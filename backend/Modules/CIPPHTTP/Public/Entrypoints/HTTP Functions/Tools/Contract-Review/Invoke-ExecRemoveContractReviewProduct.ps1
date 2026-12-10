function Invoke-ExecRemoveContractReviewProduct {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Removes a saved Contract Review product mapping: the default, or with tenantFilter that tenant's own mapping, so the tenant goes back to the default. With serviceId, the service counts as a possible Microsoft license again.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Remove this tenant's own mapping. Leave out to remove the default.
    $TenantFilter = "$($Request.Body.tenantFilter)".Trim()
    # Microsoft skuId of the product.
    $SkuInput = "$($Request.Body.skuId)".Trim()
    $SkuId = [guid]::Empty
    # Autotask service id marked as not a Microsoft license.
    $ServiceId = $Request.Body.serviceId -as [long]
    if (-not [guid]::TryParse($SkuInput, [ref]$SkuId) -and -not ($ServiceId -gt 0)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'skuId or serviceId is required.' } })
    }

    try {
        $Tenant = $null
        if ($TenantFilter) {
            $Tenant = @(Get-Tenants -TenantFilter $TenantFilter -IncludeErrors)[0]
            if (-not $Tenant.customerId) {
                throw [System.Management.Automation.ItemNotFoundException]::new("Tenant $TenantFilter was not found.")
            }
        }
        $ProductTable = Get-CIPPTable -TableName 'ContractReviewProducts'
        $PartitionKey = if ($Tenant) { "$($Tenant.customerId)" } else { 'default' }
        $RowKey = if ($SkuInput) { "sku-$SkuId" } else { "service-$ServiceId" }
        $Existing = Get-CIPPAzDataTableEntity @ProductTable -Filter "PartitionKey eq '$PartitionKey' and RowKey eq '$RowKey'" -Property PartitionKey, RowKey, name
        if (-not $Existing) {
            throw [System.Management.Automation.ItemNotFoundException]::new('There is no saved mapping to remove.')
        }
        Remove-AzDataTableEntity @ProductTable -Entity $Existing -Force
        $Message = "Removed the Contract Review mapping of $($Existing.name)$(if ($Tenant) { " for $($Tenant.displayName); the tenant uses the default again" }). It takes effect on the next review."
        Write-LogMessage -headers $Headers -API $APIName -tenant ($Tenant.defaultDomainName ?? 'none') -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Removing the Contract Review mapping failed: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant ($Tenant.defaultDomainName ?? 'none') -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
