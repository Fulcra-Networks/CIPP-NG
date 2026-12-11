function Invoke-ExecContractReviewAcknowledge {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Acknowledges one Contract Review finding with a reason, so it leaves the list of findings that need attention in this and later runs. It comes back when its status, expected or actual value changes, or when it is resolved and then found again. Errors cannot be acknowledged.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # The run id, from ListContractReviewRuns.
    $RunId = "$($Request.Body.runId)"
    # The findingKey, from ListContractReviewFindings.
    $FindingKey = "$($Request.Body.findingKey)"
    if ($RunId -notmatch '^\d{19}$' -or $FindingKey -notmatch '^[0-9a-f]{32}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'runId and findingKey are required: the finding to acknowledge.' } })
    }
    # Why the finding is accepted.
    if ([string]::IsNullOrWhiteSpace($Request.Body.reason)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Enter the reason this finding is accepted.' } })
    }
    $Reason = "$($Request.Body.reason)".Trim()

    try {
        $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
        $Finding = Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$RunId' and RowKey eq '$FindingKey'"
        if (-not $Finding) { throw [System.Management.Automation.ItemNotFoundException]::new('That finding is not in this review.') }
        if ($Finding.status -notin 'Mismatch', 'Review', 'Info') {
            throw [System.ArgumentException]::new($(if ($Finding.status -eq 'Error') { 'An error cannot be acknowledged: it means the check was not made.' } else { 'Only a finding that needs attention can be acknowledged.' }))
        }
        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $Entity = @{
            PartitionKey   = 'finding'
            RowKey         = $FindingKey
            runId          = $RunId
            section        = "$($Finding.section)"
            scope          = "$($Finding.scope)"
            checkId        = "$($Finding.checkId)"
            check          = "$($Finding.check)"
            status         = "$($Finding.status)"
            tenantId       = "$($Finding.tenantId)"
            subject        = "$($Finding.subject)"
            signature      = Get-ContractReviewFindingSignature -Finding $Finding
            reason         = $Reason
            acknowledgedBy = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
            acknowledgedAt = [datetime]::UtcNow.ToString('o')
            resolvedAt     = ''
        }
        $Table = Get-CIPPTable -TableName 'ContractReviewAcknowledgements'
        Add-CIPPAzDataTableEntity @Table -Entity $Entity -Force
        $Message = "Acknowledged '$($Finding.check)' for $($Finding.scope)."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "$Message Reason: $Reason" -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = if ($_.Exception -is [System.ArgumentException]) { $_.Exception.Message } else { "Acknowledging the finding failed: $($ErrorMessage.NormalizedError)" }
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
