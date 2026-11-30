<#
.SYNOPSIS
    LOCAL PATCH: every AutotaskAPI web call goes through here.
.DESCRIPTION
    Invoke-RestMethod's own debug output lists the request headers, and Autotask's carry the API user,
    secret and integration code, so verbose logging wrote them to the console and Craft's log file.
    This runs the request with that output off and writes its own debug line without headers.
#>
function Invoke-AutotaskRestMethod {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Uri,
        [string]$Method = 'Get',
        $Headers,
        $Body
    )
    $Params = @{ Uri = $Uri; Method = $Method; Debug = $false }
    if ($Headers) { $Params.Headers = $Headers }
    if ($null -ne $Body) { $Params.Body = $Body }
    Write-Debug ('Autotask {0} {1}' -f $Method.ToUpperInvariant(), ($Uri -replace '(?i)([?&]user=)[^&]*', '$1***'))
    Invoke-RestMethod @Params
}
