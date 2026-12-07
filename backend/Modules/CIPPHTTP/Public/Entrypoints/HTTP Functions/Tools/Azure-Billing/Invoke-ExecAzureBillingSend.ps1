function Invoke-ExecAzureBillingSend {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Sends a fetched Azure Billing month to Autotask: one contract charge per charge shown in the review (ExecGetAzureBillingCharges). A month already sent, by CIPP or by the old billing tool, is refused, in test mode too. A month partly sent retries only the charges that did not go through. In test mode (a test contract is set in the integration settings) every charge goes to the test contract, named [TEST], and the month itself stays unsent.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # Usage month to send, yyyy-MM.
    $Month = "$($Request.Body.billMonth)"
    if ($Month -notmatch '^\d{4}-(0[1-9]|1[0-2])$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'billMonth is required, as yyyy-MM.' } })
    }

    $RunTable = $null
    $RunKey = $null
    $Claimed = $false
    $PriorState = 'None'
    try {
        $ConfigTable = Get-CIPPTable -TableName Extensionsconfig
        $Configuration = (Get-CIPPAzDataTableEntity @ConfigTable -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'").config | ConvertFrom-Json -Depth 10
        if ($Configuration.AzureBilling.Enabled -ne $true) {
            throw [System.ArgumentException]::new('Arrow Azure Billing is not enabled. Turn it on under Settings > Integrations.')
        }
        $TestContractId = "$($Configuration.AzureBilling.TestContractId)".Trim()
        $TestMode = [bool]$TestContractId
        if ($TestMode -and $TestContractId -notmatch '^\d+$') {
            throw [System.ArgumentException]::new("The test contract '$TestContractId' is not an Autotask contract id. Fix it under Settings > Integrations > Arrow Azure Billing.")
        }
        if (-not $TestMode -and -not [System.Environment]::GetEnvironmentVariable('WEBSITE_INSTANCE_ID')) {
            throw [System.ArgumentException]::new('This CIPP is not hosted in Azure, so it only sends in test mode. Set a test contract under Settings > Integrations > Arrow Azure Billing.')
        }
        $RunKey = if ($TestMode) { "TEST-$Month" } else { $Month }
        $Label = if ($TestMode) { "the test send of $Month" } else { $Month }

        $RunTable = Get-CIPPTable -TableName 'AzBillingRuns'
        $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$Month' and RowKey eq 'run'"
        if (-not $Run) {
            throw [System.Management.Automation.ItemNotFoundException]::new("Azure usage for $Month has not been fetched from Arrow. Fetch it first.")
        }
        if ($Run.fetchState -ne 'Ready') {
            throw [System.ArgumentException]::new("The fetch for $Month is not finished (state: $($Run.fetchState)).")
        }
        # A month already billed, by the old tool or by CIPP (even in part), is never sent again, not even as a test.
        foreach ($Sent in @(Get-AzureBillingSentCharges -Month $Month)) {
            if ($Sent.source -eq 'Legacy') {
                return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = "$Month was already billed by the old billing tool. It cannot be sent again, not even as a test." } })
            }
        }
        if ($TestMode -and $Run.sendState -in 'Sent', 'Sending', 'Partial') {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = "$Month has been sent to Autotask ($($Run.sendState)). Test sends are only for months not sent yet." } })
        }
        if (-not $TestMode) {
            if ($Run.reachesMonthEnd -ne $true -or $Run.totalsStable -ne $true) {
                throw [System.ArgumentException]::new("Arrow's usage for $Month may not be final yet (usage reaches $($Run.usageMax); totals confirmed by a second fetch: $($Run.totalsStable -eq $true)). Fetch it again later and send once the usage reaches the end of the month and the totals have not changed.")
            }
        }

        $State = if ($TestMode) { Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$RunKey' and RowKey eq 'run'" } else { $Run }
        if (-not $State) {
            try { Add-CIPPAzDataTableEntity @RunTable -Entity @{ PartitionKey = $RunKey; RowKey = 'run'; sendState = 'None' } } catch { Write-Information "Test run row for $Month already exists: $($_.Exception.Message)" }
            $State = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq '$RunKey' and RowKey eq 'run'"
        }
        $Now = [datetime]::UtcNow
        if ($State.sendState -eq 'Sent') {
            $Message = if ($TestMode) { "The test send of $Month finished on $($State.sentAt). Reset it (ExecAzureBillingResetTest) to send it again." } else { "$Month was already sent to Autotask on $($State.sentAt) by $($State.sentBy)." }
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = $Message } })
        }
        $Stale = $State.sendState -eq 'Sending' -and (-not $State.sendStartedAt -or [datetime]::Parse($State.sendStartedAt, $null, 'RoundtripKind') -lt $Now.AddMinutes(-15))
        if ($State.sendState -eq 'Sending' -and -not $Stale) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = "$Label is being sent (started $($State.sendStartedAt) by $($State.sentBy))." } })
        }
        if ($State.sendState) { $PriorState = $State.sendState }

        Get-AutotaskToken

        $User = if ($Headers.'x-ms-client-principal') {
            try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
        }
        $User = "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
        try {
            $null = Update-AzDataTableEntity @RunTable -Entity @{
                PartitionKey  = $RunKey
                RowKey        = 'run'
                ETag          = $State.ETag
                sendState     = 'Sending'
                sendStartedAt = $Now.ToString('o')
                sentBy        = $User
            } -OperationType UpdateMerge -ErrorAction Stop
            $Claimed = $true
        } catch {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::Conflict; Body = @{ Results = "Another send of $Label started at the same moment." } })
        }

        $ChargeTable = Get-CIPPTable -TableName 'AzBillingRunCharges'
        $Existing = @(Get-CIPPAzDataTableEntity @ChargeTable -Filter "PartitionKey eq '$RunKey'")
        $Retry = $PriorState -ne 'None' -and $Existing.Count -gt 0
        if ($Retry) {
            $AllCharges = $Existing
        } else {
            if ($Existing.Count -gt 0) { Remove-AzDataTableEntity @ChargeTable -Entity $Existing -Force }
            $Resolved = Get-AzureBillingSendCharges -Month $Month -Configuration $Configuration.AzureBilling
            if (@($Resolved.SendCharges).Count -eq 0) {
                throw [System.ArgumentException]::new("$Month has no mapped charges to send. Link the customers first.")
            }
            $AllCharges = foreach ($Send in $Resolved.SendCharges) {
                @{
                    PartitionKey     = $RunKey
                    RowKey           = $Send.chargeKey
                    status           = 'Pending'
                    customerRef      = "$($Send.customerRef)"
                    customer         = "$($Send.customer)"
                    licenseRef       = "$($Send.licenseRef)"
                    group            = "$($Send.group)"
                    groups           = @($Send.groups) -join ','
                    companyId        = "$($Send.companyId)"
                    contractId       = if ($TestMode) { $TestContractId } else { "$($Send.contractId)" }
                    mappedContractId = "$($Send.contractId)"
                    billingCodeId    = "$($Send.billingCodeId)"
                    billable         = [bool]$Send.billable
                    chargeName       = if ($TestMode) { "[TEST] $($Send.chargeName)" } else { "$($Send.chargeName)" }
                    cost             = [double]$Send.cost
                    sell             = [double]$Send.sell
                    price            = [double]$Send.price
                    pricingBasis     = 'Sell'
                    markupMethod     = "$($Send.markupMethod)"
                    datePurchased    = "$Month-28T00:00:00"
                    testMode         = $TestMode
                }
            }
            Add-CIPPAzDataTableEntity @ChargeTable -Entity @($AllCharges) -Force
        }

        $ModeText = if ($TestMode) { " in test mode (every charge goes to Autotask contract $TestContractId)" } else { '' }
        $RetryText = if ($Retry) { ', retrying the charges not sent' } else { '' }
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Sending Azure Billing for $Month to Autotask$ModeText$RetryText." -sev Info

        # From here charges may reach Autotask: an error leaves the run Sending, so the next send retries with a lookup.
        $Claimed = $false
        $Results = [System.Collections.Generic.List[object]]::new()
        $Attempted = 0
        $Failed = 0
        [decimal]$SentTotal = 0
        foreach ($Charge in $AllCharges) {
            $Name = "$($Charge.chargeName)"
            $Price = [decimal]::Round([decimal]($Charge.price -as [double]), 2, [MidpointRounding]::AwayFromZero)
            if ($Charge.status -eq 'Sent') {
                $SentTotal += $Price
                continue
            }
            $Attempted++
            $Update = @{ PartitionKey = $RunKey; RowKey = $Charge.RowKey; attemptedAt = [datetime]::UtcNow.ToString('o') }
            try {
                $ChargeId = $null
                $Verb = 'Sent'
                if ($Retry) {
                    # A charge Autotask created before the earlier attempt could record it must not be created twice.
                    $Query = @{ filter = @(@{ op = 'eq'; field = 'contractID'; value = [long]$Charge.contractId }, @{ op = 'eq'; field = 'name'; value = $Name }) } | ConvertTo-Json -Depth 5 -Compress
                    foreach ($Found in @(Get-AutotaskAPIResource -Resource ContractCharges -SearchQuery ([uri]::EscapeDataString($Query)) -ErrorAction Stop)) {
                        $Purchased = $Found.datePurchased
                        $PurchasedMonth = if ($Purchased -is [datetime]) { $Purchased.ToUniversalTime().ToString('yyyy-MM') } else { "$Purchased" -replace '^(\d{4}-\d{2}).*$', '$1' }
                        if ($PurchasedMonth -eq $Month) { $ChargeId = $Found.id; $Verb = "Found already in Autotask (charge $ChargeId):"; break }
                    }
                }
                if (-not $ChargeId) {
                    $Body = [pscustomobject]@{
                        name                = $Name
                        contractID          = [long]$Charge.contractId
                        billingCodeID       = [long]$Charge.billingCodeId
                        isBillableToCompany = [bool]$Charge.billable
                        unitCost            = [decimal]::Round([decimal]($Charge.cost -as [double]), 2, [MidpointRounding]::AwayFromZero)
                        unitPrice           = $Price
                        unitQuantity        = 1
                        datePurchased       = "$($Charge.datePurchased)"
                        chargeType          = 1
                        status              = 6
                    }
                    $Created = New-AutotaskAPIResource -Resource ContractChargesChild -ParentId $Charge.contractId -Body $Body -ErrorAction Stop
                    if (-not $Created.itemId) { throw 'Autotask did not return the new charge id.' }
                    $ChargeId = $Created.itemId
                }
                $Update.status = 'Sent'
                $Update.autotaskChargeId = "$ChargeId"
                $Update.sentAt = [datetime]::UtcNow.ToString('o')
                $Update.error = ''
                $SentTotal += $Price
                $Results.Add(@{ resultText = "$Verb $Name on contract $($Charge.contractId): `$$Price"; state = 'success' })
            } catch {
                $ErrorText = if ($_.ErrorDetails.Message) { Get-NormalizedError -Message $_.ErrorDetails.Message } else { $_.Exception.Message }
                $Update.status = 'Failed'
                $Update.error = "$ErrorText"
                $Failed++
                $Results.Add(@{ resultText = "Could not send $Name to contract $($Charge.contractId): $ErrorText"; state = 'error' })
            }
            try {
                $null = Update-AzDataTableEntity @ChargeTable -Entity $Update -OperationType UpdateMerge -Force
            } catch {
                Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Could not record Azure charge $Name ($($Update.status), Autotask id $($Update.autotaskChargeId)): $($_.Exception.Message)" -sev Error
            }
        }

        $SendState = if ($Failed -eq 0) { 'Sent' } else { 'Partial' }
        $RunUpdate = @{
            PartitionKey = $RunKey
            RowKey       = 'run'
            sendState    = $SendState
            sentAt       = [datetime]::UtcNow.ToString('o')
            sentBy       = $User
            sentTotal    = [double]$SentTotal
            chargeCount  = @($AllCharges).Count
            failedCount  = $Failed
            pricingBasis = 'Sell'
        }
        if ($TestMode) { $RunUpdate.testContractId = $TestContractId }
        $null = Update-AzDataTableEntity @RunTable -Entity $RunUpdate -OperationType UpdateMerge -Force

        $Summary = "Sent Azure Billing for $Month$ModeText`: $($Attempted - $Failed) of $Attempted charges sent, total sent `$$SentTotal."
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Summary -sev $(if ($Failed) { 'Error' } else { 'Info' })
        $Results.Insert(0, @{ resultText = $Summary; state = if ($Failed) { 'warning' } else { 'success' } })
        $StatusCode = Get-CippBulkStatusCode -Total ([Math]::Max($Attempted, 1)) -Failed $Failed
        $Body = @{
            Results   = @($Results)
            sendState = $SendState
            testMode  = $TestMode
            sentTotal = $SentTotal
        }
    } catch {
        if ($Claimed) {
            try {
                $null = Update-AzDataTableEntity @RunTable -Entity @{ PartitionKey = $RunKey; RowKey = 'run'; sendState = $PriorState } -OperationType UpdateMerge -Force
            } catch {
                Write-Information "Could not release the send of $RunKey`: $($_.Exception.Message)"
            }
        }
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Sending Azure Billing for $Month failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Sending Azure Billing for $Month failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
