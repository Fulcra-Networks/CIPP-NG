function Update-AzureBillingExports {
    <#
    .SYNOPSIS
        Moves a month's Arrow exports one step on, and updates the month's fetch state.
    .DESCRIPTION
        Fulcra custom extension (migration plan 04a). Each AzBillingExports row (one per Azure license) goes
        Queued -> Requested -> Parsed, or Failed:
        - Queued: asks Arrow for the export. 423 (a similar export is still running) stays Queued.
        - Requested: checks the export. When Arrow has the file ready, downloads it to the azbilling container,
          totals it by resource group and replaces the license's AzBillingRawCharges rows for the month.
        A row is checked at most once per PollSeconds. It is claimed with an ETag-checked write first, so the
        wizard's status calls and the fallback timer never work on the same export at once.
    .PARAMETER Configuration
        The whole extensions configuration (reads .AzureBilling).
    .PARAMETER Month
        The usage month, yyyy-MM.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [Parameter(Mandatory = $true)]
        [ValidatePattern('^\d{4}-\d{2}$')]
        [string]$Month
    )

    $AzConfig = $Configuration.AzureBilling
    $PollSeconds = $AzConfig.PollSeconds -as [int]
    if (-not $PollSeconds -or $PollSeconds -lt 1) { $PollSeconds = 10 }
    $ClaimSeconds = [Math]::Max(120, $PollSeconds)
    $GiveUpHours = 6
    $MonthStart = [datetime]::ParseExact("$Month-01", 'yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
    $MonthEnd = $MonthStart.AddMonths(1).AddDays(-1).ToString('yyyy-MM-dd')
    $Columns = @(
        'Usage Start date', 'Meter Category', 'Meter Sub-Category', 'Region', 'Resource Name',
        'Subscription Friendly Name', 'Customer Xsp Ref', 'Customer Name', 'Vendor Name',
        'Vendor Billing Start Date', 'Vendor Billing End Date', 'Vendor Ressource SKU', 'Vendor Product Name',
        'Vendor Meter Category', 'Vendor Meter Sub-Category', 'Resource Group', 'Name', 'Cost Center',
        'Project', 'Application', 'Environment', 'Custom Tag', 'UOM', 'Level Chargeable Quantity',
        'Country currency code', 'Unit buy price', 'Total buy price', 'Unit sell price', 'Total sell price'
    )

    $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
    $ExportTable = Get-CIPPTable -TableName 'AzBillingExports'
    $RawTable = Get-CIPPTable -TableName 'AzBillingRawCharges'
    $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$Month' and RowKey eq 'run'"
    if (-not $Run) {
        throw [System.Management.Automation.ItemNotFoundException]::new("No Azure Billing fetch has been started for $Month.")
    }
    $Exports = @(Get-CIPPAzDataTableEntity @ExportTable -Filter "PartitionKey eq '$Month'")
    $Headers = $null
    $ContainerReady = $false

    foreach ($Export in $Exports) {
        if ($Export.status -ne 'Queued' -and $Export.status -ne 'Requested') { continue }
        $Now = [datetime]::UtcNow
        if ($Export.nextCheckAt -and [datetime]::Parse($Export.nextCheckAt, $null, 'RoundtripKind') -gt $Now) { continue }
        try {
            $null = Update-AzDataTableEntity @ExportTable -Entity @{
                PartitionKey = $Export.PartitionKey
                RowKey       = $Export.RowKey
                ETag         = $Export.ETag
                nextCheckAt  = $Now.AddSeconds($ClaimSeconds).ToString('o')
            } -OperationType UpdateMerge -ErrorAction Stop
        } catch {
            continue
        }

        $Update = @{
            PartitionKey  = $Export.PartitionKey
            RowKey        = $Export.RowKey
            lastCheckedAt = $Now.ToString('o')
            nextCheckAt   = $Now.AddSeconds($PollSeconds).ToString('o')
        }
        try {
            if ($null -eq $Headers) { $Headers = Get-AzureBillingToken -Configuration $AzConfig }
            $Started = [datetime]::Parse($Export.createdAt, $null, 'RoundtripKind')

            if ($Export.status -eq 'Queued') {
                $Body = [ordered]@{
                    customer   = $Export.customerRef
                    licenseRef = $Export.RowKey
                    dateStart  = "$Month-01"
                    dateEnd    = $MonthEnd
                    columns    = $Columns
                }
                $Response = Invoke-ArrowRequest -Configuration $AzConfig -Headers $Headers -Method POST -Path '/consumption/v2/downloadRequest' -Body $Body
                $Ref = $Response.Json.ref ?? $Response.Json.data.ref
                $Update.lastResponse = $Response.StatusCode
                if ($Response.StatusCode -lt 300 -and $Ref) {
                    $Update.status = 'Requested'
                    $Update.ref = "$Ref"
                    $Update.requestedAt = $Now.ToString('o')
                } elseif ($Response.StatusCode -eq 423 -and $Now -lt $Started.AddHours($GiveUpHours)) {
                    $Update.nextCheckAt = $Now.AddSeconds([Math]::Max(15, $PollSeconds)).ToString('o')
                } else {
                    $Update.status = 'Failed'
                    $Update.error = "Arrow refused the export request ($($Response.StatusCode)): $($Response.Text)"
                }
            } else {
                $Response = Invoke-ArrowRequest -Configuration $AzConfig -Headers $Headers -Path "/consumption/v2/downloadRequest/$([uri]::EscapeDataString($Export.ref))"
                $Update.lastResponse = $Response.StatusCode
                $Urls = @(foreach ($Candidate in @($Response.Json.data.signedUrl, $Response.Json.signedUrl, $Response.Json.data.link, $Response.Json.link)) {
                        foreach ($Url in @($Candidate)) { if ($Url) { "$Url" } }
                    })
                if ($Response.StatusCode -eq 200 -and $Urls.Count -gt 0) {
                    if (-not $ContainerReady) {
                        $Containers = @(New-CIPPAzStorageRequest -Service 'blob' -Component 'list' -ErrorAction Stop)
                        if (-not ($Containers.Name -contains 'azbilling')) {
                            $null = New-CIPPAzStorageRequest -Service 'blob' -Resource 'azbilling' -Method 'PUT' -QueryParams @{ restype = 'container' } -ErrorAction Stop
                        }
                        $ContainerReady = $true
                    }
                    $Groups = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    $Files = [System.Collections.Generic.List[object]]::new()
                    $LineCount = 0
                    $BadPriceCount = 0
                    $SellTotal = [decimal]0
                    $BuyTotal = [decimal]0
                    $UsageMax = $null
                    $Currencies = [System.Collections.Generic.HashSet[string]]::new()
                    $Part = 0
                    foreach ($Url in $Urls) {
                        $Part++
                        # A signed URL: no Arrow headers, so the key never goes to the storage host.
                        $Download = Invoke-WebRequest -Uri $Url -SkipHttpErrorCheck -TimeoutSec 300 -ErrorAction Stop
                        if ([int]$Download.StatusCode -ne 200) {
                            throw "Downloading the Arrow export failed ($([int]$Download.StatusCode))."
                        }
                        $Bytes = $Download.RawContentStream.ToArray()
                        $BlobPath = "azbilling/$Month/$($Export.RowKey)/$($Export.ref)-$Part.xlsx"
                        $null = New-CIPPAzStorageRequest -Service 'blob' -Resource $BlobPath -Method 'PUT' -Body $Bytes -ContentType 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' -ErrorAction Stop
                        $Parsed = ConvertFrom-ArrowConsumptionExport -Bytes $Bytes
                        $Files.Add([ordered]@{
                                blob      = $BlobPath
                                bytes     = $Bytes.Length
                                sha256    = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes))
                                lineCount = $Parsed.LineCount
                            })
                        $LineCount += $Parsed.LineCount
                        $BadPriceCount += $Parsed.BadPriceCount
                        $SellTotal += $Parsed.SellTotal
                        $BuyTotal += $Parsed.BuyTotal
                        if ($Parsed.UsageMax -and ($null -eq $UsageMax -or $Parsed.UsageMax -gt $UsageMax)) { $UsageMax = $Parsed.UsageMax }
                        foreach ($Currency in $Parsed.Currencies) { $null = $Currencies.Add($Currency) }
                        foreach ($Group in $Parsed.Groups) {
                            $Existing = $Groups[$Group.group]
                            if ($null -eq $Existing) {
                                $Groups[$Group.group] = $Group
                            } else {
                                $Existing.lineCount += $Group.lineCount
                                $Existing.sell += $Group.sell
                                $Existing.buy += $Group.buy
                            }
                        }
                    }

                    $SafeLicense = ConvertTo-CIPPODataFilterValue -Value $Export.RowKey -Type String
                    $OldRows = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$Month' and licenseRef eq '$SafeLicense'" -Property PartitionKey, RowKey)
                    if ($OldRows.Count -gt 0) { Remove-AzDataTableEntity @RawTable -Entity $OldRows -Force }
                    $Currency = @($Currencies) -join ','
                    $NewRows = foreach ($Group in $Groups.Values) {
                        @{
                            PartitionKey  = $Month
                            RowKey        = "$($Export.RowKey) - $($Group.group -replace '[/\\#?]', '')"
                            licenseRef    = $Export.RowKey
                            subscription  = "$($Export.subscription)"
                            customerRef   = if ($Group.customerRef) { $Group.customerRef } else { "$($Export.customerRef)" }
                            customer      = if ($Group.customer) { $Group.customer } else { "$($Export.customer)" }
                            group         = $Group.group
                            currency      = $Currency
                            totalReseller = [double][Math]::Round($Group.buy, 6)
                            totalCustomer = [double][Math]::Round($Group.sell, 6)
                            lineCount     = [int]$Group.lineCount
                            exportRef     = "$($Export.ref)"
                        }
                    }
                    if ($NewRows) { Add-CIPPAzDataTableEntity @RawTable -Entity @($NewRows) -Force }

                    $Update.status = 'Parsed'
                    $Update.readyAt = $Now.ToString('o')
                    $Update.parsedAt = [datetime]::UtcNow.ToString('o')
                    $Update.files = [string](ConvertTo-Json -InputObject @($Files) -Compress)
                    $Update.lineCount = $LineCount
                    $Update.badPriceCount = $BadPriceCount
                    $Update.sellTotal = [double][Math]::Round($SellTotal, 6)
                    $Update.buyTotal = [double][Math]::Round($BuyTotal, 6)
                    $Update.usageMax = "$UsageMax"
                    $Update.groupCount = $Groups.Count
                } elseif ($Response.StatusCode -eq 401 -or $Response.StatusCode -eq 403) {
                    $Update.status = 'Failed'
                    $Update.error = "Arrow refused the status check ($($Response.StatusCode)): $($Response.Text)"
                } elseif ($Now -gt $Started.AddHours($GiveUpHours)) {
                    $Update.status = 'Failed'
                    $Update.error = "Arrow did not finish the export within $GiveUpHours hours (last response $($Response.StatusCode))."
                }
            }
        } catch {
            $Update.status = 'Failed'
            $Update.error = "$($_.Exception.Message)"
            Write-LogMessage -API 'AzureBilling' -tenant 'none' -message "Azure Billing export for $($Export.RowKey) ($Month) failed: $($_.Exception.Message)" -sev Error
        }
        $null = Update-AzDataTableEntity @ExportTable -Entity $Update -OperationType UpdateMerge -Force
        foreach ($Key in $Update.Keys) {
            if ($null -ne $Export.PSObject.Properties[$Key]) { $Export.$Key = $Update[$Key] } else { $Export | Add-Member -NotePropertyName $Key -NotePropertyValue $Update[$Key] }
        }
    }

    $Pending = 0
    $Failed = 0
    $SellTotal = 0.0
    $BuyTotal = 0.0
    $LineCount = 0
    $UsageMax = ''
    foreach ($Export in $Exports) {
        switch ($Export.status) {
            'Parsed' {
                $SellTotal += [double]$Export.sellTotal
                $BuyTotal += [double]$Export.buyTotal
                $LineCount += [int]$Export.lineCount
                if ("$($Export.usageMax)" -gt $UsageMax) { $UsageMax = "$($Export.usageMax)" }
            }
            'Failed' { $Failed++ }
            default { $Pending++ }
        }
    }
    $FetchState = if ($Pending -gt 0) { 'Requested' } elseif ($Failed -gt 0) { 'Failed' } else { 'Ready' }
    $RunUpdate = @{
        PartitionKey    = $Month
        RowKey          = 'run'
        fetchState      = $FetchState
        exportCount     = $Exports.Count
        failedCount     = $Failed
        sellTotal       = [double][Math]::Round($SellTotal, 6)
        buyTotal        = [double][Math]::Round($BuyTotal, 6)
        lineCount       = $LineCount
        usageMax        = $UsageMax
        reachesMonthEnd = $UsageMax -ge $MonthEnd
        totalsStable    = $FetchState -eq 'Ready' -and $null -ne $Run.previousSellTotal -and [Math]::Round([double]$Run.previousSellTotal, 2) -eq [Math]::Round($SellTotal, 2)
    }
    if ($FetchState -eq 'Ready' -and $Run.fetchState -ne 'Ready') { $RunUpdate.readyAt = [datetime]::UtcNow.ToString('o') }
    if ($FetchState -ne $Run.fetchState -or $Run.lineCount -ne $LineCount -or $Run.failedCount -ne $Failed) {
        $null = Update-AzDataTableEntity @RunTable -Entity $RunUpdate -OperationType UpdateMerge -Force
    }
    foreach ($Key in $RunUpdate.Keys) {
        if ($null -ne $Run.PSObject.Properties[$Key]) { $Run.$Key = $RunUpdate[$Key] } else { $Run | Add-Member -NotePropertyName $Key -NotePropertyValue $RunUpdate[$Key] }
    }

    [pscustomobject]@{
        Run         = $Run
        Exports     = $Exports
        PollSeconds = $PollSeconds
    }
}
