function Get-AzureBillingAutotaskNames {
    <#
    .SYNOPSIS
        Checks an Autotask company (and optionally one of its contracts) and returns their names.
    .DESCRIPTION
        Azure Billing stores Autotask names next to the ids for display. The names come from Autotask,
        never from the request, so a saved name always matches the id. Throws ArgumentException when the
        company does not exist or the contract is not one of its active recurring contracts.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][long]$CompanyId,
        [long]$ContractId
    )

    $Company = @(Get-AutotaskCompanies -queryObj @{ filter = @(@{ op = 'eq'; field = 'id'; value = $CompanyId }) })
    if ($Company.Count -eq 1 -and $Company[0].id -eq -1) { throw "$($Company[0].companyName)" }
    $Company = $Company.Where({ "$($_.id)" -eq "$CompanyId" }, 'First')
    if (-not $Company) {
        throw [System.ArgumentException]::new("Autotask company $CompanyId was not found.")
    }

    $ContractName = $null
    if ($ContractId) {
        $Contracts = @(Get-AutotaskCompanyContracts -CompanyId $CompanyId)
        if ($Contracts.Count -eq 1 -and $null -eq $Contracts[0].id -and "$($Contracts[0].name)" -like 'Could not get*') { throw "$($Contracts[0].name)" }
        $Contract = $Contracts.Where({ "$($_.id)" -eq "$ContractId" }, 'First')
        if (-not $Contract) {
            throw [System.ArgumentException]::new("Contract $ContractId is not an active recurring contract of Autotask company $CompanyId.")
        }
        $ContractName = "$($Contract[0].contractName ?? $Contract[0].name)"
    }

    [pscustomobject]@{
        companyName  = "$($Company[0].companyName)"
        contractName = $ContractName
    }
}
