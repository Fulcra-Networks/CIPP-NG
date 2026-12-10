function Get-AutotaskConfigurationItemCategories {
    <#
    .SYNOPSIS
        Returns the active Autotask configuration item categories, as id and name.
    .DESCRIPTION
        Used for the category picker in the Contract Review settings. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param ()

    Get-AutotaskToken
    $Query = @{ filter = @(@{ op = 'eq'; field = 'isActive'; value = $true }) } | ConvertTo-Json -Depth 5 -Compress
    foreach ($Category in @(Get-AutotaskAPIResource -Resource ConfigurationItemCategories -SearchQuery $Query -ErrorAction Stop)) {
        if ($null -ne $Category) { [pscustomobject]@{ id = $Category.id; name = $Category.name } }
    }
}
