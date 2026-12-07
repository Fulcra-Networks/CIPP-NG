function Invoke-ExecRemoveAzureBillingOverride {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Removes an Azure Billing override, so the resource group goes back to the customer's defaults.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Arrow license reference.
    $LicenseRef = "$($Request.Body.licenseRef)".Trim().ToUpperInvariant()
    # Resource group name, or * for the whole license.
    $Group = "$($Request.Body.group)".Trim()
    if ($LicenseRef -notmatch '^[A-Z0-9_.-]{1,64}$' -or -not $Group) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'licenseRef and group are required.' } })
    }
    $GroupKey = if ($Group -eq '*') { '*' } else { ConvertTo-AzureBillingGroupKey -Group $Group }

    try {
        $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
        $SafeKey = ConvertTo-CIPPODataFilterValue -Value $GroupKey -Type String
        $Existing = Get-CIPPAzDataTableEntity @OverrideTable -Filter "PartitionKey eq '$LicenseRef' and RowKey eq '$SafeKey'" -Property PartitionKey, RowKey
        if (-not $Existing) {
            throw [System.Management.Automation.ItemNotFoundException]::new("There is no override for $LicenseRef / $Group.")
        }
        Remove-AzDataTableEntity @OverrideTable -Entity $Existing -Force
        $Message = "Removed the Azure Billing override for $LicenseRef / $Group."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Removing the Azure Billing override for $LicenseRef / $Group failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Message = "Removing the Azure Billing override for $LicenseRef / $Group failed: $($ErrorMessage.NormalizedError)"
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
