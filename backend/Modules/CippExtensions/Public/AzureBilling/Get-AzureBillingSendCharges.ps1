function Get-AzureBillingSendCharges {
    <#
    .SYNOPSIS
        Resolves a fetched month's Azure usage and groups the mapped rows into the charges Send creates.
    .DESCRIPTION
        Shared by the review (ExecGetAzureBillingCharges) and Send (ExecAzureBillingSend), so what the operator
        reviews is exactly what is sent. Returns Charges (every resource group, resolved) and SendCharges (one per
        chargeKey; summed groups combined, cost and price added from the per-group rounded amounts).
    .PARAMETER Month
        The usage month, yyyy-MM.
    .PARAMETER Configuration
        The AzureBilling configuration block (billing code and charge name template).
    .PARAMETER FlagNew
        Read last month's raw rows (NG, else the old record) to flag resource groups billed for the first time.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidatePattern('^\d{4}-\d{2}$')][string]$Month,
        $Configuration,
        [switch]$FlagNew
    )

    $CustomerTable = Get-CIPPTable -TableName 'AzBillingCustomers'
    $Links = @(Get-CIPPAzDataTableEntity @CustomerTable)
    $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
    $Overrides = @(Get-CIPPAzDataTableEntity @OverrideTable)
    $RawTable = Get-CIPPTable -TableName 'AzBillingRawCharges'
    $RawRows = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$Month'")

    $PreviousGroups = $null
    if ($FlagNew) {
        $PreviousMonth = [datetime]::ParseExact("$Month-01", 'yyyy-MM-dd', [cultureinfo]::InvariantCulture).AddMonths(-1).ToString('yyyy-MM')
        $PreviousRaw = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$PreviousMonth'" -Property PartitionKey, RowKey, licenseRef, group)
        if ($PreviousRaw.Count -eq 0) { $PreviousRaw = @(Get-AzureBillingLegacyRows -Table RawCharges -Filter "PartitionKey eq '$PreviousMonth'") }
        $PreviousGroups = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($Row in $PreviousRaw) { $null = $PreviousGroups.Add("$($Row.licenseRef)|$(ConvertTo-AzureBillingGroupKey -Group $Row.group)") }
    }
    $Charges = @(Get-AzureBillingMappedCharges -RawRows $RawRows -Customers $Links -Overrides $Overrides -Configuration $Configuration -PreviousGroups $PreviousGroups)

    $SendCharges = [ordered]@{}
    foreach ($Charge in $Charges) {
        if ($Charge.status -ne 'Mapped') { continue }
        $Send = $SendCharges[$Charge.chargeKey]
        if (-not $Send) {
            $Send = [ordered]@{
                chargeKey     = $Charge.chargeKey
                customerRef   = $Charge.customerRef
                customer      = $Charge.customer
                licenseRef    = $Charge.licenseRef
                group         = if ($Charge.sumGroup) { $null } else { $Charge.groupKey }
                companyId     = $Charge.companyId
                contractId    = $Charge.contractId
                billingCodeId = $Charge.billingCodeId
                billable      = $Charge.billable
                markupMethod  = $Charge.markupMethod
                chargeName    = $Charge.chargeName
                cost          = [decimal]0
                sell          = [decimal]0
                price         = [decimal]0
                isNew         = $false
                groups        = [System.Collections.Generic.List[string]]::new()
            }
            $SendCharges[$Charge.chargeKey] = $Send
        }
        $Send.cost += $Charge.cost
        $Send.sell += $Charge.sell
        $Send.price += $Charge.price
        if ($Charge.isNew) { $Send.isNew = $true }
        $Send.groups.Add("$($Charge.licenseRef)|$($Charge.groupKey)")
    }

    [pscustomobject]@{
        Charges     = $Charges
        SendCharges = @(foreach ($Send in $SendCharges.Values) { [pscustomobject]$Send })
    }
}
