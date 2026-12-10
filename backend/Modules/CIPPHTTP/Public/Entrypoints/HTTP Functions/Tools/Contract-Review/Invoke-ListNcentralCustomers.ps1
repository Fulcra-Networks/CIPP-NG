function Invoke-ListNcentralCustomers {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists the N-able N-central customers (id and name) the configured N-central API user can see, for linking a tenant to its N-central customer in Contract Review.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
        $Configuration = if ($ConfigRow.config) { ($ConfigRow.config | ConvertFrom-Json -Depth 10).NCentral }
        if ($Configuration.Enabled -ne $true) {
            throw [System.ArgumentException]::new('The N-central integration is off. Turn it on under Settings > Integrations > N-able N-central.')
        }
        $Rows = foreach ($Customer in @(Get-NcentralCustomers -Configuration $Configuration)) {
            [pscustomobject]@{ id = $Customer.customerId; name = "$($Customer.customerName)" }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @(@($Rows) | Sort-Object name)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing N-central customers failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing N-central customers failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
