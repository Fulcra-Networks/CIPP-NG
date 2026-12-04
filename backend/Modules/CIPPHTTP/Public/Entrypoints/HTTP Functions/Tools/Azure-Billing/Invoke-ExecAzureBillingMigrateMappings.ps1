function Invoke-ExecAzureBillingMigrateMappings {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Builds Azure Billing customer links and overrides from the old tool's resource group mappings, for the licenses Arrow lists in a fetched month. Returns a report that compares that month's charges under the old mappings and the new ones. Nothing is saved unless dryRun is false. Customers that already have a link are left unchanged.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Save the links and overrides. Without it the report is only a preview.
    $Save = $Request.Body.dryRun -eq $false
    # Arrow customer refs to leave unlinked, such as former clients.
    $SkipCustomers = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Ref in @($Request.Body.skipCustomerRefs)) { if ($Ref) { [void]$SkipCustomers.Add("$Ref".Trim()) } }
    # The fetched usage month to compare, yyyy-MM. Defaults to the latest fetched month.
    $Month = "$($Request.Body.billMonth)"
    if ($Month -and $Month -notmatch '^\d{4}-(0[1-9]|1[0-2])$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'billMonth must be yyyy-MM.' } })
    }

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        if (-not $Month) {
            $Ready = @(Get-CIPPAzDataTableEntity @RunTable -Filter "RowKey eq 'run' and fetchState eq 'Ready'" -Property PartitionKey, RowKey)
            $Month = ($Ready.PartitionKey | Sort-Object -Descending | Select-Object -First 1)
        }
        if (-not $Month) {
            throw [System.ArgumentException]::new('No month has been fetched from Arrow yet. Fetch one first: the migration uses it to find the active licenses.')
        }
        $ExportTable = Get-CIPPTable -TableName 'AzBillingExports'
        $Exports = @(Get-CIPPAzDataTableEntity @ExportTable -Filter "PartitionKey eq '$Month'")
        if ($Exports.Count -eq 0) {
            throw [System.Management.Automation.ItemNotFoundException]::new("No Arrow licenses were fetched for $Month.")
        }
        $LicenseIndex = @{}
        foreach ($Export in $Exports) { $LicenseIndex["$($Export.RowKey)".ToUpperInvariant()] = $Export }

        $RawTable = Get-CIPPTable -TableName 'AzBillingRawCharges'
        $RawRows = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$Month'")
        $CustomerTable = Get-CIPPTable -TableName 'AzBillingCustomers'
        $ExistingLinks = @(Get-CIPPAzDataTableEntity @CustomerTable)
        $LinkIndex = @{}
        foreach ($Link in $ExistingLinks) { $LinkIndex[$Link.RowKey] = $Link }
        $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
        $ExistingOverrides = @(Get-CIPPAzDataTableEntity @OverrideTable)

        $Legacy = @(Get-AzureBillingLegacyRows -Table Mapping)
        $ByCustomer = [ordered]@{}
        $InactiveCount = 0
        foreach ($Row in $Legacy) {
            $Export = $LicenseIndex["$($Row.PartitionKey)".Trim().ToUpperInvariant()]
            if (-not $Export) { $InactiveCount++; continue }
            if (-not $ByCustomer.Contains($Export.customerRef)) { $ByCustomer[$Export.customerRef] = [System.Collections.Generic.List[object]]::new() }
            $ByCustomer[$Export.customerRef].Add($Row)
        }

        $ActiveRows = foreach ($Rows in $ByCustomer.Values) { $Rows }
        $CodeCounts = @{}
        $NameCounts = @{}
        foreach ($Row in $ActiveRows) {
            $CodeCounts["$($Row.allocationCodeId)"] = 1 + [int]$CodeCounts["$($Row.allocationCodeId)"]
            $Name = if ($Row.appendGroup -eq $false) { "$($Row.chargeName)" } else { "$($Row.chargeName) - {rg}" }
            $NameCounts[$Name] = 1 + [int]$NameCounts[$Name]
        }
        $SuggestedCode = ($CodeCounts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
        $SuggestedTemplate = ($NameCounts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key

        $Now = [datetime]::UtcNow.ToString('o')
        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $User = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"

        $NewLinks = [System.Collections.Generic.List[object]]::new()
        $NewOverrides = [ordered]@{}
        $CustomerReport = foreach ($CustomerRef in $ByCustomer.Keys) {
            $Rows = $ByCustomer[$CustomerRef]
            $Licenses = @($Rows.PartitionKey | Sort-Object -Unique)
            $CustomerName = ($Exports.Where({ $_.customerRef -eq $CustomerRef }, 'First'))[0].customer
            if ($SkipCustomers.Contains($CustomerRef)) {
                [pscustomobject]@{ customerRef = $CustomerRef; customer = $CustomerName; licenses = $Licenses; action = 'Skipped'; legacyRows = $Rows.Count; overrides = 0; redundant = 0; default = $null }
                continue
            }
            if ($LinkIndex.ContainsKey($CustomerRef)) {
                [pscustomobject]@{ customerRef = $CustomerRef; customer = $CustomerName; licenses = $Licenses; action = 'Already linked'; legacyRows = $Rows.Count; overrides = 0; redundant = 0; default = $null }
                continue
            }

            $Enabled = @($Rows.Where({ $_.isEnabled -ne $false }))
            $Pool = if ($Enabled.Count -gt 0) { $Enabled } else { @($Rows) }
            $Combos = @{}
            foreach ($Row in $Pool) {
                $Markup = if ("$($Row.markup)") { [decimal]$Row.markup * 100 } else { [decimal]0 }
                $Key = '{0}|{1}|{2}|{3}' -f $Row.atCustId, $Row.contractId, ($Row.billableToAccount -ne $false), $Markup
                $Combos[$Key] = 1 + [int]$Combos[$Key]
            }
            $Ranked = @($Combos.GetEnumerator() | Sort-Object Value -Descending)
            $Default = if ($Ranked.Count -eq 1 -or $Ranked[0].Value -gt $Ranked[1].Value) { $Ranked[0].Key -split '\|' }

            $Link = @{
                PartitionKey = 'customer'
                RowKey       = $CustomerRef
                customer     = "$CustomerName"
                enabled      = $Enabled.Count -gt 0
                sumGroup     = $false
                billable     = $true
                markupPct    = [double]0
                source       = 'migration'
                updatedBy    = $User
                updatedAt    = $Now
            }
            if ($Default) {
                $Link.companyId = [long]$Default[0]
                $Link.contractId = [long]$Default[1]
                $Link.billable = $Default[2] -eq 'True'
                $Link.markupPct = [double]$Default[3]
            }
            $Codes = @($Rows.allocationCodeId | ForEach-Object { "$_" } | Sort-Object -Unique)
            if ($Codes.Count -eq 1 -and $Codes[0] -ne $SuggestedCode) { $Link.billingCodeId = [long]$Codes[0] }
            $Names = @($Rows | ForEach-Object { if ($_.appendGroup -eq $false) { "$($_.chargeName)" } else { "$($_.chargeName) - {rg}" } } | Sort-Object -Unique)
            if ($Names.Count -eq 1 -and $Names[0] -ne $SuggestedTemplate) { $Link.chargeNameTemplate = $Names[0] }
            $NewLinks.Add($Link)

            $OverrideCount = 0
            $Redundant = 0
            foreach ($Row in $Rows) {
                $Override = @{
                    PartitionKey = "$($Row.PartitionKey)".Trim().ToUpperInvariant()
                    RowKey       = (ConvertTo-AzureBillingGroupKey -Group "$($Row.paxResourceGroupName)")
                    customerRef  = $CustomerRef
                    group        = "$($Row.paxResourceGroupName)".Trim()
                    source       = 'migration'
                    updatedBy    = $User
                    updatedAt    = $Now
                }
                $Markup = if ("$($Row.markup)") { [double]([decimal]$Row.markup * 100) } else { [double]0 }
                $Billable = $Row.billableToAccount -ne $false
                if ($Row.isEnabled -eq $false -and $Link.enabled) {
                    $Override.exclude = $true
                } elseif (-not $Default) {
                    $Override.companyId = [long]$Row.atCustId
                    $Override.contractId = [long]$Row.contractId
                    $Override.billable = $Billable
                    $Override.markupPct = $Markup
                } else {
                    if ("$($Row.contractId)" -ne $Default[1] -or "$($Row.atCustId)" -ne $Default[0]) {
                        $Override.companyId = [long]$Row.atCustId
                        $Override.contractId = [long]$Row.contractId
                    }
                    if ($Billable -ne $Link.billable) { $Override.billable = $Billable }
                    if ($Markup -ne $Link.markupPct) { $Override.markupPct = $Markup }
                }
                if ($Override.ContainsKey('exclude') -or $Override.ContainsKey('contractId') -or $Override.ContainsKey('billable') -or $Override.ContainsKey('markupPct')) {
                    $NewOverrides["$($Override.PartitionKey)|$($Override.RowKey)"] = $Override
                    $OverrideCount++
                } else { $Redundant++ }
            }
            [pscustomobject]@{
                customerRef = $CustomerRef
                customer    = $CustomerName
                licenses    = $Licenses
                action      = if (-not $Link.enabled) { 'Link (turned off)' } elseif ($Default) { 'Link' } else { 'Link (no default contract)' }
                legacyRows  = $Rows.Count
                overrides   = $OverrideCount
                redundant   = $Redundant
                default     = if ($Default) { @{ companyId = $Link.companyId; contractId = $Link.contractId; billable = $Link.billable; markupPct = $Link.markupPct } }
            }
        }

        $NewLinkIndex = @{}
        foreach ($Link in $NewLinks) { $NewLinkIndex[$Link.RowKey] = $Link }
        $ProposedLinks = @(foreach ($Link in $ExistingLinks) { if (-not $NewLinkIndex.ContainsKey($Link.RowKey)) { $Link } }) + @(foreach ($Link in $NewLinks) { [pscustomobject]$Link })
        $ProposedOverrides = @(foreach ($Override in $ExistingOverrides) { if (-not $NewOverrides.Contains("$($Override.PartitionKey)|$($Override.RowKey)")) { $Override } }) + @(foreach ($Override in $NewOverrides.Values) { [pscustomobject]$Override })
        $Settings = [pscustomobject]@{
            BillingCodeId      = if ($Configuration.AzureBilling.BillingCodeId) { $Configuration.AzureBilling.BillingCodeId } else { $SuggestedCode }
            ChargeNameTemplate = if ($Configuration.AzureBilling.ChargeNameTemplate) { $Configuration.AzureBilling.ChargeNameTemplate } else { $SuggestedTemplate }
        }
        $Mapped = @{}
        foreach ($Charge in @(Get-AzureBillingMappedCharges -RawRows $RawRows -Customers $ProposedLinks -Overrides $ProposedOverrides -Configuration $Settings)) {
            $Mapped["$($Charge.licenseRef)|$($Charge.groupKey)"] = $Charge
        }

        $LegacyIndex = @{}
        foreach ($Row in $Legacy) {
            if ($Row.isEnabled -eq $false -or -not "$($Row.paxResourceGroupName)".Trim()) { continue }
            $LegacyIndex["$($Row.PartitionKey)".Trim().ToUpperInvariant() + '|' + "$($Row.paxResourceGroupName)".Trim().ToUpperInvariant()] = $Row
        }
        [decimal]$LegacyTotal = 0
        [decimal]$NewTotal = 0
        $Comparison = foreach ($Raw in $RawRows) {
            $GroupKey = ConvertTo-AzureBillingGroupKey -Group $Raw.group
            $Key = "$($Raw.licenseRef)".ToUpperInvariant() + '|' + $GroupKey
            $Old = $LegacyIndex[$Key]
            $New = $Mapped[$Key]
            $OldPrice = $null
            $OldName = $null
            if ($Old) {
                $Markup = if ("$($Old.markup)") { [decimal]$Old.markup } else { [decimal]0 }
                $OldPrice = [decimal]::Round([decimal]$Raw.totalCustomer * (1 + $Markup), 2, [MidpointRounding]::AwayFromZero)
                $OldName = if ($Old.appendGroup -eq $false) { "$($Old.chargeName)" } else { "$($Old.chargeName) - $GroupKey" }
                $LegacyTotal += $OldPrice
            }
            $NewSent = $New.status -eq 'Mapped'
            if ($NewSent) { $NewTotal += $New.price }
            $Same = if ($Old -and $NewSent) {
                "$($Old.contractId)" -eq "$($New.contractId)" -and $OldPrice -eq $New.price -and $OldName -eq $New.chargeName -and ($Old.billableToAccount -ne $false) -eq $New.billable
            } else { -not $Old -and -not $NewSent }
            [pscustomobject]@{
                licenseRef     = $Raw.licenseRef
                customerRef    = $Raw.customerRef
                group          = $Raw.group
                sell           = [decimal]$Raw.totalCustomer
                legacySent     = [bool]$Old
                legacyContract = $Old.contractId
                legacyPrice    = $OldPrice
                legacyName     = $OldName
                newStatus      = $New.status
                newContract    = $New.contractId
                newPrice       = if ($NewSent) { $New.price }
                newName        = if ($NewSent) { $New.chargeName }
                mappedBy       = $New.mappedBy
                reason         = $New.reason
                same           = $Same
            }
        }

        if ($Save -and ($NewLinks.Count -gt 0 -or $NewOverrides.Count -gt 0)) {
            # The old mappings hold only Autotask ids. Store the names too, for display; the ids stay
            # authoritative, so a failed lookup only leaves the names empty.
            try {
                $CompanyNames = @{}
                foreach ($Company in @(Get-AutotaskCompanies)) { if ($Company.id -gt 0) { $CompanyNames["$($Company.id)"] = "$($Company.companyName)" } }
                $ContractNames = @{}
                $Entities = @($NewLinks) + @($NewOverrides.Values)
                foreach ($CompanyId in @($Entities | Where-Object { $_.companyId } | ForEach-Object { "$($_.companyId)" } | Sort-Object -Unique)) {
                    foreach ($Contract in @(Get-AutotaskCompanyContracts -CompanyId $CompanyId)) { if ($Contract.id) { $ContractNames["$($Contract.id)"] = "$($Contract.contractName ?? $Contract.name)" } }
                }
                foreach ($Entity in $Entities) {
                    if ($Entity.companyId -and $CompanyNames["$($Entity.companyId)"]) { $Entity.companyName = $CompanyNames["$($Entity.companyId)"] }
                    if ($Entity.contractId -and $ContractNames["$($Entity.contractId)"]) { $Entity.contractName = $ContractNames["$($Entity.contractId)"] }
                }
            } catch {
                Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Azure Billing migration could not look up Autotask names; saving ids only: $($_.Exception.Message)" -sev Warning
            }
            if ($NewLinks.Count -gt 0) { Add-CIPPAzDataTableEntity @CustomerTable -Entity @($NewLinks) -Force }
            if ($NewOverrides.Count -gt 0) { Add-CIPPAzDataTableEntity @OverrideTable -Entity @($NewOverrides.Values) -Force }
            Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Migrated Azure Billing mappings: $($NewLinks.Count) customer links, $($NewOverrides.Count) overrides." -sev Info
        }

        $Changed = @($Comparison.Where({ -not $_.same })).Count
        $Verb = if ($Save) { 'Saved' } else { 'Would save' }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @{
            Results    = "$Verb $($NewLinks.Count) customer links and $($NewOverrides.Count) overrides from $($ActiveRows.Count) old mappings on active licenses ($InactiveCount on licenses Arrow no longer lists are kept only in the old table). $Changed of $($Comparison.Count) $Month charges differ from the old mappings."
            Month      = $Month
            Saved      = $Save
            Counts     = @{ legacyRows = $Legacy.Count; activeLicenseRows = @($ActiveRows).Count; inactiveLicenseRows = $InactiveCount; links = $NewLinks.Count; overrides = $NewOverrides.Count }
            Settings   = @{ BillingCodeId = $SuggestedCode; ChargeNameTemplate = $SuggestedTemplate; current = $Configuration.AzureBilling | Select-Object BillingCodeId, ChargeNameTemplate }
            Customers  = @($CustomerReport)
            Links      = @($NewLinks)
            Overrides  = @($NewOverrides.Values)
            Totals     = @{ legacy = $LegacyTotal; new = $NewTotal }
            Comparison = @($Comparison | Sort-Object same, licenseRef, group)
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Azure Billing mapping migration failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Azure Billing mapping migration failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
