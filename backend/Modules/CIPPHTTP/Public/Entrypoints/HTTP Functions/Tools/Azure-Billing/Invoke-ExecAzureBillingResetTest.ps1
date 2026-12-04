function Invoke-ExecAzureBillingResetTest {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Clears the record of an Azure Billing test send for a month, so the month can be test-sent again. Only test sends are touched; the real month is never changed. The test charges already in Autotask are listed so they can be deleted from the test contract by hand.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Usage month whose test send is cleared, yyyy-MM.
    $Month = "$($Request.Body.billMonth)"
    if ($Month -notmatch '^\d{4}-(0[1-9]|1[0-2])$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'billMonth is required, as yyyy-MM.' } })
    }
    $RunKey = "TEST-$Month"

    try {
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $TestRun = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$RunKey' and RowKey eq 'run'"
        $ChargeTable = Get-CIPPTable -TableName 'AzBillingRunCharges'
        $Charges = @(Get-CIPPAzDataTableEntity @ChargeTable -Filter "PartitionKey eq '$RunKey'")
        if (-not $TestRun -and $Charges.Count -eq 0) {
            throw [System.Management.Automation.ItemNotFoundException]::new("No test send is recorded for $Month.")
        }
        if ($TestRun.sendState -eq 'Sending' -and $TestRun.sendStartedAt -and [datetime]::Parse($TestRun.sendStartedAt, $null, 'RoundtripKind') -gt [datetime]::UtcNow.AddMinutes(-15)) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = "The test send of $Month is still running. Try again when it has finished." } })
        }

        $InAutotask = [System.Collections.Generic.List[string]]::new()
        foreach ($Charge in $Charges) {
            if ($Charge.autotaskChargeId) { $InAutotask.Add("$($Charge.autotaskChargeId) ($($Charge.chargeName), contract $($Charge.contractId))") }
        }
        if ($Charges.Count -gt 0) { Remove-AzDataTableEntity @ChargeTable -Entity $Charges -Force }
        if ($TestRun) { Remove-AzDataTableEntity @RunTable -Entity $TestRun -Force }

        $Message = "Cleared the test send of $Month ($($Charges.Count) charges)."
        if ($InAutotask.Count -gt 0) { $Message += " Delete these test charges from Autotask by hand: $($InAutotask -join '; ')." }
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Info
        $StatusCode = [HttpStatusCode]::OK
        $Body = @{ Results = $Message; autotaskChargeIds = @($Charges.autotaskChargeId | Where-Object { $_ }) }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Clearing the Azure Billing test send for $Month failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Clearing the Azure Billing test send for $Month failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
