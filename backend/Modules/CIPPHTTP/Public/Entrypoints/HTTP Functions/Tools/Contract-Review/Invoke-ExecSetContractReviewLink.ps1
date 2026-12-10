function Invoke-ExecSetContractReviewLink {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Links a tenant to an Autotask company for Contract Review: the company's managed services contract with the services that bill users and PCs, the Microsoft licenses that count as a billed user, and the contracts that bill Microsoft licenses. A company needs a managed services contract, a Microsoft contract, or both. Replaces the tenant's existing link to the same company. A tenant can be linked to several companies.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter

    # Autotask company id.
    $CompanyId = $Request.Body.companyId -as [long]
    # Autotask contract id of the managed services contract: one of the company's active recurring contracts. Optional when Microsoft contracts are given.
    $ContractId = $Request.Body.contractId -as [long]
    if (-not $CompanyId -or $CompanyId -lt 1) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'companyId is required: the Autotask company id.' } })
    }
    $Invalid = [System.Collections.Generic.List[string]]::new()
    if ("$($Request.Body.contractId)" -and -not ($ContractId -gt 0)) { $Invalid.Add("contract '$($Request.Body.contractId)'") }
    # Autotask contract ids that bill Microsoft licenses: active recurring contracts of the same company.
    $MicrosoftContractIds = @(foreach ($Value in @($Request.Body.microsoftContractIds)) {
            if ($null -eq $Value -or "$Value" -eq '') { continue }
            $Id = ($Value.value ?? $Value) -as [long]
            if ($Id -gt 0) { $Id } else { $Invalid.Add("Microsoft contract '$Value'") }
        }) | Select-Object -Unique
    $MicrosoftContractIds = @($MicrosoftContractIds)
    # Autotask service ids that bill per user.
    $UserServiceIds = @(foreach ($Value in @($Request.Body.userServiceIds)) {
            if ($null -eq $Value -or "$Value" -eq '') { continue }
            $Id = ($Value.value ?? $Value) -as [long]
            if ($Id -gt 0) { $Id } else { $Invalid.Add("user service '$Value'") }
        })
    # Autotask service ids that bill per PC.
    $PcServiceIds = @(foreach ($Value in @($Request.Body.pcServiceIds)) {
            if ($null -eq $Value -or "$Value" -eq '') { continue }
            $Id = ($Value.value ?? $Value) -as [long]
            if ($Id -gt 0) { $Id } else { $Invalid.Add("PC service '$Value'") }
        })
    # Microsoft skuIds whose group members are billed users. Default: Microsoft 365 Business Premium.
    $UserSkuIds = @(foreach ($Value in @($Request.Body.userSkuIds)) {
            if ($null -eq $Value -or "$Value" -eq '') { continue }
            $Guid = [guid]::Empty
            if ([guid]::TryParse("$($Value.value ?? $Value)", [ref]$Guid)) { $Guid.ToString() } else { $Invalid.Add("license '$Value'") }
        })
    if ($UserSkuIds.Count -eq 0) { $UserSkuIds = @('cbdc14ab-d96c-4c30-b9f4-6ada7cdc1d46') }
    # Accounts that hold a directly assigned user license on purpose, such as your admin account.
    $AdminAccounts = @(foreach ($Value in @($Request.Body.adminAccounts)) { if ("$Value".Trim()) { "$($Value.value ?? $Value)".Trim() } })
    # Shared accounts that are billed on purpose.
    $SharedAccounts = @(foreach ($Value in @($Request.Body.sharedAccounts)) { if ("$Value".Trim()) { "$($Value.value ?? $Value)".Trim() } })
    # N-central customer id (ListNcentralCustomers), for the RMM device checks. Optional.
    $NcentralCustomerId = "$($Request.Body.ncentralCustomerId)".Trim()
    if ($NcentralCustomerId -and -not (($NcentralCustomerId -as [long]) -gt 0)) { $Invalid.Add("N-central customer '$NcentralCustomerId'") }
    if ($Invalid.Count) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "These values are not valid ids: $($Invalid -join ', ')." } })
    }
    if (-not $ContractId -and $MicrosoftContractIds.Count -eq 0) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose the managed services contract, at least one Microsoft contract, or both.' } })
    }
    if (-not $ContractId -and ($UserServiceIds.Count -or $PcServiceIds.Count)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose the contract that bills the user and PC services.' } })
    }
    if ($ContractId -and $UserServiceIds.Count -eq 0 -and $PcServiceIds.Count -eq 0) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose at least one user or PC service.' } })
    }

    try {
        $Tenant = @(Get-Tenants -TenantFilter $TenantFilter -IncludeErrors)[0]
        if (-not $Tenant.customerId) {
            throw [System.Management.Automation.ItemNotFoundException]::new("Tenant $TenantFilter was not found.")
        }
        # Names come from Autotask, never the request, so a stored name always matches its id.
        $Names = Get-AzureBillingAutotaskNames -CompanyId $CompanyId -ContractId $ContractId
        $MicrosoftContractNames = @(foreach ($Id in $MicrosoftContractIds) { "$((Get-AzureBillingAutotaskNames -CompanyId $CompanyId -ContractId $Id).contractName)" })
        $ServiceIds = @($UserServiceIds; $PcServiceIds)
        $Found = [System.Collections.Generic.HashSet[long]]::new()
        if ($ServiceIds.Count) { foreach ($Service in @(Get-AutotaskServices -Ids $ServiceIds)) { [void]$Found.Add([long]$Service.id) } }
        $Unknown = @(foreach ($Id in $ServiceIds) { if (-not $Found.Contains($Id)) { $Id } })
        if ($Unknown.Count) {
            throw [System.ArgumentException]::new("Autotask has no service with id $($Unknown -join ', ').")
        }

        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $Entity = @{
            PartitionKey       = "$($Tenant.customerId)"
            RowKey             = "$CompanyId"
            companyName        = "$($Names.companyName)"
            userServiceIds     = ConvertTo-Json -InputObject @($UserServiceIds) -Compress
            pcServiceIds       = ConvertTo-Json -InputObject @($PcServiceIds) -Compress
            userSkuIds         = ConvertTo-Json -InputObject @($UserSkuIds) -Compress
            adminAccounts      = ConvertTo-Json -InputObject @($AdminAccounts) -Compress
            sharedAccounts     = ConvertTo-Json -InputObject @($SharedAccounts) -Compress
            ncentralCustomerId = $NcentralCustomerId
            # Review this company. Default true.
            enabled            = $Request.Body.enabled -ne $false
            updatedBy          = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
            updatedAt          = [datetime]::UtcNow.ToString('o')
        }
        if ($ContractId) {
            $Entity.contractId = $ContractId
            $Entity.contractName = "$($Names.contractName)"
        }
        if ($MicrosoftContractIds.Count) {
            $Entity.microsoftContractIds = ConvertTo-Json -InputObject @($MicrosoftContractIds) -Compress
            $Entity.microsoftContractNames = ConvertTo-Json -InputObject @($MicrosoftContractNames) -Compress
        }
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        Add-CIPPAzDataTableEntity @LinkTable -Entity $Entity -Force
        $Message = "Linked $($Tenant.displayName) to $($Names.companyName), contract $(@(if ($ContractId) { $Names.contractName }; $MicrosoftContractNames) -join ', '), for Contract Review."
        Write-LogMessage -headers $Headers -API $APIName -tenant $Tenant.defaultDomainName -message "$Message User services $($UserServiceIds -join ', '); PC services $($PcServiceIds -join ', '); enabled $($Entity.enabled)." -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Saving the Contract Review link for $TenantFilter failed: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
