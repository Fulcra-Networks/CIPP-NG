function Invoke-ArrowRequest {
    <#
    .SYNOPSIS
        Sends a request to the Arrow xSP API and returns the status code and parsed body.
    .DESCRIPTION
        Fulcra custom extension (migration plan 04a). HTTP errors are returned, not thrown, because the export
        API uses them as states (423 = a similar export is still running).
    .PARAMETER Path
        Path below /index.php/api, for example '/whoami'.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [Parameter(Mandatory = $true)]
        [hashtable]$Headers,
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [ValidateSet('GET', 'POST')]
        [string]$Method = 'GET',
        $Body
    )

    $Request = @{
        Uri                = "$("$($Configuration.APIHost)".Trim().TrimEnd('/'))/index.php/api/$($Path.TrimStart('/'))"
        Method             = $Method
        Headers            = $Headers
        SkipHttpErrorCheck = $true
        TimeoutSec         = 120
        ErrorAction        = 'Stop'
    }
    if ($null -ne $Body) {
        $Request.Body = ConvertTo-Json -InputObject $Body -Depth 10 -Compress
        $Request.ContentType = 'application/json'
    }
    $Response = Invoke-WebRequest @Request
    $Text = if ($Response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($Response.Content) } else { "$($Response.Content)" }
    $Json = $null
    if ($Text.StartsWith('{') -or $Text.StartsWith('[')) {
        try { $Json = ConvertFrom-Json -InputObject $Text -Depth 20 } catch { $Json = $null }
    }
    [pscustomobject]@{
        StatusCode = [int]$Response.StatusCode
        Json       = $Json
        Text       = if ($Text.Length -gt 500) { $Text.Substring(0, 500) } else { $Text }
    }
}
