function Invoke-ExecSetContractReviewProduct {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Sets how Contract Review compares a Microsoft product: the Autotask services that bill it, or that it is not billed, with the reason. Applies to every tenant, or with tenantFilter to that tenant only, in place of the default. With serviceId instead of skuId, marks an Autotask service as not a Microsoft license. Replaces what was saved before.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Only this tenant. Leave out for the default every tenant uses.
    $TenantFilter = "$($Request.Body.tenantFilter)".Trim()
    # Microsoft skuId of the product.
    $SkuInput = "$($Request.Body.skuId)".Trim()
    $SkuId = [guid]::Empty
    if ($SkuInput -and -not [guid]::TryParse($SkuInput, [ref]$SkuId)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'skuId must be a Microsoft skuId.' } })
    }
    # Autotask service id to mark as not a Microsoft license. Not with skuId.
    $ServiceId = ($Request.Body.serviceId.value ?? $Request.Body.serviceId) -as [long]
    # Why the product is not billed, or the service is not a Microsoft license. Required for both.
    $Reason = "$($Request.Body.reason)".Trim()
    # The product is not billed to the client.
    $NotBilled = $Request.Body.notBilled -eq $true
    $Invalid = [System.Collections.Generic.List[string]]::new()
    # Autotask service ids that bill the product. Their units are added up.
    $ServiceIds = @(foreach ($Value in @($Request.Body.serviceIds)) {
            if ($null -eq $Value -or "$Value" -eq '') { continue }
            $Id = ($Value.value ?? $Value) -as [long]
            if ($Id -gt 0) { $Id } else { $Invalid.Add("'$($Value.value ?? $Value)'") }
        }) | Select-Object -Unique
    $ServiceIds = @($ServiceIds)

    $Problem = if ($Invalid.Count) { "These are not Autotask service ids: $($Invalid -join ', ')." }
    elseif ($SkuInput -and $ServiceId) { 'Send a Microsoft product or an Autotask service, not both.' }
    elseif (-not $SkuInput -and -not ($ServiceId -gt 0)) { 'Choose a Microsoft product or an Autotask service.' }
    elseif ($ServiceId -and $TenantFilter) { 'A service is marked as not a Microsoft license for every tenant, not one.' }
    elseif (($ServiceId -or $NotBilled) -and -not $Reason) { 'Enter the reason.' }
    elseif ($NotBilled -and $ServiceIds.Count) { 'A product that is not billed has no Autotask services.' }
    elseif ($SkuInput -and -not $NotBilled -and -not $ServiceIds.Count) { 'Choose at least one Autotask service, or mark the product as not billed.' }
    if ($Problem) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = $Problem } })
    }

    $Label = if ($SkuInput) { "$SkuId" } else { "service $ServiceId" }
    try {
        $Tenant = $null
        if ($TenantFilter) {
            $Tenant = @(Get-Tenants -TenantFilter $TenantFilter -IncludeErrors)[0]
            if (-not $Tenant.customerId) {
                throw [System.Management.Automation.ItemNotFoundException]::new("Tenant $TenantFilter was not found.")
            }
        }
        # Names come from Autotask, never the request, so a stored name always matches its id.
        $LookupIds = if ($ServiceId) { @($ServiceId) } else { $ServiceIds }
        $Names = @{}
        if ($LookupIds.Count) { foreach ($Service in @(Get-AutotaskServices -Ids $LookupIds)) { $Names["$($Service.id)"] = "$($Service.name)" } }
        $Unknown = @(foreach ($Id in $LookupIds) { if (-not $Names.ContainsKey("$Id")) { $Id } })
        if ($Unknown.Count) {
            throw [System.ArgumentException]::new("Autotask has no service with id $($Unknown -join ', ').")
        }
        $Label = if ($ServiceId) { $Names["$ServiceId"] } else { @(Get-CIPPLicenseSkuName -SkuIds @("$SkuId"))[0].displayName ?? "$SkuId" }

        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $Entity = @{
            PartitionKey = if ($Tenant) { "$($Tenant.customerId)" } else { 'default' }
            RowKey       = if ($ServiceId) { "service-$ServiceId" } else { "sku-$SkuId" }
            name         = "$Label"
            notBilled    = $NotBilled -or [bool]$ServiceId
            reason       = if ($NotBilled -or $ServiceId) { $Reason } else { '' }
            serviceIds   = ConvertTo-Json -InputObject @($ServiceIds) -Compress
            serviceNames = ConvertTo-Json -InputObject @(foreach ($Id in $ServiceIds) { $Names["$Id"] }) -Compress
            updatedBy    = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
            updatedAt    = [datetime]::UtcNow.ToString('o')
        }
        $ProductTable = Get-CIPPTable -TableName 'ContractReviewProducts'
        Add-CIPPAzDataTableEntity @ProductTable -Entity $Entity -Force
        $Where = if ($Tenant) { "for $($Tenant.displayName)" } else { 'for every tenant without its own mapping' }
        $Message = if ($ServiceId) { "Marked $Label as not a Microsoft license: $Reason" }
        elseif ($NotBilled) { "Marked $Label as not billed $($Where): $Reason" }
        else { "Mapped $Label to $(@(foreach ($Id in $ServiceIds) { $Names["$Id"] }) -join ' + ') $Where." }
        $Message = "$Message It takes effect on the next review."
        Write-LogMessage -headers $Headers -API $APIName -tenant ($Tenant.defaultDomainName ?? 'none') -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Saving the Contract Review mapping of $Label failed: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant ($Tenant.defaultDomainName ?? 'none') -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
