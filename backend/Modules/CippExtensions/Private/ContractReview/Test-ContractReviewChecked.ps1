function Test-ContractReviewChecked {
    <#
    .SYNOPSIS
        Whether a Contract Review run would have reported this finding if it were there.
    .DESCRIPTION
        False when the tenant or section was not in the run, or the check could not be made. Unclear cases are false:
        a finding is never called resolved or new only because one of the two runs did not look.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        # From Get-ContractReviewCoverage.
        [Parameter(Mandatory = $true)][hashtable]$Coverage,
        [Parameter(Mandatory = $true)]$Finding
    )

    $Tenant = "$($Finding.tenantId)"
    $CheckId = "$($Finding.checkId)"
    $Has = { param($Id) $Coverage.Checks.Contains("$Tenant|$Id") }

    # Reported in every run, whatever the result: without it, it was not checked.
    if ($CheckId -in 'UserServiceUnits', 'PcServiceUnits', 'NcentralWorkstations', 'GroupServiceUnits') { return $Coverage.Found.Contains("$($Finding.RowKey)") }

    switch ("$($Finding.section)") {
        'License Review' {
            if ($Coverage.LicensesFailed) { return $false }
            if (-not $Tenant) { return $Coverage.Sections.Count -gt 0 }
            return (& $Has 'LicenseUnassigned')
        }
        'Microsoft License Review' {
            return $Coverage.MicrosoftCompared.Contains($Tenant) -and -not (& $Has 'MicrosoftReviewFailed')
        }
        'Group License Review' {
            return $Coverage.Sections.Contains("$Tenant|Group License Review") -and -not (& $Has 'GroupReviewFailed')
        }
        { $_ -in 'User Service Review', 'PC Service Review', 'Devices not on contract', 'Device Review' } {
            if (-not $Coverage.Managed.Contains($Tenant) -or (& $Has 'TenantFailed')) { return $false }
            if ($_ -eq 'Device Review' -or $CheckId -in 'PcServiceInactiveCi', 'DeviceNotOnContract') {
                # The Device Review also decides which of those two are listed.
                if ((& $Has 'DeviceReviewFailed') -or (& $Has 'AutopilotRead')) { return $false }
            }
            if ($_ -eq 'Device Review') {
                if (-not $Coverage.Sections.Contains("$Tenant|Device Review")) { return $false }
                # One finding stands in for all of these.
                if ($CheckId -eq 'ManagedPcNotInAutopilot' -and (& $Has 'AutopilotEmpty')) { return $false }
            }
            $Accounts = 'AccountInBothLists', 'ListedAccountNoLicense', 'ListedAccountNotFound', 'AdminAccountBilled', 'SharedAccountBilled', 'UserLicenseDirectAndGroup', 'UserLicenseDirect'
            if ($CheckId -in $Accounts -and ((& $Has 'UsersCache') -or (& $Has 'GroupsCache') -or (& $Has 'UserLicenseUnknown'))) { return $false }
            if ($CheckId -eq 'UserLicenseUnknown' -and (& $Has 'UsersCache')) { return $false }
            if ($CheckId -eq 'UserServiceDynamicGroup' -and (& $Has 'GroupsCache')) { return $false }
            return $true
        }
    }
    $false
}
