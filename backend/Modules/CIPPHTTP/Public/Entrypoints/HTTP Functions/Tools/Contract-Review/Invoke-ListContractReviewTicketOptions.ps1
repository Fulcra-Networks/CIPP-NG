function Invoke-ListContractReviewTicketOptions {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists the Autotask values the Contract Review ticket can use: active companies, and the active ticket queues, issue types, sub-issue types (with the issue type each belongs to) and priorities. Read from Autotask.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Fields = @(Get-AutotaskTicketFieldPicklists)
        $Pick = @{}
        foreach ($Name in 'queueID', 'issueType', 'subIssueType', 'priority') {
            $Field = $Fields.Where({ $_.name -eq $Name }, 'First')[0]
            $Pick[$Name] = @(foreach ($Value in @($Field.picklistValues)) {
                    if ($Value.isActive -eq $false) { continue }
                    [pscustomobject]@{ value = "$($Value.value)"; label = "$($Value.label)"; parent = "$($Value.parentValue)"; isDefault = $Value.isDefaultValue -eq $true }
                })
        }
        $Companies = @(Get-AutotaskCompanies -queryObj @{ filter = @(@{ op = 'eq'; field = 'isActive'; value = $true }) })
        if ($Companies.Count -eq 1 -and $Companies[0].id -eq -1) { throw "$($Companies[0].companyName)" }
        $StatusCode = [HttpStatusCode]::OK
        $Body = [pscustomobject]@{
            companies     = @(foreach ($Company in ($Companies | Sort-Object companyName)) { [pscustomobject]@{ value = "$($Company.id)"; label = "$($Company.companyName)" } })
            queues        = @($Pick['queueID'] | Sort-Object label)
            issueTypes    = @($Pick['issueType'] | Sort-Object label)
            subIssueTypes = @($Pick['subIssueType'] | Sort-Object label)
            priorities    = @($Pick['priority'])
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Reading the Autotask ticket options failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Reading the Autotask ticket options failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
