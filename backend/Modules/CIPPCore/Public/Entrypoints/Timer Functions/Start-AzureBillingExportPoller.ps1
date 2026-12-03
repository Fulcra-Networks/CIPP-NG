function Start-AzureBillingExportPoller {
    <#
    .SYNOPSIS
        Finishes Azure Billing fetches that are still running.
    .DESCRIPTION
        Fulcra custom extension (migration plan 04a). The billing wizard checks its fetch every PollSeconds while
        it is open; this timer (every 5 minutes) finishes a fetch left running when the page was closed.
        Returns at once when no month is being fetched.
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding()]
    param()
    try {
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Runs = @(Get-CIPPAzDataTableEntity @RunTable -Filter "fetchState eq 'Requested'" -Property PartitionKey, RowKey)
        if ($Runs.Count -eq 0) { return }
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        if ($Configuration.AzureBilling.Enabled -ne $true) { return }
        foreach ($Run in $Runs) {
            $null = Update-AzureBillingExports -Configuration $Configuration -Month $Run.PartitionKey
        }
    } catch {
        Write-LogMessage -API 'Scheduler_AzureBilling' -tenant 'none' -message "Azure Billing export check failed: $($_.Exception.Message)" -sev Error
    }
}
