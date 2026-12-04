function Invoke-ExecSetAzureBillingOverride {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Sets an Azure Billing override for one resource group of an Arrow license, or for the whole license with group '*'. Only the fields given replace the customer's defaults; exclude stops the resource group being sent. Replaces any existing override for the same license and group.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Arrow license reference the resource group belongs to.
    $LicenseRef = "$($Request.Body.licenseRef)".Trim().ToUpperInvariant()
    # Resource group name, or * for the whole license.
    $Group = "$($Request.Body.group)".Trim()
    # Arrow customer reference that owns the license.
    $CustomerRef = "$($Request.Body.customerRef)".Trim()
    if ($LicenseRef -notmatch '^[A-Z0-9_.-]{1,64}$' -or -not $Group -or $CustomerRef -notmatch '^[A-Za-z0-9_.-]{1,64}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'licenseRef, group and customerRef are required.' } })
    }
    $GroupKey = if ($Group -eq '*') { '*' } else { ConvertTo-AzureBillingGroupKey -Group $Group }
    # Autotask company id, replacing the customer's.
    $CompanyId = $Request.Body.companyId -as [long]
    # Autotask contract id, replacing the customer's default. Needs companyId.
    $ContractId = $Request.Body.contractId -as [long]
    # Markup in percent (10 = 10%), replacing the customer's. Leave out to inherit.
    $MarkupPct = if ("$($Request.Body.markupPct)") { $Request.Body.markupPct -as [double] }
    if ("$($Request.Body.markupPct)" -and ($null -eq $MarkupPct -or $MarkupPct -lt 0 -or $MarkupPct -gt 100)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'markupPct must be a number from 0 to 100.' } })
    }
    if ($ContractId -and -not $CompanyId) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose the Autotask company before the contract.' } })
    }

    $Entity = @{
        PartitionKey = $LicenseRef
        RowKey       = $GroupKey
        customerRef  = $CustomerRef
        group        = $Group
    }
    if ($CompanyId) { $Entity.companyId = $CompanyId; $Entity.companyName = "$($Request.Body.companyName)" }
    if ($ContractId) { $Entity.contractId = $ContractId; $Entity.contractName = "$($Request.Body.contractName)" }
    if ($null -ne $MarkupPct) { $Entity.markupPct = $MarkupPct }
    # Billable to the company, replacing the customer's. Leave out to inherit.
    if ($null -ne $Request.Body.billable) { $Entity.billable = $Request.Body.billable -eq $true }
    # Sum into one charge per contract, replacing the customer's. Leave out to inherit.
    if ($null -ne $Request.Body.sumGroup) { $Entity.sumGroup = $Request.Body.sumGroup -eq $true }
    # Never send this resource group.
    if ($Request.Body.exclude -eq $true) { $Entity.exclude = $true }
    if (-not ($Entity.ContainsKey('contractId') -or $Entity.ContainsKey('markupPct') -or $Entity.ContainsKey('billable') -or $Entity.ContainsKey('sumGroup') -or $Entity.ContainsKey('exclude'))) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'The override changes nothing. Remove it instead.' } })
    }

    try {
        # The license must belong to the customer, as the latest Arrow fetch of it says.
        $ExportTable = Get-CIPPTable -TableName 'AzBillingExports'
        $Owner = @(Get-CIPPAzDataTableEntity @ExportTable -Filter "RowKey eq '$LicenseRef'" -Property PartitionKey, RowKey, customerRef, customer) |
            Sort-Object -Property PartitionKey -Descending | Select-Object -First 1
        if (-not $Owner) {
            throw [System.ArgumentException]::new("License $LicenseRef is not in any Arrow fetch. Fetch a month that includes it first.")
        }
        if ("$($Owner.customerRef)" -ne $CustomerRef) {
            throw [System.ArgumentException]::new("License $LicenseRef belongs to Arrow customer $($Owner.customerRef) ($($Owner.customer)), not $CustomerRef.")
        }
        if ($ContractId) {
            $Contracts = @(Get-AutotaskCompanyContracts -CompanyId $CompanyId)
            if ($Contracts.Count -eq 1 -and $null -eq $Contracts[0].id -and "$($Contracts[0].name)" -like 'Could not get*') { throw "$($Contracts[0].name)" }
            if (-not $Contracts.Where({ "$($_.id)" -eq "$ContractId" }, 'First')) {
                throw [System.ArgumentException]::new("Contract $ContractId is not an active recurring contract of Autotask company $CompanyId.")
            }
        }
        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $Entity.source = 'manual'
        $Entity.updatedBy = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
        $Entity.updatedAt = [datetime]::UtcNow.ToString('o')
        $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
        Add-CIPPAzDataTableEntity @OverrideTable -Entity $Entity -Force
        $Message = "Saved the Azure Billing override for $LicenseRef / $Group."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "$Message Company $CompanyId, contract $ContractId, markup $MarkupPct, exclude $($Entity.exclude -eq $true)." -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Saving the Azure Billing override for $LicenseRef / $Group failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Message = "Saving the Azure Billing override for $LicenseRef / $Group failed: $($ErrorMessage.NormalizedError)"
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
