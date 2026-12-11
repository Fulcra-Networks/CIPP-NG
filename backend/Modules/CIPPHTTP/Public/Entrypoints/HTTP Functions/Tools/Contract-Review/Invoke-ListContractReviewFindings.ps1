function Invoke-ListContractReviewFindings {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists one Contract Review run's findings by section: what was checked, its status (OK, Mismatch, Review, Info, Error), the expected and actual values, and the action to take.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # The run id, from ListContractReviewRuns.
    $RunId = "$($Request.Query.runId)"
    if ($RunId -notmatch '^\d{19}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'runId is required: the id of a contract review run.' } })
    }

    try {
        $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
        $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey eq '$RunId'" -Property PartitionKey, RowKey
        if (-not $Run) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = "There is no contract review run $RunId." } })
        }
        $SectionOrder = @{ 'User Service Review' = 1; 'PC Service Review' = 2; 'Devices not on contract' = 3; 'Device Review' = 4; 'License Review' = 5; 'Microsoft License Review' = 6; 'Group License Review' = 7 }
        $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
        $Rows = foreach ($Finding in @(Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$RunId'")) {
            [pscustomobject]@{
                findingKey   = $Finding.RowKey
                section      = $Finding.section
                sectionOrder = $SectionOrder["$($Finding.section)"] ?? 9
                scope        = $Finding.scope
                check        = $Finding.check
                checkId      = $Finding.checkId
                status       = $Finding.status
                expected     = $Finding.expected
                actual       = $Finding.actual
                action       = $Finding.action
                detail       = $Finding.detail
                tenantId     = $Finding.tenantId
                companyId    = $Finding.companyId
                subject      = $Finding.subject
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object sectionOrder, scope, check)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing the findings of contract review run $RunId failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing the findings of contract review run $RunId failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
