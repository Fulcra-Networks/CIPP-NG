function Get-AutotaskContractServices {
    <#
    .SYNOPSIS
        Returns the services on an Autotask contract, as id and name.
    .DESCRIPTION
        Used for the Contract Review service picker, so a link only offers services the contract bills. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][long]$ContractId
    )

    Get-AutotaskToken
    $Query = @{ filter = @(@{ op = 'eq'; field = 'contractID'; value = $ContractId }) } | ConvertTo-Json -Depth 5 -Compress
    $ServiceIds = @(foreach ($Row in @(Get-AutotaskAPIResource -Resource ContractServices -SearchQuery $Query -ErrorAction Stop)) {
            if ($null -ne $Row -and $Row.serviceID) { [long]$Row.serviceID }
        }) | Select-Object -Unique
    if (-not $ServiceIds) { return }
    foreach ($Service in @(Get-AutotaskServices -Ids $ServiceIds)) {
        [pscustomobject]@{ id = $Service.id; name = $Service.name }
    }
}
