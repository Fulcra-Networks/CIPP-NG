function Invoke-ListAzureBillingRuns {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists Azure Billing months: fetch state, Arrow totals (cost and sell), latest usage day, and whether the month was sent to Autotask.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Runs = @(Get-CIPPAzDataTableEntity @RunTable -Filter "RowKey eq 'run'")
        $Rows = foreach ($Run in $Runs) {
            [pscustomobject]@{
                month           = $Run.PartitionKey
                fetchState      = $Run.fetchState
                sendState       = $Run.sendState
                requestedBy     = $Run.requestedBy
                requestedAt     = $Run.requestedAt
                readyAt         = $Run.readyAt
                sentBy          = $Run.sentBy
                sentAt          = $Run.sentAt
                exportCount     = $Run.exportCount
                failedCount     = $Run.failedCount
                lineCount       = $Run.lineCount
                cost            = $Run.buyTotal
                sell            = $Run.sellTotal
                usageMax        = $Run.usageMax
                reachesMonthEnd = $Run.reachesMonthEnd
                totalsStable    = $Run.totalsStable
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object month -Descending)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing Azure Billing months failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing Azure Billing months failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
