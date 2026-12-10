function Get-NcentralDevices {
    <#
    .SYNOPSIS
        Lists the devices under an N-central organization unit (a customer's id is its org unit id).
    .DESCRIPTION
        GET /api/org-units/{OrgUnitId}/devices, every page. Each row carries deviceId, longName and deviceClass.
        Throws on failure.
    .PARAMETER Configuration
        The NCentral configuration block (needs ApiHost).
    .PARAMETER OrgUnitId
        The N-central customer or other organization unit id.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [Parameter(Mandatory = $true)]
        [long]$OrgUnitId
    )

    Invoke-NcentralRequest -Configuration $Configuration -Path "org-units/$OrgUnitId/devices"
}
