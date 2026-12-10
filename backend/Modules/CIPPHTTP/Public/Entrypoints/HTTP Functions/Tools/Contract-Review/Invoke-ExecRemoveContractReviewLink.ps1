function Invoke-ExecRemoveContractReviewLink {
    <#
    .FUNCTIONALITY
        Entrypoint
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Removes a tenant's Contract Review link to one Autotask company. The tenant's other company links stay.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers
    $TenantFilter = $Request.Body.tenantFilter

    # Autotask company id of the link to remove.
    $CompanyId = $Request.Body.companyId -as [long]
    if (-not $CompanyId -or $CompanyId -lt 1) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'companyId is required: the Autotask company id.' } })
    }

    try {
        $Tenant = @(Get-Tenants -TenantFilter $TenantFilter -IncludeErrors)[0]
        $CustomerId = "$($Tenant.customerId ?? $TenantFilter)"
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        $Filter = "PartitionKey eq '{0}' and RowKey eq '{1}'" -f (ConvertTo-CIPPODataFilterValue -Value $CustomerId -Type String), $CompanyId
        $Link = Get-CIPPAzDataTableEntity @LinkTable -Filter $Filter -Property PartitionKey, RowKey, companyName
        if (-not $Link) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = "$TenantFilter has no Contract Review link to Autotask company $CompanyId." } })
        }
        Remove-AzDataTableEntity @LinkTable -Entity $Link -Force
        $Message = "Removed the Contract Review link from $($Tenant.displayName ?? $TenantFilter) to $($Link.companyName ?? "company $CompanyId")."
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Removing the Contract Review link for $TenantFilter failed: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant $TenantFilter -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
