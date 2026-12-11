function Get-AutotaskConfigurationItems {
    <#
    .SYNOPSIS
        Returns a company's Autotask configuration items, with their user-defined fields.
    .DESCRIPTION
        With -ServiceIds, the items on those contract services. With -NoContract, the active items that are not on
        any contract service. -HasSerial leaves out the ones without a serial number. -CategoryIds limits
        either to those configuration item categories. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][long]$CompanyId,
        [long[]]$ServiceIds,
        [switch]$NoContract,
        [switch]$HasSerial,
        [long[]]$CategoryIds
    )

    Get-AutotaskToken
    $Filter = @(
        @{ op = 'eq'; field = 'companyID'; value = $CompanyId }
        if ($ServiceIds) { @{ op = 'in'; field = 'serviceID'; value = @($ServiceIds) } }
        if ($NoContract) {
            @{ op = 'notExist'; field = 'contractServiceID' }
            @{ op = 'eq'; field = 'isActive'; value = $true }
        }
        if ($HasSerial) { @{ op = 'exist'; field = 'serialNumber' } }
        if ($CategoryIds) { @{ op = 'in'; field = 'configurationItemCategoryID'; value = @($CategoryIds) } }
    )
    $Query = @{ filter = $Filter } | ConvertTo-Json -Depth 5 -Compress
    @(Get-AutotaskAPIResource -Resource ConfigurationItems -SearchQuery $Query -ErrorAction Stop).Where({ $null -ne $_ })
}
