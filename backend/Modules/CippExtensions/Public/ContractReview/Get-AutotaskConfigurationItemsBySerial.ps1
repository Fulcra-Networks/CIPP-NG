function Get-AutotaskConfigurationItemsBySerial {
    <#
    .SYNOPSIS
        Returns the Autotask configuration items of any company, active or not, that have one of the given serial numbers.
    .DESCRIPTION
        Serial numbers with characters that are not safe in the query are left out. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [string[]]$Serials
    )

    $Safe = @(foreach ($Serial in $Serials) { if ($Serial -match '^[A-Za-z0-9 ._/-]+$') { $Serial } })
    if (-not $Safe.Count) { return }
    Get-AutotaskToken
    # The query goes in the URL, so it is sent in parts.
    for ($i = 0; $i -lt $Safe.Count; $i += 30) {
        $Part = @($Safe[$i..([math]::Min($i + 29, $Safe.Count - 1))])
        $Query = @{ filter = @(@{ op = 'in'; field = 'serialNumber'; value = $Part }) } | ConvertTo-Json -Depth 5 -Compress
        @(Get-AutotaskAPIResource -Resource ConfigurationItems -SearchQuery $Query -ErrorAction Stop).Where({ $null -ne $_ })
    }
}
