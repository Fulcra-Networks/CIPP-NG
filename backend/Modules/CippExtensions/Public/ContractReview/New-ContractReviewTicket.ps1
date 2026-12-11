function New-ContractReviewTicket {
    <#
    .SYNOPSIS
        Raises the Autotask ticket for a scheduled Contract Review: its summary, a review that failed, or a test.
    .DESCRIPTION
        The company, queue, issue type, sub-issue type, priority and title prefix come from the Contract Review
        settings (Settings tab). The ticket is a Service Request with status New, unassigned. A priority left empty
        uses the Autotask default priority. Returns one line saying what happened and never throws.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Run')]
    param (
        # The finished run to summarise.
        [Parameter(Mandatory = $true, ParameterSetName = 'Run')][Parameter(ParameterSetName = 'Failed')][string]$RunId,
        # Why the scheduled review did not finish. With RunId, the run that failed.
        [Parameter(Mandatory = $true, ParameterSetName = 'Failed')][string]$Failure,
        # Send a test ticket with sample text.
        [Parameter(Mandatory = $true, ParameterSetName = 'Test')][switch]$Test,
        # Who asked for the test ticket.
        [Parameter(ParameterSetName = 'Test')][string]$RequestedBy,
        # The Contract Review settings. Defaults to the stored ones.
        $Settings
    )

    $MaxDescription = 8000
    $MaxTitle = 255
    try {
        if ($null -eq $Settings) {
            $Table = Get-CIPPTable -TableName Extensionsconfig
            $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
            $Settings = if ($ConfigRow.config) { ($ConfigRow.config | ConvertFrom-Json -Depth 10).ContractReview }
        }
        $CompanyId = "$($Settings.ticketCompanyId)" -as [long]
        $QueueId = "$($Settings.ticketQueueId)" -as [long]
        if ($null -eq $CompanyId -or "$($Settings.ticketCompanyId)" -eq '' -or -not $QueueId) {
            return 'No ticket raised: choose the Autotask company and queue for the ticket on the Contract Review Settings tab.'
        }

        $CippHost = try { Get-CIPPHostname } catch { $null }
        $Prefix = "$($Settings.ticketTitlePrefix)".Trim()
        if ($Prefix) { $Prefix = "$Prefix " }
        $Lines = [System.Collections.Generic.List[string]]::new()
        if ($Test) {
            $Title = "$($Prefix)Contract Review: test ticket"
            $Lines.Add('This is a test ticket from Contract Review in CIPP. It checks the ticket settings on the Contract Review Settings tab. Close it when you have seen it.')
            if ($RequestedBy) { $Lines.Add("Sent by $RequestedBy.") }
        } else {
            $Run = if ($RunId) {
                $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
                Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey eq '$RunId'"
            }
            $Month = if ($Run.scheduleMonth) { $Run.scheduleMonth } else { [datetime]::UtcNow.ToString('yyyy-MM') }
            if ($Failure) {
                $Title = "$($Prefix)Contract Review $($Month): the scheduled review did not finish"
                $Lines.Add('The scheduled contract review did not finish, so there are no results for this month yet.')
                $Lines.Add("Reason: $Failure")
                $Lines.Add('Run the review again from Tools > Contract Review in CIPP. If it fails again, check the CIPP logbook.')
            } else {
                $Summary = Get-ContractReviewRunSummary -RunId $RunId
                $Open = $Summary.Changes.New + $Summary.Changes['Still open']
                $Title = "$($Prefix)Contract Review $($Month): $($Summary.Changes.New) new, $Open open, $($Summary.ByStatus.Error) errors"
                $Lines.Add("The scheduled contract review finished. It compared Autotask contract units in effect on $($Run.compareDate) with $($Run.tenantCount) linked tenants and the licenses of every tenant.")
                $Lines.Add('')
                $Since = if ($Summary.PreviousRunAt) { "since the review of $(([datetime]$Summary.PreviousRunAt).ToUniversalTime().ToString('yyyy-MM-dd'))" } else { '(no earlier review to compare with)' }
                $Lines.Add("Changes $($Since):")
                foreach ($Name in $Summary.Changes.Keys) { $Lines.Add("  $($Name): $($Summary.Changes[$Name])") }
                $Lines.Add("  Acknowledged (hidden until they change): $($Summary.Acknowledged)")
                $Lines.Add('')
                $Lines.Add('Findings by status:')
                foreach ($Name in $Summary.ByStatus.Keys) { $Lines.Add("  $($Name): $($Summary.ByStatus[$Name])") }
                if ($Summary.Errors.Count) {
                    $Lines.Add('')
                    $Lines.Add('These checks did not run, so their results are missing:')
                    foreach ($ErrorLine in @($Summary.Errors | Select-Object -First 20)) { $Lines.Add("  - $ErrorLine") }
                    if ($Summary.Errors.Count -gt 20) { $Lines.Add("  ...and $($Summary.Errors.Count - 20) more.") }
                }
            }
            $Lines.Add('')
            if ($RunId -and $CippHost) {
                $Lines.Add("Open the review: https://$CippHost/tools/contract-review/run?runId=$RunId")
            } else {
                $Lines.Add('Open Tools > Contract Review in CIPP to see the review.')
            }
        }

        $Body = $Lines -join "`n"
        if ($Body.Length -gt $MaxDescription) {
            $Suffix = "`n...[cut short: open the review in CIPP for the rest]"
            $Body = $Body.Substring(0, $MaxDescription - $Suffix.Length) + $Suffix
        }
        if ($Title.Length -gt $MaxTitle) { $Title = $Title.Substring(0, $MaxTitle - 3) + '...' }

        Get-AutotaskToken
        $Priority = "$($Settings.ticketPriority)" -as [int]
        if (-not $Priority) {
            $Fields = @(Get-AutotaskTicketFieldPicklists)
            $Priority = @(foreach ($Value in @($Fields.Where({ $_.name -eq 'priority' }, 'First').picklistValues)) { if ($Value.isDefaultValue -and $Value.isActive) { [int]$Value.value } })[0]
            if (-not $Priority) { throw 'Autotask has no default ticket priority. Choose a priority on the Contract Review Settings tab.' }
        }
        $Ticket = [ordered]@{
            Id          = 0
            CompanyID   = $CompanyId
            Title       = $Title
            Description = $Body
            Status      = 1   # New
            Priority    = $Priority
            TicketType  = 1   # Service Request
            QueueID     = $QueueId
        }
        if ("$($Settings.ticketIssueTypeId)" -as [int]) { $Ticket.IssueType = [int]"$($Settings.ticketIssueTypeId)" }
        if ("$($Settings.ticketSubIssueTypeId)" -as [int]) { $Ticket.SubIssueType = [int]"$($Settings.ticketSubIssueTypeId)" }

        if (-not $PSCmdlet.ShouldProcess("Autotask company $CompanyId", 'Create ticket')) { return "Would raise the Autotask ticket '$Title'." }
        $Created = New-AutotaskAPIResource -Resource Tickets -Body ([pscustomobject]$Ticket) -ErrorAction Stop
        if (-not $Created.itemId) { throw 'Autotask accepted the request but returned no ticket id.' }
        $Label = "id $($Created.itemId)"
        try {
            $Number = (Get-AutotaskAPIResource -Resource Tickets -ID $Created.itemId -ErrorAction Stop).ticketNumber
            if ($Number) { $Label = "$Number (id $($Created.itemId))" }
        } catch { $null = $_ }
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Raised Autotask ticket $Label for the contract review." -sev Info
        return "Raised Autotask ticket $Label."
    } catch {
        $Message = if ($_.ErrorDetails.Message) { Get-NormalizedError -Message $_.ErrorDetails.Message } else { $_.Exception.Message }
        Write-LogMessage -API 'ContractReview' -tenant 'none' -message "Raising the Contract Review Autotask ticket failed: $Message" -sev Error
        return "Failed to raise the Autotask ticket: $Message"
    }
}
