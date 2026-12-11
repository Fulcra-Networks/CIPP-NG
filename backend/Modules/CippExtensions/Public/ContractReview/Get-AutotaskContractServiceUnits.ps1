function Get-AutotaskContractServiceUnits {
    <#
    .SYNOPSIS
        Returns a contract's dated service unit rows that overlap a date range.
    .DESCRIPTION
        Autotask splits a month into dated rows whenever a service's units change, so the units on a day are the
        sum of the rows covering it. Without -ServiceIds, every service on the contract is read. startDate and endDate
        are returned as UTC dates. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][long]$ContractId,
        [long[]]$ServiceIds,
        [Parameter(Mandatory = $true)][datetime]$From,
        [Parameter(Mandatory = $true)][datetime]$To
    )

    Get-AutotaskToken
    $Query = @{
        filter = @(
            @{ op = 'eq'; field = 'contractID'; value = $ContractId }
            if ($ServiceIds) { @{ op = 'in'; field = 'serviceID'; value = @($ServiceIds) } }
            @{ op = 'gte'; field = 'endDate'; value = $From.ToString('yyyy-MM-dd') }
            @{ op = 'lte'; field = 'startDate'; value = $To.ToString('yyyy-MM-dd') }
        )
    } | ConvertTo-Json -Depth 5 -Compress
    $Rows = @(Get-AutotaskAPIResource -Resource ContractServiceUnits -SearchQuery $Query -ErrorAction Stop)

    foreach ($Row in $Rows) {
        if ($null -eq $Row) { continue }
        # Autotask dates are UTC midnight; a parsed date must not shift into local time.
        $Dates = foreach ($Value in @($Row.startDate, $Row.endDate)) {
            if ($Value -is [datetime]) {
                if ($Value.Kind -eq [DateTimeKind]::Local) { $Value.ToUniversalTime().Date } else { $Value.Date }
            } else {
                [DateTimeOffset]::Parse("$Value", [cultureinfo]::InvariantCulture).UtcDateTime.Date
            }
        }
        [pscustomobject]@{
            id         = $Row.id
            contractID = [long]$Row.contractID
            serviceID  = [long]$Row.serviceID
            startDate  = $Dates[0]
            endDate    = $Dates[1]
            units      = [int]$Row.units
        }
    }
}
