function Invoke-ContractReviewScheduledCheck {
    <#
    .SYNOPSIS
        The daily check behind the scheduled Contract Review: starts this month's review on its day, once.
    .DESCRIPTION
        Called by Invoke-ContractReviewScheduledRun. The scheduler has no monthly repeat, so the task runs daily and
        this starts the review on DayOfMonth (the last day of a shorter month), or at the first check after it.
        A month is claimed in ContractReviewRuns (partition 'schedule', row yyyy-MM) before the review starts, so two
        checks, two tasks or a retry cannot start a second review that month. A review that failed to start or did
        not finish raises a ticket saying so, once; it is not retried. Always returns one line for the task's result.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [int]$DayOfMonth = 20,
        # The scheduled task running this check, to refuse an All Tenants or tenant group task.
        [string]$TaskId,
        [datetime]$Now = [datetime]::UtcNow
    )

    if ($TaskId) {
        $TaskTable = Get-CIPPTable -TableName 'ScheduledTasks'
        $Task = Get-CIPPAzDataTableEntity @TaskTable -Filter "PartitionKey eq 'ScheduledTask' and RowKey eq '$(ConvertTo-CIPPODataFilterValue -Value $TaskId)'" -Property PartitionKey, RowKey, Tenant, TenantGroup
        if ($Task -and ($Task.Tenant -eq 'AllTenants' -or $Task.TenantGroup)) {
            return 'Not run: this task is set to All Tenants or a tenant group, so it would run once per tenant and open one ticket per client. Edit the task and choose a single tenant. The review still covers every linked client.'
        }
    }

    if ($DayOfMonth -lt 1 -or $DayOfMonth -gt 31) { return "Not run: DayOfMonth must be between 1 and 31, not $DayOfMonth." }
    $Today = $Now.Date
    $DueDate = [datetime]::new($Today.Year, $Today.Month, [Math]::Min($DayOfMonth, [datetime]::DaysInMonth($Today.Year, $Today.Month)))
    $NextMonth = $DueDate.AddDays(1 - $DueDate.Day).AddMonths(1)
    $NextDue = [datetime]::new($NextMonth.Year, $NextMonth.Month, [Math]::Min($DayOfMonth, [datetime]::DaysInMonth($NextMonth.Year, $NextMonth.Month)))
    if ($Today -lt $DueDate) { return "Not due: the next contract review runs on $($DueDate.ToString('yyyy-MM-dd'))." }

    $Month = $Today.ToString('yyyy-MM')
    $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
    $ClaimFilter = "PartitionKey eq 'schedule' and RowKey eq '$Month'"
    $Claim = Get-CIPPAzDataTableEntity @RunTable -Filter $ClaimFilter
    if ($Claim) {
        $Run = if ($Claim.runId) { Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey eq '$($Claim.runId)'" -Property PartitionKey, RowKey, state, startedAt }
        if ($Run.state -eq 'Complete') {
            return "Already reviewed this month (run $($Run.RowKey)). The next contract review runs on $($NextDue.ToString('yyyy-MM-dd'))."
        }
        $Started = if ($Run.startedAt) { [datetime]$Run.startedAt } elseif ($Claim.claimedAt) { [datetime]$Claim.claimedAt } else { $Now }
        $Stuck = $Run.state -ne 'Failed' -and $Started.ToUniversalTime() -lt $Now.AddHours(-6)
        if ($Run.state -eq 'Failed' -or $Claim.failureTicket) {
            return "This month's scheduled review did not finish and a ticket was raised. Run it again from Tools > Contract Review. The next scheduled review runs on $($NextDue.ToString('yyyy-MM-dd'))."
        }
        if (-not $Stuck) { return "This month's contract review started at $($Started.ToUniversalTime().ToString('yyyy-MM-dd HH:mm')) UTC and is still running." }
        $Reason = if ($Run) { 'It was still running after 6 hours.' } else { 'It was claimed but never started.' }
        $TicketParams = @{ Failure = $Reason }
        if ($Run) { $TicketParams.RunId = $Run.RowKey }
        $TicketResult = New-ContractReviewTicket @TicketParams
        Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'schedule'; RowKey = $Month; failureTicket = $TicketResult }
        if ($Run) { Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'run'; RowKey = $Run.RowKey; state = 'Failed'; finishedAt = $Now.ToString('o'); error = $Reason } }
        return "This month's contract review did not finish. $Reason $TicketResult"
    }

    $Since = $Now.AddMinutes(-30).ToString('o')
    $Running = @(Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and state eq 'Running' and startedAt ge '$Since'" -Property PartitionKey, RowKey, startedBy)
    if ($Running.Count) {
        return "Not started: a review started by $($Running[0].startedBy) is still running. This month's review starts at the next check."
    }

    try {
        Add-CIPPAzDataTableEntity @RunTable -OperationType Add -Entity @{ PartitionKey = 'schedule'; RowKey = $Month; claimedAt = $Now.ToString('o'); dayOfMonth = $DayOfMonth; taskId = "$TaskId" }
    } catch {
        if (Get-CIPPAzDataTableEntity @RunTable -Filter $ClaimFilter) { return "Not started: another check already started this month's review." }
        throw
    }

    $CompareDate = [datetime]::new($Today.Year, $Today.Month, 1).AddMonths(1)
    try {
        $Started = Start-ContractReviewRun -CompareDate $CompareDate -StartedBy 'Scheduled review' -Trigger Scheduled -ScheduleMonth $Month
    } catch {
        $Message = $_.Exception.Message
        $TicketResult = New-ContractReviewTicket -Failure "It could not start: $Message"
        Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'schedule'; RowKey = $Month; failureTicket = $TicketResult }
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "The scheduled contract review could not start: $Message" -sev Error
        return "The contract review could not start: $Message $TicketResult"
    }
    Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'schedule'; RowKey = $Month; runId = $Started.RunId }
    Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Started the scheduled contract review for $Month (run $($Started.RunId))." -sev Info
    "Started this month's contract review of $($Started.TenantCount) linked tenants, comparing contract units in effect on $($Started.CompareDate) (run $($Started.RunId)). A ticket is raised in Autotask when it finishes."
}
