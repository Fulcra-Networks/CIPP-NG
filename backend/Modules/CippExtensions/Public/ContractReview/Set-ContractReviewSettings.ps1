function Set-ContractReviewSettings {
    <#
    .SYNOPSIS
        Changes the Contract Review settings stored with the integration settings.
    .DESCRIPTION
        Replaces only the settings given, and adds one license note when asked. Everything else in the stored
        configuration is kept. Throws an ArgumentException when a given license note's
        pattern cannot be read, or the one to add is already there.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        # Settings to replace, by name.
        [System.Collections.IDictionary]$Settings = @{},
        # A license note (match and note) to add to the ones already stored.
        $AddLicenseNote
    )

    # An unreadable pattern would fail the whole License Review.
    foreach ($Note in @($Settings['licenseNotes']; $AddLicenseNote)) {
        if ($null -eq $Note) { continue }
        try { $null = '' -like $Note.match } catch {
            throw [System.ArgumentException]::new("'$($Note.match)' is not a valid pattern. Put a backtick before a [ that is part of the license name.")
        }
    }

    $Table = Get-CIPPTable -TableName Extensionsconfig
    $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
    $Config = if ($ConfigRow.config) { $ConfigRow.config | ConvertFrom-Json -Depth 10 } else { [pscustomobject]@{} }
    $Block = [ordered]@{}
    foreach ($Property in @(if ($Config.ContractReview) { $Config.ContractReview.PSObject.Properties })) { $Block[$Property.Name] = $Property.Value }
    foreach ($Name in $Settings.Keys) { $Block[$Name] = $Settings[$Name] }
    if ($AddLicenseNote) {
        $Notes = @(foreach ($Note in @($Block['licenseNotes'])) { if ($null -ne $Note) { $Note } })
        foreach ($Note in $Notes) {
            if ([string]::Equals("$($Note.match)".Trim(), "$($AddLicenseNote.match)", [System.StringComparison]::OrdinalIgnoreCase)) {
                throw [System.ArgumentException]::new("'$($Note.match)' is already ignored, with the reason: $($Note.note)")
            }
        }
        $Block['licenseNotes'] = @($Notes; $AddLicenseNote)
    }
    $Config | Add-Member -NotePropertyName ContractReview -NotePropertyValue ([pscustomobject]$Block) -Force
    Add-CIPPAzDataTableEntity @Table -Force -Entity @{
        PartitionKey = 'CippExtensions'
        RowKey       = 'Config'
        config       = [string]($Config | ConvertTo-Json -Depth 10 -Compress)
    }
}
