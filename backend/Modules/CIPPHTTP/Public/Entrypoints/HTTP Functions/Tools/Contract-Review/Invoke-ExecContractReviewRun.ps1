function Invoke-ExecContractReviewRun {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Starts a Contract Review run in the background: Autotask contract units and configuration items against each linked tenant's licensed users, plus unassigned licenses in every tenant. Returns the run id; ListContractReviewRuns shows when it is complete.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Today = [datetime]::UtcNow.Date
    # Compare the contract units in effect on this date, yyyy-MM-dd. Default: the 1st of next month.
    $CompareInput = "$($Request.Body.compareDate)".Trim()
    $CompareDate = [datetime]::new($Today.Year, $Today.Month, 1).AddMonths(1)
    if ($CompareInput -and -not [datetime]::TryParseExact($CompareInput, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$CompareDate)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'compareDate must be a date as yyyy-MM-dd.' } })
    }

    try {
        $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
        $Since = [datetime]::UtcNow.AddMinutes(-30).ToString('o')
        $Running = @(Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and state eq 'Running' and startedAt ge '$Since'" -Property PartitionKey, RowKey, startedBy)
        if ($Running.Count) {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Conflict
                    Body       = @{ Results = "A review started by $($Running[0].startedBy) is still running. Wait for it to finish, then run again." }
                })
        }

        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $Started = Start-ContractReviewRun -CompareDate $CompareDate -StartedBy "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
        $RunId = $Started.RunId
        $CompareLabel = $Started.CompareDate

        $Message = "Started a contract review of $($Started.TenantCount) linked tenants and the licenses of every tenant, comparing contract units as of $CompareLabel."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::Accepted
        $Body = @{ Results = $Message; runId = $RunId }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Starting a contract review failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Starting a contract review failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
