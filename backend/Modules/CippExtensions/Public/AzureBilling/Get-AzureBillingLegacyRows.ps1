function Get-AzureBillingLegacyRows {
    <#
    .SYNOPSIS
        Reads a table written by the old Azure Billing tool. Read only.
    .DESCRIPTION
        The old tables are the billing record before NG (D-043). This is the only function that names them, and it never writes.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Mapping', 'ChargesSent', 'RawCharges')][string]$Table,
        [string]$Filter
    )

    $TableName = switch ($Table) {
        'Mapping' { 'AzureBillingMapping' }
        'ChargesSent' { 'AzureBillingChargesSent' }
        'RawCharges' { 'AzureBillingRawCharges' }
    }
    $Context = Get-CIPPTable -TableName $TableName
    if ($Filter) { Get-CIPPAzDataTableEntity @Context -Filter $Filter } else { Get-CIPPAzDataTableEntity @Context }
}
