function Invoke-ListContractReviewSchedule {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Returns the scheduled Contract Review setup: the review day, the Autotask ticket settings, the scheduler tasks that run the review (with their tenant, repeat, next run and last result), and the scheduled reviews of recent months.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
        $Settings = if ($ConfigRow.config) { ($ConfigRow.config | ConvertFrom-Json -Depth 10).ContractReview }

        $TaskTable = Get-CIPPTable -TableName 'ScheduledTasks'
        $Tasks = @(foreach ($Task in @(Get-CIPPAzDataTableEntity @TaskTable -Filter "PartitionKey eq 'ScheduledTask' and Command eq 'Invoke-ContractReviewScheduledRun'")) {
                $NextRun = "$($Task.ScheduledTime)" -as [long]
                $LastRun = "$($Task.ExecutedTime)" -as [long]
                # The scheduler stores a command's result as {"Results": ...}.
                $LastResult = "$($Task.Results)"
                if ($LastResult.StartsWith('{')) { try { $LastResult = "$(($LastResult | ConvertFrom-Json -ErrorAction Stop).Results ?? $LastResult)" } catch { $null = $_ } }
                [pscustomobject]@{
                    id          = $Task.RowKey
                    name        = $Task.Name
                    tenant      = "$($Task.Tenant)"
                    multiTenant = $Task.Tenant -eq 'AllTenants' -or [bool]$Task.TenantGroup
                    recurrence  = "$($Task.Recurrence)"
                    state       = "$($Task.TaskState)"
                    disabled    = $Task.Disabled -eq $true
                    nextRun     = if ($NextRun) { [DateTimeOffset]::FromUnixTimeSeconds($NextRun).UtcDateTime.ToString('o') } else { '' }
                    lastRun     = if ($LastRun) { [DateTimeOffset]::FromUnixTimeSeconds($LastRun).UtcDateTime.ToString('o') } else { '' }
                    lastResult  = $LastResult
                }
            })

        $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
        $Months = @(Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'schedule'" | Sort-Object RowKey -Descending | Select-Object -First 6)
        $StatusCode = [HttpStatusCode]::OK
        $Body = [pscustomobject]@{
            dayOfMonth = if ("$($Settings.scheduleDayOfMonth)" -as [int]) { [int]"$($Settings.scheduleDayOfMonth)" } else { 20 }
            ticket     = [pscustomobject]@{
                companyId       = "$($Settings.ticketCompanyId)"
                companyName     = "$($Settings.ticketCompanyName)"
                queueId         = "$($Settings.ticketQueueId)"
                queueName       = "$($Settings.ticketQueueName)"
                issueTypeId     = "$($Settings.ticketIssueTypeId)"
                issueTypeName   = "$($Settings.ticketIssueTypeName)"
                subIssueTypeId  = "$($Settings.ticketSubIssueTypeId)"
                subIssueName    = "$($Settings.ticketSubIssueTypeName)"
                priority        = "$($Settings.ticketPriority)"
                priorityName    = "$($Settings.ticketPriorityName)"
                titlePrefix     = "$($Settings.ticketTitlePrefix)"
            }
            tasks      = $Tasks
            months     = @(foreach ($Month in $Months) {
                    [pscustomobject]@{ month = $Month.RowKey; runId = "$($Month.runId)"; claimedAt = "$($Month.claimedAt)"; failureTicket = "$($Month.failureTicket)" }
                })
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Reading the Contract Review schedule failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Reading the Contract Review schedule failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
