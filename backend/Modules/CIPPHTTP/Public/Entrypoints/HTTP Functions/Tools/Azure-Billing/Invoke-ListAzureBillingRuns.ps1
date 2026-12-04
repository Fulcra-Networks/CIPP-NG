function Invoke-ListAzureBillingRuns {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists Azure Billing months: fetch state, Arrow totals (cost and sell), latest usage day, and whether the month was sent to Autotask and for how much. sentSource says whether NG or the old billing tool (Legacy) sent it.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Runs = @(Get-CIPPAzDataTableEntity @RunTable -Filter "RowKey eq 'run' and PartitionKey lt 'A'")
        $SentByMonth = @{}
        foreach ($Sent in @(Get-AzureBillingSentCharges)) {
            if ($Sent.status -ne 'Sent') { continue }
            if (-not $SentByMonth[$Sent.month]) { $SentByMonth[$Sent.month] = @{ source = $Sent.source; total = [decimal]0; count = 0 } }
            $SentByMonth[$Sent.month].total += $Sent.price
            $SentByMonth[$Sent.month].count++
        }
        $RunMonths = [System.Collections.Generic.HashSet[string]]::new()
        $Rows = foreach ($Run in $Runs) {
            $null = $RunMonths.Add($Run.PartitionKey)
            [pscustomobject]@{
                month           = $Run.PartitionKey
                sentSource      = $SentByMonth[$Run.PartitionKey].source
                sentTotal       = $SentByMonth[$Run.PartitionKey].total
                sentCount       = $SentByMonth[$Run.PartitionKey].count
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
        $LegacyRows = foreach ($Month in $SentByMonth.Keys) {
            if ($RunMonths.Contains($Month)) { continue }
            [pscustomobject]@{
                month      = $Month
                sentSource = $SentByMonth[$Month].source
                sentTotal  = $SentByMonth[$Month].total
                sentCount  = $SentByMonth[$Month].count
                sendState  = 'Sent'
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @(@($Rows; $LegacyRows) | Sort-Object month -Descending)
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
