function Invoke-ListContractReviewProducts {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists the Microsoft products Contract Review compares with Autotask contracts: every product the linked tenants own, plus saved mappings, with the Autotask services that bill it, its status (Mapped, Not billed or Unmapped) and how each tenant resolves. Also lists the Autotask services marked as not a Microsoft license.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Products = Get-ContractReviewProducts
        $TenantIndex = @{}
        foreach ($Tenant in @(Get-Tenants -IncludeErrors)) { if ($Tenant.customerId) { $TenantIndex["$($Tenant.customerId)"] = $Tenant } }

        # Linked tenants, and the user licenses User Service Review already compares there.
        $Linked = @{}
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable)) {
            $CustomerId = "$($Link.PartitionKey)"
            if ($Link.enabled -eq $false -or -not $TenantIndex.ContainsKey($CustomerId)) { continue }
            if (-not $Linked.ContainsKey($CustomerId)) { $Linked[$CustomerId] = @{ HasUserServices = $false; UserSkus = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) } }
            if (-not $Link.contractId) { continue }
            if ($Link.userServiceIds -and @(ConvertFrom-Json -InputObject $Link.userServiceIds).Count) { $Linked[$CustomerId].HasUserServices = $true }
            $UserSkus = @(if ($Link.userSkuIds) { ConvertFrom-Json -InputObject $Link.userSkuIds })
            if (-not $UserSkus.Count) { $UserSkus = @('cbdc14ab-d96c-4c30-b9f4-6ada7cdc1d46') }
            foreach ($Sku in $UserSkus) { [void]$Linked[$CustomerId].UserSkus.Add("$Sku") }
        }

        $Names = @{}
        $Owned = @{}
        $Fields = [string[]]@('License', 'skuId', 'CountAvailable', 'TotalLicenses')
        foreach ($CustomerId in $Linked.Keys) {
            foreach ($Row in @(Get-CIPPDbItem -Partition $TenantIndex[$CustomerId].defaultDomainName -Type 'LicenseOverview')) {
                if ($Row.RowKey -eq 'LicenseOverview-Count' -or -not $Row.Data) { continue }
                $License = [CIPP.CippJson]::ConvertFromJson($Row.Data, $Fields)
                $Sku = "$($License.skuId)".ToLowerInvariant()
                $Total = [int]$License.TotalLicenses
                $Saved = $Products.Defaults.ContainsKey($Sku) -or ($Products.Tenants.ContainsKey($CustomerId) -and $Products.Tenants[$CustomerId].ContainsKey($Sku))
                # 9999 or more is a free or trial product; the review skips it unless it is mapped.
                if (-not $Saved -and ($Total -le 0 -or $Total -ge 9999 -or [int]$License.CountAvailable -ge 9999)) { continue }
                $Names[$Sku] = "$($License.License)"
                if (-not $Owned.ContainsKey($Sku)) { $Owned[$Sku] = @{} }
                $Owned[$Sku][$CustomerId] = $Total
            }
        }

        $Skus = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Sku in @($Owned.Keys; $Products.Defaults.Keys; foreach ($Set in $Products.Tenants.Values) { $Set.Keys })) { [void]$Skus.Add($Sku) }
        $Rows = foreach ($Sku in $Skus) {
            $Default = $Products.Defaults[$Sku]
            $Overrides = 0
            $Name = $Names[$Sku] ?? $Default.name
            $States = [System.Collections.Generic.HashSet[string]]::new()
            $TenantRows = foreach ($CustomerId in @($Linked.Keys; $Products.Tenants.Keys) | Select-Object -Unique) {
                $Override = if ($Products.Tenants.ContainsKey($CustomerId)) { $Products.Tenants[$CustomerId][$Sku] }
                $IsOwned = $Owned.ContainsKey($Sku) -and $Owned[$Sku].ContainsKey($CustomerId)
                if (-not $TenantIndex.ContainsKey($CustomerId) -or (-not $Override -and -not $IsOwned)) { continue }
                if ($Override) { $Overrides++; $Name = $Name ?? $Override.name }
                $Entry = $Override ?? $Default
                $Status = if (-not $Entry) { 'Unmapped' } elseif ($Entry.notBilled) { 'Not billed' } else { 'Mapped' }
                $InUserReview = $Linked.ContainsKey($CustomerId) -and $Linked[$CustomerId].HasUserServices -and $Linked[$CustomerId].UserSkus.Contains($Sku)
                if ($InUserReview) { $Status = 'In User Service Review' }
                [void]$States.Add($Status)
                [pscustomobject]@{
                    customerId        = $CustomerId
                    tenant            = $TenantIndex[$CustomerId].displayName
                    defaultDomainName = $TenantIndex[$CustomerId].defaultDomainName
                    licensesOwned     = if ($IsOwned) { $Owned[$Sku][$CustomerId] } else { 0 }
                    status            = $Status
                    setBy             = if ($Override) { 'Override' } elseif ($Default) { 'Default' } else { '' }
                    services          = @(if ($Entry) { $Entry.services })
                    serviceNames      = @($Entry.services.name) -join ', '
                    reason            = "$($Entry.reason)"
                    hasOverride       = [bool]$Override
                }
            }
            [pscustomobject]@{
                kind         = 'Microsoft product'
                id           = $Sku
                name         = if ($Name) { $Name } else { $Sku }
                # Without a default, the status says whether any tenant still needs a mapping.
                status       = if ($Default) { if ($Default.notBilled) { 'Not billed' } else { 'Mapped' } } else { @('Unmapped', 'Mapped', 'Not billed', 'In User Service Review').Where({ $States.Contains($_) }, 'First')[0] ?? 'Unmapped' }
                services     = @(if ($Default) { $Default.services })
                serviceNames = @($Default.services.name) -join ', '
                reason       = "$($Default.reason)"
                hasDefault   = [bool]$Default
                overrides    = $Overrides
                tenants      = @($TenantRows | Sort-Object tenant)
                updatedBy    = $Default.updatedBy
                updatedAt    = $Default.updatedAt
            }
        }
        $ServiceRows = foreach ($ServiceId in $Products.Services.Keys) {
            $Service = $Products.Services[$ServiceId]
            [pscustomobject]@{
                kind         = 'Autotask service'
                id           = $ServiceId
                name         = $Service.name
                status       = 'Not a Microsoft license'
                services     = @()
                serviceNames = ''
                reason       = $Service.reason
                hasDefault   = $true
                overrides    = 0
                tenants      = @()
                updatedBy    = $Service.updatedBy
                updatedAt    = $Service.updatedAt
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @(@($Rows; $ServiceRows) | Sort-Object @{ Expression = 'kind'; Descending = $true }, name)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing the Contract Review products failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing the Contract Review products failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
