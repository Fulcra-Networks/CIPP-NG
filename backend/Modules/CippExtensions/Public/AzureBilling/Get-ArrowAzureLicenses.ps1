function Get-ArrowAzureLicenses {
    <#
    .SYNOPSIS
        Lists the Azure licenses of every Arrow customer.
    .DESCRIPTION
        Fulcra custom extension (migration plan 04a). A license is Azure when its SKU is in the configured SKU list
        (comma separated; default Azure Plan 'DZH318Z0BPS6:0001'). Licenses in every state are returned, because a
        license cancelled during the month still has usage to bill.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [Parameter(Mandatory = $true)]
        [hashtable]$Headers
    )

    $SkuList = @("$($Configuration.SKU)" -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($SkuList.Count -eq 0) { $SkuList = @('DZH318Z0BPS6:0001') }
    $Skus = [System.Collections.Generic.HashSet[string]]::new([string[]]$SkuList, [System.StringComparer]::OrdinalIgnoreCase)

    $Customers = Invoke-ArrowRequest -Configuration $Configuration -Headers $Headers -Path '/customers'
    if ($Customers.StatusCode -ne 200) {
        throw "Arrow customer list failed ($($Customers.StatusCode)): $($Customers.Text)"
    }
    foreach ($Customer in @($Customers.Json.data.customers)) {
        if (-not $Customer.Reference) { continue }
        $Licenses = Invoke-ArrowRequest -Configuration $Configuration -Headers $Headers -Path "/customers/v2/$([uri]::EscapeDataString($Customer.Reference))/licenses"
        if ($Licenses.StatusCode -ne 200) {
            throw "Arrow license list for $($Customer.Reference) failed ($($Licenses.StatusCode)): $($Licenses.Text)"
        }
        foreach ($License in @($Licenses.Json.data.licenses)) {
            if (-not $License.license_id -or -not $Skus.Contains("$($License.sku)")) { continue }
            [pscustomobject]@{
                customerRef  = "$($Customer.Reference)"
                customer     = "$($Customer.CompanyName)"
                licenseRef   = "$($License.license_id)"
                friendlyName = "$($License.friendlyName ?? $License.name)"
                state        = "$($License.state)"
            }
        }
    }
}
