function Start-ContractReviewRun {
    <#
    .SYNOPSIS
        Starts a Contract Review run in the background and returns its run id.
    .DESCRIPTION
        Used by the Run button (ExecContractReviewRun) and the scheduled review. Writes the run row, then queues one
        review per linked tenant plus the License Review; Push-ContractReviewFinish completes the run. A run that
        could not be queued is marked Failed and the error is thrown.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        # Compare the contract units in effect on this date.
        [Parameter(Mandatory = $true)][datetime]$CompareDate,
        # Who started it, shown on the Runs tab.
        [string]$StartedBy = 'CIPP',
        # Manual or Scheduled. A scheduled run raises an Autotask ticket when it finishes.
        [ValidateSet('Manual', 'Scheduled')][string]$Trigger = 'Manual',
        # yyyy-MM: the month a scheduled run is for.
        [string]$ScheduleMonth
    )

    $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
    $RunId = ([datetime]::MaxValue.Ticks - [datetime]::UtcNow.Ticks).ToString('D19')
    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
        $Config = if ($ConfigRow.config) { $ConfigRow.config | ConvertFrom-Json -Depth 10 }
        $Settings = $Config.ContractReview
        $LinkTable = Get-CIPPTable -TableName 'ContractReviewLinks'
        $CustomerIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($Link in @(Get-CIPPAzDataTableEntity @LinkTable -Property PartitionKey, RowKey, enabled)) {
            if ($Link.enabled -ne $false) { [void]$CustomerIds.Add([string]$Link.PartitionKey) }
        }

        $CompareLabel = $CompareDate.ToString('yyyy-MM-dd')
        $TodayLabel = [datetime]::UtcNow.Date.ToString('yyyy-MM-dd')
        $Run = @{
            PartitionKey  = 'run'
            RowKey        = $RunId
            state         = 'Running'
            compareDate   = $CompareLabel
            startedAt     = [datetime]::UtcNow.ToString('o')
            startedBy     = $StartedBy
            tenantCount   = $CustomerIds.Count
            sopUrl        = "$($Settings.sopUrl)"
            trigger       = $Trigger
            schemaVersion = 1
        }
        if ($ScheduleMonth) { $Run.scheduleMonth = $ScheduleMonth }
        Add-CIPPAzDataTableEntity @RunTable -Force -Entity $Run

        $CategoryIds = @(foreach ($Id in @("$($Settings.ciCategoryIds)" -split '[,\s]+')) { if ($Id -as [long]) { [long]$Id } })
        # N-central device classes counted as workstations: a list, or one comma-separated string.
        $DeviceClasses = @(foreach ($Value in @($Settings.ncentralDeviceClasses)) { foreach ($Class in "$Value" -split ',') { if ($Class.Trim()) { $Class.Trim() } } })
        if (-not $DeviceClasses.Count) { $DeviceClasses = @('Workstations - Windows', 'Laptop - Windows') }
        $Ncentral = [pscustomobject]@{
            Enabled       = $Config.NCentral.Enabled -eq $true
            ApiHost       = "$($Config.NCentral.ApiHost)"
            DeviceClasses = $DeviceClasses
        }
        $Batch = @(
            foreach ($CustomerId in $CustomerIds) {
                [pscustomobject]@{
                    FunctionName = 'ContractReviewTenant'
                    RunId        = $RunId
                    CustomerId   = $CustomerId
                    CompareDate  = $CompareLabel
                    Today        = $TodayLabel
                    CategoryIds  = $CategoryIds
                    Ncentral     = $Ncentral
                }
            }
            [pscustomobject]@{
                FunctionName = 'ContractReviewLicenses'
                RunId        = $RunId
                LicenseNotes = @(foreach ($Note in @($Settings.licenseNotes)) { if ($Note.match) { @{ match = "$($Note.match)"; note = "$($Note.note)" } } })
            }
        )
        $null = Start-CIPPOrchestrator -InputObject ([pscustomobject]@{
                OrchestratorName = "ContractReview_$RunId"
                Batch            = $Batch
                SkipLog          = $true
                PostExecution    = @{
                    FunctionName = 'ContractReviewFinish'
                    Parameters   = @{ RunId = $RunId; CustomerIds = @($CustomerIds) }
                }
            })
    } catch {
        $Failure = $_
        try { Add-CIPPAzDataTableEntity @RunTable -OperationType UpsertMerge -Entity @{ PartitionKey = 'run'; RowKey = $RunId; state = 'Failed'; finishedAt = [datetime]::UtcNow.ToString('o'); error = "$($Failure.Exception.Message)" } } catch { $null = $_ }
        throw $Failure
    }

    [pscustomobject]@{
        RunId       = $RunId
        TenantCount = $CustomerIds.Count
        CompareDate = $CompareLabel
    }
}
