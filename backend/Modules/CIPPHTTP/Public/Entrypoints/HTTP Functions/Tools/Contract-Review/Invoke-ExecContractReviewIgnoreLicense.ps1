function Invoke-ExecContractReviewIgnoreLicense {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Adds one license pattern to the licenses Contract Review ignores, with the reason. Applies to every tenant from the next review; the other ignored licenses and settings stay as they are.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # License name or SKU to ignore. * ? and [ ] are wildcards; put a backtick before one to match it literally.
    if ([string]::IsNullOrWhiteSpace($Request.Body.match)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Enter the license name or pattern to ignore.' } })
    }
    # Why the license is unassigned on purpose, shown on the finding.
    if ([string]::IsNullOrWhiteSpace($Request.Body.note)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Enter the reason this license is ignored.' } })
    }
    $Match = "$($Request.Body.match)".Trim()
    $Note = "$($Request.Body.note)".Trim()
    # An unreadable pattern would fail the whole License Review.
    try { $null = '' -like $Match } catch {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "'$Match' is not a valid pattern. Put a backtick before a [ that is part of the license name." } })
    }

    try {
        Set-ContractReviewSettings -AddLicenseNote ([pscustomobject]@{ match = $Match; note = $Note })
        $Message = "Added '$Match' to the ignored licenses for all tenants. It takes effect on the next review; findings from past reviews do not change."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "$Message Reason: $Note" -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = if ($_.Exception -is [System.ArgumentException]) { $_.Exception.Message } else { "Adding '$Match' to the ignored licenses failed: $($ErrorMessage.NormalizedError)" }
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
