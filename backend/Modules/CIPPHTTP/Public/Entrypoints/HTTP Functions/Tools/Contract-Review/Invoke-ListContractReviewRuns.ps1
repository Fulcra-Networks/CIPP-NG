function Invoke-ListContractReviewRuns {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists Contract Review runs, newest first: state, the date contract units were compared as of, who started it, and how many findings it has per status.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
        $Runs = @(Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run'")
        $Rows = foreach ($Run in $Runs) {
            [pscustomobject]@{
                runId         = $Run.RowKey
                state         = $Run.state
                compareDate   = $Run.compareDate
                startedAt     = $Run.startedAt
                startedBy     = $Run.startedBy
                finishedAt    = $Run.finishedAt
                tenantCount   = $Run.tenantCount
                countOK       = $Run.countOK
                countMismatch = $Run.countMismatch
                countReview   = $Run.countReview
                countInfo     = $Run.countInfo
                countError    = $Run.countError
                cacheAsOf     = $Run.cacheAsOf
                sopUrl        = $Run.sopUrl
                error         = $Run.error
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object runId)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing contract review runs failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing contract review runs failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
