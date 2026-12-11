function Get-AutotaskTicketFieldPicklists {
    <#
    .SYNOPSIS
        Returns the Autotask ticket fields that are picklists, with their values.
    .DESCRIPTION
        Reads Tickets/entityInformation/fields, which lists each field with its picklistValues (value, label,
        isActive, isDefaultValue, parentValue). Sub-issue types carry the issue type they belong to in parentValue.
        Read-only. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param ()

    Get-AutotaskToken
    $Module = Get-Module AutotaskAPI
    $Fields = & $Module { (Invoke-AutotaskRestMethod -Uri "$($Script:AutotaskBaseURI)/V1.0/Tickets/entityInformation/fields" -Headers $Script:AutotaskAuthHeader -Method Get).fields }
    @(foreach ($Field in @($Fields)) { if ($Field.isPickList) { $Field } })
}
