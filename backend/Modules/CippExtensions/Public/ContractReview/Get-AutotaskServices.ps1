function Get-AutotaskServices {
    <#
    .SYNOPSIS
        Returns Autotask services: the ones with the given ids, or every active service.
    .DESCRIPTION
        Used for service names in Contract Review and for the service picker. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [long[]]$Ids
    )

    Get-AutotaskToken
    $Filter = if ($Ids) {
        @(@{ op = 'in'; field = 'id'; value = @($Ids) })
    } else {
        @(@{ op = 'eq'; field = 'isActive'; value = $true })
    }
    $Query = @{ filter = $Filter } | ConvertTo-Json -Depth 5 -Compress
    @(Get-AutotaskAPIResource -Resource Services -SearchQuery $Query -ErrorAction Stop).Where({ $null -ne $_ })
}
