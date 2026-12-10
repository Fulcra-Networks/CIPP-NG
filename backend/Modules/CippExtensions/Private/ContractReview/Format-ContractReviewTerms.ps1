function Format-ContractReviewTerms {
    <#
    .SYNOPSIS
        Describes a cached license's subscription terms, such as '30 x Yearly, renews 2030-06-01'.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        $TermInfo,
        # Also name the state of a term that is not active.
        [switch]$ShowStatus
    )

    @(foreach ($Term in @($TermInfo)) {
            if ($null -eq $Term) { continue }
            $Renews = if (-not $Term.NextLifecycle) { '?' }
            elseif ($Term.NextLifecycle -is [datetime]) { $Term.NextLifecycle.ToUniversalTime().ToString('yyyy-MM-dd') }
            else { [DateTimeOffset]::Parse("$($Term.NextLifecycle)", [cultureinfo]::InvariantCulture).UtcDateTime.ToString('yyyy-MM-dd') }
            "$($Term.TotalLicenses) x $($Term.Term), $(if ($ShowStatus -and $Term.Status -and $Term.Status -ne 'Enabled') { "$($Term.Status.ToLowerInvariant()), next change $Renews" } else { "renews $Renews" })"
        }) -join '; '
}
