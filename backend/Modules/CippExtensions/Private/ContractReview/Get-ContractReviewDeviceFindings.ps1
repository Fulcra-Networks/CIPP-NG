function Get-ContractReviewDeviceFindings {
    <#
    .SYNOPSIS
        Contract Review Device Review for one tenant: Autopilot devices against Autotask configuration items, by serial number.
    .DESCRIPTION
        Autopilot is read live. When it cannot be read, the tenant gets an Error finding and nothing is compared with
        it; duplicate serials in Autotask are still checked. Intune and N-central are evidence only. Returns the findings and the
        ids of the configuration items they already explain, so the caller can drop its own findings about those:
        InactiveCiIds (inactive on a PC service) and LooseCiIds (active, not on contract).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)]$Tenant,
        # The tenant's companies with a managed contract.
        [Parameter(Mandatory = $true)][object[]]$Companies,
        # Configuration items on the PC services, active or not.
        [object[]]$ServiceCis = @(),
        # Active configuration items the caller reported as not on contract.
        [object[]]$LooseCis = @(),
        # Service names by id.
        [hashtable]$ServiceNames = @{},
        # Configuration item categories of workstations; empty for every category.
        [long[]]$CategoryIds = @(),
        # Ids of the N-central workstations, or $null when N-central was not read.
        $NcDeviceIds
    )

    $TenantId = "$($Tenant.customerId)"
    $Base = @{ RunId = $RunId; Section = 'Device Review'; Scope = "$($Tenant.displayName)"; TenantId = $TenantId }
    $Findings = [System.Collections.Generic.List[hashtable]]::new()
    $InactiveCiIds = [System.Collections.Generic.HashSet[string]]::new()
    $LooseCiIds = [System.Collections.Generic.HashSet[string]]::new()

    # Autopilot devices by serial number, or $null when they could not be read.
    $Autopilot = $null
    try {
        $Read = @{}
        foreach ($Device in @(New-GraphGetRequest -uri 'https://graph.microsoft.com/beta/deviceManagement/windowsAutopilotDeviceIdentities?$top=999' -tenantid $Tenant.defaultDomainName)) {
            if ($null -eq $Device) { continue }
            if (-not $Device.id) { throw 'Microsoft Graph returned something other than a list of devices.' }
            $Serial = Get-ContractReviewSerial $Device.serialNumber
            if ($Serial) { $Read[$Serial] = $Device }
        }
        $Autopilot = $Read
    } catch {
        $ReadError = Get-CippException -Exception $_
        $Findings.Add((New-ContractReviewFinding @Base -Subject $TenantId -CheckId 'AutopilotRead' -Check 'Autopilot devices' -Status Error `
                    -Detail "The Autopilot devices could not be read, so they were not compared with Autotask: $($ReadError.NormalizedError)" `
                    -Action 'Check that the tenant has Intune and that CIPP can read its Autopilot devices, then run the review again.'))
    }

    # Evidence only, so a missing cache is not reported.
    $Intune = @{}
    $IntuneAsOf = $null
    try {
        $CacheRow = @(Get-CIPPDbItem -Partition $Tenant.defaultDomainName -Type 'ManagedDevices' -CountsOnly)[0]
        if ($CacheRow.Timestamp) {
            foreach ($Row in @(Get-CIPPDbItem -Partition $Tenant.defaultDomainName -Type 'ManagedDevices')) {
                if ($Row.RowKey -eq 'ManagedDevices-Count' -or -not $Row.Data) { continue }
                $Device = [CIPP.CippJson]::ConvertFromJson($Row.Data, [string[]]@('deviceName', 'serialNumber', 'lastSyncDateTime'))
                $Serial = Get-ContractReviewSerial $Device.serialNumber
                if ($Serial -and (-not $Intune.ContainsKey($Serial) -or "$($Device.lastSyncDateTime)" -gt "$($Intune[$Serial].Sync)")) {
                    $Sync = if ($Device.lastSyncDateTime -is [datetime]) { $Device.lastSyncDateTime.ToString('yyyy-MM-dd') } else { "$($Device.lastSyncDateTime)".Split('T')[0] }
                    $Intune[$Serial] = [pscustomobject]@{ Name = "$($Device.deviceName)"; Sync = $Sync }
                }
            }
            $IntuneAsOf = ([datetimeoffset]$CacheRow.Timestamp).UtcDateTime.ToString('yyyy-MM-dd')
        }
    } catch { $IntuneAsOf = $null }

    # Every configuration item with a usable serial number: of this tenant's companies, then of any other company.
    $CompanyNames = @{}
    foreach ($Company in $Companies) { $CompanyNames["$($Company.CompanyId)"] = $Company.CompanyName }
    $OwnCompanies = [System.Collections.Generic.HashSet[string]]::new([string[]]@($CompanyNames.Keys))
    $BySerial = @{}
    $CiSerials = @{}
    $AddCi = {
        param($Ci)
        $Serial = Get-ContractReviewSerial $Ci.serialNumber
        if (-not $Serial -or $CiSerials.ContainsKey("$($Ci.id)")) { return }
        $CiSerials["$($Ci.id)"] = $Serial
        if (-not $BySerial.ContainsKey($Serial)) { $BySerial[$Serial] = [System.Collections.Generic.List[object]]::new() }
        $BySerial[$Serial].Add($Ci)
    }
    foreach ($Company in $Companies) {
        foreach ($Ci in @(Get-AutotaskConfigurationItems -CompanyId $Company.CompanyId -HasSerial)) { if ($Ci) { & $AddCi $Ci } }
    }
    $Serials = [System.Collections.Generic.HashSet[string]]::new([string[]]@($BySerial.Keys))
    if ($Autopilot) { foreach ($Serial in $Autopilot.Keys) { [void]$Serials.Add($Serial) } }
    $OtherCompanies = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($Ci in @(Get-AutotaskConfigurationItemsBySerial -Serials @($Serials))) {
        if (-not $Ci -or $OwnCompanies.Contains("$($Ci.companyID)")) { continue }
        & $AddCi $Ci
        [void]$OtherCompanies.Add("$($Ci.companyID)")
    }
    $LinkedCompanies = [System.Collections.Generic.HashSet[string]]::new($OwnCompanies)
    if ($OtherCompanies.Count) {
        $Names = Get-AutotaskCompanyNames -Ids ([long[]]@($OtherCompanies))
        foreach ($Id in $OtherCompanies) { $CompanyNames[$Id] = if ($Names[$Id]) { $Names[$Id] } else { "Company $Id" } }
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable -Property PartitionKey, RowKey, enabled, contractId)) {
            if ($Link.enabled -ne $false -and [long]$Link.contractId) { [void]$LinkedCompanies.Add("$($Link.RowKey)") }
        }
    }

    $ServiceById = @{}
    foreach ($Ci in $ServiceCis) { if ($Ci) { $ServiceById["$($Ci.id)"] = $ServiceNames["$($Ci.serviceID)"] ?? "Service $($Ci.serviceID)" } }
    $LooseIds = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($Ci in $LooseCis) { if ($Ci) { [void]$LooseIds.Add("$($Ci.id)") } }

    $GetUdf = { param($Ci, $Name) foreach ($Udf in @($Ci.userDefinedFields)) { if ($Udf.name -eq $Name) { return "$($Udf.value)".Trim() } } }
    $CompanyOf = { param($Ci) if ($CompanyNames["$($Ci.companyID)"]) { $CompanyNames["$($Ci.companyID)"] } else { "Company $($Ci.companyID)" } }
    $Describe = {
        param($Ci)
        $Place = if ($ServiceById["$($Ci.id)"]) { "on $($ServiceById["$($Ci.id)"])" } elseif ($Ci.contractServiceID) { if ($OwnCompanies.Contains("$($Ci.companyID)")) { 'on another contract service' } else { 'on contract' } } else { 'not on contract' }
        "$($Ci.referenceTitle) (CI $($Ci.id), $(& $CompanyOf $Ci), $(if ($Ci.isActive) { 'active' } else { 'inactive' }), $Place)"
    }
    $Evidence = {
        param($Serial, $Ci)
        $Parts = @(
            if ($Autopilot -and $Autopilot[$Serial].model) { "Model: $($Autopilot[$Serial].model)." }
            if ($IntuneAsOf) {
                if ($Intune[$Serial]) { "In Intune as $($Intune[$Serial].Name), last synced $($Intune[$Serial].Sync)." } else { "Not in Intune as of $IntuneAsOf." }
            }
            if ($Ci -and $null -ne $NcDeviceIds) {
                $NcId = & $GetUdf $Ci 'N-central Device ID'
                "In N-central: $(if ($NcId -and $NcDeviceIds.Contains($NcId)) { 'yes' } else { 'no' })."
            }
        )
        $Parts -join ' '
    }

    # Duplicate serials: at least two items, at least one of them active. Only for workstations, because other items can
    # share a serial number on purpose.
    $DuplicateSerials = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($Serial in @($BySerial.Keys)) {
        $Cis = @($BySerial[$Serial] | Sort-Object @{ Expression = { -not $_.isActive } }, @{ Expression = { [long]$_.id } })
        $Active = @($Cis.Where({ $_.isActive }))
        $Own = @($Cis.Where({ $OwnCompanies.Contains("$($_.companyID)") }))
        if ($Cis.Count -lt 2 -or -not $Active.Count -or -not $Own.Count) { continue }
        $Device = $Cis.Where({ -not $CategoryIds.Count -or $CategoryIds -contains $_.configurationItemCategoryID -or $ServiceById.ContainsKey("$($_.id)") }).Count -gt 0
        if (-not $Device -and -not ($Autopilot -and $Autopilot.ContainsKey($Serial))) { continue }
        [void]$DuplicateSerials.Add($Serial)

        # Companies of several linked tenants: the one with the lowest id reports it, so it is reported once.
        $Reporter = @($Cis.Where({ $LinkedCompanies.Contains("$($_.companyID)") }) | Sort-Object { [long]$_.companyID })[0]
        if (-not $OwnCompanies.Contains("$($Reporter.companyID)")) { continue }

        $OnService = @($Cis.Where({ $ServiceById.ContainsKey("$($_.id)") }))
        $InactiveOnService = @($OnService.Where({ -not $_.isActive }))
        $CompanyCount = @($Cis | ForEach-Object { "$($_.companyID)" } | Select-Object -Unique).Count
        foreach ($Ci in $InactiveOnService) { [void]$InactiveCiIds.Add("$($Ci.id)") }
        # Being off the contract is explained only by a duplicate that is on it.
        if ($OnService.Count) { foreach ($Ci in $Active) { if (-not $ServiceById.ContainsKey("$($Ci.id)")) { [void]$LooseCiIds.Add("$($Ci.id)") } } }

        $Moved = $InactiveOnService.Count -and -not $OnService.Where({ $_.isActive }).Count
        $Kind = if ($Active.Count -eq 1) { if ($Moved) { 'the contract is on the inactive CI' } else { 'active and inactive' } } else { "$($Active.Count) active" }
        $Action = if ($Moved -and $Active.Count -eq 1 -and -not $Active[0].contractServiceID) {
            "Move the contract service and contact from CI $($InactiveOnService[0].id) to CI $($Active[0].id), the active one, then take the serial number off the inactive CI."
        } elseif ($Active.Count -gt 1) {
            'Keep one CI: move the contract service and contact to the one your RMM tool updates, then deactivate the others and take the serial number off them.'
        } elseif ($InactiveOnService.Count) {
            "Check that CI $($Active[0].id) is the right one, then take the contract service and the serial number off the inactive CI."
        } else {
            "Check that CI $($Active[0].id) is the right one, then take the serial number off the inactive CI."
        }
        $Text = @(
            ($(foreach ($Ci in $Cis) { & $Describe $Ci }) -join '; ') + '.'
            if ($Moved) { 'This is a typical duplicate from an RMM import.' }
            & $Evidence $Serial
        ) -join ' '
        $Findings.Add((New-ContractReviewFinding @Base -CompanyId "$($Own[0].companyID)" -Subject $Serial -CheckId 'DuplicateSerial' `
                    -Check "Duplicate serial$(if ($CompanyCount -gt 1) { ' in two or more companies' }): $Kind" -Status $(if ($Active.Count -gt 1) { 'Mismatch' } else { 'Review' }) `
                    -Expected 1 -Actual "$($Cis.Count) CIs with serial $Serial" -Detail $Text.Trim() -Action $Action))
    }

    # Active items on the PC services, by serial number; the ones without a serial number cannot be matched.
    $PcCis = @{}
    $NoSerial = [System.Collections.Generic.List[object]]::new()
    foreach ($Ci in $ServiceCis) {
        if (-not $Ci -or -not $Ci.isActive) { continue }
        $Serial = Get-ContractReviewSerial $Ci.serialNumber
        if (-not $Serial) { $NoSerial.Add($Ci) } elseif (-not $PcCis.ContainsKey($Serial)) { $PcCis[$Serial] = $Ci }
    }

    # Items already named as the likely match of an Autopilot device that has none.
    $Explained = [System.Collections.Generic.HashSet[string]]::new()
    if ($null -ne $Autopilot) {
        $NotMatched = @{}
        foreach ($Ci in @($NoSerial; foreach ($Serial in $PcCis.Keys) { if (-not $Autopilot.ContainsKey($Serial)) { $PcCis[$Serial] } })) {
            $Title = "$($Ci.referenceTitle)".Trim().ToUpperInvariant()
            if (-not $Title) { continue }
            if (-not $NotMatched.ContainsKey($Title)) { $NotMatched[$Title] = [System.Collections.Generic.List[object]]::new() }
            $NotMatched[$Title].Add($Ci)
        }

        foreach ($Serial in $Autopilot.Keys) {
            if ($DuplicateSerials.Contains($Serial)) { continue }
            $Cis = @(if ($BySerial.ContainsKey($Serial)) { $BySerial[$Serial] })
            $Own = @($Cis.Where({ $OwnCompanies.Contains("$($_.companyID)") }))
            $Common = $Base + @{ Subject = $Serial; CompanyId = if ($Own.Count) { "$($Own[0].companyID)" } elseif ($Companies.Count -eq 1) { "$($Companies[0].CompanyId)" } else { '' } }

            if (-not $Own.Count) {
                $Name = if ($Intune[$Serial]) { $Intune[$Serial].Name } else { "$($Autopilot[$Serial].displayName)" }
                $Likely = if ($Name) { $NotMatched[$Name.Trim().ToUpperInvariant()] }
                $Common.Actual = "$(if ($Name) { "$Name, " })serial $Serial"
                if ($Cis.Count) {
                    $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AutopilotNoCi' -Check 'Autopilot device under another company in Autotask' -Status Mismatch `
                                -Detail "$(@(foreach ($Ci in $Cis) { & $Describe $Ci }) -join '; '). $(& $Evidence $Serial)".Trim() `
                                -Action "If this client uses the PC, move the CI to their company. Otherwise remove the device from this tenant's Autopilot."))
                } elseif ($Likely -and $Likely.Count -eq 1) {
                    [void]$Explained.Add("$($Likely[0].id)")
                    $CiSerial = Get-ContractReviewSerial $Likely[0].serialNumber
                    $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AutopilotNoCi' -Check 'Autopilot device without a configuration item' -Status Mismatch `
                                -Detail "CI $($Likely[0].id) on the contract has the same name, but $(if ($CiSerial) { "serial $CiSerial, which is not in Autopilot" } else { 'no serial number' }). $(& $Evidence $Serial $Likely[0])".Trim() `
                                -Action "If CI $($Likely[0].id) is this PC, correct its serial number. Otherwise add a CI for this PC."))
                } else {
                    $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AutopilotNoCi' -Check 'Autopilot device without a configuration item' -Status Mismatch -Detail (& $Evidence $Serial) `
                                -Action 'If the PC is in use or a spare, add a CI with this serial number. If it is retired, remove it from Autopilot.'))
                }
                continue
            }

            $Active = @($Own.Where({ $_.isActive }))
            if (-not $Active.Count) {
                $OnService = @($Own.Where({ $ServiceById.ContainsKey("$($_.id)") }))
                foreach ($Ci in $OnService) { [void]$InactiveCiIds.Add("$($Ci.id)") }
                $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AutopilotInactiveCi' -Check "Autopilot device with an inactive configuration item$(if ($OnService.Count) { ' on contract' })" -Status Review `
                            -Actual "$($Own[0].referenceTitle), serial $Serial" -Detail "$(@(foreach ($Ci in $Own) { & $Describe $Ci }) -join '; '). $(& $Evidence $Serial $Own[0])".Trim() `
                            -Action "If the PC is in use or a spare, make the CI active. If it is retired, remove it from Autopilot$(if ($OnService.Count) { ' and take the contract service off the CI' })."))
                continue
            }

            $Ci = $Active[0]
            if ($ServiceById.ContainsKey("$($Ci.id)") -or $LooseIds.Contains("$($Ci.id)")) { continue }
            # Autotask returns 1 for Yes.
            if (-not $Ci.contractServiceID -and (& $GetUdf $Ci 'Spare') -eq '1') { continue }
            $Findings.Add((New-ContractReviewFinding @Common -CheckId 'AutopilotNotOnPcService' -Check 'Autopilot device not on a PC service' -Status Review `
                        -Actual "$($Ci.referenceTitle), serial $Serial" -Detail "$(& $Describe $Ci). $(& $Evidence $Serial $Ci)".Trim() `
                        -Action "$(if ($Ci.contractServiceID) { "Move the CI to the PC service, or add its service to the PC services on the tenant's Contract Review link." } else { "If the PC is assigned to a person, add it to the contract. If it is a spare, set Spare. Check the CI's category too." })"))
        }

        $Missing = @(foreach ($Serial in $PcCis.Keys) { if (-not $Autopilot.ContainsKey($Serial)) { $Serial } })
        if ($Missing.Count -and -not $Autopilot.Count) {
            # One cause, so one finding instead of one for every PC.
            $Findings.Add((New-ContractReviewFinding @Base -Subject $TenantId -CheckId 'AutopilotEmpty' -Check 'No Autopilot devices' -Status Review -Expected $Missing.Count -Actual 0 `
                        -Detail "The tenant has no Autopilot devices, but $($Missing.Count) active CIs on PC services." -Action 'Register the managed PCs in Autopilot, or check that this is the right tenant for the company.'))
        } else {
            foreach ($Serial in $Missing) {
                $Ci = $PcCis[$Serial]
                if ($Explained.Contains("$($Ci.id)")) { continue }
                $Findings.Add((New-ContractReviewFinding @Base -CompanyId "$($Ci.companyID)" -Subject $Serial -CheckId 'ManagedPcNotInAutopilot' -Check 'Managed PC not in Autopilot' -Status Mismatch `
                            -Actual "$($Ci.referenceTitle) (CI $($Ci.id), serial $Serial)" -Detail (& $Evidence $Serial $Ci) `
                            -Action 'Check the serial number on the CI. If it is right, register the PC in Autopilot, or take it off the contract if the client no longer uses it.'))
            }
        }
    }

    foreach ($Ci in $NoSerial) {
        if ($Explained.Contains("$($Ci.id)")) { continue }
        $Findings.Add((New-ContractReviewFinding @Base -CompanyId "$($Ci.companyID)" -Subject "$($Ci.id)" -CheckId 'ManagedPcNoSerial' -Check 'Managed PC without a serial number' -Status Review `
                    -Actual "$($Ci.referenceTitle) (CI $($Ci.id))" -Action 'Enter the serial number on the CI. Without it the PC cannot be matched to Autopilot.'))
    }

    if (-not $Findings.Count) {
        $Findings.Add((New-ContractReviewFinding @Base -Subject $TenantId -CheckId 'DevicesMatch' -Check 'Autopilot devices match Autotask' -Status OK -Actual $Autopilot.Count))
    }
    [pscustomobject]@{ Findings = @($Findings); InactiveCiIds = $InactiveCiIds; LooseCiIds = $LooseCiIds }
}
