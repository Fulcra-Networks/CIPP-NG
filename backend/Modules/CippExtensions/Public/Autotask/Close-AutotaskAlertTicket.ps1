function Close-AutotaskAlertTicket {
    <#
    .SYNOPSIS
        Notes and, where allowed, completes the Autotask ticket an alert raised once the alert has cleared.
    .DESCRIPTION
        Fulcra custom extension, called by Close-CippExtAlertTicket. Every open ticket gets an internal
        note. Only a ticket still in an AutoComplete status (Get-AutotaskTicketStatusRule) is set to
        Complete; one a technician has picked up is left open for them.

        Returns AlreadyClosed, Completed or NoteOnly. Throws on API failure so the caller retries.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$TicketId,
        [string]$AlertName,
        $Configuration
    )

    $Rules = Get-AutotaskTicketStatusRule
    Get-AutotaskToken -Configuration $Configuration
    $Ticket = Get-AutotaskAPIResource -Resource Tickets -ID $TicketId -ErrorAction Stop
    if (-not $Ticket.id) { throw "Autotask ticket $TicketId could not be read." }
    if ([int]$Ticket.status -in $Rules.Closed) { return 'AlreadyClosed' }

    $Complete = [int]$Ticket.status -in $Rules.AutoComplete
    $Text = if ($Complete) {
        "CIPP: the alert condition for $AlertName has cleared, so this ticket was completed automatically."
    } else {
        "CIPP: the alert condition for $AlertName has cleared. The ticket was left open because it is already being worked."
    }
    $Note = [pscustomobject]@{
        TicketID    = [long]$TicketId
        Title       = 'Alert cleared'
        Description = $Text
        NoteType    = 3   # Task Notes
        Publish     = 1   # All Autotask Users (internal)
    }
    $null = New-AutotaskAPIResource -Resource TicketNotesChild -ParentId $TicketId -Body $Note -ErrorAction Stop
    if (-not $Complete) { return 'NoteOnly' }

    $null = Set-AutotaskAPIResource -Resource Tickets -ID $TicketId -body ([pscustomobject]@{ status = $Rules.Complete; resolution = $Text }) -ErrorAction Stop
    'Completed'
}
