function Get-NcentralToken {
    <#
    .SYNOPSIS
        Exchanges the stored N-central API-user JWT for an access token.
    .DESCRIPTION
        POST https://{ApiHost}/api/auth/authenticate with the JWT as the bearer token. The access token is kept for
        this worker until shortly before it expires, keyed on the host and the JWT, so a changed host or a new JWT
        signs in again. Returns the host and the access token. Throws on failure.
    .PARAMETER Configuration
        The NCentral configuration block (needs ApiHost, a host name such as server.example.com).
    .PARAMETER Force
        Sign in again even if a token is held.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [switch]$Force
    )

    $ApiHost = "$($Configuration.ApiHost)".Trim().TrimEnd('/')
    if (-not $ApiHost) {
        throw [System.ArgumentException]::new('N-central is not configured: set the server address under Settings > Integrations > N-able N-central.')
    }
    if ([uri]::CheckHostName($ApiHost) -ne [System.UriHostNameType]::Dns) {
        throw [System.ArgumentException]::new('The N-central server address must be a host name such as server.example.com, without https:// or a path.')
    }
    $Jwt = Get-ExtensionAPIKey -Extension 'NCentral' -Address $ApiHost
    if (-not $Jwt) {
        throw 'N-central API token not found. Enter it under Settings > Integrations > N-able N-central.'
    }

    $Hash = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes("$Jwt")))
    $Key = "$($ApiHost.ToLowerInvariant())|$Hash"
    $Held = $script:NcentralAccessToken
    if (-not $Force -and $Held -and $Held.Key -eq $Key -and $Held.ExpiresAt -gt [datetime]::UtcNow.AddMinutes(2)) {
        return [pscustomobject]@{ ApiHost = $Held.ApiHost; Token = $Held.Token }
    }

    $script:NcentralAccessToken = $null
    try {
        $Response = Invoke-RestMethod -Method Post -Uri "https://$ApiHost/api/auth/authenticate" -Headers @{ Authorization = "Bearer $Jwt" } -ErrorAction Stop
    } catch {
        $Status = $_.Exception.Response.StatusCode.value__
        $Message = if ($Status -eq 401 -or $Status -eq 403) {
            'N-central rejected the API token. Generate a new token for the API user in N-central and enter it again.'
        } elseif ($_.ErrorDetails.Message) {
            Get-NormalizedError -Message $_.ErrorDetails.Message
        } else {
            $_.Exception.Message
        }
        Write-LogMessage -API 'NCentral' -tenant 'CIPP' -message "N-central authentication failed: $Message" -sev Error
        throw "N-central authentication failed: $Message"
    }
    $Access = $Response.tokens.access
    if (-not $Access.token) {
        throw 'N-central authentication failed: no access token was returned.'
    }
    $Seconds = $Access.expirySeconds -as [int]
    if (-not $Seconds -or $Seconds -le 0) { $Seconds = 3600 }
    $script:NcentralAccessToken = @{
        Key       = $Key
        ApiHost   = $ApiHost
        Token     = "$($Access.token)"
        ExpiresAt = [datetime]::UtcNow.AddSeconds($Seconds)
    }
    [pscustomobject]@{ ApiHost = $ApiHost; Token = "$($Access.token)" }
}
