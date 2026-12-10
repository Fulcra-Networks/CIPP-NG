function Get-ContractReviewProducts {
    <#
    .SYNOPSIS
        Returns the saved Contract Review product mappings: the defaults, each tenant's overrides, and the services that are not Microsoft licenses.
    .DESCRIPTION
        A tenant's override replaces the default for the same Microsoft product. Defaults and Tenants hold the products
        by skuId; Services holds the Autotask services marked as not a Microsoft license by service id.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        # Read the overrides of this tenant only.
        [string]$CustomerId
    )

    $Products = @{ Defaults = @{}; Tenants = @{}; Services = @{} }
    $Table = Get-CIPPTable -TableName 'ContractReviewProducts'
    $Query = @{}
    if ($CustomerId) { $Query.Filter = "PartitionKey eq 'default' or PartitionKey eq '{0}'" -f (ConvertTo-CIPPODataFilterValue -Value $CustomerId -Type String) }
    foreach ($Row in @(Get-CIPPAzDataTableEntity @Table @Query)) {
        $Kind, $Id = "$($Row.RowKey)" -split '-', 2
        $ServiceIds = @(if ($Row.serviceIds) { ConvertFrom-Json -InputObject $Row.serviceIds })
        $ServiceNames = @(if ($Row.serviceNames) { ConvertFrom-Json -InputObject $Row.serviceNames })
        $Entry = [pscustomobject]@{
            name      = "$($Row.name)"
            notBilled = $Row.notBilled -eq $true
            reason    = "$($Row.reason)"
            services  = @(for ($i = 0; $i -lt $ServiceIds.Count; $i++) { [pscustomobject]@{ id = [long]$ServiceIds[$i]; name = "$($ServiceNames[$i] ?? "Service $($ServiceIds[$i])")" } })
            updatedBy = $Row.updatedBy
            updatedAt = $Row.updatedAt
        }
        if ($Kind -eq 'service') {
            $Products.Services[$Id] = $Entry
        } elseif ($Row.PartitionKey -eq 'default') {
            $Products.Defaults[$Id] = $Entry
        } else {
            $Tenant = "$($Row.PartitionKey)"
            if (-not $Products.Tenants.ContainsKey($Tenant)) { $Products.Tenants[$Tenant] = @{} }
            $Products.Tenants[$Tenant][$Id] = $Entry
        }
    }
    $Products
}
