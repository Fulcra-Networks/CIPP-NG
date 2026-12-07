function Get-AzureBillingMappedCharges {
    <#
    .SYNOPSIS
        Resolves a month's Azure usage rows (AzBillingRawCharges) to Autotask charges.
    .DESCRIPTION
        Marketplace resource groups are informational and never sent. A disabled customer is not sent. Otherwise the
        customer's defaults apply, then a license-wide (*) override, then an exact license + resource group override.
        A row without a contract is unmapped. The customer's markupMethod sets the formula (D-047), rounded to the cent:
        'add' (default): price = sell x (1 + markup %), so 10% is exactly 10% over Arrow sell.
        'recover': price = sell / (1 - markup %), so a tax of markup % on the price leaves Fulcra exactly sell.
        Rows with sumGroup on share a chargeKey per customer and contract and are sent as one charge.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()]$RawRows = @(),
        [AllowEmptyCollection()]$Customers = @(),
        [AllowEmptyCollection()]$Overrides = @(),
        $Configuration,
        # 'LICENSE|GROUPKEY' seen in earlier months; when given, a group billed by default and not in it is flagged new.
        [System.Collections.Generic.HashSet[string]]$PreviousGroups
    )

    $CustomerIndex = @{}
    foreach ($Customer in $Customers) { $CustomerIndex[$Customer.RowKey] = $Customer }
    $OverrideIndex = @{}
    foreach ($Override in $Overrides) { $OverrideIndex["$($Override.PartitionKey)|$($Override.RowKey)"] = $Override }

    $DefaultTemplate = if ($Configuration.ChargeNameTemplate) { "$($Configuration.ChargeNameTemplate)" } else { 'Azure - {rg}' }
    $DefaultBillingCode = $Configuration.BillingCodeId

    foreach ($Row in $RawRows) {
        $License = "$($Row.licenseRef)"
        $GroupKey = ConvertTo-AzureBillingGroupKey -Group $Row.group
        $Sell = [decimal]$Row.totalCustomer
        $Link = $CustomerIndex["$($Row.customerRef)"]
        $Wide = $OverrideIndex["$License|*"]
        $Exact = $OverrideIndex["$License|$GroupKey"]

        $Status = 'Mapped'
        $Reason = $null
        $MappedBy = $null
        $CompanyId = $Link.companyId
        $ContractId = $Link.contractId
        $Billable = if ($null -ne $Link.billable) { [bool]$Link.billable } else { $true }
        $SumGroup = $Link.sumGroup -eq $true
        $MarkupPct = if ($null -ne $Link.markupPct) { [decimal]$Link.markupPct } else { [decimal]0 }
        $MarkupSource = 'inherited'
        # The formula is customer-wide; an override's markup % uses the customer's formula.
        $MarkupMethod = if ("$($Link.markupMethod)" -eq 'recover') { 'recover' } else { 'add' }
        $BillingCodeId = if ($Link.billingCodeId) { $Link.billingCodeId } else { $DefaultBillingCode }
        $Template = if ($Link.chargeNameTemplate) { "$($Link.chargeNameTemplate)" } else { $DefaultTemplate }
        if ($Link -and $ContractId) { $MappedBy = 'customer' }

        foreach ($Override in @($Wide, $Exact)) {
            if (-not $Override) { continue }
            if ($Override.companyId) { $CompanyId = $Override.companyId }
            if ($Override.contractId) { $ContractId = $Override.contractId }
            if ($null -ne $Override.billable) { $Billable = [bool]$Override.billable }
            if ($null -ne $Override.sumGroup) { $SumGroup = [bool]$Override.sumGroup }
            if ($null -ne $Override.markupPct) { $MarkupPct = [decimal]$Override.markupPct; $MarkupSource = 'override' }
            $MappedBy = if ($Override.RowKey -eq '*') { 'subscription' } else { 'override' }
        }
        $Excluded = ($Exact.exclude -eq $true) -or ($Wide.exclude -eq $true -and $Exact.exclude -ne $false)

        if ($GroupKey -like 'MARKETPLACE-*') {
            $Status = 'Informational'; $Reason = 'Marketplace usage is billed through Autotask recurring contracts.'
        } elseif ($Link -and $Link.enabled -eq $false) {
            $Status = 'Disabled'; $Reason = 'This customer is turned off for Azure billing.'
        } elseif ($Excluded) {
            $Status = 'Excluded'; $Reason = 'Excluded by an override.'
        } elseif (-not $ContractId) {
            $Status = 'Unmapped'
            $Reason = if ($Link -or $Wide -or $Exact) { 'No Autotask contract is set.' } else { 'This customer is not linked to Autotask.' }
        } elseif (-not $BillingCodeId) {
            $Status = 'Unmapped'; $Reason = 'No billing code is set. Set one under Settings > Integrations > Arrow Azure Billing.'
        } elseif ($MarkupMethod -eq 'recover' -and $MarkupPct -ge 100) {
            $Status = 'Unmapped'; $Reason = 'A tax-recovery markup must be below 100%.'
        }

        $Price = Get-AzureBillingPrice -Sell $Sell -MarkupPct $MarkupPct -MarkupMethod $MarkupMethod
        $NameGroup = if ($SumGroup) { 'All resource groups' } else { $GroupKey }
        $ChargeName = $Template.Replace('{rg}', $NameGroup).Replace('{license}', $License).Replace('{subscription}', "$($Row.subscription)").Replace('{customer}', "$($Row.customer)")

        [pscustomobject]@{
            month         = $Row.PartitionKey
            licenseRef    = $License
            customerRef   = $Row.customerRef
            customer      = $Row.customer
            subscription  = $Row.subscription
            group         = $Row.group
            groupKey      = $GroupKey
            status        = $Status
            reason        = $Reason
            mappedBy      = if ($Status -eq 'Mapped') { $MappedBy } else { $null }
            isNew         = $Status -eq 'Mapped' -and $MappedBy -ne 'override' -and $null -ne $PreviousGroups -and -not $PreviousGroups.Contains("$License|$GroupKey")
            cost          = [decimal]::Round([decimal]$Row.totalReseller, 2, [MidpointRounding]::AwayFromZero)
            sell          = $Sell
            markupPct     = $MarkupPct
            markupSource  = $MarkupSource
            markupMethod  = $MarkupMethod
            price         = $Price
            companyId     = $CompanyId
            contractId    = $ContractId
            billable      = $Billable
            sumGroup      = $SumGroup
            billingCodeId = $BillingCodeId
            chargeName    = $ChargeName
            chargeKey     = if ($SumGroup) { "$($Row.customerRef)|$ContractId|SUM" } else { "$License|$GroupKey" }
        }
    }
}
