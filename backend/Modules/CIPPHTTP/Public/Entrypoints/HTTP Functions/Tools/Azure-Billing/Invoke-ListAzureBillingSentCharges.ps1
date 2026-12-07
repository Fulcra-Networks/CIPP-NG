function Invoke-ListAzureBillingSentCharges {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists the Azure charges sent to Autotask, for one usage month or every month: customer, resource group, Autotask company and contract, cost, price, status and the Autotask charge id. Months sent by NG come from its own record; earlier months come from the old billing tool's record (source Legacy), which has no Autotask charge id. Test sends are not listed.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Usage month, yyyy-MM. Leave out for every month.
    $Month = "$($Request.Query.month ?? $Request.Body.month)".Trim()
    if ($Month -and $Month -notmatch '^\d{4}-\d{2}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'month must be yyyy-MM.' } })
    }

    try {
        # Company and contract names as saved on the customer links and overrides (read from Autotask when saved).
        $CompanyNames = @{}
        $ContractNames = @{}
        $ContractCompany = @{}
        $CustomerTable = Get-CIPPTable -TableName 'AzBillingCustomers'
        $OverrideTable = Get-CIPPTable -TableName 'AzBillingOverrides'
        foreach ($Link in @(@(Get-CIPPAzDataTableEntity @CustomerTable) + @(Get-CIPPAzDataTableEntity @OverrideTable))) {
            if ($Link.companyId -and $Link.companyName) { $CompanyNames["$($Link.companyId)"] = "$($Link.companyName)" }
            if ($Link.contractId -and $Link.contractName) { $ContractNames["$($Link.contractId)"] = "$($Link.contractName)" }
            if ($Link.contractId -and $Link.companyId) { $ContractCompany["$($Link.contractId)"] = "$($Link.companyId)" }
        }

        $Sent = if ($Month) { @(Get-AzureBillingSentCharges -Month $Month) } else { @(Get-AzureBillingSentCharges) }
        $Rows = foreach ($Charge in $Sent) {
            $ContractId = "$($Charge.contractId)"
            $CompanyId = if ("$($Charge.companyId)") { "$($Charge.companyId)" } else { $ContractCompany[$ContractId] }
            [pscustomobject]@{
                month            = $Charge.month
                source           = $Charge.source
                customerRef      = $Charge.customerRef
                customer         = $Charge.customer
                group            = if ($Charge.group) { $Charge.group } else { 'All resource groups' }
                chargeName       = $Charge.chargeName
                companyId        = $CompanyId
                companyName      = if ($CompanyId) { $CompanyNames[$CompanyId] }
                contractId       = $ContractId
                contractName     = $ContractNames[$ContractId]
                cost             = $Charge.cost
                price            = $Charge.price
                billable         = $Charge.billable
                markupMethod     = $Charge.markupMethod
                status           = $Charge.status
                autotaskChargeId = $Charge.autotaskChargeId
                sentAt           = $Charge.sentAt
                error            = $Charge.error
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object @{ Expression = 'month'; Descending = $true }, customer, group)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing sent Azure charges failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing sent Azure charges failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
