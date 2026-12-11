function Get-ContractReviewCoverage {
    <#
    .SYNOPSIS
        Summarizes what one Contract Review run checked, from its findings.
    .DESCRIPTION
        Read from the findings, so it also works for runs from before this existed. Test-ContractReviewChecked
        answers questions about it.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [object[]]$Findings = @()
    )

    $New = { , [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) }
    # Found: the key of every finding. Checks: 'tenant|check id'. Sections: 'tenant|section'. Managed: tenants whose managed contract was reviewed.
    $Coverage = @{ Found = & $New; Checks = & $New; Sections = & $New; Managed = & $New; LicensesFailed = $false; NcentralCompared = & $New; MicrosoftCompared = & $New }
    $ManagedSections = 'User Service Review', 'PC Service Review', 'Devices not on contract', 'Device Review'
    foreach ($Finding in $Findings) {
        if ($null -eq $Finding) { continue }
        $Tenant = "$($Finding.tenantId)"
        [void]$Coverage.Found.Add("$($Finding.RowKey)")
        [void]$Coverage.Checks.Add("$Tenant|$($Finding.checkId)")
        [void]$Coverage.Sections.Add("$Tenant|$($Finding.section)")
        if ($Finding.checkId -eq 'LicenseReviewFailed') { $Coverage.LicensesFailed = $true }
        if ($ManagedSections -contains $Finding.section -and $Finding.checkId -notin 'TenantLinks', 'TenantFailed') { [void]$Coverage.Managed.Add($Tenant) }
        if ($Finding.checkId -eq 'NcentralWorkstations' -and $Finding.status -notin 'Info', 'Error') { [void]$Coverage.NcentralCompared.Add($Tenant) }
        if ($Finding.section -eq 'Microsoft License Review' -and $Finding.checkId -notin 'MicrosoftLicenseCache', 'MicrosoftLicenseNoContract', 'MicrosoftReviewFailed') { [void]$Coverage.MicrosoftCompared.Add($Tenant) }
    }
    $Coverage
}
