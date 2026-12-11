function Compare-ContractReviewFindings {
    <#
    .SYNOPSIS
        Compares the findings of a Contract Review run with those of an earlier one.
    .DESCRIPTION
        Returns every current finding, plus the earlier open findings that are no longer there (Gone), each with its
        Change: New, Still open, Resolved, Not checked before, Not checked now, or empty for a finding that is not
        open in either run. Mismatch, Review and Error are open. Findings are matched on their key.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [object[]]$Current = @(),
        [object[]]$Previous = @()
    )

    $Open = 'Mismatch', 'Review', 'Error'
    $CurrentCoverage = Get-ContractReviewCoverage -Findings $Current
    $PreviousCoverage = Get-ContractReviewCoverage -Findings $Previous
    $Earlier = @{}
    foreach ($Finding in $Previous) { if ($null -ne $Finding) { $Earlier["$($Finding.RowKey)"] = $Finding } }
    # "Spare with a stale N-central ID" can only be found when N-central was read.
    $NeedsNcentral = { param($Finding, $Coverage) $Finding.checkId -eq 'DeviceNotOnContract' -and "$($Finding.check)".EndsWith('stale N-central ID') -and -not $Coverage.NcentralCompared.Contains("$($Finding.tenantId)") }

    foreach ($Finding in $Current) {
        if ($null -eq $Finding) { continue }
        $Old = $Earlier["$($Finding.RowKey)"]
        $IsOpen = $Finding.status -in $Open
        $WasOpen = $Old -and $Old.status -in $Open
        # N-central turned off is Info, not a result.
        $NotCompared = { param($Row) $Row.status -eq 'Error' -or ($Row.checkId -eq 'NcentralWorkstations' -and $Row.status -eq 'Info') }
        $Change = if ($IsOpen -and $Finding.status -ne 'Error') {
            if (-not $Old) {
                if (Test-ContractReviewChecked -Coverage $PreviousCoverage -Finding $Finding) { 'New' } else { 'Not checked before' }
            } elseif ((& $NotCompared $Old) -or (-not $WasOpen -and (& $NeedsNcentral $Finding $PreviousCoverage))) { 'Not checked before' }
            elseif ($WasOpen) { 'Still open' } else { 'New' }
        } elseif ($IsOpen) {
            if (-not $WasOpen) { 'New' } elseif ($Old.status -eq 'Error') { 'Still open' } else { 'Not checked now' }
        } elseif ($WasOpen) {
            if ((& $NotCompared $Finding) -or (& $NeedsNcentral $Old $CurrentCoverage)) { 'Not checked now' } else { 'Resolved' }
        } else { '' }
        [pscustomobject]@{ Finding = $Finding; Previous = $Old; Change = $Change; Gone = $false }
    }

    foreach ($Finding in $Previous) {
        if ($null -eq $Finding -or $Finding.status -notin $Open -or $CurrentCoverage.Found.Contains("$($Finding.RowKey)")) { continue }
        $Change = if (Test-ContractReviewChecked -Coverage $CurrentCoverage -Finding $Finding) { 'Resolved' } else { 'Not checked now' }
        [pscustomobject]@{ Finding = $Finding; Previous = $Finding; Change = $Change; Gone = $true }
    }
}
