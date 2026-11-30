# Pester tests for the Autotask auto-close path (Fulcra custom): Close-AutotaskAlertTicket, and the Autotask
# branch of Close-CippExtAlertTicket. Every open ticket gets a note; only a New ticket is set to Complete.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-CIPPTable { param([string]$TableName) }
    function Get-CIPPAzDataTableEntity { param($TableName, $Filter) }
    function Update-CIPPAzDataTableEntity { param($TableName, $Entity) }
    function Remove-CIPPAzDataTableEntity { param($TableName, $Entity, [switch]$Force) }
    function Get-Tenants { param($TenantFilter) }
    function Get-StringHash { param($String) }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippException { param($Exception) }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData) }
    function Get-AutotaskToken { param($Configuration, [switch]$Force) }
    function Get-AutotaskAPIResource { [CmdletBinding()] param($Resource, $ID) }
    function New-AutotaskAPIResource { [CmdletBinding()] param($Resource, $Body, $ParentId) }
    function Set-AutotaskAPIResource { [CmdletBinding()] param($Resource, $ID, $body) }

    . (Join-Path $BackendRoot 'Modules/CippExtensions/Public/Autotask/Get-AutotaskTicketStatusRule.ps1')
    . (Join-Path $BackendRoot 'Modules/CippExtensions/Public/Autotask/Close-AutotaskAlertTicket.ps1')
    . (Join-Path $BackendRoot 'Modules/CippExtensions/Public/Close-CippExtAlertTicket.ps1')
    . (Join-Path $BackendRoot 'Modules/CIPPCore/Public/ConvertTo-CIPPODataFilterValue.ps1')
}

Describe 'Close-AutotaskAlertTicket' {
    BeforeEach {
        $script:Status = 1
        $script:Note = $null
        $script:Patch = $null
        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource { [pscustomobject]@{ id = 900; status = $script:Status } }
        Mock New-AutotaskAPIResource { $script:Note = $Body; [pscustomobject]@{ itemId = 1 } }
        Mock Set-AutotaskAPIResource { $script:Patch = $body }
    }

    It 'notes and completes a ticket still in New' {
        Close-AutotaskAlertTicket -TicketId 900 -AlertName 'Risky sign-ins' | Should -Be 'Completed'

        $script:Note.TicketID | Should -Be 900
        $script:Note.NoteType | Should -Be 3
        $script:Note.Publish | Should -Be 1
        $script:Note.Description | Should -BeLike '*Risky sign-ins*completed automatically*'
        $script:Patch.status | Should -Be 5
        $script:Patch.resolution | Should -Not -BeNullOrEmpty
        Should -Invoke Set-AutotaskAPIResource -ParameterFilter { $Resource -eq 'Tickets' -and $ID -eq 900 }
    }

    It 'only notes a ticket that is already being worked' -TestCases @(@{ S = 8 }, @{ S = 22 }, @{ S = 7 }) {
        $script:Status = $S
        Close-AutotaskAlertTicket -TicketId 900 -AlertName 'A' | Should -Be 'NoteOnly'
        $script:Note.Description | Should -BeLike '*left open*'
        Should -Invoke Set-AutotaskAPIResource -Times 0
    }

    It 'leaves a closed ticket alone' -TestCases @(@{ S = 5 }, @{ S = 28 }, @{ S = 29 }) {
        $script:Status = $S
        Close-AutotaskAlertTicket -TicketId 900 -AlertName 'A' | Should -Be 'AlreadyClosed'
        Should -Invoke New-AutotaskAPIResource -Times 0
        Should -Invoke Set-AutotaskAPIResource -Times 0
    }

    It 'throws when the ticket cannot be read, so the caller retries' {
        Mock Get-AutotaskAPIResource { }
        { Close-AutotaskAlertTicket -TicketId 900 -AlertName 'A' } | Should -Throw '*could not be read*'
    }
}

