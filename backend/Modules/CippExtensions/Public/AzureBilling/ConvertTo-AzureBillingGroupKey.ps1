function ConvertTo-AzureBillingGroupKey {
    <#
    .SYNOPSIS
        Returns the key a resource group is matched on: upper case, without the characters a table key can't hold. A blank group is NA.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][AllowNull()][string]$Group)

    $Key = ($Group -replace '[/\\#?]', '').Trim().ToUpperInvariant()
    if (-not $Key -or $Key -eq 'NULL') { 'NA' } else { $Key }
}
