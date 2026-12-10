function Get-NcentralCustomers {
    <#
    .SYNOPSIS
        Lists the N-central customers the API user can see.
    .DESCRIPTION
        GET /api/customers, every page. Each row carries customerId and customerName. Throws on failure.
    .PARAMETER Configuration
        The NCentral configuration block (needs ApiHost).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration
    )

    Invoke-NcentralRequest -Configuration $Configuration -Path 'customers'
}
