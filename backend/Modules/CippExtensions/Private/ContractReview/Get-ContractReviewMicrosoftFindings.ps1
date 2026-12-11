function Get-ContractReviewMicrosoftFindings {
    <#
    .SYNOPSIS
        Contract Review Microsoft License Review for one tenant: licenses owned against contract units.
    .DESCRIPTION
        Every license the tenant owns, assigned or not, must be billed by the units of the Autotask services its product
        is mapped to, added up over all the tenant's contracts. Products that share a service are compared together.
        Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)]$Tenant,
        # The tenant's enabled links, as Push-ContractReviewTenant reads them.
        [Parameter(Mandatory = $true)][object[]]$Companies,
        [Parameter(Mandatory = $true)][datetime]$CompareDate,
        [Parameter(Mandatory = $true)][datetime]$Today
    )

    $CustomerId = "$($Tenant.customerId)"
    $Domain = "$($Tenant.defaultDomainName)"
    $CompareLabel = $CompareDate.ToString('yyyy-MM-dd')
    $DecreaseLabel = [datetime]::new($Today.Year, $Today.Month, 1).AddMonths(1).ToString('yyyy-MM-dd')
    $Common = @{
        RunId = $RunId; Section = 'Microsoft License Review'; Scope = "$($Tenant.displayName)"; TenantId = $CustomerId
        CompanyId = if ($Companies.Count -eq 1) { "$($Companies[0].CompanyId)" } else { '' }
    }

    # A contract picked as both the managed and a Microsoft contract is read once, as a Microsoft contract.
    $Contracts = [ordered]@{}
    $Covered = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $LinkServices = [System.Collections.Generic.HashSet[long]]::new()
    $GroupBilled = [System.Collections.Generic.HashSet[long]]::new()
    $HasUserServices = $false
    $HasMicrosoft = $false
    foreach ($Company in $Companies) {
        if ($Company.ContractId) {
            if (-not $Contracts.Contains("$($Company.ContractId)")) { $Contracts["$($Company.ContractId)"] = @{ Id = $Company.ContractId; Name = $Company.ContractName; CompanyId = $Company.CompanyId; Microsoft = $false } }
            foreach ($Sku in $Company.UserSkuIds) { [void]$Covered.Add($Sku) }
            foreach ($Id in @($Company.UserServiceIds; $Company.PcServiceIds)) { [void]$LinkServices.Add($Id) }
            if ($Company.UserServiceIds.Count) { $HasUserServices = $true }
        }
        foreach ($Entry in $Company.GroupServices) { [void]$GroupBilled.Add($Entry.ServiceId); [void]$LinkServices.Add($Entry.ServiceId) }
        foreach ($Contract in $Company.MicrosoftContracts) {
            $Contracts["$($Contract.Id)"] = @{ Id = $Contract.Id; Name = $Contract.Name; CompanyId = $Company.CompanyId; Microsoft = $true }
            $HasMicrosoft = $true
        }
    }
    # User Service Review only compares the user licenses when the tenant has user services.
    if (-not $HasUserServices) { $Covered.Clear() }
    if (-not $HasMicrosoft) {
        New-ContractReviewFinding @Common -Subject $CustomerId -CheckId 'MicrosoftLicenseNoContract' -Check 'No Microsoft contract on the link' -Status Info `
            -Detail "The tenant's Microsoft licenses were not compared with its contracts." `
            -Action "If this client is billed for Microsoft licenses, add the contract under Microsoft and software contracts on the tenant's Contract Review link."
        return
    }

    $CacheRow = @(Get-CIPPDbItem -Partition $Domain -Type 'LicenseOverview' -CountsOnly)[0]
    $CacheAge = if ($CacheRow.Timestamp) { [datetime]::UtcNow - ([datetimeoffset]$CacheRow.Timestamp).UtcDateTime }
    $LicenseRows = @(if ($null -ne $CacheAge) { foreach ($Row in @(Get-CIPPDbItem -Partition $Domain -Type 'LicenseOverview')) { if ($Row.RowKey -ne 'LicenseOverview-Count' -and $Row.Data) { $Row } } })
    if ($LicenseRows.Count -eq 0 -or $CacheAge.TotalHours -gt 36) {
        New-ContractReviewFinding @Common -Subject $CustomerId -CheckId 'MicrosoftLicenseCache' -Check 'Reporting cache: licenses' -Status Error `
            -Detail $(if ($LicenseRows.Count -eq 0) { 'The licenses for this tenant are not in the reporting cache, so they were not compared.' } else { "The licenses for this tenant were last read $([int]$CacheAge.TotalHours) hours ago." }) `
            -Action 'Refresh the reporting cache for this tenant, then run the review again.'
        if ($LicenseRows.Count -eq 0) { return }
    }

    $Products = Get-ContractReviewProducts -CustomerId $CustomerId
    $Mapping = @{}
    foreach ($Sku in $Products.Defaults.Keys) { $Mapping[$Sku] = $Products.Defaults[$Sku] }
    if ($Products.Tenants.ContainsKey($CustomerId)) { foreach ($Sku in $Products.Tenants[$CustomerId].Keys) { $Mapping[$Sku] = $Products.Tenants[$CustomerId][$Sku] } }
    # A service billed by group is compared in Group License Review. A product it alone bills is left out.
    foreach ($Sku in @($Mapping.Keys)) {
        $Entry = $Mapping[$Sku]
        if ($Entry.notBilled -or -not @($Entry.services.id).Where({ $GroupBilled.Contains($_) }, 'First').Count) { continue }
        $Mapping[$Sku] = [pscustomobject]@{ name = $Entry.name; notBilled = $false; reason = ''; services = @($Entry.services.Where({ -not $GroupBilled.Contains($_.id) })) }
        if (-not $Mapping[$Sku].services.Count) { [void]$Covered.Add($Sku) }
    }
    $ServiceNames = @{}
    $MappedServices = [System.Collections.Generic.HashSet[long]]::new()
    foreach ($Entry in $Mapping.Values) { foreach ($Service in $Entry.services) { [void]$MappedServices.Add($Service.id); $ServiceNames["$($Service.id)"] = $Service.name } }

    # Units per contract and service: Current = today, Next = the compare date. A managed contract counts only its mapped services.
    $Units = [ordered]@{}
    $Range = @{
        From = if ($CompareDate -lt $Today) { $CompareDate } else { $Today }
        To   = if ($CompareDate -gt $Today) { $CompareDate } else { $Today }
    }
    foreach ($Contract in $Contracts.Values) {
        $Query = @{ ContractId = $Contract.Id }
        if (-not $Contract.Microsoft) {
            if (-not $MappedServices.Count) { continue }
            $Query.ServiceIds = [long[]]@($MappedServices)
        }
        foreach ($Row in @(Get-AutotaskContractServiceUnits @Query @Range)) {
            $Key = "$($Contract.Id)|$($Row.serviceID)"
            if (-not $Units.Contains($Key)) { $Units[$Key] = @{ Contract = $Contract; ServiceId = [long]$Row.serviceID; Current = 0; Next = 0 } }
            if ($Row.startDate -le $Today -and $Row.endDate -ge $Today) { $Units[$Key].Current = $Units[$Key].Current + $Row.units }
            if ($Row.startDate -le $CompareDate -and $Row.endDate -ge $CompareDate) { $Units[$Key].Next = $Units[$Key].Next + $Row.units }
        }
    }
    $Lines = @(foreach ($Line in $Units.Values) { if ($Line.Current -or $Line.Next) { $Line } })
    $NameIds = [System.Collections.Generic.HashSet[long]]::new($MappedServices)
    foreach ($Line in $Lines) { [void]$NameIds.Add($Line.ServiceId) }
    if ($NameIds.Count) { foreach ($Service in @(Get-AutotaskServices -Ids ([long[]]@($NameIds)))) { $ServiceNames["$($Service.id)"] = "$($Service.name)" } }
    foreach ($Id in $NameIds) { if (-not $ServiceNames.ContainsKey("$Id")) { $ServiceNames["$Id"] = "Service $Id" } }

    # Licenses owned. TotalLicenses counts the active licenses of every term, assigned or not.
    $Fields = [string[]]@('License', 'skuId', 'CountAvailable', 'TotalLicenses', 'TermInfo')
    $Owned = @{}
    $Compared = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($Row in $LicenseRows) {
        $License = [CIPP.CippJson]::ConvertFromJson($Row.Data, $Fields)
        $Sku = "$($License.skuId)".ToLowerInvariant()
        $Total = [int]$License.TotalLicenses
        $Name = "$($License.License)"
        $Terms = Format-ContractReviewTerms -TermInfo $License.TermInfo -ShowStatus
        $Owned[$Sku] = @{ Name = $Name; Total = $Total; Terms = $Terms }
        if ($Total -le 0 -or $Covered.Contains($Sku)) { continue }
        $Entry = $Mapping[$Sku]
        if ($Entry.notBilled) {
            New-ContractReviewFinding @Common -Subject $Sku -CheckId 'MicrosoftLicenseNotBilled' -Check "${Name}: not billed" -Status Info -Expected $Total -Detail "$($Entry.reason)"
        } elseif ($Entry) {
            $Compared.Add(@{ Sku = $Sku; Name = $Name; Total = $Total; Terms = $Terms; Services = @($Entry.services.id) })
        } elseif ($Total -lt 9999 -and [int]$License.CountAvailable -lt 9999) {
            # 9999 or more is a free or trial product.
            New-ContractReviewFinding @Common -Subject $Sku -CheckId 'MicrosoftLicenseUnmapped' -Check "${Name}: unmapped" -Status Review -Expected $Total -Detail "License terms: $Terms" `
                -Action 'Map this product to the Autotask service that bills it, or mark it as not billed, on the Products tab.'
        }
    }
    $Claimed = [System.Collections.Generic.HashSet[long]]::new()
    foreach ($Product in $Compared) { foreach ($Id in $Product.Services) { [void]$Claimed.Add($Id) } }

    # Mapped services with units but none of their licenses owned. A service an owned product also uses is compared there.
    foreach ($Sku in @($Mapping.Keys | Sort-Object)) {
        $Entry = $Mapping[$Sku]
        if ($Entry.notBilled -or $Covered.Contains($Sku) -or $Owned[$Sku].Total -gt 0) { continue }
        $Services = @(foreach ($Id in $Entry.services.id) { if (-not $Claimed.Contains($Id) -and $Lines.Where({ $_.ServiceId -eq $Id }).Count) { $Id } })
        if ($Services.Count) { $Compared.Add(@{ Sku = $Sku; Name = $Owned[$Sku].Name ?? $Entry.name; Total = 0; Terms = $Owned[$Sku].Terms; Services = $Services }) }
    }

    # Products that share a service, directly or through another product, make one group.
    $Groups = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($Product in $Compared) {
        $Group = @{ Products = @($Product); Services = [System.Collections.Generic.HashSet[long]]::new([long[]]$Product.Services) }
        foreach ($Other in @($Groups)) {
            if (-not $Other.Services.Overlaps($Group.Services)) { continue }
            $Group.Products = @($Other.Products; $Group.Products)
            $Group.Services.UnionWith($Other.Services)
            [void]$Groups.Remove($Other)
        }
        $Groups.Add($Group)
    }

    foreach ($Group in $Groups) {
        $Items = @($Group.Products | Sort-Object { $_.Name })
        $Label = @($Items.Name) -join ' + '
        $ServiceLabel = @(foreach ($Id in @($Group.Services | Sort-Object)) { $ServiceNames["$Id"] }) -join ' + '
        $Total = 0
        foreach ($Item in $Items) { $Total = $Total + $Item.Total }
        $GroupLines = $Lines.Where({ $Group.Services.Contains($_.ServiceId) })
        $Current = 0
        $Next = 0
        foreach ($Line in $GroupLines) { $Current = $Current + $Line.Current; $Next = $Next + $Line.Next }
        $Terms = @(foreach ($Item in $Items) { if ($Item.Terms) { if ($Items.Count -gt 1) { "$($Item.Name): $($Item.Terms)" } else { $Item.Terms } } }) -join '; '
        $Detail = @(
            if ($Items.Count -gt 1) { 'Licenses owned: ' + (@(foreach ($Item in $Items) { "$($Item.Name) $($Item.Total)" }) -join ', ') + '.' }
            if ($GroupLines.Count) { 'Units: ' + (@(foreach ($Line in $GroupLines) { "$($Line.Contract.Name): $($ServiceNames["$($Line.ServiceId)"]) $($Line.Next)" }) -join '; ') + '.' } else { "The tenant's contracts have no units for this." }
            if ($Current -ne $Next) { "Scheduled change already on the contract: $Current now -> $Next from $CompareLabel." }
            if ($Terms) { "License terms: $Terms." }
        ) -join ' '
        $Result = $Common + @{
            Subject = @($Items.Sku | Sort-Object) -join '+'; CheckId = 'MicrosoftLicenseUnits'; Expected = $Total; Actual = $Next; Detail = $Detail
            Check = "$Label licenses = $ServiceLabel units from $CompareLabel"
        }
        if ($Total -eq $Next) {
            New-ContractReviewFinding @Result -Status OK
        } elseif ($Total -eq $Current) {
            New-ContractReviewFinding @Result -Status Review -Action "The licenses match the units in effect today. Check that the licenses change from $Total to $Next when they renew; if not, correct the scheduled units."
        } elseif ($Total -gt $Next) {
            New-ContractReviewFinding @Result -Status Mismatch -Action "Increase $ServiceLabel from $Next to $Total, effective the date the licenses were added."
        } else {
            New-ContractReviewFinding @Result -Status Mismatch -Action "Decrease $ServiceLabel from $Next to $Total, effective $DecreaseLabel (1st of the following month)."
        }
        foreach ($Id in $Group.Services) { [void]$Claimed.Add($Id) }
    }

    # Units for a license User Service Review already compares: shown, so they do not go unnoticed.
    foreach ($Sku in @($Covered)) {
        $Entry = $Mapping[$Sku]
        $CoveredUnits = 0
        $CoveredLines = @(foreach ($Line in $Lines) { if ($Line.Next -and $Entry.services.id -contains $Line.ServiceId -and -not $Claimed.Contains($Line.ServiceId) -and -not $LinkServices.Contains($Line.ServiceId)) { $Line } })
        if (-not $CoveredLines.Count) { continue }
        foreach ($Line in $CoveredLines) { $CoveredUnits = $CoveredUnits + $Line.Next }
        New-ContractReviewFinding @Common -Subject $Sku -CheckId 'MicrosoftLicenseCovered' -Check "$($Owned[$Sku].Name ?? $Entry.name): compared in User Service Review" -Status Info `
            -Expected $Owned[$Sku].Total -Actual $CoveredUnits `
            -Detail "The contract also has units for this license, which were not compared: $(@(foreach ($Line in $CoveredLines) { "$($Line.Contract.Name): $($ServiceNames["$($Line.ServiceId)"]) $($Line.Next)" }) -join '; ')."
    }

    # Services on a Microsoft contract that no product is mapped to.
    foreach ($Line in $Lines) {
        $Id = $Line.ServiceId
        if (-not $Line.Contract.Microsoft -or -not $Line.Next -or $MappedServices.Contains($Id) -or $LinkServices.Contains($Id) -or $Products.Services.ContainsKey("$Id")) { continue }
        $Result = $Common + @{}
        $Result.CompanyId = "$($Line.Contract.CompanyId)"
        New-ContractReviewFinding @Result -Subject "$($Line.Contract.Id)|$Id" -CheckId 'MicrosoftServiceUnmapped' -Check "$($ServiceNames["$Id"]): no product mapped" -Status Review -Actual $Line.Next `
            -Detail "On $($Line.Contract.Name)." -Action "Map a Microsoft product to this service or mark the service as not a Microsoft license, on the Products tab. If it is billed for the members of a group, add it under Services billed by group on the tenant's Contract Review link."
    }
}
