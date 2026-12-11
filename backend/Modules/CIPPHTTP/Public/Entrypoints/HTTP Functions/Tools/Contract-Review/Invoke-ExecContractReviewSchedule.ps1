function Invoke-ExecContractReviewSchedule {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Manages the scheduled Contract Review. SaveSettings stores the review day and the Autotask ticket's company, queue, issue type, sub-issue type, priority and title prefix. CreateSchedule adds the scheduler task that runs the review: daily, on one tenant. TestTicket raises a test ticket in Autotask with the saved settings.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # SaveSettings, CreateSchedule or TestTicket.
    $Action = "$($Request.Body.Action)"
    if ($Action -notin 'SaveSettings', 'CreateSchedule', 'TestTicket') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'Action must be SaveSettings, CreateSchedule or TestTicket.' } })
    }
    $User = if ($Headers.'x-ms-client-principal') {
        try { ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($Headers.'x-ms-client-principal')) | ConvertFrom-Json).userDetails } catch { $null }
    }

    try {
        switch ($Action) {
            'SaveSettings' {
                # The day of the month the review runs, 1 to 31. A day past the end of a month runs on its last day.
                $Day = "$($Request.Body.dayOfMonth.value ?? $Request.Body.dayOfMonth)" -as [int]
                if (-not $Day -or $Day -lt 1 -or $Day -gt 31) { throw [System.ArgumentException]::new('The review day must be a number from 1 to 31.') }
                # Autotask company the ticket is raised for, as {label, value}.
                $Company = $Request.Body.ticketCompany
                # Autotask ticket queue, as {label, value}.
                $Queue = $Request.Body.ticketQueue
                # Autotask issue type, as {label, value}. Optional.
                $IssueType = $Request.Body.ticketIssueType
                # Autotask sub-issue type, as {label, value}. Optional.
                $SubIssueType = $Request.Body.ticketSubIssueType
                # Autotask ticket priority, as {label, value}. Required with a company.
                $Priority = $Request.Body.ticketPriority
                $Ids = @{}
                foreach ($Pair in @(@('company', $Company), @('queue', $Queue), @('issueType', $IssueType), @('subIssueType', $SubIssueType), @('priority', $Priority))) {
                    $Raw = "$($Pair[1].value ?? $Pair[1])".Trim()
                    if ($Raw -and $Raw -notmatch '^\d+$') { throw [System.ArgumentException]::new("'$Raw' is not an Autotask id. Pick the $($Pair[0]) from the list.") }
                    $Ids[$Pair[0]] = $Raw
                }
                if ($Ids.company -and -not $Ids.queue) { throw [System.ArgumentException]::new('Choose the queue the ticket goes to.') }
                if ($Ids.company -and -not $Ids.priority) { throw [System.ArgumentException]::new('Choose the priority of the ticket.') }
                if ($Ids.subIssueType -and -not $Ids.issueType) { throw [System.ArgumentException]::new('Choose the issue type the sub-issue type belongs to.') }
                $Label = { param($Value) if ($Value.label) { "$($Value.label)" } else { '' } }
                Set-ContractReviewSettings -Settings @{
                    scheduleDayOfMonth     = $Day
                    ticketCompanyId        = $Ids.company
                    ticketCompanyName      = & $Label $Company
                    ticketQueueId          = $Ids.queue
                    ticketQueueName        = & $Label $Queue
                    ticketIssueTypeId      = $Ids.issueType
                    ticketIssueTypeName    = & $Label $IssueType
                    ticketSubIssueTypeId   = $Ids.subIssueType
                    ticketSubIssueTypeName = & $Label $SubIssueType
                    ticketPriority         = $Ids.priority
                    ticketPriorityName     = & $Label $Priority
                    # Text put before the ticket title. Optional.
                    ticketTitlePrefix      = "$($Request.Body.ticketTitlePrefix)".Trim()
                }
                $Result = "Saved the scheduled review settings: the review runs on day $Day of each month."
                Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Result -sev Info
            }
            'CreateSchedule' {
                # The one tenant the task is set to. The review covers every linked tenant whichever is chosen.
                $TenantFilter = "$($Request.Body.tenantFilter.value ?? $Request.Body.tenantFilter)".Trim()
                if (-not $TenantFilter -or $TenantFilter -eq 'AllTenants' -or $TenantFilter -like 'group:*' -or $Request.Body.tenantFilter.type -eq 'Group') {
                    throw [System.ArgumentException]::new('Choose one tenant. All Tenants or a tenant group would run the review once per tenant and open one ticket per client.')
                }
                $Tenant = Get-Tenants -TenantFilter $TenantFilter
                if (-not $Tenant) { throw [System.Management.Automation.ItemNotFoundException]::new("There is no tenant $TenantFilter.") }
                $TaskTable = Get-CIPPTable -TableName 'ScheduledTasks'
                $Existing = @(Get-CIPPAzDataTableEntity @TaskTable -Filter "PartitionKey eq 'ScheduledTask' and Command eq 'Invoke-ContractReviewScheduledRun'" -Property PartitionKey, RowKey, Name)
                if ($Existing.Count) { throw [System.ArgumentException]::new("The scheduler already has a contract review task ($($Existing[0].Name)). Edit that one in the scheduler.") }
                # First check today at 14:00 UTC, or tomorrow if that has passed.
                $First = [datetime]::UtcNow.Date.AddHours(14)
                if ($First -le [datetime]::UtcNow) { $First = $First.AddDays(1) }
                $Result = Add-CIPPScheduledTask -Hidden $false -Headers $Headers -Task ([pscustomobject]@{
                        Name          = 'Contract Review (monthly)'
                        Command       = [pscustomobject]@{ value = 'Invoke-ContractReviewScheduledRun'; label = 'Invoke-ContractReviewScheduledRun' }
                        Parameters    = [pscustomobject]@{}
                        Recurrence    = '1d'
                        ScheduledTime = [int64]($First - [datetime]'1970-01-01').TotalSeconds
                        TenantFilter  = $Tenant.defaultDomainName
                    })
                if ("$Result" -like 'Error*') { throw "$Result" }
            }
            'TestTicket' {
                $Result = New-ContractReviewTicket -Test -RequestedBy "$($User ?? $Headers.'x-ms-client-principal-name' ?? 'CIPP')"
                if ($Result -like 'No ticket raised*') { throw [System.ArgumentException]::new($Result) }
                if ($Result -notlike 'Raised*') { throw "$Result" }
            }
        }
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Result = "$($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Contract Review schedule ($Action) failed: $Result" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Result }
        })
}
