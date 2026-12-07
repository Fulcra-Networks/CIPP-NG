function Get-AzureBillingSentCharges {
    <#
    .SYNOPSIS
        Returns the Azure charges sent to Autotask for a usage month, or for every month.
    .DESCRIPTION
        A month sent by NG is read from AzBillingRunCharges. A month NG never sent is read from the old tool's record
        (D-043), where the partition is the usage month plus '-28' and the row key is 'customerRef - group'.
        Test runs (TEST-yyyy-MM) are never returned.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [ValidatePattern('^\d{4}-\d{2}$')][string]$Month
    )

    $RunChargeTable = Get-CIPPTable -TableName 'AzBillingRunCharges'
    $NgRows = if ($Month) {
        @(Get-CIPPAzDataTableEntity @RunChargeTable -Filter "PartitionKey eq '$Month'")
    } else {
        @(Get-CIPPAzDataTableEntity @RunChargeTable -Filter "PartitionKey lt 'A'")
    }
    $NgMonths = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($Row in $NgRows) {
        $null = $NgMonths.Add($Row.PartitionKey)
        [pscustomobject]@{
            month            = $Row.PartitionKey
            source           = 'NG'
            chargeKey        = $Row.RowKey
            customerRef      = $Row.customerRef
            customer         = $Row.customer
            group            = $Row.group
            contractId       = $Row.contractId
            chargeName       = $Row.chargeName
            cost             = [decimal]::Round([decimal]($Row.cost -as [double]), 2, [MidpointRounding]::AwayFromZero)
            price            = [decimal]::Round([decimal]($Row.price -as [double]), 2, [MidpointRounding]::AwayFromZero)
            status           = $Row.status
            autotaskChargeId = $Row.autotaskChargeId
            companyId        = $Row.companyId
            billable         = $Row.billable
            markupMethod     = $Row.markupMethod
            sentAt           = $Row.sentAt
            error            = $Row.error
        }
    }

    $LegacyRows = if ($Month) {
        if (-not $NgMonths.Contains($Month)) { @(Get-AzureBillingLegacyRows -Table ChargesSent -Filter "PartitionKey eq '$Month-28'") }
    } else {
        @(Get-AzureBillingLegacyRows -Table ChargesSent)
    }
    foreach ($Row in $LegacyRows) {
        if ("$($Row.PartitionKey)" -notmatch '^(\d{4}-\d{2})-') { continue }
        $RowMonth = $Matches[1]
        if ($NgMonths.Contains($RowMonth)) { continue }
        $Split = "$($Row.RowKey)".IndexOf(' - ')
        $CustomerRef = if ($Split -gt 0) { "$($Row.RowKey)".Substring(0, $Split) } else { "$($Row.RowKey)" }
        $Group = if ($Split -gt 0) { "$($Row.RowKey)".Substring($Split + 3) } else { $null }
        [pscustomobject]@{
            month            = $RowMonth
            source           = 'Legacy'
            chargeKey        = $Row.RowKey
            customerRef      = $CustomerRef
            customer         = $Row.Customer
            group            = $Group
            contractId       = $Row.ContractId
            chargeName       = $null
            cost             = [decimal]::Round([decimal]($Row.cost -as [double]), 2, [MidpointRounding]::AwayFromZero)
            price            = [decimal]::Round([decimal]($Row.price -as [double]), 2, [MidpointRounding]::AwayFromZero)
            status           = 'Sent'
            autotaskChargeId = $null
            companyId        = $null
            billable         = $null
            markupMethod     = $null
            # The old tool recorded a charge just before creating it in Autotask, so this is when it was attempted.
            sentAt           = $Row.Timestamp
            error            = $null
        }
    }
}
