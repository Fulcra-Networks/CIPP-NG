function Get-AutotaskTicketStatusRule {
    <#
    .SYNOPSIS
        The Autotask ticket statuses that drive alert ticket consolidation and auto-close.
    .DESCRIPTION
        Fulcra custom extension. Ids are from the Fulcra instance's Tickets.status picklist.

        Closed       - a ticket in one of these is done: a repeat alert raises a new ticket, and
                       auto-close leaves it alone.
        AutoComplete - when the alert clears, a ticket still in one of these is set to Complete.
                       Any other open status only gets a note, because a technician has picked it up.
                       Ready To Engage (22) is the next candidate.
        Complete     - the status auto-close sets.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param()

    @{
        Closed       = @(5, 28, 29)   # Complete, Complete - Silent, RMM Resolved
        AutoComplete = @(1)           # New
        Complete     = 5
    }
}
