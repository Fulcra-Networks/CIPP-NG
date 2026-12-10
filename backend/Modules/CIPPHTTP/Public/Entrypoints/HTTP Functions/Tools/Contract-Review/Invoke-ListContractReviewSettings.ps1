function Invoke-ListContractReviewSettings {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.Read
    .DESCRIPTION
        Returns the Contract Review settings: the Autotask configuration item categories counted as PCs, the notes for licenses that are unassigned on purpose, the SOP link shown on a run, and the N-central device classes counted as workstations.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
        $Settings = if ($ConfigRow.config) { ($ConfigRow.config | ConvertFrom-Json -Depth 10).ContractReview }
        $DeviceClasses = @(foreach ($Value in @($Settings.ncentralDeviceClasses)) { foreach ($Class in "$Value" -split ',') { if ($Class.Trim()) { $Class.Trim() } } })
        $StatusCode = [HttpStatusCode]::OK
        $Body = [pscustomobject]@{
            ciCategoryIds         = @(foreach ($Id in @("$($Settings.ciCategoryIds)" -split '[,\s]+')) { if (($Id -as [long]) -gt 0) { [long]$Id } })
            licenseNotes          = @(foreach ($Note in @($Settings.licenseNotes)) { if ($Note.match) { [pscustomobject]@{ match = "$($Note.match)"; note = "$($Note.note)" } } })
            sopUrl                = "$($Settings.sopUrl)"
            ncentralDeviceClasses = @(if ($DeviceClasses.Count) { $DeviceClasses } else { 'Workstations - Windows', 'Laptop - Windows' })
        }
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "Reading the Contract Review settings failed: $($ErrorMessage.NormalizedError)" -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
        $Body = @{ Results = "Reading the Contract Review settings failed: $($ErrorMessage.NormalizedError)" }
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = $Body
        })
}
