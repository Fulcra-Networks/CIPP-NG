function Invoke-ListAzureBillingAutotask {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists the Autotask records Azure Billing and Contract Review link to: active customer companies, a company's active recurring contracts, the billing codes Azure charges can use, services (every active service, or the services on one contract), or active configuration item categories.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Autotask company id, for type contracts.
    $CompanyId = $Request.Query.companyId -as [long]
    # Autotask contract id, for type services: only the services on that contract.
    $ContractId = $Request.Query.contractId -as [long]
    if ($Request.Query.contractId -and -not ($ContractId -gt 0)) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'contractId must be an Autotask contract id.' } })
    }
    $Type = "$($Request.Query.type)"
    if ($Type -eq 'contracts' -and -not $CompanyId) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'companyId is required for contracts.' } })
    }

    try {
        # What to list.
        $Rows = switch ($Type) {
            'companies' { @(Get-AutotaskCompanies) | ForEach-Object { [pscustomobject]@{ id = $_.id; name = $_.companyName } } }
            'contracts' { @(Get-AutotaskCompanyContracts -CompanyId $CompanyId) | ForEach-Object { [pscustomobject]@{ id = $_.id; name = $_.contractName ?? $_.name } } }
            'billingcodes' { @(Get-AutotaskBillingCodes) | ForEach-Object { [pscustomobject]@{ id = $_.id; name = $_.name } } }
            'services' {
                if ($ContractId) { Get-AutotaskContractServices -ContractId $ContractId }
                else { foreach ($Service in Get-AutotaskServices) { [pscustomobject]@{ id = $Service.id; name = $Service.name } } }
            }
            'cicategories' { Get-AutotaskConfigurationItemCategories }
            default { throw [System.ArgumentException]::new('type must be companies, contracts, billingcodes, services or cicategories.') }
        }
        $Rows = @($Rows)
        if ($Rows.Count -eq 1 -and ($null -eq $Rows[0].id -or $Rows[0].id -eq -1) -and "$($Rows[0].name)" -like 'Could not get*') {
            throw "$($Rows[0].name)"
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object name)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing Autotask $Type for Azure Billing failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing Autotask $Type for Azure Billing failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
