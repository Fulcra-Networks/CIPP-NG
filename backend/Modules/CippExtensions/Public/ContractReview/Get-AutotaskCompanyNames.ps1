function Get-AutotaskCompanyNames {
    <#
    .SYNOPSIS
        Returns the names of Autotask companies, by company id.
    .DESCRIPTION
        Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [long[]]$Ids
    )

    $Names = @{}
    # Not "if ($Ids)": id 0, the own company, would be false.
    if ($Ids.Count) {
        Get-AutotaskToken
        for ($i = 0; $i -lt $Ids.Count; $i += 50) {
            $Part = @($Ids[$i..([math]::Min($i + 49, $Ids.Count - 1))])
            $Query = @{ filter = @(@{ op = 'in'; field = 'id'; value = $Part }) } | ConvertTo-Json -Depth 5 -Compress
            foreach ($Company in @(Get-AutotaskAPIResource -Resource Companies -SearchQuery $Query -ErrorAction Stop)) {
                if ($null -ne $Company) { $Names["$($Company.id)"] = "$($Company.companyName)" }
            }
        }
    }
    $Names
}
