function New-ContractReviewFinding {
    <#
    .SYNOPSIS
        Builds one ContractReviewFindings row.
    .DESCRIPTION
        The RowKey is a hash of section, tenant, check id and subject, so the same finding has the same key in every
        run. Check is the text shown to the technician; CheckId is the stable name of the check.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)][string]$Section,
        [Parameter(Mandatory = $true)][string]$Scope,
        [Parameter(Mandatory = $true)][string]$CheckId,
        [Parameter(Mandatory = $true)][string]$Check,
        [Parameter(Mandatory = $true)][ValidateSet('OK', 'Mismatch', 'Review', 'Info', 'Error')][string]$Status,
        [string]$TenantId = '',
        [string]$CompanyId = '',
        [string]$Subject = '',
        $Expected,
        $Actual,
        [string]$Action = '',
        [string]$Detail = ''
    )

    $Bytes = [System.Text.Encoding]::UTF8.GetBytes("$Section|$TenantId|$CheckId|$Subject".ToLowerInvariant())
    $Entity = @{
        PartitionKey = $RunId
        RowKey       = [System.Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes)).Substring(0, 32).ToLowerInvariant()
        section      = $Section
        scope        = $Scope
        checkId      = $CheckId
        check        = $Check
        status       = $Status
        tenantId     = $TenantId
        companyId    = $CompanyId
        subject      = $Subject
        action       = $Action
        detail       = $Detail
    }
    if ($null -ne $Expected) { $Entity.expected = $Expected }
    if ($null -ne $Actual) { $Entity.actual = $Actual }
    $Entity
}
