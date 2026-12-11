function Invoke-ListContractReviewFindings {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Lists one Contract Review run's findings by section: what was checked, its status (OK, Mismatch, Review, Info, Error), the expected and actual values, and the action to take. For a finished run, also how each finding changed since the previous finished run (New, Still open, Resolved, Not checked before, Not checked now), including the findings that are gone, and which findings were acknowledged and why.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    # The run id, from ListContractReviewRuns.
    $RunId = "$($Request.Query.runId)"
    if ($RunId -notmatch '^\d{19}$') {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = 'runId is required: the id of a contract review run.' } })
    }

    try {
        $RunTable = Get-CIPPTable -TableName 'ContractReviewRuns'
        $Run = Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey eq '$RunId'" -Property PartitionKey, RowKey, state
        if (-not $Run) {
            return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::NotFound; Body = @{ Results = "There is no contract review run $RunId." } })
        }
        $SectionOrder = @{ 'User Service Review' = 1; 'PC Service Review' = 2; 'Devices not on contract' = 3; 'Device Review' = 4; 'License Review' = 5; 'Microsoft License Review' = 6; 'Group License Review' = 7 }
        $FindingTable = Get-CIPPTable -TableName 'ContractReviewFindings'
        $Current = @(Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$RunId'")
        # Run ids count down, so an earlier run has a higher id. A run that is not finished is not compared.
        $PreviousRun = if ($Run.state -eq 'Complete') {
            @(Get-CIPPAzDataTableEntity @RunTable -Filter "PartitionKey eq 'run' and RowKey gt '$RunId' and state eq 'Complete'" -Property PartitionKey, RowKey, startedAt | Sort-Object RowKey)[0]
        }
        $Compared = if ($PreviousRun) {
            Compare-ContractReviewFindings -Current $Current -Previous @(Get-CIPPAzDataTableEntity @FindingTable -Filter "PartitionKey eq '$($PreviousRun.RowKey)'")
        } else {
            foreach ($Finding in $Current) { [pscustomobject]@{ Finding = $Finding; Previous = $null; Change = ''; Gone = $false } }
        }
        $AckTable = Get-CIPPTable -TableName 'ContractReviewAcknowledgements'
        $Acknowledgements = @{}
        foreach ($Ack in @(Get-CIPPAzDataTableEntity @AckTable -Filter "PartitionKey eq 'finding'")) { if ($Ack.RowKey) { $Acknowledgements["$($Ack.RowKey)"] = $Ack } }

        $Rows = foreach ($Item in $Compared) {
            $Finding = $Item.Finding
            $Signature = Get-ContractReviewFindingSignature -Finding $Finding
            $Changed = $Item.Change -eq 'Still open' -and $Signature -cne (Get-ContractReviewFindingSignature -Finding $Item.Previous)
            $Before = if ($Item.Previous -and -not $Item.Gone -and ($Changed -or $Item.Change -in 'Resolved', 'Not checked now', 'Not checked before')) {
                @($Item.Previous.status; if ("$($Item.Previous.expected)" -ne '') { "expected $($Item.Previous.expected)" }; if ("$($Item.Previous.actual)" -ne '') { "actual $($Item.Previous.actual)" }) -join ', '
            }
            $Ack = if ($Item.Change -ne 'Resolved' -and $Finding.status -ne 'OK') { $Acknowledgements["$($Finding.RowKey)"] }
            # Errors are never acknowledged; a finding that changed, or was resolved and came back, no longer is.
            $IsAcknowledged = $null -ne $Ack -and $Finding.status -ne 'Error' -and -not $Ack.resolvedAt -and $Ack.signature -ceq $Signature
            [pscustomobject]@{
                runId              = $RunId
                findingKey         = $Finding.RowKey
                section            = $Finding.section
                sectionOrder       = $SectionOrder["$($Finding.section)"] ?? 9
                scope              = $Finding.scope
                check              = $Finding.check
                checkId            = $Finding.checkId
                status             = $Finding.status
                expected           = $Finding.expected
                actual             = $Finding.actual
                action             = $Finding.action
                detail             = $Finding.detail
                tenantId           = $Finding.tenantId
                companyId          = $Finding.companyId
                subject            = $Finding.subject
                change             = $Item.Change
                changed            = $Changed
                before             = "$Before"
                # An earlier finding that this run does not have.
                gone               = $Item.Gone
                previousRunId      = "$($PreviousRun.RowKey)"
                previousRunAt      = "$($PreviousRun.startedAt)"
                acknowledged       = $IsAcknowledged
                acknowledgedReason = "$($Ack.reason)"
                acknowledgedBy     = "$($Ack.acknowledgedBy)"
                acknowledgedAt     = "$($Ack.acknowledgedAt)"
            }
        }
        $StatusCode = [HttpStatusCode]::OK
        $Body = @($Rows | Sort-Object sectionOrder, scope, check)
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Listing the findings of contract review run $RunId failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Listing the findings of contract review run $RunId failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
