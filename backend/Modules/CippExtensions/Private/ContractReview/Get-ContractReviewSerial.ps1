function Get-ContractReviewSerial {
    <#
    .SYNOPSIS
        Returns a serial number trimmed and in upper case, or nothing when it is blank or a placeholder.
    .DESCRIPTION
        Placeholders are the texts hardware makers and import tools leave in an unset serial number field, one
        character repeated, and anything shorter than four characters. They would otherwise look like the same device many times over.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param ($Serial)

    $Value = "$Serial".Trim().ToUpperInvariant()
    if ($Value.Length -lt 4 -or $Value -match '^(.)\1*$') { return }
    if ($Value -match '^(N/?A|NONE|NULL|UNKNOWN|INVALID|TBD|DEFAULT( STRING)?|TO BE FILLED BY O\.?E\.?M\.?|O\.?E\.?M\.?|NOT (SPECIFIED|AVAILABLE|APPLICABLE)|NO SERIAL( NUMBER)?|((SYSTEM|CHASSIS|BASE BOARD) )?SERIAL( NUMBER)?|0?123456789[0A-F]*)$') { return }
    $Value
}
