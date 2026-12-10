function Push-ContractReviewLicenses {
    <#
    .SYNOPSIS
        Contract Review License Review: unassigned licenses in every tenant, from the License Overview cache.
    .DESCRIPTION
        Free and trial SKUs (9999 or more available) are ignored. Licenses matching a licenseNotes pattern are noted as
        Info instead of flagged. A tenant whose cache is missing or older than 36 hours gets an Error finding.
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding()]
    param($Item)

    $RunId = [string]$Item.RunId
    $Section = 'License Review'
    $Notes = @(foreach ($Note in @($Item.LicenseNotes)) { if ($Note.match) { $Note } })
    $Findings = [System.Collections.Generic.List[hashtable]]::new()

    try {
        $Tenants = @(Get-Tenants | Sort-Object displayName)
        $ByTenant = Get-CIPPDbItem -TenantFilter 'allTenants' -Type 'LicenseOverview' -ByTenant
        $CachedAt = @{}
        foreach ($Row in @(Get-CIPPDbItem -TenantFilter 'allTenants' -Type 'LicenseOverview' -CountsOnly)) {
            if ($Row.Timestamp) { $CachedAt["$($Row.PartitionKey)"] = ([datetimeoffset]$Row.Timestamp).UtcDateTime }
        }
        $LicenseFields = [string[]]@('License', 'skuPartNumber', 'skuId', 'CountAvailable', 'CountUsed', 'TotalLicenses', 'TermInfo')

        foreach ($Tenant in $Tenants) {
            $Domain = "$($Tenant.defaultDomainName)"
            $Scope = "$($Tenant.displayName) ($Domain)"
            $TenantId = "$($Tenant.customerId)"
            $Rows = if ($ByTenant.Contains($Domain)) { $ByTenant[$Domain] }
            $Age = if ($CachedAt.ContainsKey($Domain)) { [datetime]::UtcNow - $CachedAt[$Domain] }
            if (-not $Rows -or $null -eq $Age -or $Age.TotalHours -gt 36) {
                $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $Section -Scope $Scope -TenantId $TenantId -Subject $TenantId `
                            -CheckId 'LicenseCache' -Check 'Reporting cache: licenses' -Status Error `
                            -Detail $(if (-not $Rows) { 'The licenses for this tenant are not in the reporting cache.' } elseif ($null -eq $Age) { 'The age of the license data for this tenant is not known.' } else { "The licenses for this tenant were last read $([int]$Age.TotalHours) hours ago." }) `
                            -Action 'Refresh the reporting cache for this tenant, then run the review again.'))
                if (-not $Rows) { continue }
            }

            $Flagged = 0
            foreach ($Row in $Rows) {
                if (-not $Row.Data) { continue }
                $License = [CIPP.CippJson]::ConvertFromJson($Row.Data, $LicenseFields)
                $Available = [int]$License.CountAvailable
                if ($Available -le 0 -or $Available -ge 9999) { continue }
                $Terms = @(foreach ($Term in @($License.TermInfo)) {
                        if ($null -eq $Term) { continue }
                        $Renews = if (-not $Term.NextLifecycle) { '?' }
                        elseif ($Term.NextLifecycle -is [datetime]) { $Term.NextLifecycle.ToUniversalTime().ToString('yyyy-MM-dd') }
                        else { [DateTimeOffset]::Parse("$($Term.NextLifecycle)", [cultureinfo]::InvariantCulture).UtcDateTime.ToString('yyyy-MM-dd') }
                        "$($Term.TotalLicenses) x $($Term.Term), renews $Renews"
                    }) -join '; '
                $Detail = "Total $($License.TotalLicenses), used $($License.CountUsed). Terms: $Terms"
                $Note = $null
                foreach ($Candidate in $Notes) {
                    if ("$($License.License)" -like $Candidate.match -or "$($License.skuPartNumber)" -like $Candidate.match) { $Note = $Candidate; break }
                }
                $Common = @{ RunId = $RunId; Section = $Section; Scope = $Scope; TenantId = $TenantId; Subject = "$($License.skuId)"; CheckId = 'LicenseUnassigned' }
                if ($Note) {
                    $Findings.Add((New-ContractReviewFinding @Common -Check "$($License.License): unassigned (noted)" -Status Info -Actual $Available -Detail "$($Note.note) $Detail"))
                    continue
                }
                $Flagged++
                $Findings.Add((New-ContractReviewFinding @Common -Check "$($License.License): unassigned" -Status Mismatch -Expected 0 -Actual $Available -Detail $Detail `
                            -Action "Reduce by $Available with your license distributor (lower the renewal quantity), then update the client's contract. Annual terms only reduce at renewal."))
            }
            if (-not $Flagged) {
                $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $Section -Scope $Scope -TenantId $TenantId -Subject 'none' `
                            -CheckId 'LicenseUnassigned' -Check 'No unassigned licenses' -Status OK))
            }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Contract Review license review failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $Findings.Add((New-ContractReviewFinding -RunId $RunId -Section $Section -Scope 'All tenants' -Subject 'all' `
                    -CheckId 'LicenseReviewFailed' -Check 'Review failed' -Status Error -Detail "$($ErrorMessage.NormalizedError)" `
                    -Action 'Run the review again. If it fails again, check the logbook.'))
    }

    $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
    Add-CIPPAzDataTableEntity @FindingTable -Entity @($Findings) -Force
    [pscustomobject]@{ Licenses = $true; Findings = $Findings.Count }
}
