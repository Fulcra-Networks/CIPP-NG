function Invoke-ExecContractReviewSettings {
    <#
    .FUNCTIONALITY
        Entrypoint,AnyTenant
    .ROLE
        CIPP.Extension.ReadWrite
    .DESCRIPTION
        Saves the Contract Review settings. Only the Contract Review settings change; the other integrations' settings stay as they are.
    #>
    [CmdletBinding()]
    param($Request, $TriggerMetadata)
    $APIName = $Request.Params.CIPPEndpoint
    $Headers = $Request.Headers

    $Invalid = [System.Collections.Generic.List[string]]::new()
    # Autotask configuration item category ids counted as PCs, as a list or one comma-separated string. Empty counts every category.
    $CategoryIds = @(foreach ($Value in @($Request.Body.ciCategoryIds)) {
            foreach ($Id in "$($Value.value ?? $Value)" -split '[,\s]+') {
                if (-not $Id) { continue }
                if (($Id -as [long]) -gt 0) { [long]$Id } else { $Invalid.Add("'$Id' is not a configuration item category id.") }
            }
        }) | Select-Object -Unique
    # Licenses that are unassigned on purpose: match is a license name or SKU pattern (wildcards allowed), note is shown on the finding.
    $LicenseNotes = @(foreach ($Note in @($Request.Body.licenseNotes)) {
            if ($null -eq $Note) { continue }
            $Match = "$($Note.match)".Trim()
            $Text = "$($Note.note)".Trim()
            if (-not $Match -and -not $Text) { continue }
            if (-not $Match) { $Invalid.Add("The license note '$Text' needs a license name or pattern."); continue }
            [ordered]@{ match = $Match; note = $Text }
        })
    # Link to the SOP shown on each run. Empty for none.
    $SopUrl = "$($Request.Body.sopUrl)".Trim()
    $ParsedUrl = $null
    if ($SopUrl -and (-not [uri]::TryCreate($SopUrl, [System.UriKind]::Absolute, [ref]$ParsedUrl) -or $ParsedUrl.Scheme -ne 'https' -or $ParsedUrl.UserInfo)) {
        $Invalid.Add('The SOP link must be an https URL without a user name or password in it.')
    }
    # N-central device classes counted as workstations. Empty uses Workstations - Windows and Laptop - Windows.
    $DeviceClasses = @(foreach ($Value in @($Request.Body.ncentralDeviceClasses)) {
            foreach ($Class in "$($Value.value ?? $Value)" -split ',') { if ($Class.Trim()) { $Class.Trim() } }
        }) | Select-Object -Unique
    if ($Invalid.Count) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "Contract Review settings not saved: $($Invalid -join ' ')" } })
    }

    try {
        $Table = Get-CIPPTable -TableName Extensionsconfig
        $ConfigRow = Get-CIPPAzDataTableEntity @Table -Filter "PartitionKey eq 'CippExtensions' and RowKey eq 'Config'"
        $Config = if ($ConfigRow.config) { $ConfigRow.config | ConvertFrom-Json -Depth 10 } else { [pscustomobject]@{} }
        $Block = [ordered]@{}
        foreach ($Property in @(if ($Config.ContractReview) { $Config.ContractReview.PSObject.Properties })) {
            if ($Property.Name -notin @('ciCategoryIds', 'licenseNotes', 'sopUrl', 'ncentralDeviceClasses')) { $Block[$Property.Name] = $Property.Value }
        }
        $Block.ciCategoryIds = @($CategoryIds) -join ', '
        $Block.licenseNotes = @($LicenseNotes)
        $Block.sopUrl = $SopUrl
        $Block.ncentralDeviceClasses = @($DeviceClasses)
        $Config | Add-Member -NotePropertyName ContractReview -NotePropertyValue ([pscustomobject]$Block) -Force
        Add-CIPPAzDataTableEntity @Table -Force -Entity @{
            PartitionKey = 'CippExtensions'
            RowKey       = 'Config'
            config       = [string]($Config | ConvertTo-Json -Depth 10 -Compress)
        }
        $Message = 'Saved the Contract Review settings.'
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "$Message Categories $($Block.ciCategoryIds); $($LicenseNotes.Count) license notes; device classes $($DeviceClasses -join ', ')." -sev Info
        $StatusCode = [HttpStatusCode]::OK
    } catch {
        $ErrorMessage = Get-CippException -Exception $_
        $Message = "Saving the Contract Review settings failed: $($ErrorMessage.NormalizedError)"
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message $Message -sev Error -LogData $ErrorMessage
        $StatusCode = Get-CippErrorStatusCode -ErrorRecord $_
    }

    return ([HttpResponseContext]@{
            StatusCode = $StatusCode
            Body       = @{ Results = $Message }
        })
}
