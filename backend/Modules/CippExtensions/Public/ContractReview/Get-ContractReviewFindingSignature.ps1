function Get-ContractReviewFindingSignature {
    <#
    .SYNOPSIS
        The details of a Contract Review finding that matter: when they change, the finding has changed.
    .DESCRIPTION
        Status, expected and actual. Text that changes by itself (dates, last sync, names) is left out. A few checks
        keep what matters in other fields.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]$Finding
    )

    switch ("$($Finding.checkId)") {
        { $_ -in 'AutopilotNoCi', 'AutopilotInactiveCi' } { return "$($Finding.status)|$($Finding.check)" }
        { $_ -in 'DuplicateSerial', 'DeviceNotOnContract' } { return "$($Finding.status)|$($Finding.expected)|$($Finding.actual)|$($Finding.check)" }
        'NcentralWorkstations' {
            # The devices listed, in any order.
            $Devices = @("$($Finding.detail)" -split '[,.:]\s+|\.$' | Sort-Object) -join ','
            return "$($Finding.status)|$($Finding.expected)|$($Finding.actual)|$Devices"
        }
    }
    "$($Finding.status)|$($Finding.expected)|$($Finding.actual)"
}
