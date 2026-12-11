function Get-ContractReviewRunSummary {
    <#
    .SYNOPSIS
        Counts one finished Contract Review run's findings by status and by change since the previous finished run.
    .DESCRIPTION
        Uses the same comparison and acknowledgement rules as the findings page (ListContractReviewFindings), so the
        ticket and the page agree. Open findings are Mismatch, Review and Error; an acknowledged one is counted once,
        as Acknowledged, and not in New or Still open.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][string]$RunId
    )

    $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
    $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
    $Current = @(Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$RunId'")
    # Run ids count down, so an earlier run has a higher id.
    $PreviousRun = @(Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey gt '$RunId' and state eq 'Complete'" -Property PartitionKey, RowKey, startedAt | Sort-Object RowKey)[0]
    $Compared = if ($PreviousRun) {
        @(Compare-ContractReviewFindings -Current $Current -Previous @(Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$($PreviousRun.RowKey)'"))
    } else {
        @(foreach ($Finding in $Current) { [pscustomobject]@{ Finding = $Finding; Previous = $null; Change = ''; Gone = $false } })
    }
    $AckTable = Get-CIPPTable -TableName 'ContractReviewAcknowledgements'
    $Acknowledgements = @{}
    foreach ($Ack in @(Get-CIPPAzDataTableEntity @AckTable -Filter "PartitionKey eq 'finding'")) { if ($Ack.RowKey) { $Acknowledgements["$($Ack.RowKey)"] = $Ack } }

    $ByStatus = [ordered]@{ Mismatch = 0; Review = 0; Error = 0; Info = 0; OK = 0 }
    $Changes = [ordered]@{ New = 0; 'Still open' = 0; Resolved = 0; 'Not checked' = 0 }
    $Acknowledged = 0
    $Errors = [System.Collections.Generic.List[string]]::new()
    foreach ($Item in $Compared) {
        $Finding = $Item.Finding
        if ($Item.Change -eq 'Resolved') { $Changes.Resolved++; continue }
        if ($Item.Gone) { if ($Item.Change -eq 'Not checked now') { $Changes['Not checked']++ }; continue }
        if ($ByStatus.Contains("$($Finding.status)")) { $ByStatus["$($Finding.status)"]++ }
        if ($Finding.status -eq 'Error') { $Errors.Add("$($Finding.scope): $($Finding.check)") }
        $Ack = if ($Finding.status -notin 'OK', 'Error') { $Acknowledgements["$($Finding.RowKey)"] }
        if ($null -ne $Ack -and -not $Ack.resolvedAt -and $Ack.signature -ceq (Get-ContractReviewFindingSignature -Finding $Finding)) { $Acknowledged++; continue }
        switch ($Item.Change) {
            'New' { $Changes.New++ }
            'Still open' { $Changes['Still open']++ }
            { $_ -in 'Not checked before', 'Not checked now' } { $Changes['Not checked']++ }
        }
    }

    [pscustomobject]@{
        RunId         = $RunId
        PreviousRunId = "$($PreviousRun.RowKey)"
        PreviousRunAt = "$($PreviousRun.startedAt)"
        ByStatus      = $ByStatus
        Changes       = $Changes
        Acknowledged  = $Acknowledged
        Errors        = @($Errors)
    }
}
