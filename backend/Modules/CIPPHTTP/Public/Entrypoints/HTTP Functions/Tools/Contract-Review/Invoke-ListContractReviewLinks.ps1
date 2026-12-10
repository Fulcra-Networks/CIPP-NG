function Invoke-ListContractReviewLinks {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists every tenant with its Contract Review links to Autotask (company, managed services contract, Microsoft and software contracts, user and PC services, services billed by group, user licenses) and its link status: Linked, Disabled or Not linked.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Tenants = @(Get-Tenants -IncludeErrors)
        $Lookup = Get-CIPPTenantLookup -Tenants $Tenants
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        $LinksByTenant = @{}
        foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable)) {
            $Key = "$($Lookup["$($Link.PartitionKey)"].customerId ?? $Link.PartitionKey)"
            if (-not $LinksByTenant.ContainsKey($Key)) { $LinksByTenant[$Key] = [System.Collections.Generic.List[object]]::new() }
            $LinksByTenant[$Key].Add([pscustomobject]@{
                    companyId              = [long]$Link.RowKey
                    companyName            = $Link.companyName
                    contractId             = $Link.contractId
                    contractName           = $Link.contractName
                    microsoftContractIds   = @(if ($Link.microsoftContractIds) { ConvertFrom-Json -InputObject $Link.microsoftContractIds })
                    microsoftContractNames = @(if ($Link.microsoftContractNames) { ConvertFrom-Json -InputObject $Link.microsoftContractNames })
                    userServiceIds         = @(if ($Link.userServiceIds) { ConvertFrom-Json -InputObject $Link.userServiceIds })
                    pcServiceIds           = @(if ($Link.pcServiceIds) { ConvertFrom-Json -InputObject $Link.pcServiceIds })
                    groupServices          = @(if ($Link.groupServices) { ConvertFrom-Json -InputObject $Link.groupServices })
                    userSkuIds             = @(if ($Link.userSkuIds) { ConvertFrom-Json -InputObject $Link.userSkuIds })
                    adminAccounts          = @(if ($Link.adminAccounts) { ConvertFrom-Json -InputObject $Link.adminAccounts })
                    sharedAccounts         = @(if ($Link.sharedAccounts) { ConvertFrom-Json -InputObject $Link.sharedAccounts })
                    ncentralCustomerId     = $Link.ncentralCustomerId
                    enabled                = $Link.enabled -ne $false
                    updatedBy              = $Link.updatedBy
                    updatedAt              = $Link.updatedAt
                })
        }

        $Listed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $Rows = foreach ($Tenant in $Tenants) {
            $CustomerId = "$($Tenant.customerId)"
            if (-not $CustomerId -or -not $Listed.Add($CustomerId)) { continue }
            $Companies = @(if ($LinksByTenant.ContainsKey($CustomerId)) { $LinksByTenant[$CustomerId] })
            [pscustomobject]@{
                Tenant            = $Tenant.displayName
                defaultDomainName = $Tenant.defaultDomainName
                customerId        = $CustomerId
                linkStatus        = if (-not $Companies.Count) { 'Not linked' } elseif ($Companies.enabled -contains $true) { 'Linked' } else { 'Disabled' }
                companyNames      = @($Companies.companyName) -join ', '
                contractNames     = @(foreach ($Company in $Companies) { if ($Company.contractName) { $Company.contractName } }) -join ', '
                companies         = $Companies
            }
        }
        $Orphans = foreach ($CustomerId in $LinksByTenant.Keys) {
            if ($Listed.Contains($CustomerId)) { continue }
            $Companies = @($LinksByTenant[$CustomerId])
            [pscustomobject]@{
                Tenant            = $CustomerId
                defaultDomainName = ''
                customerId        = $CustomerId
                linkStatus        = 'Tenant not found'
                companyNames      = @($Companies.companyName) -join ', '
                contractNames     = @(foreach ($Company in $Companies) { if ($Company.contractName) { $Company.contractName } }) -join ', '
                companies         = $Companies
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @(@($Rows; $Orphans) | Sort-Object Tenant)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing contract review links failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing contract review links failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
