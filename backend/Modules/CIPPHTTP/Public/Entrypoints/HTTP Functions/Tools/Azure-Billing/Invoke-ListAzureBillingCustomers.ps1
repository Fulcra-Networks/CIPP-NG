function Invoke-ListAzureBillingCustomers {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists Arrow customers with their Azure Billing link to Autotask (company, default contract, markup), their resource group overrides, and how each resource group in the latest fetched month resolves.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        $CustomerTable = Get-CIPPTable -TableName 'AzBillingCustomers'
        $Links = @(Get-CIPPAzDataTableEntity @CustomerTable)
        $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
        $Overrides = @(Get-CIPPAzDataTableEntity @OverrideTable)

        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Ready = @(Get-CIPPAzDataTableEntity @RunTable -Filter "RowKey eq 'run' and fetchState eq 'Ready'" -Property PartitionKey, RowKey)
        $Month = $Ready.PartitionKey | Sort-Object -Descending | Select-Object -First 1
        $Exports = @()
        $Charges = @()
        if ($Month) {
            $ExportTable = Get-CIPPTable -TableName 'AzBillingExports'
            $Exports = @(Get-CIPPAzDataTableEntity @ExportTable -Filter "PartitionKey eq '$Month'")
            $RawTable = Get-CIPPTable -TableName 'AzBillingRawCharges'
            $RawRows = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$Month'")
            $Charges = @(Get-AzureBillingMappedCharges -RawRows $RawRows -Customers $Links -Overrides $Overrides -Configuration $Configuration.AzureBilling)
        }

        $Customers = [ordered]@{}
        foreach ($Export in $Exports) {
            if (-not $Customers.Contains($Export.customerRef)) {
                $Customers[$Export.customerRef] = @{ customer = $Export.customer; licenses = [System.Collections.Generic.List[string]]::new() }
            }
            $Customers[$Export.customerRef].licenses.Add($Export.RowKey)
        }
        $LinkIndex = @{}
        foreach ($Link in $Links) {
            $LinkIndex[$Link.RowKey] = $Link
            if (-not $Customers.Contains($Link.RowKey)) {
                $Customers[$Link.RowKey] = @{ customer = $Link.customer; licenses = [System.Collections.Generic.List[string]]::new() }
            }
        }
        $OverridesByCustomer = @{}
        foreach ($Override in $Overrides) {
            if (-not $OverridesByCustomer[$Override.customerRef]) { $OverridesByCustomer[$Override.customerRef] = [System.Collections.Generic.List[object]]::new() }
            $OverridesByCustomer[$Override.customerRef].Add([pscustomobject]@{
                    licenseRef   = $Override.PartitionKey
                    group        = if ($Override.group) { $Override.group } else { $Override.RowKey }
                    groupKey     = $Override.RowKey
                    companyId    = $Override.companyId
                    companyName  = $Override.companyName
                    contractId   = $Override.contractId
                    contractName = $Override.contractName
                    markupPct    = $Override.markupPct
                    billable     = $Override.billable
                    sumGroup     = $Override.sumGroup
                    exclude      = $Override.exclude -eq $true
                })
        }
        $ChargesByCustomer = @{}
        foreach ($Charge in $Charges) {
            if (-not $ChargesByCustomer[$Charge.customerRef]) { $ChargesByCustomer[$Charge.customerRef] = [System.Collections.Generic.List[object]]::new() }
            $ChargesByCustomer[$Charge.customerRef].Add($Charge)
        }

        $Rows = foreach ($CustomerRef in $Customers.Keys) {
            $Link = $LinkIndex[$CustomerRef]
            $CustomerCharges = @(if ($ChargesByCustomer[$CustomerRef]) { $ChargesByCustomer[$CustomerRef].ToArray() })
            $CustomerOverrides = @(if ($OverridesByCustomer[$CustomerRef]) { $OverridesByCustomer[$CustomerRef].ToArray() })
            [decimal]$Sell = 0
            [decimal]$Price = 0
            foreach ($Charge in $CustomerCharges) {
                $Sell += $Charge.sell
                if ($Charge.status -eq 'Mapped') { $Price += $Charge.price }
            }
            [pscustomobject]@{
                customerRef        = $CustomerRef
                customer           = $Customers[$CustomerRef].customer
                licenses           = @($Customers[$CustomerRef].licenses)
                linkStatus         = if (-not $Link) { 'Not linked' } elseif ($Link.enabled -eq $false) { 'Disabled' } else { 'Linked' }
                companyId          = $Link.companyId
                companyName        = $Link.companyName
                contractId         = $Link.contractId
                contractName       = $Link.contractName
                markupPct          = $Link.markupPct
                markupMethod       = if ("$($Link.markupMethod)" -eq 'recover') { 'recover' } else { 'add' }
                billable           = $Link.billable
                sumGroup           = $Link.sumGroup -eq $true
                enabled            = $Link.enabled -ne $false
                billingCodeId      = $Link.billingCodeId
                chargeNameTemplate = $Link.chargeNameTemplate
                overrideCount      = $CustomerOverrides.Count
                overrides          = @($CustomerOverrides)
                month              = $Month
                monthSell          = $Sell
                monthPrice         = $Price
                groups             = @($CustomerCharges)
                updatedBy          = $Link.updatedBy
                updatedAt          = $Link.updatedAt
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object customer)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing Azure Billing customers failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing Azure Billing customers failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
