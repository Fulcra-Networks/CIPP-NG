function Get-AzureBillingToken {
    <#
    .SYNOPSIS
        Returns the Arrow API headers for Azure Billing.
    .DESCRIPTION
        Fulcra custom extension (migration plan 04a). Both Arrow credentials are stored secrets: the API key as
        'AzureBillingKey' and the API secret as 'AzureBilling'. With -Validate, calls whoami and checks the account
        is the configured Arrow MSP name, so a key for another Arrow account is refused.
    .PARAMETER Configuration
        The AzureBilling configuration block (needs APIHost; CompanyName for -Validate).
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [switch]$Validate
    )

    if (-not "$($Configuration.APIHost)".Trim()) {
        throw [System.ArgumentException]::new('Azure Billing is not configured: set the Arrow API host under Settings > Integrations > Arrow Azure Billing.')
    }
    $ApiHost = "$($Configuration.APIHost)".Trim().TrimEnd('/')
    $Key = Get-ExtensionAPIKey -Extension 'AzureBillingKey' -Address $ApiHost
    $Secret = Get-ExtensionAPIKey -Extension 'AzureBilling' -Address $ApiHost
    if (-not $Key -or -not $Secret) {
        throw [System.ArgumentException]::new('The Arrow API key or secret is missing. Enter both under Settings > Integrations > Arrow Azure Billing.')
    }
    $Headers = @{ apiKey = "$Key"; secret = "$Secret" }

    if ($Validate) {
        $WhoAmI = Invoke-ArrowRequest -Configuration $Configuration -Headers $Headers -Path '/whoami'
        if ($WhoAmI.StatusCode -ne 200) {
            throw "Arrow authentication failed ($($WhoAmI.StatusCode)): $($WhoAmI.Text)"
        }
        $CompanyName = "$($Configuration.CompanyName)".Trim()
        if ($CompanyName -and "$($WhoAmI.Json.data.companyName)".Trim() -ne $CompanyName) {
            throw [System.ArgumentException]::new("The Arrow key belongs to '$($WhoAmI.Json.data.companyName)', not the configured Arrow MSP name '$CompanyName'.")
        }
    }
    return $Headers
}
