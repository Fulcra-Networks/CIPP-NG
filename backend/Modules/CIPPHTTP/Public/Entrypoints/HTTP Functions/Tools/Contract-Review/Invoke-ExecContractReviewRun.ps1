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

        $Table = Get-CIPPTable -TableName Extensionsconfig
        $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
        $Config = if ($ConfigRow.config) { $ConfigRow.config | ConvertFrom-Json -Depth 10 }
        $Settings = $Config.ContractReview
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        $CustomerIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable -Property PartitionKey, RowKey, enabled)) {
            if ($Link.enabled -ne $false) { [void]$CustomerIds.Add([string]$Link.PartitionKey) }
        }

        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $RunId = ([datetime]::MaxValue.Ticks - [datetime]::UtcNow.Ticks).ToString('D19')
        $CompareLabel = $CompareDate.ToString('yyyy-MM-dd')
        $TodayLabel = $Today.ToString('yyyy-MM-dd')
        Add-CIPPAzDataTableEntity @RunTable -Force -Entity @{
            PartitionKey  = 'run'
            RowKey        = $RunId
            state         = 'Running'
            compareDate   = $CompareLabel
            startedAt     = [datetime]::UtcNow.ToString('o')
            startedBy     = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
            tenantCount   = $CustomerIds.Count
            sopUrl        = "$($Settings.sopUrl)"
            schemaVersion = 1
        }

        $CategoryIds = @(foreach ($Id in @("$($Settings.ciCategoryIds)" -split '[,\s]+')) { if ($Id -as [long]) { [long]$Id } })
        # N-central device classes counted as workstations: a list, or one comma-separated string.
        $DeviceClasses = @(foreach ($Value in @($Settings.ncentralDeviceClasses)) { foreach ($Class in "$Value" -split ',') { if ($Class.Trim()) { $Class.Trim() } } })
        if (-not $DeviceClasses.Count) { $DeviceClasses = @('Workstations - Windows', 'Laptop - Windows') }
        $Ncentral = [pscustomobject]@{
            Enabled       = $Config.NCentral.Enabled -eq $true
            ApiHost       = "$($Config.NCentral.ApiHost)"
            DeviceClasses = $DeviceClasses
        }
        $Batch = @(
            foreach ($CustomerId in $CustomerIds) {
                [pscustomobject]@{
                    FunctionName = 'ContractReviewTenant'
                    RunId        = $RunId
                    CustomerId   = $CustomerId
                    CompareDate  = $CompareLabel
                    Today        = $TodayLabel
                    CategoryIds  = $CategoryIds
                    Ncentral     = $Ncentral
                }
            }
            [pscustomobject]@{
                FunctionName = 'ContractReviewLicenses'
                RunId        = $RunId
                LicenseNotes = @(foreach ($Note in @($Settings.licenseNotes)) { if ($Note.match) { @{ match = "$($Note.match)"; note = "$($Note.note)" } } })
            }
        )
        $null = Start-CIPPOrchestrator -InputObject ([pscustomobject]@{
                OrchestratorName = "ContractReview_$RunId"
                Batch            = $Batch
                SkipLog          = $true
                PostExecution    = @{
                    FunctionName = 'ContractReviewFinish'
                    Parameters   = @{ RunId = $RunId; CustomerIds = @($CustomerIds) }
                }
            })

        $Message = "Started a contract review of $($CustomerIds.Count) linked tenants and the licenses of every tenant, comparing contract units as of $CompareLabel."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::Accepted
        $Body = @{ Results = $Message; runId = $RunId }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Starting a contract review failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        if ($RunId) {
            try { Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'run'; RowKey = $RunId; state = 'Failed'; error = "$($ErrorMessage.NormalizedError)" } } catch { $null = $_ }
        }
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Starting a contract review failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
