function Invoke-ExecAzureBillingFetch {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Starts fetching a month's Azure usage from Arrow: one Consumption Detail V2 export per Azure license. Returns the month's fetch progress; call ExecAzureBillingFetchStatus every pollSeconds until fetchState is Ready. A month already sent to Autotask is refused.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # The usage month to fetch, yyyy-MM. Only a finished month can be fetched.
    $Month = "$($Request.Body.billMonth)"
    if ($Month -notmatch '^\d{4}-(0[1-9]|1[0-2])$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'billMonth is required, as yyyy-MM.' } })
    }
    if ($Month -ge [datetime]::UtcNow.ToString('yyyy-MM')) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "$Month has not finished yet. Only a finished month can be billed." } })
    }
    # Request every license again, replacing the month's fetched data. Without it, a fetch already started is only checked.
    $Force = $Request.Body.force -eq $true

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        if ($Configuration.AzureBilling.Enabled -ne $true) {
            throw [System.ArgumentException]::new('Arrow Azure Billing is not enabled. Turn it on under Settings > Integrations.')
        }
        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$Month' and RowKey eq 'run'"
        if ($Run.sendState -eq 'Sent' -or $Run.sendState -eq 'Partial' -or $Run.sendState -eq 'Sending') {
            return ([HttpResponseContext]@{
                    StatusCode = [HttpStatusCode]::Conflict
                    Body       = @{ Results = "$Month was already sent to Autotask on $($Run.sentAt) by $($Run.sentBy). A sent month cannot be fetched again." }
                })
        }

        if ($Run -and -not $Force -and ($Run.fetchState -eq 'Requested' -or $Run.fetchState -eq 'Ready')) {
            $Status = Update-AzureBillingExports -Configuration $Configuration -Month $Month
            $Message = "Using the Azure usage already fetched for $Month."
        } else {
            $ArrowHeaders = Get-AzureBillingToken -Configuration $Configuration.AzureBilling -Validate
            $Licenses = @(Get-ArrowAzureLicenses -Configuration $Configuration.AzureBilling -Headers $ArrowHeaders)
            if ($Licenses.Count -eq 0) {
                throw [System.ArgumentException]::new('Arrow lists no Azure licenses. Check the SKU setting under Settings > Integrations > Arrow Azure Billing.')
            }

            $ExportTable = Get-CIPPTable -TableName 'AzBillingExports'
            $OldExports = @(Get-CIPPAzDataTableEntity @ExportTable -Filter "PartitionKey eq '$Month'" -Property PartitionKey, RowKey)
            if ($OldExports.Count -gt 0) { Remove-AzDataTableEntity @ExportTable -Entity $OldExports -Force }
            $RawTable = Get-CIPPTable -TableName 'AzBillingRawCharges'
            $OldRaw = @(Get-CIPPAzDataTableEntity @RawTable -Filter "PartitionKey eq '$Month'" -Property PartitionKey, RowKey)
            if ($OldRaw.Count -gt 0) { Remove-AzDataTableEntity @RawTable -Entity $OldRaw -Force }

            $Now = [datetime]::UtcNow.ToString('o')
            $Exports = foreach ($License in $Licenses) {
                @{
                    PartitionKey = $Month
                    RowKey       = $License.licenseRef
                    customerRef  = $License.customerRef
                    customer     = $License.customer
                    subscription = $License.friendlyName
                    licenseState = $License.state
                    status       = 'Queued'
                    createdAt    = $Now
                }
            }
            Add-CIPPAzDataTableEntity @ExportTable -Entity @($Exports) -Force

            $User = if ($Headers.'x-ms-client-principal') {
                try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
            }
            $NewRun = @{
                PartitionKey = $Month
                RowKey       = 'run'
                fetchState   = 'Requested'
                sendState    = 'None'
                requestedBy  = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
                requestedAt  = $Now
            }
            if ($Run.fetchState -eq 'Ready' -and $null -ne $Run.sellTotal) { $NewRun.previousSellTotal = [double]$Run.sellTotal }
            Add-CIPPAzDataTableEntity @RunTable -Entity $NewRun -Force

            Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Requested Azure usage for $Month from Arrow ($($Licenses.Count) licenses)." -sev Info
            $Status = Update-AzureBillingExports -Configuration $Configuration -Month $Month
            $Message = "Requested Azure usage for $Month from Arrow ($($Licenses.Count) licenses)."
        }
        # One summary line: the month page reads the progress itself (ExecAzureBillingFetchStatus), and a
        # response carrying the run and every export would be listed field by field in the dialog.
        $Exports = @($Status.Exports)
        $Parsed = @($Exports | Where-Object { $_.status -eq 'Parsed' }).Count
        $FailedFiles = @($Exports | Where-Object { $_.status -eq 'Failed' }).Count
        $UsageMax = $Status.Run.usageMax
        $UsageDay = if ($UsageMax -is [datetime]) { $UsageMax.ToUniversalTime().ToString('yyyy-MM-dd') } else { "$UsageMax" -replace 'T.*$', '' }
        $Progress = switch ("$($Status.Run.fetchState)") {
            'Ready' { "All $($Exports.Count) files are in: Arrow sell `$$([Math]::Round([double]$Status.Run.sellTotal, 2)), usage up to $UsageDay." }
            'Failed' { "$FailedFiles of $($Exports.Count) files could not be read; the month page lists them." }
            default { "$Parsed of $($Exports.Count) files ready so far; the month page shows the progress." }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @{
            Results = @(@{
                    resultText = "$Message $Progress"
                    state      = if ("$($Status.Run.fetchState)" -eq 'Failed') { 'error' } else { 'success' }
                })
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Azure Billing fetch for $Month failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Azure Billing fetch for $Month failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
