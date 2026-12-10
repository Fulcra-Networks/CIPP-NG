function Push-ContractReviewTenant {
    <#
    .SYNOPSIS
        Contract Review for one tenant: User Service Review, PC Service Review and Devices not on contract.
    .DESCRIPTION
        Reviews every enabled Autotask company linked to the tenant together, so companies sharing a tenant are
        compared against one set of licensed users and one set of N-central workstations. Contract units are read as of the run's compare date, with the
        units in effect today shown when they differ. Writes the tenant's findings in one batch; a failure becomes an
        Error finding for the tenant.
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding()]
    param($Item)

    $RunId = [string]$Item.RunId
    $CustomerId = [string]$Item.CustomerId
    $CompareLabel = [string]$Item.CompareDate
    $CompareDate = [datetime]::ParseExact($CompareLabel, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $Today = [datetime]::ParseExact([string]$Item.Today, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $CategoryIds = @(foreach ($Id in @($Item.CategoryIds)) { if ($Id -as [long]) { [long]$Id } })
    $DefaultSkuId = 'cbdc14ab-d96c-4c30-b9f4-6ada7cdc1d46'
    $UserSection = 'User Service Review'
    $PcSection = 'PC Service Review'
    $DeviceSection = 'Devices not on contract'
    $Findings = [System.Collections.Generic.List[hashtable]]::new()
    $Scope = $CustomerId

    try {
        $Tenant = @(Get-Tenants -TenantFilter $CustomerId -IncludeErrors)[0]
        if (-not $Tenant) { throw "Tenant $CustomerId is no longer managed in CIPP." }
        $Scope = "$($Tenant.displayName)"

        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        $Companies = foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable -Filter "PartitionKey eq '$CustomerId'")) {
            if ($Link.enabled -eq $false) { continue }
            $SkuIds = @(foreach ($Sku in @(if ($Link.userSkuIds) { ConvertFrom-Json -InputObject $Link.userSkuIds })) { "$Sku".ToLowerInvariant() })
            [pscustomobject]@{
                CompanyId      = [long]$Link.RowKey
                CompanyName    = if ($Link.companyName) { "$($Link.companyName)" } else { "Company $($Link.RowKey)" }
                ContractId     = [long]$Link.contractId
                ContractName   = if ($Link.contractName) { "$($Link.contractName)" } else { "$($Link.contractId)" }
                UserServiceIds = @(foreach ($Id in @(if ($Link.userServiceIds) { ConvertFrom-Json -InputObject $Link.userServiceIds })) { [long]$Id })
                PcServiceIds   = @(foreach ($Id in @(if ($Link.pcServiceIds) { ConvertFrom-Json -InputObject $Link.pcServiceIds })) { [long]$Id })
                UserSkuIds     = if ($SkuIds.Count) { $SkuIds } else { @($DefaultSkuId) }
                NcentralId     = "$($Link.ncentralCustomerId)".Trim()
            }
        }
        $Companies = @($Companies | Sort-Object CompanyName)
        if ($Companies.Count -eq 0) {
            $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                        -CheckId 'TenantLinks' -Check 'Contract Review link' -Status Info -Detail 'This tenant has no enabled Autotask company links, so it was not reviewed.'))
        } else {
            $AllServiceIds = [System.Collections.Generic.HashSet[long]]::new()
            foreach ($Company in $Companies) {
                foreach ($Id in @($Company.UserServiceIds; $Company.PcServiceIds)) { [void]$AllServiceIds.Add($Id) }
            }
            $ServiceNames = @{}
            if ($AllServiceIds.Count) {
                foreach ($Service in @(Get-AutotaskServices -Ids ([long[]]@($AllServiceIds)))) { $ServiceNames["$($Service.id)"] = "$($Service.name)" }
            }
            foreach ($Id in $AllServiceIds) { if (-not $ServiceNames.ContainsKey("$Id")) { $ServiceNames["$Id"] = "Service $Id" } }

            # Units per company and service: Current = today, Next = the compare date. $null when no row covers the day.
            $Units = @{}
            $From = if ($CompareDate -lt $Today) { $CompareDate } else { $Today }
            $To = if ($CompareDate -gt $Today) { $CompareDate } else { $Today }
            foreach ($Company in $Companies) {
                $Ids = [long[]]@([System.Linq.Enumerable]::Distinct([long[]]@($Company.UserServiceIds; $Company.PcServiceIds)))
                if (-not $Ids.Count) { continue }
                foreach ($Id in $Ids) { $Units["$($Company.CompanyId)|$Id"] = @{ Current = $null; Next = $null } }
                foreach ($Row in @(Get-AutotaskContractServiceUnits -ContractId $Company.ContractId -ServiceIds $Ids -From $From -To $To)) {
                    $Entry = $Units["$($Company.CompanyId)|$($Row.serviceID)"]
                    if (-not $Entry) { continue }
                    if ($Row.startDate -le $Today -and $Row.endDate -ge $Today) { $Entry.Current = [int]$Entry.Current + $Row.units }
                    if ($Row.startDate -le $CompareDate -and $Row.endDate -ge $CompareDate) { $Entry.Next = [int]$Entry.Next + $Row.units }
                }
            }

            # User Service Review
            $UserLines = foreach ($Company in $Companies) {
                foreach ($Id in $Company.UserServiceIds) {
                    [pscustomobject]@{
                        Company   = $Company
                        ServiceId = $Id
                        Service   = $ServiceNames["$Id"]
                        Label     = if ($Companies.Count -gt 1) { $Company.CompanyName } else { $ServiceNames["$Id"] }
                        Units     = $Units["$($Company.CompanyId)|$Id"]
                    }
                }
            }
            $UserLines = @($UserLines)
            if ($UserLines.Count) {
                foreach ($Line in $UserLines) {
                    if ($null -ne $Line.Units.Next) { continue }
                    $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -CompanyId $Line.Company.CompanyId `
                                -Subject "$($Line.Company.CompanyId)|$($Line.ServiceId)" -CheckId 'UserServiceNoUnits' -Check "$($Line.Service) units" -Status Error `
                                -Detail "No units for $($Line.Service) on $($Line.Company.CompanyName)'s contract ($($Line.Company.ContractName)) from $CompareLabel. Check the contract, or the user services on this tenant's Contract Review link."))
                }

                $CacheRow = @(Get-CIPPDbItem -Partition $Tenant.defaultDomainName -Type 'Groups' -CountsOnly)[0]
                $CacheAge = if ($CacheRow.Timestamp) { [datetime]::UtcNow - ([datetimeoffset]$CacheRow.Timestamp).UtcDateTime }
                if ($null -eq $CacheAge -or $CacheAge.TotalHours -gt 36) {
                    $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                                -CheckId 'GroupsCache' -Check 'Reporting cache: groups' -Status Error `
                                -Detail $(if ($null -eq $CacheAge) { 'The groups for this tenant are not in the reporting cache.' } else { "The groups for this tenant were last read $([int]$CacheAge.TotalHours) hours ago." }) `
                                -Action 'Refresh the reporting cache for this tenant, then run the review again.'))
                }

                if ($null -ne $CacheAge) {
                    $SkuSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    foreach ($Company in $Companies) { foreach ($Sku in $Company.UserSkuIds) { [void]$SkuSet.Add($Sku) } }
                    $Members = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    $GroupNames = [System.Collections.Generic.List[string]]::new()
                    $DynamicGroups = [System.Collections.Generic.List[string]]::new()
                    $GroupFields = [string[]]@('id', 'displayName', 'assignedLicenses', 'members', 'groupTypes')
                    foreach ($Row in @(Get-CIPPDbItem -Partition $Tenant.defaultDomainName -Type 'Groups')) {
                        if ($Row.RowKey -eq 'Groups-Count' -or -not $Row.Data) { continue }
                        $Group = [CIPP.CippJson]::ConvertFromJson($Row.Data, $GroupFields)
                        $Licensed = $false
                        foreach ($License in @($Group.assignedLicenses)) {
                            if ($License.skuId -and $SkuSet.Contains([string]$License.skuId)) { $Licensed = $true; break }
                        }
                        if (-not $Licensed) { continue }
                        $GroupNames.Add([string]$Group.displayName)
                        if (@($Group.groupTypes) -contains 'DynamicMembership') { $DynamicGroups.Add([string]$Group.displayName); continue }
                        foreach ($Member in @($Group.members)) { if ($Member.id) { [void]$Members.Add([string]$Member.id) } }
                    }
                    $GroupNames.Sort([System.StringComparer]::OrdinalIgnoreCase)

                    if ($DynamicGroups.Count) {
                        $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                                    -CheckId 'UserServiceDynamicGroup' -Check 'Dynamic license groups' -Status Error `
                                    -Detail "The members of dynamic groups are not in the reporting cache, so the count leaves them out: $($DynamicGroups -join ', ')." `
                                    -Action 'Assign the license through an assigned (static) group, or count these members by hand.'))
                    }
                    $ServiceLabel = @([System.Linq.Enumerable]::Distinct([string[]]@($UserLines.Service))) -join ' + '
                    if ($GroupNames.Count -eq 0) {
                        $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                                    -CheckId 'UserServiceUnits' -Check "License group members = $ServiceLabel units from $CompareLabel" -Status Error `
                                    -Detail 'No group in this tenant assigns the user license chosen on the Contract Review link.' `
                                    -Action "Check the tenant's user licenses on its Contract Review link, or refresh the reporting cache for this tenant."))
                    } else {
                        $MemberCount = $Members.Count
                        $UnitTotal = 0
                        foreach ($Line in $UserLines) { if ($null -ne $Line.Units.Next) { $UnitTotal = $UnitTotal + $Line.Units.Next } }
                        $Changed = @(foreach ($Line in $UserLines) {
                                if ($null -ne $Line.Units.Current -and $Line.Units.Current -ne $Line.Units.Next) { "$($Line.Label) $($Line.Units.Current) now -> $($Line.Units.Next) from $CompareLabel" }
                            })
                        $Detail = @(
                            if ($Companies.Count -gt 1) { 'Units per company: ' + (@(foreach ($Line in $UserLines) { "$($Line.Company.CompanyName) $($Line.Units.Next)" }) -join ', ') + '. Decide which contract changes.' }
                            if ($Changed.Count) { 'Scheduled change already on the contract: ' + ($Changed -join '; ') + '.' }
                        ) -join ' '
                        $Check = "$($GroupNames -join ', ') members = $ServiceLabel units from $CompareLabel"
                        $Common = @{
                            RunId = $RunId; Section = $UserSection; Scope = $Scope; TenantId = $CustomerId; Subject = $CustomerId
                            CompanyId = if ($Companies.Count -eq 1) { "$($Companies[0].CompanyId)" } else { '' }
                            CheckId = 'UserServiceUnits'; Check = $Check; Expected = $MemberCount; Actual = $UnitTotal; Detail = $Detail
                        }
                        if ($MemberCount -eq $UnitTotal) {
                            $Findings.Add((New-ContractReviewFinding @Common -Status OK))
                        } elseif ($UnitTotal -gt $MemberCount) {
                            $Findings.Add((New-ContractReviewFinding @Common -Status Mismatch -Action "Decrease $ServiceLabel from $UnitTotal to $MemberCount, effective $CompareLabel (1st of the following month)."))
                        } else {
                            $Findings.Add((New-ContractReviewFinding @Common -Status Mismatch -Action "Increase $ServiceLabel from $UnitTotal to $MemberCount, effective each new user's onboarding date."))
                        }
                    }
                }
            }

            # PC Service Review
            $ServiceCis = [System.Collections.Generic.List[object]]::new()
            foreach ($Company in $Companies) {
                if (-not $Company.PcServiceIds.Count) { continue }
                $CisByService = @{}
                foreach ($Ci in @(Get-AutotaskConfigurationItems -CompanyId $Company.CompanyId -ServiceIds $Company.PcServiceIds)) {
                    $ServiceCis.Add($Ci)
                    $Key = "$($Ci.serviceID)"
                    if (-not $CisByService.ContainsKey($Key)) { $CisByService[$Key] = [System.Collections.Generic.List[object]]::new() }
                    $CisByService[$Key].Add($Ci)
                }
                foreach ($Id in $Company.PcServiceIds) {
                    $Service = $ServiceNames["$Id"]
                    $Active = [System.Collections.Generic.List[object]]::new()
                    $Inactive = [System.Collections.Generic.List[object]]::new()
                    foreach ($Ci in @($CisByService["$Id"])) {
                        if ($null -eq $Ci) { continue }
                        if ($Ci.isActive) { $Active.Add($Ci) } else { $Inactive.Add($Ci) }
                    }
                    $UnitInfo = $Units["$($Company.CompanyId)|$Id"]
                    $Count = $Active.Count
                    $Detail = if ($null -ne $UnitInfo.Current -and $UnitInfo.Current -ne $UnitInfo.Next) { "Scheduled change already on the contract: $Service $($UnitInfo.Current) now -> $($UnitInfo.Next) from $CompareLabel." } else { '' }
                    $Common = @{
                        RunId = $RunId; Section = $PcSection; Scope = $Scope; TenantId = $CustomerId; CompanyId = "$($Company.CompanyId)"
                        Subject = "$($Company.CompanyId)|$Id"; CheckId = 'PcServiceUnits'; Check = "$($Company.CompanyName): active CIs = $Service units from $CompareLabel"
                    }
                    if ($null -eq $UnitInfo.Next) {
                        $Findings.Add((New-ContractReviewFinding @Common -Status Error `
                                    -Detail "No units for $Service on contract $($Company.ContractName) from $CompareLabel. Check the contract, or the PC services on this tenant's Contract Review link."))
                    } elseif ($Count -eq $UnitInfo.Next) {
                        $Findings.Add((New-ContractReviewFinding @Common -Status OK -Expected $Count -Actual $UnitInfo.Next -Detail $Detail))
                    } elseif ($Count -gt $UnitInfo.Next) {
                        $Findings.Add((New-ContractReviewFinding @Common -Status Mismatch -Expected $Count -Actual $UnitInfo.Next -Detail $Detail `
                                    -Action "Increase $Service on the contract from $($UnitInfo.Next) to $Count."))
                    } else {
                        $Findings.Add((New-ContractReviewFinding @Common -Status Review -Expected $Count -Actual $UnitInfo.Next -Detail $Detail `
                                    -Action "Fewer active CIs than units: find the removed PC(s). If a PC is off the contract, decrement effective $CompareLabel."))
                    }
                    foreach ($Ci in $Inactive) {
                        $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $PcSection -Scope $Scope -TenantId $CustomerId -CompanyId "$($Company.CompanyId)" `
                                    -Subject "$($Ci.id)" -CheckId 'PcServiceInactiveCi' -Check "$($Company.CompanyName): inactive CI on $Service" -Status Review `
                                    -Actual "$($Ci.referenceTitle) (CI $($Ci.id)$(if ($Ci.serialNumber) { ", serial $($Ci.serialNumber)" }))" `
                                    -Action "If the PC must come off the contract, remove it and decrement effective $CompareLabel. If it should be active, check that it still reports in your RMM tool and that the CI's device ID matches."))
                    }
                }
            }

            # PC Service Review: the N-central workstations of the linked customers against the active CIs on the PC services.
            # Companies sharing a tenant usually share one N-central customer, so each customer is read once.
            $NcentralIds = [System.Collections.Generic.List[string]]::new()
            foreach ($Company in $Companies) { if ($Company.NcentralId -and -not $NcentralIds.Contains($Company.NcentralId)) { $NcentralIds.Add($Company.NcentralId) } }
            # Ids of the N-central workstations, or $null when N-central was not read: then no N-central evidence is shown.
            $NcDeviceIds = $null
            if ($NcentralIds.Count) {
                $NcCommon = @{
                    RunId = $RunId; Section = $PcSection; Scope = $Scope; TenantId = $CustomerId; Subject = $CustomerId
                    CompanyId = if ($Companies.Count -eq 1) { "$($Companies[0].CompanyId)" } else { '' }
                    CheckId = 'NcentralWorkstations'; Check = 'N-central workstations = active CIs on PC services'
                }
                if ($Item.Ncentral.Enabled -ne $true) {
                    $Findings.Add((New-ContractReviewFinding @NcCommon -Status Info `
                                -Detail 'This tenant is linked to an N-central customer, but the N-central integration is off, so N-central was not compared.' `
                                -Action 'Turn on N-central under Settings > Integrations, or remove the N-central customer from the Contract Review link.'))
                } else {
                    try {
                        $Classes = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                        foreach ($Class in @($Item.Ncentral.DeviceClasses)) { if ("$Class") { [void]$Classes.Add("$Class") } }
                        if (-not $Classes.Count) { foreach ($Class in 'Workstations - Windows', 'Laptop - Windows') { [void]$Classes.Add($Class) } }
                        $NcIds = [System.Collections.Generic.HashSet[string]]::new()
                        $NcDevices = [System.Collections.Generic.List[object]]::new()
                        foreach ($Id in $NcentralIds) {
                            $OrgUnitId = $Id -as [long]
                            if (-not ($OrgUnitId -gt 0)) { throw "'$Id' on the Contract Review link is not an N-central customer id." }
                            foreach ($Device in @(Get-NcentralDevices -Configuration $Item.Ncentral -OrgUnitId $OrgUnitId)) {
                                if ($null -eq $Device -or -not $Classes.Contains("$($Device.deviceClass)")) { continue }
                                if ($NcIds.Add("$($Device.deviceId)")) { $NcDevices.Add($Device) }
                            }
                        }
                        $CiNcIds = [System.Collections.Generic.HashSet[string]]::new()
                        $NotInNc = [System.Collections.Generic.List[string]]::new()
                        $ActiveCount = 0
                        foreach ($Ci in $ServiceCis) {
                            if (-not $Ci.isActive) { continue }
                            $ActiveCount++
                            $NcId = $null
                            foreach ($Udf in @($Ci.userDefinedFields)) { if ($Udf.name -eq 'N-central Device ID') { $NcId = "$($Udf.value)".Trim(); break } }
                            if ($NcId) { [void]$CiNcIds.Add($NcId) }
                            if (-not $NcId -or -not $NcIds.Contains($NcId)) { $NotInNc.Add("$($Ci.referenceTitle)") }
                        }
                        $NotOnContract = @(foreach ($Device in $NcDevices) { if (-not $CiNcIds.Contains("$($Device.deviceId)")) { "$($Device.longName)" } })
                        $Detail = @(
                            if ($NotOnContract.Count) { "In N-central but not an active CI on contract: $($NotOnContract -join ', ')." }
                            if ($NotInNc.Count) { "Active CI on contract but not in N-central (by N-central Device ID): $($NotInNc -join ', ')." }
                        ) -join ' '
                        if ($NcDevices.Count -eq $ActiveCount -and -not $Detail) {
                            $Findings.Add((New-ContractReviewFinding @NcCommon -Status OK -Expected $ActiveCount -Actual $NcDevices.Count))
                        } else {
                            $Findings.Add((New-ContractReviewFinding @NcCommon -Status Review -Expected $ActiveCount -Actual $NcDevices.Count -Detail $Detail `
                                        -Action 'Check each device listed. N-central is supporting evidence here; contract units follow the CIs.'))
                        }
                        $NcDeviceIds = $NcIds
                    } catch {
                        $NcError = Get-CippException -Exception $_
                        $Findings.Add((New-ContractReviewFinding @NcCommon -Status Error -Detail "N-central could not be read: $($NcError.NormalizedError)" `
                                    -Action 'Test the connection under Settings > Integrations > N-able N-central, then run the review again.'))
                    }
                }
            }

            # Devices not on contract
            $CisBySerial = @{}
            foreach ($Ci in $ServiceCis) {
                if (-not $Ci.serialNumber) { continue }
                $Serial = "$($Ci.serialNumber)"
                if (-not $CisBySerial.ContainsKey($Serial)) { $CisBySerial[$Serial] = [System.Collections.Generic.List[object]]::new() }
                $CisBySerial[$Serial].Add($Ci)
            }
            foreach ($Company in $Companies) {
                foreach ($Ci in @(Get-AutotaskConfigurationItems -CompanyId $Company.CompanyId -NoContract -CategoryIds $CategoryIds)) {
                    $Spare = $null
                    $NcId = $null
                    foreach ($Udf in @($Ci.userDefinedFields)) {
                        if ($Udf.name -eq 'Spare') { $Spare = $Udf.value } elseif ($Udf.name -eq 'N-central Device ID') { $NcId = "$($Udf.value)".Trim() }
                    }
                    $Twin = $null
                    if ($Ci.serialNumber -and $CisBySerial.ContainsKey("$($Ci.serialNumber)")) {
                        foreach ($Candidate in $CisBySerial["$($Ci.serialNumber)"]) { if ("$($Candidate.id)" -ne "$($Ci.id)") { $Twin = $Candidate; break } }
                    }
                    $SpareText = if ($null -eq $Spare -or "$Spare" -eq '') { 'empty' } elseif ("$Spare" -eq '1') { 'Yes' } else { 'No' }
                    $InNc = $null -ne $NcDeviceIds -and $NcId -and $NcDeviceIds.Contains($NcId)
                    $Evidence = if ($null -ne $NcDeviceIds) { "Spare=$SpareText; in N-central: $(if ($InNc) { 'yes' } else { 'no' })." } else { "Spare=$SpareText." }
                    $Common = @{
                        RunId = $RunId; Section = $DeviceSection; Scope = $Scope; TenantId = $CustomerId; CompanyId = "$($Company.CompanyId)"
                        Subject = "$($Ci.id)"; CheckId = 'DeviceNotOnContract'
                        Actual = "$($Ci.referenceTitle) (CI $($Ci.id)$(if ($Ci.serialNumber) { ", serial $($Ci.serialNumber)" }))"
                    }
                    if ($Twin) {
                        $Findings.Add((New-ContractReviewFinding @Common -Check "$($Company.CompanyName): possible duplicate CI" -Status Review `
                                    -Detail "Same serial as $($Twin.referenceTitle) (CI $($Twin.id), serial $($Twin.serialNumber)), which is on the contract (active: $([bool]$Twin.isActive)). This is a typical duplicate from an RMM import." `
                                    -Action 'Keep one CI: move the contract service and contact to the CI that your RMM tool updates, then deactivate the other.'))
                    } elseif ($SpareText -eq 'Yes' -and $null -ne $NcDeviceIds -and $NcId -and -not $InNc) {
                        $Findings.Add((New-ContractReviewFinding @Common -Check "$($Company.CompanyName): spare with stale N-central ID" -Status Review -Detail $Evidence `
                                    -Action 'Remove the N-central Device ID from the CI.'))
                    } elseif ($SpareText -eq 'Yes') {
                        $Findings.Add((New-ContractReviewFinding @Common -Check "$($Company.CompanyName): spare" -Status OK -Detail $Evidence))
                    } elseif ($SpareText -eq 'empty') {
                        $Findings.Add((New-ContractReviewFinding @Common -Check "$($Company.CompanyName): Spare field empty" -Status Review -Detail $Evidence `
                                    -Action 'Set Spare. If the PC is assigned to a person and reports in your RMM tool, add it to the contract.'))
                    } else {
                        $Findings.Add((New-ContractReviewFinding @Common -Check "$($Company.CompanyName): active, not spare, not on contract" -Status Mismatch -Detail $Evidence `
                                    -Action 'If the PC is assigned to a person and reports in your RMM tool, add it to the contract. Otherwise review the CI history.'))
                    }
                }
            }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'ContractReview' -tenant $Scope -message "Contract Review failed for $($Scope): $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                    -CheckId 'TenantFailed' -Check 'Review failed' -Status Error -Detail "$($ErrorMessage.NormalizedError)" `
                    -Action 'Run the review again. If it fails again, check the logbook and the Autotask integration.'))
    }

    $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
    Add-CIPPAzDataTableEntity @FindingTable -Entity @($Findings) -Force
    [pscustomobject]@{ CustomerId = $CustomerId; Findings = $Findings.Count }
}