Describe 'Close-CippExtAlertTicket - Autotask' {
    BeforeEach {
        $script:Result = 'Completed'
        $script:Mapped = '123'
        $script:Row = [pscustomobject]@{ PartitionKey = 'Autotask'; RowKey = '123-hash'; TicketID = '900'; ClearRuns = 1 }
        $script:Config = @{ Autotask = @{ Enabled = $true; ConsolidateTickets = $true; CloseResolvedTickets = $true } }
        Mock Get-CIPPTable { param([string]$TableName) @{ TableName = $TableName } }
        Mock Get-CIPPAzDataTableEntity {
            param($TableName, $Filter)
            switch ($TableName) {
                'Extensionsconfig' { [pscustomobject]@{ config = ($script:Config | ConvertTo-Json -Depth 5) } }
                'CippMapping' { if ($script:Mapped) { [pscustomobject]@{ IntegrationId = $script:Mapped } } }
                'PSATickets' { $script:Row }
            }
        }
        Mock Get-Tenants { [pscustomobject]@{ customerId = 'tenant-guid' } }
        Mock Get-StringHash { 'hash' }
        Mock Get-CippException { @{} }
        Mock Update-CIPPAzDataTableEntity { }
        Mock Remove-CIPPAzDataTableEntity { }
        Mock Write-LogMessage { }
        Mock Close-AutotaskAlertTicket { $script:Result }
    }

    It 'completes the ticket and stops tracking it on the second clean run' {
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'contoso.com|task1' -AlertName 'A' -ResolvedCount 0

        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Filter -like "PartitionKey eq 'AutotaskMapping'*" }
        Should -Invoke Close-AutotaskAlertTicket -Times 1 -ParameterFilter { $TicketId -eq '900' }
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 1
        Should -Invoke Write-LogMessage -ParameterFilter { $message -like 'Closed Autotask ticket 900*' }
    }

    It 'only marks the ticket on the run that resolves the last items' {
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'k' -AlertName 'A' -ResolvedCount 2

        Should -Invoke Update-CIPPAzDataTableEntity -ParameterFilter { $Entity.ClearRuns -eq 1 }
        Should -Invoke Close-AutotaskAlertTicket -Times 0
    }

    It 'keeps tracking a ticket that was only noted, and resets its clear count' {
        $script:Result = 'NoteOnly'
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'k' -AlertName 'A' -ResolvedCount 0

        Should -Invoke Update-CIPPAzDataTableEntity -ParameterFilter { $Entity.ClearRuns -eq 0 -and $Entity.RowKey -eq '123-hash' }
        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0
    }

    It 'stops tracking a ticket someone already closed' {
        $script:Result = 'AlreadyClosed'
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'k' -AlertName 'A' -ResolvedCount 0

        Should -Invoke Remove-CIPPAzDataTableEntity -Times 1
        Should -Invoke Write-LogMessage -ParameterFilter { $message -like '*already closed*' }
    }

    It 'looks under company 0 for an unmapped tenant' {
        $script:Mapped = $null
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'k' -AlertName 'A' -ResolvedCount 0

        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Filter -like "*RowKey eq '0-hash'*" }
    }

    It 'keeps the row and warns when Autotask fails' {
        Mock Close-AutotaskAlertTicket { throw 'API Error: boom' }
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'k' -AlertName 'A' -ResolvedCount 0

        Should -Invoke Remove-CIPPAzDataTableEntity -Times 0
        Should -Invoke Write-LogMessage -ParameterFilter { $sev -eq 'Warning' -and $message -like '*try again*' }
    }

    It 'does nothing unless close is switched on' -TestCases @(
        @{ Key = 'CloseResolvedTickets' }, @{ Key = 'ConsolidateTickets' }, @{ Key = 'Enabled' }
    ) {
        $script:Config.Autotask[$Key] = $false
        Close-CippExtAlertTicket -TenantFilter 'contoso.com' -ConsolidationKey 'k' -AlertName 'A' -ResolvedCount 0
        Should -Invoke Close-AutotaskAlertTicket -Times 0
    }
}
