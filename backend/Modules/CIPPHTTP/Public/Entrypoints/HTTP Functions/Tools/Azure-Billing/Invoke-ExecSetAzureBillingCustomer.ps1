function Invoke-ExecSetAzureBillingCustomer {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Links an Arrow customer to an Autotask company for Azure Billing, with the defaults every resource group uses unless an override says otherwise: contract, markup % and its formula, billable, and whether resource groups are summed into one charge. Replaces the customer's existing link.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Arrow customer reference (Customer Xsp Ref).
    $CustomerRef = "$($Request.Body.customerRef)".Trim()
    if ($CustomerRef -notmatch '^[A-Za-z0-9_.-]{1,64}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'customerRef is required: the Arrow customer reference.' } })
    }
    # Autotask company id.
    $CompanyId = $Request.Body.companyId -as [long]
    # Default Autotask contract id. Needs companyId.
    $ContractId = $Request.Body.contractId -as [long]
    # Markup in percent (10 = 10%), 0 to 100.
    $MarkupPct = if ("$($Request.Body.markupPct)") { $Request.Body.markupPct -as [double] } else { [double]0 }
    # Markup formula: add (sell x (1 + markup %), the default) or recover (sell / (1 - markup %), so a tax of markup % on the price is recovered exactly).
    $MarkupMethod = if ("$($Request.Body.markupMethod)".Trim()) { "$($Request.Body.markupMethod)".Trim().ToLowerInvariant() } else { 'add' }
    # Optional billing code id, replacing the global setting for this customer.
    $BillingCodeId = $Request.Body.billingCodeId -as [long]
    if ($null -eq $MarkupPct -or $MarkupPct -lt 0 -or $MarkupPct -gt 100) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'markupPct must be a number from 0 to 100.' } })
    }
    if ($MarkupMethod -notin 'add', 'recover') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "markupMethod must be 'add' or 'recover'." } })
    }
    if ($MarkupMethod -eq 'recover' -and $MarkupPct -ge 100) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'A tax-recovery markup must be below 100%.' } })
    }
    if ($ContractId -and -not $CompanyId) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Choose the Autotask company before the contract.' } })
    }

    try {
        # Names come from Autotask, never the request, so a stored name always matches its id.
        $Names = if ($CompanyId) { Get-AzureBillingAutotaskNames -CompanyId $CompanyId -ContractId $ContractId }
        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $Entity = @{
            PartitionKey = 'customer'
            RowKey       = $CustomerRef
            # Arrow customer name, for display.
            customer     = "$($Request.Body.customer)"
            markupPct    = $MarkupPct
            markupMethod = $MarkupMethod
            # Charges are billable to the company. Default true.
            billable     = $Request.Body.billable -ne $false
            # Sum this customer's resource groups into one charge per contract.
            sumGroup     = $Request.Body.sumGroup -eq $true
            # Bill this customer. Default true.
            enabled      = $Request.Body.enabled -ne $false
            source       = 'manual'
            updatedBy    = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
            updatedAt    = [datetime]::UtcNow.ToString('o')
        }
        if ($CompanyId) { $Entity.companyId = $CompanyId; $Entity.companyName = $Names.companyName }
        if ($ContractId) { $Entity.contractId = $ContractId; $Entity.contractName = $Names.contractName }
        if ($BillingCodeId) { $Entity.billingCodeId = $BillingCodeId }
        # Optional charge name, replacing the global setting for this customer. Tokens: {rg}, {license}, {subscription}, {customer}.
        if ("$($Request.Body.chargeNameTemplate)".Trim()) { $Entity.chargeNameTemplate = "$($Request.Body.chargeNameTemplate)".Trim() }

        $CustomerTable = Get-CIPPTable -TableName 'AzBillingCustomers'
        Add-CIPPAzDataTableEntity @CustomerTable -Entity $Entity -Force
        $Message = "Saved the Azure Billing link for $CustomerRef$(if ($Entity.customer) { " ($($Entity.customer))" })."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "$Message Company $CompanyId, contract $ContractId, markup $MarkupPct% ($MarkupMethod), enabled $($Entity.enabled)." -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Saving the Azure Billing link for $CustomerRef failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Message = "Saving the Azure Billing link for $CustomerRef failed: $($ErrorMessage.NormalizedError)"
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
