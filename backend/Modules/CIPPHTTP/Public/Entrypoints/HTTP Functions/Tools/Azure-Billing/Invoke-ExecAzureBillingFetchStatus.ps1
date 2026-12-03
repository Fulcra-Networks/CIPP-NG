function Invoke-ExecAzureBillingFetchStatus {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Checks a month's Arrow exports and returns the fetch progress. Exports Arrow has finished are downloaded and totalled by resource group. The billing wizard calls this every pollSeconds while a fetch is running.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # The usage month, yyyy-MM.
    $Month = "$($Request.Body.billMonth)"
    if ($Month -notmatch '^\d{4}-(0[1-9]|1[0-2])$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'billMonth is required, as yyyy-MM.' } })
    }

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        $Status = Update-AzureBillingExports -Configuration $Configuration -Month $Month
        $StatusCode = [HttpStatusCode]::OK
        $Body = @{
            Results     = "Azure usage for $($Month): $($Status.Run.fetchState)"
            Run         = $Status.Run
            Exports     = @($Status.Exports)
            PollSeconds = $Status.PollSeconds
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Azure Billing status for $Month failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Azure Billing status for $Month failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
