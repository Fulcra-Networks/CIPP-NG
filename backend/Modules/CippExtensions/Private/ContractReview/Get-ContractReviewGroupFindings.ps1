function Get-ContractReviewGroupFindings {
    <#
    .SYNOPSIS
        Contract Review Group License Review for one tenant: group members against the units of the service billed for them.
    .DESCRIPTION
        Covers services billed by the membership of a group that assigns no Microsoft license. Companies sharing the
        tenant are compared together. Returns nothing when no link has such a service. Throws on failure.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)][string]$RunId,
        [Parameter(Mandatory = $true)]$Tenant,
        # The tenant's enabled links, as Push-ContractReviewTenant reads them.
        [Parameter(Mandatory = $true)][object[]]$Companies,
        [Parameter(Mandatory = $true)][datetime]$CompareDate,
        [Parameter(Mandatory = $true)][datetime]$Today,
        # User Service Review already reported the state of the groups cache.
        [switch]$CacheReported
    )

    $CustomerId = "$($Tenant.customerId)"
    $Domain = "$($Tenant.defaultDomainName)"
    $CompareLabel = $CompareDate.ToString('yyyy-MM-dd')
    $DecreaseLabel = [datetime]::new($Today.Year, $Today.Month, 1).AddMonths(1).ToString('yyyy-MM-dd')
    $Common = @{ RunId = $RunId; Section = 'Group License Review'; Scope = "$($Tenant.displayName)"; TenantId = $CustomerId }

    $Services = [ordered]@{}
    $Contracts = [ordered]@{}
    foreach ($Company in $Companies) {
        foreach ($Entry in $Company.GroupServices) {
            $Key = "$($Entry.ServiceId)"
            if (-not $Services.Contains($Key)) { $Services[$Key] = @{ Id = $Entry.ServiceId; Name = $Entry.ServiceName; Groups = [ordered]@{}; CompanyIds = @() } }
            $Services[$Key].CompanyIds = @($Services[$Key].CompanyIds; $Company.CompanyId)
            foreach ($Group in $Entry.Groups) { $Services[$Key].Groups["$($Group.id)".ToLowerInvariant()] = "$($Group.name)" }
        }
        # User and PC services of a managed contract are compared in their own sections.
        if ($Company.ContractId) { $Contracts["$($Company.ContractId)"] = @{ Id = $Company.ContractId; Name = $Company.ContractName; Skip = @($Company.UserServiceIds; $Company.PcServiceIds) } }
        foreach ($Contract in $Company.MicrosoftContracts) {
            if (-not $Contracts.Contains("$($Contract.Id)")) { $Contracts["$($Contract.Id)"] = @{ Id = $Contract.Id; Name = $Contract.Name; Skip = @() } }
        }
    }
    if (-not $Services.Count) { return }

    $CacheRow = @(Get-CIPPDbItem -Partition $Domain -Type 'Groups' -CountsOnly)[0]
    $CacheAge = if ($CacheRow.Timestamp) { [datetime]::UtcNow - ([datetimeoffset]$CacheRow.Timestamp).UtcDateTime }
    if (-not $CacheReported -and ($null -eq $CacheAge -or $CacheAge.TotalHours -gt 36)) {
        New-ContractReviewFinding @Common -Subject $CustomerId -CheckId 'GroupsCache' -Check 'Reporting cache: groups' -Status Error `
            -Detail $(if ($null -eq $CacheAge) { 'The groups for this tenant are not in the reporting cache.' } else { "The groups for this tenant were last read $([int]$CacheAge.TotalHours) hours ago." }) `
            -Action 'Refresh the reporting cache for this tenant, then run the review again.'
    }
    if ($null -eq $CacheAge) { return }

    $Wanted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($Service in $Services.Values) { foreach ($Id in $Service.Groups.Keys) { [void]$Wanted.Add($Id) } }
    $Cached = @{}
    $Fields = [string[]]@('id', 'displayName', 'members', 'groupTypes')
    foreach ($Row in @(Get-CIPPDbItem -Partition $Domain -Type 'Groups')) {
        if ($Row.RowKey -eq 'Groups-Count' -or -not $Row.Data) { continue }
        $Group = [CIPP.CippJson]::ConvertFromJson($Row.Data, $Fields)
        if ($Wanted.Contains("$($Group.id)")) { $Cached["$($Group.id)"] = $Group }
    }

    $ServiceIds = [long[]]@(foreach ($Service in $Services.Values) { $Service.Id })
    foreach ($Found in @(Get-AutotaskServices -Ids $ServiceIds)) { if ($Services.Contains("$($Found.id)")) { $Services["$($Found.id)"].Name = "$($Found.name)" } }

    # Units per service and contract: Current = today, Next = the compare date. $null when no row covers the day.
    $Units = @{}
    $Range = @{
        From = if ($CompareDate -lt $Today) { $CompareDate } else { $Today }
        To   = if ($CompareDate -gt $Today) { $CompareDate } else { $Today }
    }
    foreach ($Contract in $Contracts.Values) {
        foreach ($Row in @(Get-AutotaskContractServiceUnits -ContractId $Contract.Id -ServiceIds $ServiceIds @Range)) {
            if ($null -eq $Row -or $Contract.Skip -contains $Row.serviceID) { continue }
            $Key = "$($Row.serviceID)"
            if (-not $Units.ContainsKey($Key)) { $Units[$Key] = [ordered]@{} }
            if (-not $Units[$Key].Contains("$($Contract.Id)")) { $Units[$Key]["$($Contract.Id)"] = @{ Name = $Contract.Name; Current = $null; Next = $null } }
            $Line = $Units[$Key]["$($Contract.Id)"]
            if ($Row.startDate -le $Today -and $Row.endDate -ge $Today) { $Line.Current = [int]$Line.Current + $Row.units }
            if ($Row.startDate -le $CompareDate -and $Row.endDate -ge $CompareDate) { $Line.Next = [int]$Line.Next + $Row.units }
        }
    }

    foreach ($Service in $Services.Values) {
        $Members = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $Others = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $Problems = [System.Collections.Generic.List[string]]::new()
        $Names = [System.Collections.Generic.List[string]]::new()
        foreach ($Id in $Service.Groups.Keys) {
            $Group = $Cached[$Id]
            $Name = if ($Group.displayName) { "$($Group.displayName)" } elseif ($Service.Groups[$Id]) { $Service.Groups[$Id] } else { $Id }
            $Names.Add($Name)
            if (-not $Group) {
                $Problems.Add("$Name is not in the reporting cache; it may have been deleted.")
            } elseif (@($Group.groupTypes) -contains 'DynamicMembership') {
                $Problems.Add("$Name is a dynamic group, whose members are not in the reporting cache.")
            } elseif ($null -eq $Group.members -or $Group.members.Count -ge 999) {
                # The cache holds one page of 999 members, and no list at all when reading them failed.
                $Problems.Add("The members of $Name are not all in the reporting cache.")
            } else {
                foreach ($Member in $Group.members) {
                    if (-not $Member.id) { continue }
                    $Type = $Member.'@odata.type'
                    $IsUser = if ($Type) { $Type -eq '#microsoft.graph.user' } else { [bool]$Member.userPrincipalName }
                    if ($IsUser) { [void]$Members.Add("$($Member.id)") } else { [void]$Others.Add("$($Member.id)") }
                }
            }
        }
        $Names.Sort([System.StringComparer]::OrdinalIgnoreCase)

        $Lines = @(if ($Units.ContainsKey("$($Service.Id)")) { $Units["$($Service.Id)"].Values })
        $Current = $null
        $Next = $null
        foreach ($Line in $Lines) {
            if ($null -ne $Line.Current) { $Current = [int]$Current + $Line.Current }
            if ($null -ne $Line.Next) { $Next = [int]$Next + $Line.Next }
        }
        if ($null -eq $Next) { $Problems.Add("No units for $($Service.Name) on the linked contracts from $CompareLabel.") }

        $Result = $Common + @{
            Subject = "$($Service.Id)"; CheckId = 'GroupServiceUnits'; Check = "$($Names -join ', ') members = $($Service.Name) units from $CompareLabel"
            CompanyId = if ($Service.CompanyIds.Count -eq 1) { "$($Service.CompanyIds[0])" } else { '' }
        }
        if ($Problems.Count) {
            New-ContractReviewFinding @Result -Status Error -Detail ($Problems -join ' ') `
                -Action "Check the contract, and the services billed by group on the tenant's Contract Review link. If a group is missing, refresh the reporting cache for this tenant first."
            continue
        }
        $Count = $Members.Count
        $Result.Expected = $Count
        $Result.Actual = $Next
        $Result.Detail = @(
            if ($Lines.Count -gt 1) { 'Units: ' + (@(foreach ($Line in $Lines) { "$($Line.Name) $([int]$Line.Next)" }) -join '; ') + '.' }
            if ($null -ne $Current -and $Current -ne $Next) { "Scheduled change already on the contract: $Current now -> $Next from $CompareLabel." }
            if ($Others.Count) { "Not counted: $($Others.Count) member(s) that are not users, such as devices or nested groups." }
        ) -join ' '
        if ($Count -eq $Next) {
            New-ContractReviewFinding @Result -Status OK
        } elseif ($Count -eq $Current) {
            New-ContractReviewFinding @Result -Status Review -Action "The members match the units in effect today. Check that the members change from $Count to $Next; if not, correct the scheduled units."
        } elseif ($Count -gt $Next) {
            New-ContractReviewFinding @Result -Status Mismatch -Action "Increase $($Service.Name) from $Next to $Count, effective the date each member was added."
        } else {
            New-ContractReviewFinding @Result -Status Mismatch -Action "Decrease $($Service.Name) from $Next to $Count, effective $DecreaseLabel (1st of the following month)."
        }
    }
}
