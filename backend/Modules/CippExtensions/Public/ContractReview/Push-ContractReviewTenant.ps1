function Push-ContractReviewTenant {
    <#
    .SYNOPSIS
        Contract Review for one tenant: User Service Review, PC Service Review, Devices not on contract, Device Review, Microsoft License Review and Group License Review.
    .DESCRIPTION
        Reviews every enabled Autotask company linked to the tenant together, so companies sharing a tenant are
        compared against one set of licensed users and one set of N-central workstations. Contract units are read as of the run's compare date, with the
        units in effect today shown when they differ. A company with only Microsoft contracts takes part in the Microsoft
        License Review and Group License Review alone. Writes the tenant's findings in one batch; a failure becomes an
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
    $AllCompanies = @()

    try {
        $Tenant = @(Get-Tenants -TenantFilter $CustomerId -IncludeErrors)[0]
        if (-not $Tenant) { throw "Tenant $CustomerId is no longer managed in CIPP." }
        $Scope = "$($Tenant.displayName)"

        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        $Companies = foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable -Filter "PartitionKey eq '$CustomerId'")) {
            if ($Link.enabled -eq $false) { continue }
            $SkuIds = @(foreach ($Sku in @(if ($Link.userSkuIds) { ConvertFrom-Json -InputObject $Link.userSkuIds })) { "$Sku".ToLowerInvariant() })
            $MicrosoftIds = @(if ($Link.microsoftContractIds) { ConvertFrom-Json -InputObject $Link.microsoftContractIds })
            $MicrosoftNames = @(if ($Link.microsoftContractNames) { ConvertFrom-Json -InputObject $Link.microsoftContractNames })
            [pscustomobject]@{
                CompanyId          = [long]$Link.RowKey
                CompanyName        = if ($Link.companyName) { "$($Link.companyName)" } else { "Company $($Link.RowKey)" }
                ContractId         = [long]$Link.contractId
                ContractName       = if ($Link.contractName) { "$($Link.contractName)" } else { "$($Link.contractId)" }
                MicrosoftContracts = @(for ($i = 0; $i -lt $MicrosoftIds.Count; $i++) { [pscustomobject]@{ Id = [long]$MicrosoftIds[$i]; Name = "$($MicrosoftNames[$i] ?? $MicrosoftIds[$i])" } })
                UserServiceIds     = @(foreach ($Id in @(if ($Link.userServiceIds) { ConvertFrom-Json -InputObject $Link.userServiceIds })) { [long]$Id })
                PcServiceIds       = @(foreach ($Id in @(if ($Link.pcServiceIds) { ConvertFrom-Json -InputObject $Link.pcServiceIds })) { [long]$Id })
                UserSkuIds         = if ($SkuIds.Count) { $SkuIds } else { @($DefaultSkuId) }
                GroupServices      = @(foreach ($Entry in @(if ($Link.groupServices) { ConvertFrom-Json -InputObject $Link.groupServices })) { [pscustomobject]@{ ServiceId = [long]$Entry.serviceId; ServiceName = "$($Entry.serviceName)"; Groups = @($Entry.groups) } })
                NcentralId         = "$($Link.ncentralCustomerId)".Trim()
                AdminAccounts      = @(if ($Link.adminAccounts) { ConvertFrom-Json -InputObject $Link.adminAccounts })
                SharedAccounts     = @(if ($Link.sharedAccounts) { ConvertFrom-Json -InputObject $Link.sharedAccounts })
            }
        }
        $AllCompanies = @($Companies | Sort-Object CompanyName)
        # Without a managed contract, a company's users and devices are not managed, so they are not reviewed.
        $Companies = @($AllCompanies.Where({ $_.ContractId }))
        if ($AllCompanies.Count -eq 0) {
            $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                        -CheckId 'TenantLinks' -Check 'Contract Review link' -Status Info -Detail 'This tenant has no enabled Autotask company links, so it was not reviewed.'))
        } elseif ($Companies.Count) {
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

                $SkuSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                foreach ($Company in $Companies) { foreach ($Sku in $Company.UserSkuIds) { [void]$SkuSet.Add($Sku) } }
                $Members = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                $GroupNames = [System.Collections.Generic.List[string]]::new()
                if ($null -ne $CacheAge) {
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

                # Admin and shared accounts. A user counts as billed when they are a cached member of a license group, or when
                # their license came from a group. The unit comparison above does not use any of this.
                $AccountCommon = @{
                    RunId = $RunId; Section = $UserSection; Scope = $Scope; TenantId = $CustomerId
                    CompanyId = if ($Companies.Count -eq 1) { "$($Companies[0].CompanyId)" } else { '' }
                }
                $UsersRow = @(Get-CIPPDbItem -Partition $Tenant.defaultDomainName -Type 'Users' -CountsOnly)[0]
                $UsersAge = if ($UsersRow.Timestamp) { [datetime]::UtcNow - ([datetimeoffset]$UsersRow.Timestamp).UtcDateTime }
                $UserRows = @(if ($null -ne $UsersAge) { foreach ($Row in @(Get-CIPPDbItem -Partition $Tenant.defaultDomainName -Type 'Users')) { if ($Row.RowKey -ne 'Users-Count' -and $Row.Data) { $Row } } })
                # A count row without users is a collection that failed: every listed account would look deleted.
                if ($UserRows.Count -eq 0 -or $UsersAge.TotalHours -gt 36) {
                    $Findings.Add((New-ContractReviewFinding @AccountCommon -Subject $CustomerId -CheckId 'UsersCache' -Check 'Reporting cache: users' -Status Error `
                                -Detail $(if ($UserRows.Count -eq 0) { 'The users for this tenant are not in the reporting cache, so user licenses and the admin and shared accounts were not checked.' } else { "The users for this tenant were last read $([int]$UsersAge.TotalHours) hours ago." }) `
                                -Action 'Refresh the reporting cache for this tenant, then run the review again.'))
                }
                if ($UserRows.Count) {
                    $Admins = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    $Shared = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    foreach ($Company in $Companies) {
                        foreach ($Upn in $Company.AdminAccounts) { if ("$Upn".Trim()) { [void]$Admins.Add("$Upn".Trim()) } }
                        foreach ($Upn in $Company.SharedAccounts) { if ("$Upn".Trim()) { [void]$Shared.Add("$Upn".Trim()) } }
                    }
                    $GroupLabel = if ($GroupNames.Count) { "the license group ($($GroupNames -join ', '))" } else { 'a license group' }
                    $Found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                    $UnknownUsers = [System.Collections.Generic.List[string]]::new()
                    $UserFields = [string[]]@('id', 'displayName', 'userPrincipalName', 'accountEnabled', 'assignedLicenses', 'licenseAssignmentStates')
                    foreach ($Row in $UserRows) {
                        $User = [CIPP.CippJson]::ConvertFromJson($Row.Data, $UserFields)
                        $Upn = "$($User.userPrincipalName)"
                        [void]$Found.Add($Upn)
                        $IsAdmin = $Admins.Contains($Upn)
                        $IsShared = $Shared.Contains($Upn)
                        $Direct = $false
                        $Billed = $Members.Contains("$($User.id)")
                        $HasState = $false
                        foreach ($State in $User.licenseAssignmentStates) {
                            if (-not $State.skuId -or -not $SkuSet.Contains([string]$State.skuId)) { continue }
                            $HasState = $true
                            if ($State.assignedByGroup) { $Billed = $true } elseif ($State.state -ne 'Error') { $Direct = $true }
                        }
                        # The license is there, or may be, but not how it was assigned: never assume it is direct.
                        $Unknown = $false
                        if (-not $HasState) {
                            foreach ($License in $User.assignedLicenses) { if ($License.skuId -and $SkuSet.Contains([string]$License.skuId)) { $Unknown = $true; break } }
                            if ($null -eq $User.licenseAssignmentStates -and $null -eq $User.assignedLicenses) { $Unknown = $true }
                        }
                        if ($Unknown) { $UnknownUsers.Add($Upn) }
                        if (-not ($Direct -or $IsAdmin -or $IsShared)) { continue }

                        $Common = $AccountCommon + @{
                            Subject = "$($User.id)"
                            Actual  = "$($User.displayName) ($Upn)"
                            Detail  = if ($User.accountEnabled -eq $false) { 'Sign-in is turned off for this account.' } else { '' }
                        }
                        if ($IsAdmin -and $IsShared) {
                            $Held = if ($Unknown -and -not $Billed) { 'How it gets its user license is not known.' } elseif ($Billed) { 'It is in the license group, so the client is billed for it.' } elseif ($Direct) { 'It holds a user license directly, so the client is not billed for it.' } else { 'It holds no user license.' }
                            $Common.Detail = "$Held $($Common.Detail)".Trim()
                            $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AccountInBothLists' -Check 'Listed as both an admin and a shared account' -Status Review `
                                        -Action 'Keep the account in one list on the Contract Review link: admin accounts are not billed, shared accounts are.'))
                            continue
                        }
                        if (-not $Billed -and -not $Direct) {
                            if (-not $Unknown) {
                                $Findings.Add((New-ContractReviewFinding @Common -CheckId 'ListedAccountNoLicense' -Check "$(if ($IsAdmin) { 'Admin' } else { 'Shared' }) account without a user license" -Status Review `
                                            -Action "Remove the account from the $(if ($IsAdmin) { 'admin' } else { 'shared' }) accounts on the Contract Review link, or check why it lost its license."))
                            }
                            continue
                        }
                        if ($IsAdmin) {
                            if ($Billed) {
                                $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AdminAccountBilled' -Check 'Admin account in the license group' -Status Review `
                                            -Action "The client is billed for this account. Take it out of $GroupLabel$(if (-not $Direct) { ' and license it directly' }), or remove it from the admin accounts on the Contract Review link."))
                            } else {
                                $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AdminAccountExpected' -Check 'Admin account with a direct user license (expected)' -Status OK))
                            }
                            continue
                        }
                        if ($IsShared -and $Billed) {
                            $Findings.Add((New-ContractReviewFinding @Common -CheckId 'SharedAccountBilled' -Check 'Shared account in the license group (billed intentionally)' -Status Info))
                        }
                        if (-not $Direct) { continue }
                        if ($Billed) {
                            $Findings.Add((New-ContractReviewFinding @Common -CheckId 'UserLicenseDirectAndGroup' -Check 'User license assigned directly and by the license group' -Status Review `
                                        -Action 'The account is already billed through the group. If the direct license is the same one, remove it.'))
                        } elseif ($IsShared) {
                            $Findings.Add((New-ContractReviewFinding @Common -CheckId 'UserLicenseDirect' -Check 'User license assigned directly' -Status Mismatch `
                                        -Action "This shared account is meant to be billed, but is not. Move it to $GroupLabel, or remove the license and take it off the shared accounts on the Contract Review link."))
                        } else {
                            $Findings.Add((New-ContractReviewFinding @Common -CheckId 'UserLicenseDirect' -Check 'User license assigned directly' -Status Mismatch `
                                        -Action "The client is not billed for this user. Move them to $GroupLabel, or remove the license. If this is an admin account, add it to the admin accounts on the Contract Review link."))
                        }
                    }

                    $Listed = [System.Collections.Generic.HashSet[string]]::new($Admins, [System.StringComparer]::OrdinalIgnoreCase)
                    $Listed.UnionWith($Shared)
                    foreach ($Upn in $Listed) {
                        if ($Found.Contains($Upn)) { continue }
                        $ListName = @(if ($Admins.Contains($Upn)) { 'admin' }; if ($Shared.Contains($Upn)) { 'shared' }) -join ' and '
                        $Findings.Add((New-ContractReviewFinding @AccountCommon -Subject $Upn -Actual $Upn -CheckId 'ListedAccountNotFound' -Check 'Listed account not found in the tenant' -Status Review `
                                    -Action "Correct or remove the account under $ListName accounts on the Contract Review link."))
                    }
                    if ($UnknownUsers.Count) {
                        $UnknownUsers.Sort([System.StringComparer]::OrdinalIgnoreCase)
                        $Findings.Add((New-ContractReviewFinding @AccountCommon -Subject $CustomerId -CheckId 'UserLicenseUnknown' -Check 'How user licenses are assigned' -Status Error `
                                    -Detail "The reporting cache does not show whether these accounts get their license directly or from a group: $($UnknownUsers -join ', ')." `
                                    -Action 'Refresh the reporting cache for this tenant, then run the review again.'))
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
            $LooseCis = [System.Collections.Generic.List[object]]::new()
            foreach ($Company in $Companies) {
                foreach ($Ci in @(Get-AutotaskConfigurationItems -CompanyId $Company.CompanyId -NoContract -CategoryIds $CategoryIds)) {
                    $LooseCis.Add($Ci)
                    $Spare = $null
                    $NcId = $null
                    foreach ($Udf in @($Ci.userDefinedFields)) {
                        if ($Udf.name -eq 'Spare') { $Spare = $Udf.value } elseif ($Udf.name -eq 'N-central Device ID') { $NcId = "$($Udf.value)".Trim() }
                    }
                    $SpareText = if ($null -eq $Spare -or "$Spare" -eq '') { 'empty' } elseif ("$Spare" -eq '1') { 'Yes' } else { 'No' }
                    $InNc = $null -ne $NcDeviceIds -and $NcId -and $NcDeviceIds.Contains($NcId)
                    $Evidence = if ($null -ne $NcDeviceIds) { "Spare=$SpareText; in N-central: $(if ($InNc) { 'yes' } else { 'no' })." } else { "Spare=$SpareText." }
                    $Common = @{
                        RunId = $RunId; Section = $DeviceSection; Scope = $Scope; TenantId = $CustomerId; CompanyId = "$($Company.CompanyId)"
                        Subject = "$($Ci.id)"; CheckId = 'DeviceNotOnContract'
                        Actual = "$($Ci.referenceTitle) (CI $($Ci.id)$(if ($Ci.serialNumber) { ", serial $($Ci.serialNumber)" }))"
                    }
                    if ($SpareText -eq 'Yes' -and $null -ne $NcDeviceIds -and $NcId -and -not $InNc) {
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

            # Device Review
            try {
                $DeviceReview = Get-ContractReviewDeviceFindings -RunId $RunId -Tenant $Tenant -Companies $Companies -ServiceCis @($ServiceCis) -LooseCis @($LooseCis) `
                    -ServiceNames $ServiceNames -CategoryIds $CategoryIds -NcDeviceIds $NcDeviceIds
                # One finding per cause: the ones about a CI that the Device Review already explains are dropped.
                [void]$Findings.RemoveAll({
                        param($Row)
                        ($Row.checkId -eq 'PcServiceInactiveCi' -and $DeviceReview.InactiveCiIds.Contains($Row.subject)) -or
                        ($Row.checkId -eq 'DeviceNotOnContract' -and $DeviceReview.LooseCiIds.Contains($Row.subject))
                    })
                foreach ($Finding in $DeviceReview.Findings) { $Findings.Add($Finding) }
            } catch {
                $ErrorMessage = Get-CippException -Exception $_
                Write-LogMessage -API 'ContractReview' -tenant $Scope -message "The Device Review failed for $($Scope): $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
                $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section 'Device Review' -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                            -CheckId 'DeviceReviewFailed' -Check 'Review failed' -Status Error -Detail "$($ErrorMessage.NormalizedError)" `
                            -Action 'Run the review again. If it fails again, check the logbook and the Autotask integration.'))
            }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'ContractReview' -tenant $Scope -message "Contract Review failed for $($Scope): $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $UserSection -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                    -CheckId 'TenantFailed' -Check 'Review failed' -Status Error -Detail "$($ErrorMessage.NormalizedError)" `
                    -Action 'Run the review again. If it fails again, check the logbook and the Autotask integration.'))
    }

    if ($AllCompanies.Count) {
        try {
            $MicrosoftFindings = @(Get-ContractReviewMicrosoftFindings -RunId $RunId -Tenant $Tenant -Companies $AllCompanies -CompareDate $CompareDate -Today $Today)
            if (-not $MicrosoftFindings.Count) {
                $MicrosoftFindings = @(New-ContractReviewFinding -RunId $RunId -Section 'Microsoft License Review' -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                        -CheckId 'MicrosoftLicenseNone' -Check 'No Microsoft licenses to compare' -Status OK)
            }
            foreach ($Finding in $MicrosoftFindings) { $Findings.Add($Finding) }
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-LogMessage -API 'ContractReview' -tenant $Scope -message "The Microsoft License Review failed for $($Scope): $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
            $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section 'Microsoft License Review' -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                        -CheckId 'MicrosoftReviewFailed' -Check 'Review failed' -Status Error -Detail "$($ErrorMessage.NormalizedError)" `
                        -Action 'Run the review again. If it fails again, check the logbook and the Autotask integration.'))
        }

        try {
            $CacheReported = $Findings.Where({ $_.checkId -eq 'GroupsCache' }, 'First').Count -gt 0
            foreach ($Finding in @(Get-ContractReviewGroupFindings -RunId $RunId -Tenant $Tenant -Companies $AllCompanies -CompareDate $CompareDate -Today $Today -CacheReported:$CacheReported)) { $Findings.Add($Finding) }
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-LogMessage -API 'ContractReview' -tenant $Scope -message "The Group License Review failed for $($Scope): $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
            $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section 'Group License Review' -Scope $Scope -TenantId $CustomerId -Subject $CustomerId `
                        -CheckId 'GroupReviewFailed' -Check 'Review failed' -Status Error -Detail "$($ErrorMessage.NormalizedError)" `
                        -Action 'Run the review again. If it fails again, check the logbook and the Autotask integration.'))
        }
    }

    $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
    Add-CIPPAzDataTableEntity @FindingTable -Entity @($Findings) -Force
    [pscustomobject]@{ CustomerId = $CustomerId; Findings = $Findings.Count }
}
