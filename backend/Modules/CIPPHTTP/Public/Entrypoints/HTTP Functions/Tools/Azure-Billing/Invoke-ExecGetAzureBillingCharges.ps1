function Invoke-ExecGetAzureBillingCharges {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Reviews a fetched Azure Billing month before it is sent: each resource group with its Autotask mapping and price, the charges Send would create, and a per-customer comparison with the charges sent for the previous month.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Usage month to review, yyyy-MM.
    $Month = "$($Request.Body.billMonth)"
    if ($Month -notmatch '^\d{4}-(0[1-9]|1[0-2])$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'billMonth is required, as yyyy-MM.' } })
    }
    $PreviousMonth = [datetime]::ParseExact("$Month-01", 'yyyy-MM-dd', [cultureinfo]::InvariantCulture).AddMonths(-1).ToString('yyyy-MM')

    try {
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$Month' and RowKey eq 'run'"
        if (-not $Run) {
            throw [System.Management.Automation.ItemNotFoundException]::new("Azure usage for $Month has not been fetched from Arrow. Fetch it first.")
        }
        if ($Run.fetchState -ne 'Ready') {
            throw [System.ArgumentException]::new("The fetch for $Month is not finished (state: $($Run.fetchState)).")
        }

        $ConfigTable = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @ConfigTable -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        $CustomerTable = Get-CIPPTable -TableName 'AzBillingCustomers'
        $Links = @(Get-CIPPAzDataTableEntity @CustomerTable)
        $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
        $Overrides = @(Get-CIPPAzDataTableEntity @OverrideTable)
        $RawTable = Get-CIPPTable -TableName 'AzBillingRawCharges'
        $RawRows = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$Month'")

        $PreviousRaw = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$PreviousMonth'" -Property PartitionKey, RowKey, licenseRef, group)
        if ($PreviousRaw.Count -eq 0) { $PreviousRaw = @(Get-AzureBillingLegacyRows -Table RawCharges -Filter "PartitionKey eq '$PreviousMonth'") }
        $PreviousGroups = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($Row in $PreviousRaw) { $null = $PreviousGroups.Add("$($Row.licenseRef)|$(ConvertTo-AzureBillingGroupKey -Group $Row.group)") }
        $Charges = @(Get-AzureBillingMappedCharges -RawRows $RawRows -Customers $Links -Overrides $Overrides -Configuration $Configuration.AzureBilling -PreviousGroups $PreviousGroups)

        $SendCharges = [ordered]@{}
        $ThisMonth = @{}
        $Names = @{}
        $StatusCounts = [ordered]@{ Mapped = 0; Unmapped = 0; Excluded = 0; Disabled = 0; Informational = 0 }
        [decimal]$Cost = 0; [decimal]$Sell = 0; [decimal]$Price = 0; [decimal]$UnmappedSell = 0
        foreach ($Charge in $Charges) {
            $StatusCounts[$Charge.status]++
            $Cost += $Charge.cost
            $Sell += $Charge.sell
            $Names["$($Charge.customerRef)"] = $Charge.customer
            if ($Charge.status -eq 'Unmapped') { $UnmappedSell += $Charge.sell }
            if ($Charge.status -ne 'Mapped') { continue }
            $Price += $Charge.price
            $ThisMonth["$($Charge.customerRef)"] = [decimal]$ThisMonth["$($Charge.customerRef)"] + $Charge.price
            $Send = $SendCharges[$Charge.chargeKey]
            if (-not $Send) {
                $Send = [ordered]@{
                    chargeKey     = $Charge.chargeKey
                    customerRef   = $Charge.customerRef
                    customer      = $Charge.customer
                    companyId     = $Charge.companyId
                    contractId    = $Charge.contractId
                    billingCodeId = $Charge.billingCodeId
                    billable      = $Charge.billable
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

        $Previous = @(Get-AzureBillingSentCharges -Month $PreviousMonth)
        $PreviousSource = if ($Previous.Count) { $Previous[0].source }
        $LastMonth = @{}
        foreach ($Sent in $Previous) {
            if ($Sent.status -ne 'Sent') { continue }
            $LastMonth["$($Sent.customerRef)"] = [decimal]$LastMonth["$($Sent.customerRef)"] + $Sent.price
            if (-not $Names["$($Sent.customerRef)"]) { $Names["$($Sent.customerRef)"] = $Sent.customer }
        }
        [decimal]$SentTotal = 0
        $SentSource = $null
        foreach ($Sent in @(Get-AzureBillingSentCharges -Month $Month)) {
            if ($Sent.status -ne 'Sent') { continue }
            $SentTotal += $Sent.price
            $SentSource = $Sent.source
        }
        $CustomerRefs = [System.Collections.Generic.HashSet[string]]::new([string[]]@($ThisMonth.Keys))
        foreach ($Key in $LastMonth.Keys) { $null = $CustomerRefs.Add($Key) }
        $Comparison = foreach ($CustomerRef in $CustomerRefs) {
            $Last = $LastMonth[$CustomerRef]
            $Now = [decimal]$ThisMonth[$CustomerRef]
            [pscustomobject]@{
                customerRef = $CustomerRef
                customer    = $Names[$CustomerRef]
                lastMonth   = $Last
                thisMonth   = $Now
                change      = $Now - [decimal]$Last
                changePct   = if ($Last) { [decimal]::Round(($Now - $Last) / $Last * 100, 1, [MidpointRounding]::AwayFromZero) } else { $null }
            }
        }

        $StatusCode = [HttpStatusCode]::OK
        $Body = [ordered]@{
            month          = $Month
            previousMonth  = $PreviousMonth
            previousSource = $PreviousSource
            run            = [ordered]@{
                fetchState      = $Run.fetchState
                sendState       = $Run.sendState
                sentSource      = $SentSource
                sentTotal       = $SentTotal
                sentBy          = $Run.sentBy
                sentAt          = $Run.sentAt
                usageMax        = $Run.usageMax
                reachesMonthEnd = $Run.reachesMonthEnd
                totalsStable    = $Run.totalsStable
            }
            totals         = [ordered]@{
                cost         = $Cost
                sell         = [decimal]::Round($Sell, 2, [MidpointRounding]::AwayFromZero)
                price        = $Price
                unmappedSell = [decimal]::Round($UnmappedSell, 2, [MidpointRounding]::AwayFromZero)
                chargeCount  = $SendCharges.Count
                statusCounts = $StatusCounts
            }
            charges        = @($Charges | Sort-Object customer, licenseRef, groupKey)
            sendCharges    = @(foreach ($Send in $SendCharges.Values) { [pscustomobject]$Send })
            comparison     = @($Comparison | Sort-Object { [math]::Abs($_.change) } -Descending)
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Reviewing Azure Billing for $Month failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Reviewing Azure Billing for $Month failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
