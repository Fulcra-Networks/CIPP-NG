function Invoke-ContractReviewScheduledRun {
    <#
    .SYNOPSIS
        Runs the monthly contract review on the chosen day and raises an Autotask ticket with the results.
    .DESCRIPTION
        Schedule this to repeat every day on one tenant (Create schedule on the Contract Review Settings tab does).
        On the review day set on the Settings tab, or at the first daily check after it, it reviews every linked
        client, whichever tenant the task is set to, and raises one Autotask ticket when the review finishes. On other
        days it does nothing, and it never runs twice in one month.
    .PARAMETER DayOfMonth
        Overrides the review day set on the Settings tab, 1 to 31. Leave empty to use the setting.
    .PARAMETER TenantFilter
        Set by the scheduler. The review is not limited to this tenant.
    #>
    [CmdletBinding()]
    param (
        [int]$DayOfMonth,
        [string]$TenantFilter
    )

    try {
        if (-not $DayOfMonth) {
            $Table = Get-CIPPTable -TableName Extensionsconfig
            $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
            $Setting = if ($ConfigRow.config) { ($ConfigRow.config | ConvertFrom-Json -Depth 10).ContractReview.scheduleDayOfMonth }
            $DayOfMonth = if ("$Setting" -as [int]) { [int]"$Setting" } else { 20 }
        }
        # The scheduler keeps the running task's id in CIPPCore; read it to refuse an All Tenants task.
        $Core = Get-Module CIPPCore
        $TaskId = if ($Core) { & $Core { "$($script:CippScheduledTaskIdStorage.Value)" } }
        Invoke-ContractReviewScheduledCheck -DayOfMonth $DayOfMonth -TaskId $TaskId
    } catch {
        $Message = $_.Exception.Message
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "The scheduled contract review check failed: $Message" -sev Error
        "The scheduled contract review check failed: $Message"
    }
}
