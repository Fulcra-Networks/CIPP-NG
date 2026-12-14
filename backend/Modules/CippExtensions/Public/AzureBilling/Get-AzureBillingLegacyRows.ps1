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
    $Rows = if ($Filter) { Get-CIPPAzDataTableEntity @Context -Filter $Filter } else { Get-CIPPAzDataTableEntity @Context }
    # The old tool stored text that is valid base64 (resource groups such as INTERNAL or IOTC) as binary.
    # Encoding the bytes again gives back the original text. The old tables are small, so walking each row is fine.
    foreach ($Row in $Rows) {
        foreach ($Field in @($Row.PSObject.Properties)) {
            if ($Field.Value -is [byte[]]) { $Field.Value = [System.Convert]::ToBase64String($Field.Value) }
        }
        $Row
    }
}
