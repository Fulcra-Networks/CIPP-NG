function Get-AzureBillingPrice {
    <#
    .SYNOPSIS
        The price Fulcra charges for an Arrow sell amount, with a markup, rounded to the cent.
    .DESCRIPTION
        Two formulas (D-047), chosen per customer:
        'add': sell x (1 + markup %). 10% on 100.00 is 110.00.
        'recover': sell / (1 - markup %). 10% on 100.00 is 111.11, which is 100.00 after a 10% tax on the price.
        A 'recover' markup of 100% or more has no price; it returns 0 and the caller reports it.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][decimal]$Sell,
        [decimal]$MarkupPct = 0,
        [ValidateSet('add', 'recover')][string]$MarkupMethod = 'add'
    )
    $Rate = $MarkupPct / 100
    $Raw = if ($MarkupMethod -eq 'recover') {
        if ($Rate -ge 1) { return [decimal]0 }
        $Sell / (1 - $Rate)
    } else {
        $Sell * (1 + $Rate)
    }
    [decimal]::Round($Raw, 2, [MidpointRounding]::AwayFromZero)
}
