function Invoke-ExecRemoveContractReviewAcknowledgement {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Removes the acknowledgement of one Contract Review finding, so it is listed as needing attention again.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # The findingKey, from ListContractReviewFindings.
    $FindingKey = "$($Request.Body.findingKey)"
    if ($FindingKey -notmatch '^[0-9a-f]{32}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'findingKey is required: the acknowledged finding.' } })
    }

    try {
        $Table = Get-CIPPTable -TableName 'ContractReviewAcknowledgements'
        $Existing = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'finding' and RowKey eq '$FindingKey'" -Property PartitionKey, RowKey, check, scope
        if (-not $Existing) { throw [System.Management.Automation.ItemNotFoundException]::new('That finding is not acknowledged.') }
        Remove-AzDataTableEntity @Table -Entity $Existing -Force
        $Message = "Removed the acknowledgement of '$($Existing.check)' for $($Existing.scope)."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Removing the acknowledgement failed: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
