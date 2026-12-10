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

    # A field left out is refused, so a form that did not load cannot clear the saved settings. Send it empty to clear it.
    $Missing = @(
        if ($null -eq $Request.Body.ciCategoryIds) { 'ciCategoryIds' }
        if ($null -eq $Request.Body.licenseNotes) { 'licenseNotes' }
        if ($null -eq $Request.Body.sopUrl) { 'sopUrl' }
        if ($null -eq $Request.Body.ncentralDeviceClasses) { 'ncentralDeviceClasses' }
    )
    if ($Missing.Count) {
        return ([HttpResponseContext]@{ StatusCode = [HttpStatusCode]::BadRequest; Body = @{ Results = "Contract Review settings not saved: the request left out $($Missing -join ', '). Reload the page and try again." } })
    }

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
        $CategoryText = @($CategoryIds) -join ', '
        Set-ContractReviewSettings -Settings @{
            ciCategoryIds         = $CategoryText
            licenseNotes          = @($LicenseNotes)
            sopUrl                = $SopUrl
            ncentralDeviceClasses = @($DeviceClasses)
        }
        $Message = 'Saved the Contract Review settings.'
        Write-LogMessage -headers $Headers -API $APIName -tenant 'none' -message "$Message Categories $CategoryText; $($LicenseNotes.Count) license notes; device classes $($DeviceClasses -join ', ')." -sev Info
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
