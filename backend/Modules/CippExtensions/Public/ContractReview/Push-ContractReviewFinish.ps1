function Push-ContractReviewFinish {
    <#
    .SYNOPSIS
        Post-execution for a Contract Review run: records the counts and marks the run complete.
    .DESCRIPTION
        A tenant with no findings did not finish its review, so it gets an Error finding instead of failing the run.
        The same goes for the License Review. A scheduled run then raises its Autotask ticket, once, also when
        finishing the run fails.
    .FUNCTIONALITY
        Entrypoint
    #>
    [CmdletBinding()]
    param($Item)

    $Parameters = $Item.Parameters
    $RunId = [string]$Parameters.RunId
    $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
    try {
        $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
        $Rows = @(Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$RunId'" -Property PartitionKey, RowKey, section, status, tenantId, checkId, check)
        $Reviewed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $LicenseRows = 0
        $Counts = @{ OK = 0; Mismatch = 0; Review = 0; Info = 0; Error = 0 }
        foreach ($Row in $Rows) {
            if ($Row.section -eq 'License Review') { $LicenseRows++ } elseif ($Row.tenantId) { [void]$Reviewed.Add([string]$Row.tenantId) }
            if ($Counts.ContainsKey([string]$Row.status)) { $Counts[[string]$Row.status]++ }
        }

        $Lookup = $null
        $Missing = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($CustomerId in @($Parameters.CustomerIds)) {
            if (-not $CustomerId -or $Reviewed.Contains([string]$CustomerId)) { continue }
            if ($null -eq $Lookup) { $Lookup = Get-CIPPTenantLookup }
            $Missing.Add((New-ContractReviewFinding -RunId $RunId -Section 'User Service Review' -Scope "$($Lookup["$CustomerId"].displayName ?? $CustomerId)" `
                        -TenantId $CustomerId -Subject $CustomerId -CheckId 'TenantFailed' -Check 'Review failed' -Status Error `
                        -Detail 'The review for this tenant did not finish.' -Action 'Run the review again. If it fails again, check the logbook.'))
        }
        if ($LicenseRows -eq 0) {
            $Missing.Add((New-ContractReviewFinding -RunId $RunId -Section 'License Review' -Scope 'All tenants' -Subject 'all' `
                        -CheckId 'LicenseReviewFailed' -Check 'Review failed' -Status Error `
                        -Detail 'The license review did not finish.' -Action 'Run the review again. If it fails again, check the logbook.'))
        }
        if ($Missing.Count) {
            Add-CIPPAzDataTableEntity @FindingTable -Entity @($Missing) -Force
            $Counts.Error = $Counts.Error + $Missing.Count
        }

        # An acknowledgement ends when its finding is resolved, so the finding is not hidden if it ever comes back.
        try {
            $AckTable = Get-CIPPTable -TableName 'ContractReviewAcknowledgements'
            $Acks = @(Get-CIPPAzDataTableEntity @AckTable -Filter "PartitionKey eq 'finding'")
            if ($Acks.Count) {
                $All = @($Rows; foreach ($Entity in $Missing) { [pscustomobject]$Entity })
                foreach ($Item in @(Compare-ContractReviewFindings -Current $All -Previous $Acks)) {
                    if ($Item.Change -ne 'Resolved' -or $Item.Previous.resolvedAt) { continue }
                    Add-CIPPAzDataTableEntity @AckTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'finding'; RowKey = "$($Item.Previous.RowKey)"; resolvedAt = [datetime]::UtcNow.ToString('o') }
                }
            }
        } catch {
            $ErrorMessage = Get-CippException -Exception $_
            Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Updating the acknowledged Contract Review findings failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        }

        $Oldest = $null
        foreach ($Type in 'Groups', 'Users', 'LicenseOverview') {
            foreach ($CountRow in @(Get-CIPPDbItem -TenantFilter 'allTenants' -Type $Type -CountsOnly)) {
                if (-not $CountRow.Timestamp) { continue }
                $At = ([datetimeoffset]$CountRow.Timestamp).UtcDateTime
                if ($null -eq $Oldest -or $At -lt $Oldest) { $Oldest = $At }
            }
        }

        Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{
            PartitionKey  = 'run'
            RowKey        = $RunId
            state         = 'Complete'
            finishedAt    = [datetime]::UtcNow.ToString('o')
            countOK       = $Counts.OK
            countMismatch = $Counts.Mismatch
            countReview   = $Counts.Review
            countInfo     = $Counts.Info
            countError    = $Counts.Error
            cacheAsOf     = if ($Oldest) { $Oldest.ToString('o') } else { '' }
        }
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Contract Review run $RunId finished: $($Counts.OK) OK, $($Counts.Mismatch) mismatch, $($Counts.Review) to review, $($Counts.Info) info, $($Counts.Error) errors." -sev Info
        $Failure = $null
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Finishing Contract Review run $RunId failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{
            PartitionKey = 'run'
            RowKey       = $RunId
            state        = 'Failed'
            finishedAt   = [datetime]::UtcNow.ToString('o')
            error        = "$($ErrorMessage.NormalizedError)"
        }
        $Failure = "Finishing the review failed: $($ErrorMessage.NormalizedError)"
    }

    try {
        $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey eq '$RunId'" -Property PartitionKey, RowKey, trigger, ticketResult
        if ($Run.trigger -eq 'Scheduled' -and -not $Run.ticketResult) {
            $TicketResult = if ($Failure) { New-ContractReviewTicket -RunId $RunId -Failure $Failure } else { New-ContractReviewTicket -RunId $RunId }
            Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'run'; RowKey = $RunId; ticketResult = "$TicketResult" }
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Raising the ticket for scheduled Contract Review run $RunId failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
    }
}
