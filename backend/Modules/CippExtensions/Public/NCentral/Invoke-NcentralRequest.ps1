function Invoke-NcentralRequest {
    <#
    .SYNOPSIS
        Reads every page of an N-central REST list endpoint.
    .DESCRIPTION
        GET https://{ApiHost}/api/{Path} with pageNumber and pageSize, following totalPages (or, when the response
        does not say, until a page comes back short). Returns the rows from each page's data array. Read-only.
        Throws on failure.
    .PARAMETER Configuration
        The NCentral configuration block (needs ApiHost).
    .PARAMETER Path
        Path below /api/, for example 'customers'.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        $Configuration,
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $Auth = Get-NcentralToken -Configuration $Configuration
    $Headers = @{ Authorization = "Bearer $($Auth.Token)"; Accept = 'application/json' }
    $PageSize = 1000
    $Page = 1
    $Rows = [System.Collections.Generic.List[object]]::new()
    do {
        $Uri = "https://$($Auth.ApiHost)/api/$($Path.TrimStart('/'))?pageNumber=$Page&pageSize=$PageSize"
        try {
            $Response = Invoke-RestMethod -Method Get -Uri $Uri -Headers $Headers -ErrorAction Stop
        } catch {
            $Status = $_.Exception.Response.StatusCode.value__
            $Message = if ($_.ErrorDetails.Message) { Get-NormalizedError -Message $_.ErrorDetails.Message } else { $_.Exception.Message }
            throw "N-central request for $Path failed$(if ($Status) { " ($Status)" }): $Message"
        }
        $Data = @(if ($null -ne $Response.data) { $Response.data } elseif ($Response -is [array]) { $Response })
        foreach ($Row in $Data) { if ($null -ne $Row) { $Rows.Add($Row) } }
        $TotalPages = $Response.totalPages -as [int]
        $Page++
        $More = $Data.Count -gt 0 -and $(if ($TotalPages) { $Page -le $TotalPages } else { $Data.Count -ge $PageSize })
    } while ($More)
    $Rows
}
