# Pester tests for Contract Review: units by date, the tenant checks (User Service, PC Service, Devices not on
# contract, with the N-central comparison, and the Device Review), the License Review, the Microsoft and Group License Reviews, the run's post-execution and the endpoints' guards.
# All data is made up.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Add-Type -Path (Join-Path $BackendRoot 'Shared/CIPPSharp/bin/CIPPSharp.dll') -ErrorAction SilentlyContinue
    $Files = @(
        Get-ChildItem (Join-Path $BackendRoot 'Modules/CippExtensions/Public/ContractReview') -Filter *.ps1
        Get-ChildItem (Join-Path $BackendRoot 'Modules/CippExtensions/Private/ContractReview') -Filter *.ps1
        Get-ChildItem (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tools/Contract-Review') -Filter *.ps1
        Get-Item (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tools/Azure-Billing/Invoke-ListAzureBillingAutotask.ps1')
    )

    function Get-CIPPTable { param([string]$TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($Context, $Filter, $Property) }
    function Add-CIPPAzDataTableEntity { [CmdletBinding()] param($Context, $Entity, [switch]$Force, $OperationType) }
    function Remove-AzDataTableEntity { [CmdletBinding()] param($Context, $Entity, [switch]$Force) }
    function Get-Tenants { [CmdletBinding()] param($TenantFilter, [switch]$IncludeErrors) }
    function Get-CIPPTenantLookup { param($Tenants) @{} }
    function Get-CIPPDbItem { [CmdletBinding()] param($TenantFilter, $Type, [switch]$CountsOnly, [switch]$ByTenant, $Partition) }
    function Get-AutotaskToken { param($Configuration) }
    function Get-AutotaskAPIResource { [CmdletBinding()] param($Resource, $SearchQuery) }
    function Get-AzureBillingAutotaskNames { param($CompanyId, $ContractId) }
    function Get-CIPPLicenseSkuName { param($SkuIds, $TenantFilter) }
    function New-GraphGetRequest { [CmdletBinding()] param($uri, $tenantid) }
    function Get-NcentralDevices { param($Configuration, $OrgUnitId) }
    function Get-NcentralCustomers { param($Configuration) }
    function Start-CIPPOrchestrator { param($InputObject) }
    function ConvertTo-CIPPODataFilterValue { param($Value, $Type) "$Value".Replace("'", "''") }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData, $headers) }
    function Get-CippException { param($Exception) [pscustomobject]@{ NormalizedError = $Exception.Exception.Message } }
    function Get-CippErrorStatusCode {
        param($ErrorRecord)
        if ($ErrorRecord.Exception -is [System.ArgumentException]) { [System.Net.HttpStatusCode]::BadRequest }
        elseif ($ErrorRecord.Exception -is [System.Management.Automation.ItemNotFoundException]) { [System.Net.HttpStatusCode]::NotFound }
        else { [System.Net.HttpStatusCode]::InternalServerError }
    }
    ([PSObject].Assembly.GetType('System.Management.Automation.TypeAccelerators')).GetMethod('Add').Invoke(
        $null, @('HttpStatusCode', [System.Net.HttpStatusCode]))
    class HttpResponseContext { [int]$StatusCode; [object]$Body }

    foreach ($File in $Files) { . $File.FullName }

    $script:TenantId = '00000000-0000-4000-8000-000000000001'
    $script:Domain = 'contoso.onmicrosoft.com'
    $script:Bp = 'cbdc14ab-d96c-4c30-b9f4-6ada7cdc1d46'

    function New-Link {
        param([long]$CompanyId = 1001, [string]$Name = 'Contoso Ltd', [long]$ContractId = 5001, [long[]]$User = @(201), [long[]]$Pc = @(301), [string[]]$Skus = @(), $Enabled = $true, [string]$NcentralId = '', [string[]]$Admins = @(), [string[]]$Shared = @())
        [pscustomobject]@{
            PartitionKey       = $script:TenantId
            RowKey             = "$CompanyId"
            companyName        = $Name
            contractId         = $ContractId
            contractName       = "$Name Managed Services"
            userServiceIds     = ConvertTo-Json -InputObject @($User) -Compress
            pcServiceIds       = ConvertTo-Json -InputObject @($Pc) -Compress
            userSkuIds         = ConvertTo-Json -InputObject @($Skus) -Compress
            ncentralCustomerId = $NcentralId
            adminAccounts      = ConvertTo-Json -InputObject @($Admins) -Compress
            sharedAccounts     = ConvertTo-Json -InputObject @($Shared) -Compress
            enabled            = $Enabled
        }
    }
    function New-UnitRow {
        param([long]$ServiceId, [string]$Start, [string]$End, [int]$Units, [long]$ContractId = 5001)
        [pscustomobject]@{ contractID = $ContractId; serviceID = $ServiceId; startDate = [datetime]::ParseExact($Start, 'yyyy-MM-dd', $null); endDate = [datetime]::ParseExact($End, 'yyyy-MM-dd', $null); units = $Units }
    }
    function New-GroupRow {
        param([string]$Name, [string[]]$Members, [string]$Sku = $script:Bp, [switch]$Dynamic)
        $Group = [ordered]@{
            id               = [guid]::NewGuid().ToString()
            displayName      = $Name
            assignedLicenses = @(@{ skuId = $Sku })
            groupTypes       = @(if ($Dynamic) { 'DynamicMembership' })
            members          = @(foreach ($Member in $Members) { @{ id = $Member; userPrincipalName = "$Member@contoso.com" } })
        }
        [pscustomobject]@{ PartitionKey = $script:Domain; RowKey = "Groups-$($Group.id)"; Data = ($Group | ConvertTo-Json -Depth 5 -Compress) }
    }
    function New-UserRow {
        param([string]$Id, [switch]$Direct, [switch]$ByGroup, [string]$Sku = $script:Bp, [string]$DirectState = 'Active', [switch]$NoStates, [switch]$NoFields, [bool]$Enabled = $true)
        $User = [ordered]@{ id = $Id; displayName = "User $Id"; userPrincipalName = "$Id@contoso.com"; accountEnabled = $Enabled }
        if (-not $NoFields) { $User.assignedLicenses = @(if ($Direct -or $ByGroup) { @{ skuId = $Sku } }) }
        if (-not $NoStates -and -not $NoFields) {
            $User.licenseAssignmentStates = @(
                if ($Direct) { @{ skuId = $Sku; assignedByGroup = $null; state = $DirectState } }
                if ($ByGroup) { @{ skuId = $Sku; assignedByGroup = 'g1'; state = 'Active' } }
            )
        }
        [pscustomobject]@{ PartitionKey = $script:Domain; RowKey = "Users-$Id"; Data = ($User | ConvertTo-Json -Depth 5 -Compress) }
    }
    function New-Ci {
        param([long]$Id, [long]$ServiceId = 301, [bool]$Active = $true, [string]$Serial = '', $Spare, [string]$NcId, [long]$CompanyId = 1001, $ContractServiceId, [string]$Title)
        [pscustomobject]@{
            id                = $Id
            referenceTitle    = if ($Title) { $Title } else { "PC-$Id" }
            companyID         = $CompanyId
            contractServiceID = $ContractServiceId
            serviceID         = $ServiceId
            isActive          = $Active
            serialNumber      = $Serial
            userDefinedFields = @([pscustomobject]@{ name = 'Spare'; value = $Spare }; [pscustomobject]@{ name = 'N-central Device ID'; value = $NcId })
        }
    }
    function New-NcDevice {
        param([long]$Id, [string]$Class = 'Workstations - Windows')
        [pscustomobject]@{ deviceId = $Id; longName = "NC-$Id"; deviceClass = $Class }
    }
    function Invoke-TenantReview {
        param([bool]$NcentralEnabled = $true)
        $Ncentral = [pscustomobject]@{ Enabled = $NcentralEnabled; ApiHost = 'rmm.example.com'; DeviceClasses = @('Workstations - Windows', 'Laptop - Windows') }
        Push-ContractReviewTenant -Item ([pscustomobject]@{ RunId = '0000000000000000001'; CustomerId = $script:TenantId; CompareDate = '2030-04-01'; Today = '2030-03-10'; CategoryIds = @(); Ncentral = $Ncentral })
    }
}

Describe 'Push-ContractReviewTenant' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Links = @(New-Link)
        $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-04-30' 4; New-UnitRow 301 '2030-03-01' '2030-04-30' 2)
        $script:Groups = @(New-GroupRow 'Licensed users' @('u1', 'u2', 'u3', 'u4'))
        $script:CacheTimestamp = [datetimeoffset]::UtcNow.AddHours(-2)
        $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial 'SN02')
        $script:LooseCis = @()
        $script:NcDevices = @()
        Mock Write-LogMessage {}
        Mock Get-NcentralDevices { $script:NcDevices }
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-CIPPAzDataTableEntity { $script:Links }
        Mock Get-AutotaskServices { [pscustomobject]@{ id = 201; name = 'Managed User' }; [pscustomobject]@{ id = 202; name = 'Managed User Plus' }; [pscustomobject]@{ id = 301; name = 'Managed PC' } }
        Mock Get-AutotaskContractServiceUnits { @($script:UnitRows).Where({ $_.contractID -eq $ContractId }) }
        $script:Users = @(foreach ($Id in 'u1', 'u2', 'u3', 'u4') { New-UserRow $Id -ByGroup })
        $script:UsersTimestamp = [datetimeoffset]::UtcNow.AddHours(-2)
        Mock Get-CIPPDbItem {
            $Timestamp = if ($Type -eq 'Users') { $script:UsersTimestamp } else { $script:CacheTimestamp }
            if ($CountsOnly) { if ($Timestamp) { [pscustomobject]@{ RowKey = "$Type-Count"; Timestamp = $Timestamp } } }
            elseif ($Type -eq 'Users') { $script:Users }
            else { $script:Groups }
        }
        # Configuration items of other kinds, and of other companies.
        $script:OtherCis = @()
        $script:Autopilot = $null
        Mock Get-AutotaskConfigurationItems {
            $All = @($script:ServiceCis; $script:LooseCis; $script:OtherCis).Where({ $_.companyID -eq $CompanyId })
            if ($HasSerial) { $All.Where({ $_.serialNumber }) }
            elseif ($NoContract) { @($script:LooseCis).Where({ $_.companyID -eq $CompanyId }) }
            else { @($script:ServiceCis).Where({ $_.companyID -eq $CompanyId }) }
        }
        Mock Get-AutotaskConfigurationItemsBySerial { @($script:ServiceCis; $script:LooseCis; $script:OtherCis).Where({ $_.serialNumber -and $Serials -contains $_.serialNumber.Trim() }) }
        Mock Get-AutotaskCompanyNames { @{ '2002' = 'Fabrikam' } }
        # Unless a test says otherwise, every active configuration item on the PC services is in Autopilot.
        Mock New-GraphGetRequest {
            $List = if ($null -ne $script:Autopilot) { $script:Autopilot } else { @($script:ServiceCis).Where({ $_.isActive }).ForEach({ $_.serialNumber }).Where({ $_ }) }
            foreach ($Serial in $List) { [pscustomobject]@{ id = "ap-$Serial"; serialNumber = $Serial; model = 'Model X' } }
        }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
    }

    Context 'units by date' {
        It 'sums the rows covering the compare date, across a mid-month split' {
            $script:UnitRows = @(
                New-UnitRow 201 '2030-03-01' '2030-03-06' 3
                New-UnitRow 201 '2030-03-07' '2030-03-31' 4
                New-UnitRow 201 '2030-04-01' '2030-04-30' 2
                New-UnitRow 201 '2030-04-01' '2030-04-30' 2
                New-UnitRow 301 '2030-03-01' '2030-04-30' 2
            )
            Invoke-TenantReview
            $User = $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0]
            $User.status | Should -Be 'OK'
            $User.actual | Should -Be 4
            $User.check | Should -Be 'Licensed users members = Managed User units from 2030-04-01'
        }

        It 'shows a decrease already scheduled and compares against it' {
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-03-31' 6; New-UnitRow 201 '2030-04-01' '2030-04-30' 4; New-UnitRow 301 '2030-03-01' '2030-04-30' 2)
            Invoke-TenantReview
            $User = $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0]
            $User.status | Should -Be 'OK'
            $User.detail | Should -Be 'Scheduled change already on the contract: Managed User 6 now -> 4 from 2030-04-01.'
        }

        It 'reports an Error when no row covers the compare date' {
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-03-31' 4; New-UnitRow 301 '2030-03-01' '2030-04-30' 2)
            Invoke-TenantReview
            $NoUnits = $script:Written.Where({ $_.checkId -eq 'UserServiceNoUnits' })
            $NoUnits.Count | Should -Be 1
            $NoUnits[0].status | Should -Be 'Error'
            $NoUnits[0].detail | Should -BeLike 'No units for Managed User on Contoso Ltd*from 2030-04-01*'
        }
    }

    Context 'User Service Review' {
        It 'counts members once across groups that assign the license, and ignores other groups' {
            $script:Groups = @(
                New-GroupRow 'Licensed A' @('u1', 'u2', 'u3')
                New-GroupRow 'Licensed B' @('u3', 'u4')
                New-GroupRow 'Other license' @('u5', 'u6') -Sku '11111111-1111-4111-8111-111111111111'
            )
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-04-30' 5; New-UnitRow 301 '2030-03-01' '2030-04-30' 2)
            Invoke-TenantReview
            $User = $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0]
            $User.status | Should -Be 'Mismatch'
            $User.expected | Should -Be 4
            $User.actual | Should -Be 5
            $User.check | Should -Be 'Licensed A, Licensed B members = Managed User units from 2030-04-01'
            $User.action | Should -Be 'Decrease Managed User from 5 to 4, effective 2030-04-01 (1st of the following month).'
        }

        It 'asks for an increase from the onboarding date when there are more users than units' {
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-04-30' 3; New-UnitRow 301 '2030-03-01' '2030-04-30' 2)
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0].action | Should -Be "Increase Managed User from 3 to 4, effective each new user's onboarding date."
        }

        It 'sums the units of every company on a shared tenant' {
            $script:Links = @(New-Link; New-Link -CompanyId 1002 -Name 'Contoso Labs' -ContractId 5002 -Pc @())
            $script:UnitRows = @(
                New-UnitRow 201 '2030-03-01' '2030-04-30' 3
                New-UnitRow 301 '2030-03-01' '2030-04-30' 2
                New-UnitRow 201 '2030-03-01' '2030-04-30' 1 -ContractId 5002
            )
            Invoke-TenantReview
            $User = $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0]
            $User.status | Should -Be 'OK'
            $User.actual | Should -Be 4
            $User.companyId | Should -Be ''
            $User.detail | Should -Be 'Units per company: Contoso Labs 1, Contoso Ltd 3. Decide which contract changes.'
        }

        It 'uses the licenses chosen on the link instead of the default' {
            $Sku = '22222222-2222-4222-8222-222222222222'
            $script:Links = @(New-Link -Skus @($Sku))
            $script:Groups = @(New-GroupRow 'Default license' @('u1'); New-GroupRow 'Chosen license' @('u1', 'u2', 'u3', 'u4') -Sku $Sku)
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0].check | Should -BeLike 'Chosen license members*'
        }

        It 'reports an Error and skips the count when the groups cache is missing' {
            $script:CacheTimestamp = $null
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'GroupsCache' })[0].status | Should -Be 'Error'
            $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' }).Count | Should -Be 0
        }

        It 'reports an Error for a cache older than 36 hours and still counts' {
            $script:CacheTimestamp = [datetimeoffset]::UtcNow.AddHours(-40)
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'GroupsCache' })[0].detail | Should -BeLike '*40 hours ago*'
            $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0].status | Should -Be 'OK'
        }

        It 'says so when the members of a dynamic group are not cached' {
            $script:Groups = @(New-GroupRow 'Licensed users' @('u1', 'u2', 'u3', 'u4'); New-GroupRow 'Dynamic users' @() -Dynamic)
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'UserServiceDynamicGroup' })[0].detail | Should -BeLike '*Dynamic users*'
        }
    }

    Context 'admin and shared accounts' {
        BeforeAll {
            $script:AccountChecks = @('UsersCache', 'UserLicenseDirect', 'UserLicenseDirectAndGroup', 'UserLicenseUnknown', 'AdminAccountExpected', 'AdminAccountBilled',
                'SharedAccountBilled', 'AccountInBothLists', 'ListedAccountNotFound', 'ListedAccountNoLicense')
            function Get-AccountFindings { , @($script:Written.Where({ $_.checkId -in $script:AccountChecks })) }
        }

        It 'adds nothing when every license comes from the group and no account is listed' {
            $script:Users = @($script:Users; New-UserRow 'u9'; New-UserRow 'u10' -Direct -Sku '11111111-1111-4111-8111-111111111111')
            Invoke-TenantReview
            (Get-AccountFindings).Count | Should -Be 0
        }

        It 'expects the direct license of a listed admin, matching the UPN in any case' {
            $script:Links = @(New-Link -Admins @(' ADMIN@Contoso.com '))
            $script:Users = @($script:Users; New-UserRow 'admin' -Direct)
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 1
            $Found[0].checkId | Should -Be 'AdminAccountExpected'
            $Found[0].status | Should -Be 'OK'
            $Found[0].subject | Should -Be 'admin'
            $Found[0].section | Should -Be 'User Service Review'
        }

        It 'reports a Mismatch for any other user with a direct license' {
            $script:Users = @($script:Users; New-UserRow 'u5' -Direct; New-UserRow 'u6' -Direct -Enabled $false)
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 2
            $Found.checkId | Should -Be @('UserLicenseDirect', 'UserLicenseDirect')
            $Found.status | Should -Be @('Mismatch', 'Mismatch')
            $Found[0].subject | Should -Be 'u5'
            $Found[0].actual | Should -Be 'User u5 (u5@contoso.com)'
            $Found[0].action | Should -BeLike '*the license group (Licensed users)*admin accounts on the Contract Review link.'
            $Found[0].detail | Should -Be ''
            $Found[1].detail | Should -Be 'Sign-in is turned off for this account.'
            $Found[0].RowKey | Should -Not -Be $Found[1].RowKey
        }

        It 'reports a Mismatch for direct licenses when no group assigns the license' {
            $script:Groups = @()
            $script:Users = @(New-UserRow 'u5' -Direct)
            Invoke-TenantReview
            (Get-AccountFindings)[0].checkId | Should -Be 'UserLicenseDirect'
            (Get-AccountFindings)[0].action | Should -BeLike '*Move them to a license group,*'
        }

        It 'asks for a review of a direct license on top of the group: <Case>' -ForEach @(
            @{ Case = 'license from the group'; Id = 'u9'; ByGroup = $true }
            @{ Case = 'group member whose group license is not applied yet'; Id = 'u4'; ByGroup = $false }
        ) {
            $script:Users = @(New-UserRow $Id -Direct -ByGroup:$ByGroup)
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 1
            $Found[0].checkId | Should -Be 'UserLicenseDirectAndGroup'
            $Found[0].status | Should -Be 'Review'
        }

        It 'ignores a direct assignment that failed' {
            $script:Users = @(New-UserRow 'u5' -Direct -DirectState 'Error')
            Invoke-TenantReview
            (Get-AccountFindings).Count | Should -Be 0
        }

        It 'asks for a review of a listed admin in the license group, and leaves the count alone' {
            Invoke-TenantReview
            $Before = $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0]
            $script:Written.Clear()
            $script:Links = @(New-Link -Admins @('u4@contoso.com', 'admin@contoso.com') -Shared @('u3@contoso.com'))
            $script:Users = @($script:Users; New-UserRow 'admin' -Direct; New-UserRow 'u5' -Direct)
            Invoke-TenantReview
            $After = $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })
            $After.Count | Should -Be 1
            foreach ($Key in $Before.Keys) { $After[0][$Key] | Should -Be $Before[$Key] }
            $After[0].expected | Should -Be 4
            $Billed = $script:Written.Where({ $_.checkId -eq 'AdminAccountBilled' })
            $Billed.Count | Should -Be 1
            $Billed[0].status | Should -Be 'Review'
            $Billed[0].subject | Should -Be 'u4'
        }

        It 'shows a listed shared account in the license group as billed intentionally' {
            $script:Links = @(New-Link -Shared @('u2@contoso.com'))
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 1
            $Found[0].checkId | Should -Be 'SharedAccountBilled'
            $Found[0].status | Should -Be 'Info'
        }

        It 'reports a Mismatch for a listed shared account with only a direct license' {
            $script:Links = @(New-Link -Shared @('room@contoso.com'))
            $script:Users = @(New-UserRow 'room' -Direct)
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 1
            $Found[0].checkId | Should -Be 'UserLicenseDirect'
            $Found[0].status | Should -Be 'Mismatch'
            $Found[0].action | Should -BeLike 'This shared account is meant to be billed, but is not.*'
        }

        It 'asks to correct the lists when an account is gone or lost its license' {
            $script:Links = @(New-Link -Admins @('gone@contoso.com', 'old@contoso.com'))
            $script:Users = @($script:Users; New-UserRow 'old')
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 2
            $Found.status | Should -Be @('Review', 'Review')
            $script:Written.Where({ $_.checkId -eq 'ListedAccountNotFound' })[0].subject | Should -Be 'gone@contoso.com'
            $script:Written.Where({ $_.checkId -eq 'ListedAccountNoLicense' })[0].subject | Should -Be 'old'
        }

        It 'reports an account in both lists once' {
            $script:Links = @(New-Link -Admins @('u4@contoso.com', 'gone@contoso.com') -Shared @('U4@contoso.com', 'GONE@contoso.com'))
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 2
            $Found.checkId | Sort-Object | Should -Be @('AccountInBothLists', 'ListedAccountNotFound')
            $script:Written.Where({ $_.checkId -eq 'AccountInBothLists' })[0].detail | Should -BeLike 'It is in the license group*'
        }

        It 'pools the lists of every company on the tenant' {
            $script:Links = @(New-Link; New-Link -CompanyId 1002 -Name 'Contoso Labs' -ContractId 5002 -Pc @() -Admins @('admin@contoso.com'))
            $script:Users = @($script:Users; New-UserRow 'admin' -Direct)
            Invoke-TenantReview
            (Get-AccountFindings).checkId | Should -Be 'AdminAccountExpected'
        }

        It 'does not guess when the cache does not show how a license is assigned' {
            $script:Links = @(New-Link -Admins @('admin@contoso.com'))
            $script:Users = @(New-UserRow 'u5' -Direct -NoStates; New-UserRow 'admin' -NoFields; New-UserRow 'u6' -NoStates)
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 1
            $Found[0].checkId | Should -Be 'UserLicenseUnknown'
            $Found[0].status | Should -Be 'Error'
            $Found[0].detail | Should -BeLike '*: admin@contoso.com, u5@contoso.com.'
        }

        It 'reports one Error and skips these checks when the users cache is <Case>' -ForEach @(@{ Case = 'missing' }, @{ Case = 'empty' }) {
            $script:Links = @(New-Link -Admins @('admin@contoso.com'))
            if ($Case -eq 'missing') { $script:UsersTimestamp = $null } else { $script:Users = @() }
            Invoke-TenantReview
            $Found = Get-AccountFindings
            $Found.Count | Should -Be 1
            $Found[0].checkId | Should -Be 'UsersCache'
            $Found[0].status | Should -Be 'Error'
            $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0].status | Should -Be 'OK'
            $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0].status | Should -Be 'OK'
            $script:Written.Where({ $_.checkId -eq 'TenantFailed' }).Count | Should -Be 0
        }

        It 'reports an Error for a users cache older than 36 hours and still checks' {
            $script:UsersTimestamp = [datetimeoffset]::UtcNow.AddHours(-40)
            $script:Users = @(New-UserRow 'u5' -Direct)
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'UsersCache' })[0].detail | Should -BeLike '*40 hours ago*'
            $script:Written.Where({ $_.checkId -eq 'UserLicenseDirect' }).Count | Should -Be 1
        }

        It 'still checks without the groups cache' {
            $script:CacheTimestamp = $null
            $script:Users = @(New-UserRow 'u1' -ByGroup; New-UserRow 'u5' -Direct)
            Invoke-TenantReview
            (Get-AccountFindings).checkId | Should -Be 'UserLicenseDirect'
        }

        It 'skips a tenant with no user services on its links' {
            $script:Links = @(New-Link -User @() -Admins @('gone@contoso.com'))
            $script:Users = @(New-UserRow 'u5' -Direct)
            Invoke-TenantReview
            (Get-AccountFindings).Count | Should -Be 0
            Should -Invoke Get-CIPPDbItem -Times 0 -ParameterFilter { $Type -eq 'Users' }
        }
    }

    Context 'PC Service Review' {
        It 'asks for an increase when there are more active CIs than units' {
            $script:ServiceCis = @(New-Ci 1; New-Ci 2; New-Ci 3)
            Invoke-TenantReview
            $Pc = $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0]
            $Pc.status | Should -Be 'Mismatch'
            $Pc.check | Should -Be 'Contoso Ltd: active CIs = Managed PC units from 2030-04-01'
            $Pc.action | Should -Be 'Increase Managed PC on the contract from 2 to 3.'
        }

        It 'asks for a review when there are fewer active CIs than units' {
            $script:ServiceCis = @(New-Ci 1)
            Invoke-TenantReview
            $Pc = $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0]
            $Pc.status | Should -Be 'Review'
            $Pc.expected | Should -Be 1
            $Pc.actual | Should -Be 2
        }

        It 'lists an inactive CI on the service for review' {
            $script:ServiceCis = @(New-Ci 1; New-Ci 2; New-Ci 3 -Active $false -Serial 'SN3')
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0].status | Should -Be 'OK'
            $Inactive = $script:Written.Where({ $_.checkId -eq 'PcServiceInactiveCi' })[0]
            $Inactive.status | Should -Be 'Review'
            $Inactive.actual | Should -Be 'PC-3 (CI 3, serial SN3)'
        }
    }

    Context 'Devices not on contract' {
        It 'classifies by the Spare field, and leaves the duplicate of a contract CI to the Device Review' {
            $script:LooseCis = @(
                New-Ci 11 -Spare '1'
                New-Ci 12 -Spare $null
                New-Ci 13 -Spare '0'
                New-Ci 14 -Serial 'SN01' -Spare $null
            )
            Invoke-TenantReview
            $Devices = @{}
            foreach ($Row in $script:Written.Where({ $_.section -eq 'Devices not on contract' })) { $Devices[$Row.subject] = $Row }
            $Devices['11'].status | Should -Be 'OK'
            $Devices['11'].check | Should -Be 'Contoso Ltd: spare'
            $Devices['12'].status | Should -Be 'Review'
            $Devices['12'].check | Should -Be 'Contoso Ltd: Spare field empty'
            $Devices['13'].status | Should -Be 'Mismatch'
            $Devices['13'].check | Should -Be 'Contoso Ltd: active, not spare, not on contract'
            $Devices.ContainsKey('14') | Should -BeFalse
            $script:Written.Where({ $_.checkId -eq 'DuplicateSerial' })[0].subject | Should -Be 'SN01'
        }

        It 'flags a spare whose RMM device id is stale (B1a)' {
            $script:Links = @(New-Link -NcentralId '50')
            $script:ServiceCis = @(New-Ci 1 -NcId '1'; New-Ci 2 -NcId '2')
            $script:NcDevices = @(New-NcDevice 1; New-NcDevice 2; New-NcDevice 21)
            $script:LooseCis = @(
                New-Ci 11 -Spare '1' -NcId '77'
                New-Ci 12 -Spare '1' -NcId '21'
                New-Ci 13 -Spare '1'
                New-Ci 14 -Spare $null -NcId '21'
            )
            Invoke-TenantReview
            $Devices = @{}
            foreach ($Row in $script:Written.Where({ $_.section -eq 'Devices not on contract' })) { $Devices[$Row.subject] = $Row }
            $Devices['11'].check | Should -Be 'Contoso Ltd: spare with stale N-central ID'
            $Devices['11'].status | Should -Be 'Review'
            $Devices['11'].detail | Should -Be 'Spare=Yes; in N-central: no.'
            $Devices['11'].action | Should -Be 'Remove the N-central Device ID from the CI.'
            $Devices['12'].check | Should -Be 'Contoso Ltd: spare'
            $Devices['12'].detail | Should -Be 'Spare=Yes; in N-central: yes.'
            $Devices['13'].check | Should -Be 'Contoso Ltd: spare'
            $Devices['13'].detail | Should -Be 'Spare=Yes; in N-central: no.'
            $Devices['14'].check | Should -Be 'Contoso Ltd: Spare field empty'
            $Devices['14'].detail | Should -Be 'Spare=empty; in N-central: yes.'
        }
    }

    Context 'Device Review' {
        BeforeAll {
            function Get-DeviceRows { param([string]$CheckId = '*') @($script:Written.Where({ $_.section -eq 'Device Review' -and $_.checkId -like $CheckId })) }
        }

        It 'is OK when every Autopilot device is an active CI on a PC service, in any case and with spaces' {
            $script:ServiceCis = @(New-Ci 1 -Serial ' sn01 '; New-Ci 2 -Serial 'SN02')
            $script:Autopilot = @('SN01', 'sn02')
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'DevicesMatch'
            $Rows[0].status | Should -Be 'OK'
            $Rows[0].actual | Should -Be 2
            Should -Invoke New-GraphGetRequest -Times 1 -Exactly -ParameterFilter { $tenantid -eq $script:Domain -and $uri -like '*windowsAutopilotDeviceIdentities*' }
        }

        It 'reports an Error when Autopilot cannot be read (<Case>), compares nothing with it, and still finds duplicates' -ForEach @(
            @{ Case = 'forbidden'; Reply = { throw 'Forbidden' }; Detail = '*: Forbidden' }
            @{ Case = 'not a list'; Reply = { 'unexpected' }; Detail = '*something other than a list*' }
        ) {
            Mock New-GraphGetRequest $Reply
            $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial 'SN02')
            $script:LooseCis = @(New-Ci 14 -Serial 'SN01')
            Invoke-TenantReview
            $Read = @(Get-DeviceRows 'AutopilotRead')
            $Read.Count | Should -Be 1
            $Read[0].status | Should -Be 'Error'
            $Read[0].detail | Should -BeLike $Detail
            (Get-DeviceRows).checkId | Sort-Object | Should -Be @('AutopilotRead', 'DuplicateSerial')
            $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0].status | Should -Be 'OK'
        }

        It 'reports a tenant with no Autopilot devices once, not once for every PC' {
            $script:Autopilot = @()
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'AutopilotEmpty'
            $Rows[0].expected | Should -Be 2
        }

        It 'finds an Autopilot device whose CI is inactive' {
            $script:Autopilot = @('SN01', 'SN02', 'SN09')
            $script:OtherCis = @(New-Ci 9 -ServiceId 0 -Active $false -Serial 'SN09')
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'AutopilotInactiveCi'
            $Rows[0].status | Should -Be 'Review'
            $Rows[0].subject | Should -Be 'SN09'
            $Rows[0].detail | Should -BeLike 'PC-9 (CI 9, Contoso Ltd, inactive, not on contract). Model: Model X.*'
        }

        It 'reports an inactive CI on contract that is still in Autopilot once' {
            $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial 'SN02'; New-Ci 3 -Serial 'SN03' -Active $false)
            $script:Autopilot = @('SN01', 'SN02', 'SN03')
            Invoke-TenantReview
            @(Get-DeviceRows 'AutopilotInactiveCi')[0].check | Should -Be 'Autopilot device with an inactive configuration item on contract'
            $script:Written.Where({ $_.checkId -eq 'PcServiceInactiveCi' }).Count | Should -Be 0
        }

        It 'finds an Autopilot device with no CI' {
            $script:Autopilot = @('SN01', 'SN02', 'SN09')
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'AutopilotNoCi'
            $Rows[0].status | Should -Be 'Mismatch'
            $Rows[0].actual | Should -Be 'serial SN09'
        }

        It 'says so when the CI is under another company' {
            $script:Autopilot = @('SN01', 'SN02', 'SN09')
            $script:OtherCis = @(New-Ci 9 -ServiceId 0 -Serial 'SN09' -CompanyId 2002)
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'AutopilotNoCi'
            $Rows[0].detail | Should -BeLike 'PC-9 (CI 9, Fabrikam, active, not on contract).*'
        }

        It 'reports a contract CI with the same name and a <Case> serial number together with the device' -ForEach @(@{ Case = 'wrong'; Serial = 'TYPO' }, @{ Case = 'blank'; Serial = '' }) {
            $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial $Serial -Title 'LAPTOP-2')
            $script:Autopilot = @('SN01', 'SN02')
            Mock Get-CIPPDbItem -ParameterFilter { $Type -eq 'ManagedDevices' } {
                if ($CountsOnly) { [pscustomobject]@{ RowKey = 'ManagedDevices-Count'; Timestamp = [datetimeoffset]'2030-03-09T01:00:00Z' } }
                else { [pscustomobject]@{ RowKey = 'ManagedDevices-x'; Data = '{"deviceName":"Laptop-2","serialNumber":"SN02","lastSyncDateTime":"2030-03-08T10:00:00Z"}' } }
            }
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'AutopilotNoCi'
            $Rows[0].actual | Should -Be 'Laptop-2, serial SN02'
            $Rows[0].detail | Should -BeLike 'CI 2 on the contract has the same name*In Intune as Laptop-2, last synced 2030-03-08.'
        }

        It 'reports the RMM duplicate (inactive on contract, active off contract) once, with its fix' {
            $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial 'SN02'; New-Ci 3 -Serial 'SN03' -Active $false -ContractServiceId 7)
            $script:LooseCis = @(New-Ci 4 -ServiceId 0 -Serial 'sn03 ')
            $script:Autopilot = @('SN01', 'SN02', 'SN03')
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'DuplicateSerial'
            $Rows[0].status | Should -Be 'Review'
            $Rows[0].check | Should -Be 'Duplicate serial: the contract is on the inactive CI'
            $Rows[0].action | Should -Be 'Move the contract service and contact from CI 3 to CI 4, the active one, then take the serial number off the inactive CI.'
            $script:Written.Where({ $_.checkId -in 'PcServiceInactiveCi', 'DeviceNotOnContract' }).Count | Should -Be 0
        }

        It 'finds two active CIs with one serial number' {
            $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial 'SN01')
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 1
            $Rows[0].status | Should -Be 'Mismatch'
            $Rows[0].check | Should -Be 'Duplicate serial: 2 active'
        }

        It 'still reports an off-contract CI when its inactive duplicate is off contract too' {
            $script:LooseCis = @(New-Ci 4 -ServiceId 0 -Serial 'SN03' -Spare '0')
            $script:OtherCis = @(New-Ci 5 -ServiceId 0 -Serial 'SN03' -Active $false)
            Invoke-TenantReview
            @(Get-DeviceRows 'DuplicateSerial').Count | Should -Be 1
            $script:Written.Where({ $_.checkId -eq 'DeviceNotOnContract' })[0].status | Should -Be 'Mismatch'
        }

        It 'ignores blank and placeholder serial numbers, and inactive items only, as duplicates' {
            $script:ServiceCis = @(New-Ci 1 -Serial 'To Be Filled By O.E.M.'; New-Ci 2 -Serial 'to be filled by o.e.m.')
            $script:OtherCis = @(New-Ci 5 -ServiceId 0 -Serial 'SN05' -Active $false; New-Ci 6 -ServiceId 0 -Serial 'SN05' -Active $false)
            $script:Autopilot = @('SN08')
            Invoke-TenantReview
            @(Get-DeviceRows 'DuplicateSerial').Count | Should -Be 0
            @(Get-DeviceRows 'ManagedPcNoSerial').Count | Should -Be 2
        }

        It 'finds a duplicate in another company, and leaves it to the linked company with the lowest id: <Owner>' -ForEach @(
            @{ OtherId = 2002; Owner = 'this one'; Count = 1 }
            @{ OtherId = 900; Owner = 'the other one'; Count = 0 }
        ) {
            $script:Links = @(New-Link)
            Mock Get-CIPPAzDataTableEntity { if ($Filter) { $script:Links } else { $script:Links; New-Link -CompanyId $OtherId } }
            $script:ServiceCis = @(New-Ci 1 -Serial 'SN01'; New-Ci 2 -Serial 'SN02' -Active $false)
            $script:OtherCis = @(New-Ci 9 -Serial 'SN02' -CompanyId $OtherId)
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows 'DuplicateSerial')
            $Rows.Count | Should -Be $Count
            if ($Count) { $Rows[0].check | Should -BeLike 'Duplicate serial in two or more companies:*' }
            @(Get-DeviceRows 'AutopilotInactiveCi').Count | Should -Be 0
            # The contract side stays visible when another tenant reports the duplicate.
            $script:Written.Where({ $_.checkId -eq 'PcServiceInactiveCi' }).Count | Should -Be (1 - $Count)
        }

        It 'finds a managed PC that is not in Autopilot, and an Autopilot device on another contract service' {
            $script:Autopilot = @('SN01', 'SN07', 'SN08')
            $script:OtherCis = @(New-Ci 7 -ServiceId 999 -Serial 'SN07' -ContractServiceId 70; New-Ci 8 -ServiceId 0 -Serial 'SN08' -Spare '1')
            Invoke-TenantReview
            $Rows = @(Get-DeviceRows)
            $Rows.Count | Should -Be 2
            @(Get-DeviceRows 'ManagedPcNotInAutopilot')[0].actual | Should -Be 'PC-2 (CI 2, serial SN02)'
            @(Get-DeviceRows 'ManagedPcNotInAutopilot')[0].status | Should -Be 'Mismatch'
            @(Get-DeviceRows 'AutopilotNotOnPcService')[0].subject | Should -Be 'SN07'
        }

        It 'keeps the rest of the review when the Device Review fails' {
            Mock Get-AutotaskConfigurationItemsBySerial { throw 'Autotask is unavailable' }
            Invoke-TenantReview
            @(Get-DeviceRows 'DeviceReviewFailed')[0].status | Should -Be 'Error'
            $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0].status | Should -Be 'OK'
            $script:Written.Where({ $_.checkId -eq 'TenantFailed' }).Count | Should -Be 0
        }

        It 'does not read Autopilot for a tenant without a managed contract' {
            $script:Links = @(New-Link -ContractId 0)
            Invoke-TenantReview
            Should -Invoke New-GraphGetRequest -Times 0
        }
    }

    Context 'N-central comparison' {
        It 'matches the workstations of the linked customer to the active CIs, ignoring other device classes' {
            $script:Links = @(New-Link -NcentralId '50')
            $script:ServiceCis = @(New-Ci 1 -NcId '1'; New-Ci 2 -NcId '2'; New-Ci 3 -Active $false -NcId '3')
            $script:NcDevices = @(New-NcDevice 1; New-NcDevice 2 -Class 'laptop - windows'; New-NcDevice 5 -Class 'Server - Windows')
            Invoke-TenantReview
            Should -Invoke Get-NcentralDevices -Times 1 -ParameterFilter { $OrgUnitId -eq 50 -and $Configuration.ApiHost -eq 'rmm.example.com' }
            $Nc = $script:Written.Where({ $_.checkId -eq 'NcentralWorkstations' })[0]
            $Nc.section | Should -Be 'PC Service Review'
            $Nc.check | Should -Be 'N-central workstations = active CIs on PC services'
            $Nc.status | Should -Be 'OK'
            $Nc.expected | Should -Be 2
            $Nc.actual | Should -Be 2
            $Nc.companyId | Should -Be '1001'
        }

        It 'lists the devices only in N-central and the CIs not found in N-central' {
            $script:Links = @(New-Link -NcentralId '50')
            $script:ServiceCis = @(New-Ci 1 -NcId '1'; New-Ci 2; New-Ci 4 -NcId '4')
            $script:NcDevices = @(New-NcDevice 1; New-NcDevice 9; New-NcDevice 8)
            Invoke-TenantReview
            $Nc = $script:Written.Where({ $_.checkId -eq 'NcentralWorkstations' })[0]
            $Nc.status | Should -Be 'Review'
            $Nc.expected | Should -Be 3
            $Nc.actual | Should -Be 3
            $Nc.detail | Should -Be 'In N-central but not an active CI on contract: NC-9, NC-8. Active CI on contract but not in N-central (by N-central Device ID): PC-2, PC-4.'
            $Nc.action | Should -Be 'Check each device listed. N-central is supporting evidence here; contract units follow the CIs.'
        }

        It 'reads a customer shared by two companies on one tenant once' {
            $script:Links = @(New-Link -NcentralId '50'; New-Link -CompanyId 1002 -Name 'Contoso Labs' -ContractId 5002 -Pc @() -NcentralId '50')
            $script:ServiceCis = @(New-Ci 1 -NcId '1'; New-Ci 2 -NcId '2')
            $script:NcDevices = @(New-NcDevice 1; New-NcDevice 2; New-NcDevice 2)
            Invoke-TenantReview
            Should -Invoke Get-NcentralDevices -Times 1
            $Nc = $script:Written.Where({ $_.checkId -eq 'NcentralWorkstations' })
            $Nc.Count | Should -Be 1
            $Nc[0].status | Should -Be 'OK'
            $Nc[0].actual | Should -Be 2
            $Nc[0].companyId | Should -Be ''
        }

        It 'skips N-central for a link without an N-central customer' {
            Invoke-TenantReview
            Should -Invoke Get-NcentralDevices -Times 0
            $script:Written.Where({ $_.checkId -eq 'NcentralWorkstations' }).Count | Should -Be 0
        }

        It 'notes that N-central is off instead of comparing, and shows no N-central evidence' {
            $script:Links = @(New-Link -NcentralId '50')
            $script:LooseCis = @(New-Ci 11 -Spare '1' -NcId '77')
            Invoke-TenantReview -NcentralEnabled $false
            Should -Invoke Get-NcentralDevices -Times 0
            $Nc = $script:Written.Where({ $_.checkId -eq 'NcentralWorkstations' })[0]
            $Nc.status | Should -Be 'Info'
            $Loose = $script:Written.Where({ $_.subject -eq '11' })[0]
            $Loose.check | Should -Be 'Contoso Ltd: spare'
            $Loose.detail | Should -Be 'Spare=Yes.'
        }

        It 'turns an N-central failure into an Error finding and still reviews the rest' {
            $script:Links = @(New-Link -NcentralId '50')
            $script:LooseCis = @(New-Ci 11 -Spare '1' -NcId '77')
            Mock Get-NcentralDevices { throw 'N-central authentication failed: token rejected' }
            Invoke-TenantReview
            $Nc = $script:Written.Where({ $_.checkId -eq 'NcentralWorkstations' })[0]
            $Nc.status | Should -Be 'Error'
            $Nc.detail | Should -Be 'N-central could not be read: N-central authentication failed: token rejected'
            $script:Written.Where({ $_.checkId -eq 'PcServiceUnits' })[0].status | Should -Be 'OK'
            $script:Written.Where({ $_.subject -eq '11' })[0].check | Should -Be 'Contoso Ltd: spare'
            $script:Written.Where({ $_.checkId -eq 'TenantFailed' }).Count | Should -Be 0
        }
    }

    It 'writes all findings in one batch with stable keys' {
        Invoke-TenantReview
        Should -Invoke Add-CIPPAzDataTableEntity -Times 1
        $First = @($script:Written | ForEach-Object { "$($_.RowKey)" }) | Sort-Object
        $script:Written.Clear()
        Invoke-TenantReview
        $Second = @($script:Written | ForEach-Object { "$($_.RowKey)" }) | Sort-Object
        $Second | Should -Be $First
        @($First | Select-Object -Unique).Count | Should -Be $First.Count
    }

    It 'turns a failure into an Error finding for the tenant' {
        Mock Get-AutotaskContractServiceUnits { throw 'Autotask is unavailable' }
        $Result = Invoke-TenantReview
        $Failed = $script:Written.Where({ $_.checkId -eq 'TenantFailed' })[0]
        $Failed.status | Should -Be 'Error'
        $Failed.detail | Should -Be 'Autotask is unavailable'
        $Result.CustomerId | Should -Be $script:TenantId
    }
}

Describe 'Device Review helpers' {
    It 'reads <Raw> as <Expected>' -ForEach @(
        @{ Raw = ' ab12-cd '; Expected = 'AB12-CD' }
        @{ Raw = 'N/A'; Expected = $null }
        @{ Raw = 'XY1'; Expected = $null }
        @{ Raw = 'Default string'; Expected = $null }
        @{ Raw = '0000000'; Expected = $null }
        @{ Raw = '   '; Expected = $null }
        @{ Raw = $null; Expected = $null }
        @{ Raw = '1234567'; Expected = '1234567' }
    ) {
        Get-ContractReviewSerial $Raw | Should -Be $Expected
    }

    It 'reads the name of the own company, id 0' {
        Mock Get-AutotaskAPIResource { [pscustomobject]@{ id = 0; companyName = 'Own Company' } }
        (Get-AutotaskCompanyNames -Ids @(0))['0'] | Should -Be 'Own Company'
    }

    It 'looks up serial numbers in parts, and leaves out the ones that would break the query' {
        $script:Queries = [System.Collections.Generic.List[object]]::new()
        Mock Get-AutotaskAPIResource { $script:Queries.Add(($SearchQuery | ConvertFrom-Json)) }
        Get-AutotaskConfigurationItemsBySerial -Serials @(@(1..31 | ForEach-Object { "SN$_" }); 'A&B')
        $script:Queries.Count | Should -Be 2
        @($script:Queries[0].filter[0].value).Count | Should -Be 30
        @($script:Queries[1].filter[0].value) | Should -Be @('SN31')
    }
}

Describe 'Push-ContractReviewLicenses' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Licenses = [ordered]@{}
        $script:Licenses[$script:Domain] = [System.Collections.Generic.List[object]]::new()
        $script:CountRows = @([pscustomobject]@{ PartitionKey = $script:Domain; Timestamp = [datetimeoffset]::UtcNow.AddHours(-1) })
        Mock Write-LogMessage {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-CIPPDbItem { if ($CountsOnly) { $script:CountRows } else { $script:Licenses } }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
        function Add-License {
            param([string]$Name, [int]$Available, [int]$Total = 10)
            $Data = @{ License = $Name; skuPartNumber = $Name; skuId = [guid]::NewGuid().ToString(); CountAvailable = "$Available"; CountUsed = "$($Total - $Available)"; TotalLicenses = "$Total"; TermInfo = @(@{ Term = 'Yearly'; TotalLicenses = $Total; NextLifecycle = '2030-06-01T00:00:00Z' }) } | ConvertTo-Json -Depth 4 -Compress
            $script:Licenses[$script:Domain].Add([pscustomobject]@{ RowKey = "LicenseOverview-$Name"; Data = $Data })
        }
    }

    It 'ignores free SKUs and licenses with none available' {
        Add-License 'Free Viral' 10000 -Total 10000
        Add-License 'Fully used' 0
        Push-ContractReviewLicenses -Item ([pscustomobject]@{ RunId = '1'; LicenseNotes = @() })
        $script:Written.Count | Should -Be 1
        $script:Written[0].check | Should -Be 'No unassigned licenses'
        $script:Written[0].status | Should -Be 'OK'
    }

    It 'flags unassigned licenses, and notes the ones matching licenseNotes as Info' {
        Add-License 'Contoso Plan 1' 2
        Add-License 'Extra Storage Add-on' 5
        Push-ContractReviewLicenses -Item ([pscustomobject]@{ RunId = '1'; LicenseNotes = @([pscustomobject]@{ match = '*Storage*'; note = 'Storage is not assigned to users.' }) })
        $Flagged = $script:Written.Where({ $_.status -eq 'Mismatch' })[0]
        $Flagged.check | Should -Be 'Contoso Plan 1: unassigned'
        $Flagged.expected | Should -Be 0
        $Flagged.actual | Should -Be 2
        $Flagged.detail | Should -Be 'Total 10, used 8. Terms: 10 x Yearly, renews 2030-06-01'
        $Noted = $script:Written.Where({ $_.status -eq 'Info' })[0]
        $Noted.check | Should -Be 'Extra Storage Add-on: unassigned (noted)'
        $Noted.detail | Should -BeLike 'Storage is not assigned to users. Total 10*'
        $script:Written.Where({ $_.status -eq 'OK' }).Count | Should -Be 0
    }

    # The escaped patterns are the ones escapeLicensePattern produces; tests/utils/contractReviewFormat.test.js checks that half.
    It 'matches only the license an escaped Add to Ignored pattern was made from' {
        $Name = 'Contoso [Plan] 1* (EU)? `x'
        Add-License $Name 2
        Add-License 'Contoso P 1 Extra (EU)y `x' 3
        Add-License 'Contoso [Plan] 1 and more (EU)? `x' 4
        Push-ContractReviewLicenses -Item ([pscustomobject]@{ RunId = '1'; LicenseNotes = @([pscustomobject]@{ match = 'Contoso `[Plan`] 1`* (EU)`? ``x'; note = 'Kept as spares.' }) })
        $Noted = @($script:Written.Where({ $_.status -eq 'Info' }))
        $Noted.Count | Should -Be 1
        $Noted[0].check | Should -BeExactly "$Name`: unassigned (noted)"
        $Noted[0].detail | Should -BeLike 'Kept as spares. Total 10*'
        $script:Written.Where({ $_.status -eq 'Mismatch' }).Count | Should -Be 2
    }

    It 'reports an Error for a tenant with no cached licenses' {
        $script:Licenses = [ordered]@{}
        $script:CountRows = @()
        Push-ContractReviewLicenses -Item ([pscustomobject]@{ RunId = '1'; LicenseNotes = @() })
        $script:Written.Count | Should -Be 1
        $script:Written[0].checkId | Should -Be 'LicenseCache'
        $script:Written[0].status | Should -Be 'Error'
    }
}

Describe 'Push-ContractReviewFinish' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Write-LogMessage {}
        Mock Get-CIPPDbItem {}
        Mock Get-CIPPTenantLookup { @{ '00000000-0000-4000-8000-000000000002' = [pscustomobject]@{ displayName = 'Fabrikam' } } }
        Mock Get-CIPPAzDataTableEntity {
            [pscustomobject]@{ section = 'User Service Review'; status = 'OK'; tenantId = $script:TenantId }
            [pscustomobject]@{ section = 'PC Service Review'; status = 'Mismatch'; tenantId = $script:TenantId }
            [pscustomobject]@{ section = 'License Review'; status = 'OK'; tenantId = $script:TenantId }
        }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
    }

    It 'adds an Error for a tenant that wrote no findings and marks the run complete with counts' {
        Push-ContractReviewFinish -Item ([pscustomobject]@{ Parameters = [pscustomobject]@{ RunId = '7'; CustomerIds = @($script:TenantId, '00000000-0000-4000-8000-000000000002') } })
        $Missing = $script:Written.Where({ $_.checkId -eq 'TenantFailed' })[0]
        $Missing.scope | Should -Be 'Fabrikam'
        $Run = $script:Written.Where({ $_.PartitionKey -eq 'run' })[0]
        $Run.state | Should -Be 'Complete'
        $Run.countOK | Should -Be 2
        $Run.countMismatch | Should -Be 1
        $Run.countError | Should -Be 1
    }
}

Describe 'Contract Review endpoints' {
    BeforeEach {
        Mock Write-LogMessage {}
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
    }

    It 'refuses a malformed compare date' {
        $Response = Invoke-ExecContractReviewRun -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ compareDate = '2030-13-01' } })
        $Response.StatusCode | Should -Be 400
    }

    It 'queues one item per linked tenant with an enabled link, plus the license review' {
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'ContractReviewRuns' { }
                'Extensionsconfig' { [pscustomobject]@{ config = '{"ContractReview":{"sopUrl":"https://docs.example/sop","ciCategoryIds":"7, 8","licenseNotes":[{"match":"*Storage*","note":"Not per user."}]}}' } }
                'ContractReviewLinks' {
                    [pscustomobject]@{ PartitionKey = 'tenant-a'; RowKey = '1'; enabled = $true }
                    [pscustomobject]@{ PartitionKey = 'tenant-a'; RowKey = '2'; enabled = $false }
                    [pscustomobject]@{ PartitionKey = 'tenant-b'; RowKey = '3'; enabled = $false }
                }
            }
        }
        Mock Start-CIPPOrchestrator { $script:Queued = $InputObject }
        $Response = Invoke-ExecContractReviewRun -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ compareDate = '2030-04-01' } })
        $Response.StatusCode | Should -Be 202
        $Response.Body.runId | Should -Match '^\d{19}$'
        $Tenants = @($script:Queued.Batch).Where({ $_.FunctionName -eq 'ContractReviewTenant' })
        $Tenants.Count | Should -Be 1
        $Tenants[0].CustomerId | Should -Be 'tenant-a'
        $Tenants[0].CompareDate | Should -Be '2030-04-01'
        $Tenants[0].CategoryIds | Should -Be @(7, 8)
        $Tenants[0].Ncentral.Enabled | Should -BeFalse
        $Tenants[0].Ncentral.DeviceClasses | Should -Be @('Workstations - Windows', 'Laptop - Windows')
        @($script:Queued.Batch).Where({ $_.FunctionName -eq 'ContractReviewLicenses' })[0].LicenseNotes[0].match | Should -Be '*Storage*'
        $script:Queued.PostExecution.FunctionName | Should -Be 'ContractReviewFinish'
        $script:Written[0].state | Should -Be 'Running'
        $script:Written[0].sopUrl | Should -Be 'https://docs.example/sop'
    }

    It 'passes the N-central settings and the chosen device classes to each tenant' {
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'Extensionsconfig' { [pscustomobject]@{ config = '{"NCentral":{"Enabled":true,"ApiHost":"rmm.example.com","APIKey":"SentToKeyVault"},"ContractReview":{"ncentralDeviceClasses":"Laptop - Windows, Workstations - Mac"}}' } }
                'ContractReviewLinks' { [pscustomobject]@{ PartitionKey = 'tenant-a'; RowKey = '1'; enabled = $true } }
            }
        }
        Mock Start-CIPPOrchestrator { $script:Queued = $InputObject }
        $null = Invoke-ExecContractReviewRun -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{} })
        $Tenant = @($script:Queued.Batch).Where({ $_.FunctionName -eq 'ContractReviewTenant' })[0]
        $Tenant.Ncentral.Enabled | Should -BeTrue
        $Tenant.Ncentral.ApiHost | Should -Be 'rmm.example.com'
        $Tenant.Ncentral.DeviceClasses | Should -Be @('Laptop - Windows', 'Workstations - Mac')
        $Tenant.Ncentral.PSObject.Properties.Name | Should -Not -Contain 'APIKey'
    }

    It 'refuses to start while another run is still going' {
        Mock Get-CIPPAzDataTableEntity { if ($Context -eq 'ContractReviewRuns') { [pscustomobject]@{ RowKey = '1'; startedBy = 'someone' } } }
        Mock Start-CIPPOrchestrator {}
        $Response = Invoke-ExecContractReviewRun -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{} })
        $Response.StatusCode | Should -Be 409
        Should -Invoke Start-CIPPOrchestrator -Times 0
    }

    It 'refuses a malformed run id and answers 404 for an unknown run' {
        (Invoke-ListContractReviewFindings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ runId = 'abc' } })).StatusCode | Should -Be 400
        Mock Get-CIPPAzDataTableEntity {}
        (Invoke-ListContractReviewFindings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ runId = '0000000000000000001' } })).StatusCode | Should -Be 404
    }

    It 'saves a link with names read from Autotask, not from the request' {
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-AzureBillingAutotaskNames { [pscustomobject]@{ companyName = 'Contoso Ltd'; contractName = 'Contoso Managed Services' } }
        Mock Get-AutotaskServices { [pscustomobject]@{ id = 201 }; [pscustomobject]@{ id = 301 } }
        $Body = [pscustomobject]@{ tenantFilter = $script:Domain; companyId = 1001; contractId = 5001; companyName = 'Typed name'; userServiceIds = @(201); pcServiceIds = @(301) }
        $Response = Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })
        $Response.StatusCode | Should -Be 200
        $script:Written[0].PartitionKey | Should -Be $script:TenantId
        $script:Written[0].RowKey | Should -Be '1001'
        $script:Written[0].companyName | Should -Be 'Contoso Ltd'
        $script:Written[0].userSkuIds | Should -Be "[`"$($script:Bp)`"]"
    }

    It 'refuses a link without a company, or with an unknown service' {
        (Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ tenantFilter = $script:Domain; contractId = 5001; userServiceIds = @(201) } })).StatusCode | Should -Be 400
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-AzureBillingAutotaskNames { [pscustomobject]@{ companyName = 'Contoso Ltd'; contractName = 'Contoso Managed Services' } }
        Mock Get-AutotaskServices { [pscustomobject]@{ id = 201 } }
        $Response = Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ tenantFilter = $script:Domain; companyId = 1001; contractId = 5001; userServiceIds = @(201, 999) } })
        $Response.StatusCode | Should -Be 400
        $script:Written.Count | Should -Be 0
    }

    It 'saves the N-central customer id on a link and refuses one that is not an id' {
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-AzureBillingAutotaskNames { [pscustomobject]@{ companyName = 'Contoso Ltd'; contractName = 'Contoso Managed Services' } }
        Mock Get-AutotaskServices { [pscustomobject]@{ id = 201 } }
        $Body = [pscustomobject]@{ tenantFilter = $script:Domain; companyId = 1001; contractId = 5001; userServiceIds = @(201); ncentralCustomerId = 'Contoso' }
        (Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })).StatusCode | Should -Be 400
        $script:Written.Count | Should -Be 0
        $Body.ncentralCustomerId = 50
        (Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })).StatusCode | Should -Be 200
        $script:Written[0].ncentralCustomerId | Should -Be '50'
    }

    It 'lists N-central customers as id and name, and refuses while the integration is off' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"NCentral":{"Enabled":false,"ApiHost":"rmm.example.com"}}' } }
        Mock Get-NcentralCustomers {}
        (Invoke-ListNcentralCustomers -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })).StatusCode | Should -Be 400
        Should -Invoke Get-NcentralCustomers -Times 0
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"NCentral":{"Enabled":true,"ApiHost":"rmm.example.com"}}' } }
        Mock Get-NcentralCustomers { [pscustomobject]@{ customerId = 60; customerName = 'Fabrikam'; parentId = 1 }; [pscustomobject]@{ customerId = 50; customerName = 'Contoso'; parentId = 1 } }
        $Response = Invoke-ListNcentralCustomers -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })
        $Response.StatusCode | Should -Be 200
        $Response.Body[0].id | Should -Be 50
        $Response.Body[0].name | Should -Be 'Contoso'
        $Response.Body.Count | Should -Be 2
        Mock Get-NcentralCustomers { throw 'N-central authentication failed: token rejected' }
        (Invoke-ListNcentralCustomers -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })).StatusCode | Should -Be 500
    }

    It 'reads the settings with the default device classes and the category ids as numbers' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"ContractReview":{"ciCategoryIds":"7, 8","licenseNotes":[{"match":"*Storage*","note":"Not per user."},{"match":"","note":"dropped"}]}}' } }
        $Response = Invoke-ListContractReviewSettings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })
        $Response.StatusCode | Should -Be 200
        $Response.Body.ciCategoryIds | Should -Be @(7, 8)
        @($Response.Body.licenseNotes).Count | Should -Be 1
        $Response.Body.sopUrl | Should -Be ''
        $Response.Body.ncentralDeviceClasses | Should -Be @('Workstations - Windows', 'Laptop - Windows')
        Mock Get-CIPPAzDataTableEntity {}
        $Response = Invoke-ListContractReviewSettings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })
        $Response.StatusCode | Should -Be 200
        ConvertTo-Json -InputObject $Response.Body -Compress | Should -BeLike '*"ciCategoryIds":`[`]*"licenseNotes":`[`]*'
    }

    It 'saves only the Contract Review settings and keeps the other integrations' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"NCentral":{"Enabled":true,"ApiHost":"rmm.example.com"},"ContractReview":{"ciCategoryIds":"1","APIKey":"SentToKeyVault"}}' } }
        $Body = [pscustomobject]@{
            ciCategoryIds         = @(7, [pscustomobject]@{ value = 8; label = '8' }, 7)
            licenseNotes          = @([pscustomobject]@{ match = ' *Storage* '; note = 'Not per user.' }, [pscustomobject]@{ match = ''; note = '' })
            sopUrl                = 'https://docs.example/sop'
            ncentralDeviceClasses = @('Laptop - Windows', [pscustomobject]@{ value = 'Workstations - Mac' })
        }
        $Response = Invoke-ExecContractReviewSettings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })
        $Response.StatusCode | Should -Be 200
        $Saved = $script:Written[0].config | ConvertFrom-Json
        $Saved.NCentral.ApiHost | Should -Be 'rmm.example.com'
        $Saved.ContractReview.APIKey | Should -Be 'SentToKeyVault'
        $Saved.ContractReview.ciCategoryIds | Should -Be '7, 8'
        @($Saved.ContractReview.licenseNotes).Count | Should -Be 1
        $Saved.ContractReview.licenseNotes[0].match | Should -Be '*Storage*'
        $Saved.ContractReview.sopUrl | Should -Be 'https://docs.example/sop'
        $Saved.ContractReview.ncentralDeviceClasses | Should -Be @('Laptop - Windows', 'Workstations - Mac')
    }

    It 'refuses settings with <Case>' -ForEach @(
        @{ Case = 'a bad category id'; Change = @{ ciCategoryIds = 'seven' }; Says = '*seven*' }
        @{ Case = 'a note without a pattern'; Change = @{ licenseNotes = @([pscustomobject]@{ match = ''; note = 'No pattern.' }) }; Says = '*No pattern.*' }
        @{ Case = 'a pattern that cannot be read'; Change = @{ licenseNotes = @([pscustomobject]@{ match = '*Storage*'; note = 'Fine.' }, [pscustomobject]@{ match = 'Contoso [Plan'; note = 'Spares.' }) }; Says = "*'Contoso ``[Plan' is not a valid pattern*" }
        @{ Case = 'a non-https SOP link'; Change = @{ sopUrl = 'http://docs.example/sop' }; Says = '*https*' }
        @{ Case = 'a password in the SOP link'; Change = @{ sopUrl = 'https://user:secret@docs.example/sop' }; Says = '*https*' }
        @{ Case = 'no category field'; Change = @{ ciCategoryIds = $null }; Says = '*left out ciCategoryIds.*' }
        @{ Case = 'no license notes field'; Change = @{ licenseNotes = $null }; Says = '*left out licenseNotes.*' }
        @{ Case = 'no SOP field'; Change = @{ sopUrl = $null }; Says = '*left out sopUrl.*' }
        @{ Case = 'no device class field'; Change = @{ ncentralDeviceClasses = $null }; Says = '*left out ncentralDeviceClasses.*' }
    ) {
        Mock Get-CIPPAzDataTableEntity {}
        $Body = @{ ciCategoryIds = @(7); licenseNotes = @(); sopUrl = ''; ncentralDeviceClasses = @() }
        foreach ($Key in $Change.Keys) { if ($null -eq $Change[$Key]) { $Body.Remove($Key) } else { $Body[$Key] = $Change[$Key] } }
        $Response = Invoke-ExecContractReviewSettings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]$Body })
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike $Says
        $script:Written.Count | Should -Be 0
    }

    It 'clears the settings that are sent empty' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"NCentral":{"Enabled":true},"ContractReview":{"ciCategoryIds":"7, 8","licenseNotes":[{"match":"*Storage*","note":"Not per user."}],"sopUrl":"https://docs.example/sop","ncentralDeviceClasses":["Laptop - Windows"]}}' } }
        $Body = '{"ciCategoryIds":[],"licenseNotes":[],"sopUrl":"","ncentralDeviceClasses":[]}' | ConvertFrom-Json
        (Invoke-ExecContractReviewSettings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })).StatusCode | Should -Be 200
        $Saved = $script:Written[0].config | ConvertFrom-Json
        $Saved.NCentral.Enabled | Should -BeTrue
        ConvertTo-Json -InputObject $Saved.ContractReview -Compress | Should -Be '{"ciCategoryIds":"","licenseNotes":[],"sopUrl":"","ncentralDeviceClasses":[]}'
    }

    It 'appends one ignored license and keeps the rest of the settings' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"NCentral":{"Enabled":true,"ApiHost":"rmm.example.com"},"ContractReview":{"ciCategoryIds":"7, 8","licenseNotes":[{"match":"*Storage*","note":"Not per user."}],"sopUrl":"https://docs.example/sop","APIKey":"SentToKeyVault"}}' } }
        $Response = Invoke-ExecContractReviewIgnoreLicense -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ match = ' Contoso Plan 1 '; note = ' Kept as spares. ' } })
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -BeLike '*all tenants*next review*past reviews do not change*'
        $script:Written.Count | Should -Be 1
        $Saved = $script:Written[0].config | ConvertFrom-Json
        $Saved.NCentral.ApiHost | Should -Be 'rmm.example.com'
        $Saved.ContractReview.ciCategoryIds | Should -Be '7, 8'
        $Saved.ContractReview.sopUrl | Should -Be 'https://docs.example/sop'
        $Saved.ContractReview.APIKey | Should -Be 'SentToKeyVault'
        $Saved.ContractReview.licenseNotes.match | Should -Be @('*Storage*', 'Contoso Plan 1')
        $Saved.ContractReview.licenseNotes.note | Should -Be @('Not per user.', 'Kept as spares.')
    }

    It 'stores the first ignored license as a list' {
        Mock Get-CIPPAzDataTableEntity {}
        (Invoke-ExecContractReviewIgnoreLicense -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ match = 'Contoso Plan 1'; note = 'Spares.' } })).StatusCode | Should -Be 200
        $script:Written[0].config | Should -Be '{"ContractReview":{"licenseNotes":[{"match":"Contoso Plan 1","note":"Spares."}]}}'
    }

    It 'does not add a pattern that is already ignored' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"ContractReview":{"licenseNotes":[{"match":"Contoso Plan 1","note":"Spares."}]}}' } }
        $Response = Invoke-ExecContractReviewIgnoreLicense -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ match = 'contoso plan 1'; note = 'Again.' } })
        $Response.StatusCode | Should -Be 400
        $Response.Body.Results | Should -BeLike "*already ignored*Spares.*"
        $script:Written.Count | Should -Be 0
    }

    It 'refuses to ignore a license with <Case>' -ForEach @(
        @{ Case = 'no reason'; Match = 'Contoso Plan 1'; Note = $null }
        @{ Case = 'a blank reason'; Match = 'Contoso Plan 1'; Note = "  `t" }
        @{ Case = 'no pattern'; Match = ' '; Note = 'Spares.' }
        @{ Case = 'a pattern that cannot be read'; Match = 'Contoso [Plan'; Note = 'Spares.' }
    ) {
        Mock Get-CIPPAzDataTableEntity {}
        (Invoke-ExecContractReviewIgnoreLicense -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ match = $Match; note = $Note } })).StatusCode | Should -Be 400
        $script:Written.Count | Should -Be 0
    }

    It 'lists the configuration item categories for the picker' {
        Mock Get-AutotaskConfigurationItemCategories { [pscustomobject]@{ id = 8; name = 'Workstation' }; [pscustomobject]@{ id = 7; name = 'Laptop' } }
        $Response = Invoke-ListAzureBillingAutotask -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ type = 'cicategories' } })
        $Response.StatusCode | Should -Be 200
        $Response.Body.name | Should -Be @('Laptop', 'Workstation')
        Mock Get-AutotaskConfigurationItemCategories { throw 'Autotask is unreachable' }
        (Invoke-ListAzureBillingAutotask -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ type = 'cicategories' } })).StatusCode | Should -Be 500
    }

    It 'lists the services on one contract for the picker, and refuses a contract id that is not a number' {
        Mock Get-AutotaskContractServices { [pscustomobject]@{ id = 301; name = 'Managed PC' }; [pscustomobject]@{ id = 201; name = 'Managed User' } }
        Mock Get-AutotaskServices {}
        $Response = Invoke-ListAzureBillingAutotask -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ type = 'services'; contractId = '5001' } })
        $Response.StatusCode | Should -Be 200
        $Response.Body[0].name | Should -Be 'Managed PC'
        $Response.Body.Count | Should -Be 2
        Should -Invoke Get-AutotaskContractServices -Times 1 -ParameterFilter { $ContractId -eq 5001 }
        Should -Invoke Get-AutotaskServices -Times 0
        (Invoke-ListAzureBillingAutotask -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ type = 'services'; contractId = 'abc' } })).StatusCode | Should -Be 400
    }

    It 'answers 404 when removing a link that does not exist' {
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso' } }
        Mock Get-CIPPAzDataTableEntity {}
        Mock Remove-AzDataTableEntity {}
        (Invoke-ExecRemoveContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ tenantFilter = $script:Domain; companyId = 1001 } })).StatusCode | Should -Be 404
        Should -Invoke Remove-AzDataTableEntity -Times 0
    }
}

Describe 'Microsoft License Review' {
    BeforeAll {
        $script:SkuA = 'aaaaaaaa-0000-4000-8000-000000000001'
        $script:SkuB = 'bbbbbbbb-0000-4000-8000-000000000002'
        $script:SkuC = 'cccccccc-0000-4000-8000-000000000003'
        function New-MicrosoftLink {
            param([long]$CompanyId = 1001, [string]$Name = 'Contoso Ltd', [long[]]$Microsoft = @(6001), [switch]$Managed, [string]$NcentralId = '', [string[]]$Skus = @(), [long[]]$User = @(201), [string[]]$Admins = @())
            $Link = if ($Managed) { New-Link -CompanyId $CompanyId -Name $Name -Skus $Skus -User $User -NcentralId $NcentralId -Admins $Admins } else { New-Link -CompanyId $CompanyId -Name $Name -User @() -Pc @() -Skus $Skus -NcentralId $NcentralId -Admins $Admins }
            if (-not $Managed) { $Link.PSObject.Properties.Remove('contractId'); $Link.PSObject.Properties.Remove('contractName') }
            $Link | Add-Member -NotePropertyMembers @{
                microsoftContractIds   = ConvertTo-Json -InputObject @($Microsoft) -Compress
                microsoftContractNames = ConvertTo-Json -InputObject @(foreach ($Id in $Microsoft) { "Microsoft $Id" }) -Compress
            }
            $Link
        }
        function New-LicenseRow {
            param([string]$Sku, [string]$Name, [int]$Total, [int]$Available = 0)
            $Data = @{ License = $Name; skuId = $Sku; CountAvailable = "$Available"; TotalLicenses = "$Total"; TermInfo = @(@{ Status = 'Enabled'; Term = 'Yearly'; TotalLicenses = $Total; NextLifecycle = '2030-04-01T00:00:00Z' }) } | ConvertTo-Json -Depth 4 -Compress
            [pscustomobject]@{ PartitionKey = $script:Domain; RowKey = "LicenseOverview-$Sku"; Data = $Data }
        }
        function New-Mapping {
            param([string]$Sku, [long[]]$Services = @(), [string]$Tenant = 'default', [string]$Name = 'Saved name', [string]$NotBilled, [long]$Service)
            [pscustomobject]@{
                PartitionKey = $Tenant
                RowKey       = if ($Service) { "service-$Service" } else { "sku-$Sku" }
                name         = $Name
                notBilled    = [bool]$NotBilled
                reason       = $NotBilled
                serviceIds   = ConvertTo-Json -InputObject @($Services) -Compress
                serviceNames = ConvertTo-Json -InputObject @(foreach ($Id in $Services) { "Saved $Id" }) -Compress
            }
        }
        function Get-MicrosoftRows { $script:Written.Where({ $_.section -eq 'Microsoft License Review' }) }
    }

    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Links = @(New-MicrosoftLink)
        $script:Mappings = @(New-Mapping $script:SkuA 401)
        $script:Owned = @(New-LicenseRow $script:SkuA 'Plan A' 5)
        $script:CacheTimestamp = [datetimeoffset]::UtcNow.AddHours(-2)
        $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 5 -ContractId 6001)
        Mock Write-LogMessage {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'ContractReviewLinks' { $script:Links }
                'ContractReviewProducts' { $script:Mappings }
            }
        }
        Mock Get-AutotaskServices { foreach ($Id in $Ids) { [pscustomobject]@{ id = $Id; name = "Service $Id" } } }
        Mock Get-AutotaskContractServiceUnits { @($script:UnitRows).Where({ $_.contractID -eq $ContractId -and (-not $ServiceIds -or $ServiceIds -contains $_.serviceID) }) }
        Mock Get-AutotaskConfigurationItems {}
        Mock Get-NcentralDevices {}
        Mock Get-CIPPDbItem {
            if ($CountsOnly) { if ($script:CacheTimestamp) { [pscustomobject]@{ RowKey = "$Type-Count"; Timestamp = $script:CacheTimestamp } } }
            elseif ($Type -eq 'LicenseOverview') { $script:Owned }
            elseif ($Type -eq 'Groups') { New-GroupRow 'Licensed users' @('u1') }
            elseif ($Type -eq 'Users') { New-UserRow 'u1' -ByGroup }
        }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
    }

    Context 'owned against billed' {
        It 'is OK when every license is billed' {
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftLicenseUnits'
            $Rows[0].status | Should -Be 'OK'
            $Rows[0].subject | Should -Be $script:SkuA
            $Rows[0].expected | Should -Be 5
            $Rows[0].actual | Should -Be 5
            $Rows[0].check | Should -Be 'Plan A licenses = Service 401 units from 2030-04-01'
        }

        It 'asks for an increase when more licenses are owned than billed' {
            $script:Owned = @(New-LicenseRow $script:SkuA 'Plan A' 7 -Available 3)
            Invoke-TenantReview
            $Row = @(Get-MicrosoftRows)[0]
            $Row.status | Should -Be 'Mismatch'
            $Row.expected | Should -Be 7
            $Row.action | Should -Be 'Increase Service 401 from 5 to 7, effective the date the licenses were added.'
        }

        It 'asks for a decrease on the 1st of next month when fewer are owned than billed' {
            $script:Owned = @(New-LicenseRow $script:SkuA 'Plan A' 3)
            Invoke-TenantReview
            $Row = @(Get-MicrosoftRows)[0]
            $Row.status | Should -Be 'Mismatch'
            $Row.action | Should -Be 'Decrease Service 401 from 5 to 3, effective 2030-04-01 (1st of the following month).'
        }

        It 'reviews instead when the units of today match and a change is already scheduled' {
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-03-31' 5 -ContractId 6001; New-UnitRow 401 '2030-04-01' '2030-04-30' 4 -ContractId 6001)
            Invoke-TenantReview
            $Row = @(Get-MicrosoftRows)[0]
            $Row.status | Should -Be 'Review'
            $Row.actual | Should -Be 4
            $Row.detail | Should -BeLike '*Scheduled change already on the contract: 5 now -> 4 from 2030-04-01.*License terms: 5 x Yearly, renews 2030-04-01.'
        }

        It 'is OK when the scheduled change brings the units to the licenses owned' {
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-03-31' 6 -ContractId 6001; New-UnitRow 401 '2030-04-01' '2030-04-30' 5 -ContractId 6001)
            Invoke-TenantReview
            @(Get-MicrosoftRows)[0].status | Should -Be 'OK'
        }

        It 'adds up monthly and annual services over every contract, the managed one only for mapped services' {
            $script:Links = @(New-MicrosoftLink -Managed -Microsoft 6001, 6002)
            $script:Mappings = @(New-Mapping $script:SkuA 401, 402)
            $script:UnitRows = @(
                New-UnitRow 401 '2030-03-01' '2030-04-30' 1 -ContractId 6001
                New-UnitRow 402 '2030-03-01' '2030-04-30' 2 -ContractId 6002
                New-UnitRow 402 '2030-03-01' '2030-04-30' 2 -ContractId 5001
                New-UnitRow 499 '2030-03-01' '2030-04-30' 9 -ContractId 5001
                New-UnitRow 201 '2030-03-01' '2030-04-30' 1
                New-UnitRow 301 '2030-03-01' '2030-04-30' 0
            )
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].status | Should -Be 'OK'
            $Rows[0].actual | Should -Be 5
            $Rows[0].detail | Should -BeLike '*Managed Services: Service 402 2*Microsoft 6001: Service 401 1*Microsoft 6002: Service 402 2*'
        }

        It 'reads a contract picked as both the managed and the Microsoft contract once' {
            $script:Links = @(New-MicrosoftLink -Managed -Microsoft 5001)
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 5; New-UnitRow 201 '2030-03-01' '2030-04-30' 1; New-UnitRow 301 '2030-03-01' '2030-04-30' 2)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].actual | Should -Be 5
        }

        It 'pools the contracts of every company on the tenant' {
            $script:Links = @(New-MicrosoftLink; New-MicrosoftLink -CompanyId 1002 -Name 'Contoso Labs' -Microsoft 6002)
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 2 -ContractId 6001; New-UnitRow 401 '2030-03-01' '2030-04-30' 3 -ContractId 6002)
            Invoke-TenantReview
            $Row = @(Get-MicrosoftRows)[0]
            $Row.status | Should -Be 'OK'
            $Row.companyId | Should -Be ''
        }
    }

    Context 'products sharing a service' {
        It 'compares them together, also through a third product' {
            $script:Mappings = @(New-Mapping $script:SkuA 401; New-Mapping $script:SkuB 401, 402; New-Mapping $script:SkuC 402)
            $script:Owned = @(New-LicenseRow $script:SkuA 'Plan A' 2; New-LicenseRow $script:SkuC 'Plan C' 3; New-LicenseRow $script:SkuB 'Plan B' 1)
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 4 -ContractId 6001; New-UnitRow 402 '2030-03-01' '2030-04-30' 2 -ContractId 6001)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].status | Should -Be 'OK'
            $Rows[0].expected | Should -Be 6
            $Rows[0].subject | Should -Be "$($script:SkuA)+$($script:SkuB)+$($script:SkuC)"
            $Rows[0].check | Should -Be 'Plan A + Plan B + Plan C licenses = Service 401 + Service 402 units from 2030-04-01'
            $Rows[0].detail | Should -BeLike 'Licenses owned: Plan A 2, Plan B 1, Plan C 3.*'
        }

        It 'does not join owned products through one that is not owned' {
            $script:Mappings = @(New-Mapping $script:SkuA 401; New-Mapping $script:SkuB 401, 402; New-Mapping $script:SkuC 402)
            $script:Owned = @(New-LicenseRow $script:SkuA 'Plan A' 2; New-LicenseRow $script:SkuC 'Plan C' 3)
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 2 -ContractId 6001; New-UnitRow 402 '2030-03-01' '2030-04-30' 3 -ContractId 6001)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 2
            $Rows.status | Should -Be @('OK', 'OK')
        }
    }

    Context 'not mapped, not billed, not owned' {
        It 'reviews an owned product with no mapping, but not a free one or one with no active licenses' {
            $script:Mappings = @()
            $script:Owned = @(New-LicenseRow $script:SkuA 'Plan A' 5; New-LicenseRow $script:SkuB 'Free plan' 10000 -Available 9950; New-LicenseRow $script:SkuC 'Expired plan' 0)
            $script:UnitRows = @()
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftLicenseUnmapped'
            $Rows[0].status | Should -Be 'Review'
            $Rows[0].check | Should -Be 'Plan A: unmapped'
        }

        It 'compares a mapped product with 9999 or more licenses' {
            $script:Owned = @(New-LicenseRow $script:SkuA 'Storage' 12000 -Available 12000)
            Invoke-TenantReview
            @(Get-MicrosoftRows)[0].status | Should -Be 'Mismatch'
        }

        It 'notes a product that is not billed, with the reason' {
            $script:Mappings = @(New-Mapping $script:SkuA -NotBilled 'Included in another plan.')
            $script:UnitRows = @()
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftLicenseNotBilled'
            $Rows[0].status | Should -Be 'Info'
            $Rows[0].detail | Should -Be 'Included in another plan.'
        }

        It 'reports a billed product the tenant does not own, under the same key as when it did' {
            Invoke-TenantReview
            $Key = @(Get-MicrosoftRows)[0].RowKey
            $script:Written.Clear()
            $script:Owned = @(New-LicenseRow $script:SkuB 'Free plan' 10000)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].status | Should -Be 'Mismatch'
            $Rows[0].expected | Should -Be 0
            $Rows[0].actual | Should -Be 5
            $Rows[0].check | Should -BeLike 'Saved name licenses = *'
            $Rows[0].RowKey | Should -Be $Key
        }

        It 'reviews a service on a Microsoft contract with no product, except with no units or marked as not Microsoft' {
            $script:Mappings = @(New-Mapping $script:SkuA 401; New-Mapping -Service 403 -NotBilled 'Other software.')
            $script:UnitRows = @(
                New-UnitRow 401 '2030-03-01' '2030-04-30' 5 -ContractId 6001
                New-UnitRow 402 '2030-03-01' '2030-04-30' 3 -ContractId 6001
                New-UnitRow 403 '2030-03-01' '2030-04-30' 8 -ContractId 6001
                New-UnitRow 404 '2030-03-01' '2030-04-30' 0 -ContractId 6001
            )
            Invoke-TenantReview
            $Rows = @(@(Get-MicrosoftRows).Where({ $_.checkId -eq 'MicrosoftServiceUnmapped' }))
            $Rows.Count | Should -Be 1
            $Rows[0].status | Should -Be 'Review'
            $Rows[0].subject | Should -Be '6001|402'
            $Rows[0].actual | Should -Be 3
        }

        It 'has one OK finding when there is nothing to compare' {
            $script:Owned = @(New-LicenseRow $script:SkuB 'Free plan' 10000)
            $script:UnitRows = @()
            Invoke-TenantReview
            $script:Written.Count | Should -Be 1
            $script:Written[0].checkId | Should -Be 'MicrosoftLicenseNone'
            $script:Written[0].status | Should -Be 'OK'
        }
    }

    Context 'layering' {
        It 'uses a tenant override instead of the default, not together with it' {
            $script:Mappings = @(New-Mapping $script:SkuA 401; New-Mapping $script:SkuA 402 -Tenant $script:TenantId)
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 9 -ContractId 6001; New-UnitRow 402 '2030-03-01' '2030-04-30' 5 -ContractId 6001)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Where({ $_.checkId -eq 'MicrosoftLicenseUnits' })[0].status | Should -Be 'OK'
            $Rows.Where({ $_.checkId -eq 'MicrosoftLicenseUnits' })[0].actual | Should -Be 5
            $Rows.Where({ $_.checkId -eq 'MicrosoftServiceUnmapped' })[0].subject | Should -Be '6001|401'
        }

        It 'can mark a product as not billed for one tenant' {
            $script:Mappings = @(New-Mapping $script:SkuA 401; New-Mapping $script:SkuA -Tenant $script:TenantId -NotBilled 'Free for this client.')
            $script:UnitRows = @()
            Invoke-TenantReview
            @(Get-MicrosoftRows).checkId | Should -Be @('MicrosoftLicenseNotBilled')
        }

        It 'reads the defaults and only this tenant from the table' {
            Invoke-TenantReview
            Should -Invoke Get-CIPPAzDataTableEntity -Times 1 -ParameterFilter { $Context -eq 'ContractReviewProducts' -and $Filter -eq "PartitionKey eq 'default' or PartitionKey eq '$($script:TenantId)'" }
        }
    }

    Context 'user licenses' {
        BeforeEach {
            $script:Mappings = @(New-Mapping $script:Bp 401)
            $script:Owned = @(New-LicenseRow $script:Bp 'User plan' 9)
        }

        It 'leaves out the license User Service Review compares, and notes units that bill it as well' {
            $script:Links = @(New-MicrosoftLink -Managed)
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 2 -ContractId 6001; New-UnitRow 201 '2030-03-01' '2030-04-30' 1)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftLicenseCovered'
            $Rows[0].status | Should -Be 'Info'
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-04-30' 1)
            $script:Written.Clear()
            Invoke-TenantReview
            @(Get-MicrosoftRows).checkId | Should -Be @('MicrosoftLicenseNone')
        }

        It 'compares it on a tenant without user services (managed: <Managed>)' -ForEach @(@{ Managed = $true }, @{ Managed = $false }) {
            $script:Links = @(New-MicrosoftLink -Managed:$Managed -User @())
            $script:UnitRows = @(New-UnitRow 401 '2030-03-01' '2030-04-30' 2 -ContractId 6001)
            Invoke-TenantReview
            $Row = @(Get-MicrosoftRows)[0]
            $Row.checkId | Should -Be 'MicrosoftLicenseUnits'
            $Row.status | Should -Be 'Mismatch'
        }
    }

    Context 'Microsoft-only companies' {
        It 'get no user, PC or device findings' {
            $script:Links = @(New-MicrosoftLink -NcentralId '50' -Admins 'admin@contoso.com')
            Mock Get-AutotaskConfigurationItems { New-Ci 11 }
            Invoke-TenantReview
            $script:Written.section | Select-Object -Unique | Should -Be 'Microsoft License Review'
            Should -Invoke Get-AutotaskConfigurationItems -Times 0 -Exactly
            Should -Invoke Get-NcentralDevices -Times 0 -Exactly
        }

        It 'do not change the findings of a managed company on the same tenant' {
            $script:Links = @(New-Link)
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-04-30' 1; New-UnitRow 301 '2030-03-01' '2030-04-30' 0)
            Mock Get-AutotaskConfigurationItems { if ($CompanyId -eq 1001 -and $NoContract) { New-Ci 11 } elseif ($CompanyId -ne 1001) { New-Ci 99 } }
            Invoke-TenantReview
            $Before = @($script:Written.Where({ $_.section -ne 'Microsoft License Review' }) | ForEach-Object { "$($_.RowKey)|$($_.status)|$($_.check)|$($_.companyId)|$($_.detail)" } | Sort-Object)
            $script:Written.Clear()
            $script:Links = @(New-Link; New-MicrosoftLink -CompanyId 1002 -Name 'Contoso Labs' -Skus $script:SkuA -Admins 'gone@contoso.com' -NcentralId '51')
            Invoke-TenantReview
            $After = @($script:Written.Where({ $_.section -ne 'Microsoft License Review' }) | ForEach-Object { "$($_.RowKey)|$($_.status)|$($_.check)|$($_.companyId)|$($_.detail)" } | Sort-Object)
            $Before.Count | Should -BeGreaterThan 2
            $After | Should -Be $Before
        }
    }

    Context 'data that cannot be read' {
        It 'notes a tenant with no Microsoft contract once' {
            $script:Links = @(New-Link)
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftLicenseNoContract'
            $Rows[0].status | Should -Be 'Info'
        }

        It 'reports an Error and compares nothing when the cache is <Case>' -ForEach @(@{ Case = 'missing'; Missing = $true }, @{ Case = 'empty'; Missing = $false }) {
            if ($Missing) { $script:CacheTimestamp = $null } else { $script:Owned = @() }
            Invoke-TenantReview
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftLicenseCache'
            $Rows[0].status | Should -Be 'Error'
        }

        It 'reports an old cache and still compares' {
            $script:CacheTimestamp = [datetimeoffset]::UtcNow.AddHours(-40)
            Invoke-TenantReview
            @(Get-MicrosoftRows).checkId | Should -Be @('MicrosoftLicenseCache', 'MicrosoftLicenseUnits')
        }

        It 'keeps the other findings when the Microsoft review fails' {
            $script:Links = @(New-MicrosoftLink -Managed)
            $script:UnitRows = @(New-UnitRow 201 '2030-03-01' '2030-04-30' 1; New-UnitRow 301 '2030-03-01' '2030-04-30' 0)
            Mock Get-AutotaskContractServiceUnits { throw 'Contract 6001 cannot be read' } -ParameterFilter { $ContractId -eq 6001 }
            Invoke-TenantReview
            $script:Written.Where({ $_.checkId -eq 'UserServiceUnits' })[0].status | Should -Be 'OK'
            $script:Written.Where({ $_.checkId -eq 'TenantFailed' }).Count | Should -Be 0
            $Rows = @(Get-MicrosoftRows)
            $Rows.Count | Should -Be 1
            $Rows[0].checkId | Should -Be 'MicrosoftReviewFailed'
            $Rows[0].status | Should -Be 'Error'
        }
    }
}

Describe 'Compare-ContractReviewFindings' {
    BeforeAll {
        function New-Row {
            param([string]$CheckId, [string]$Status, [string]$Section = 'Device Review', [string]$Subject = 'x', $Expected, $Actual, [string]$Check = 'Check', [string]$Detail = '', [string]$Tenant = 'tenant-a')
            [pscustomobject](New-ContractReviewFinding -RunId '1' -Section $Section -Scope 'Contoso' -TenantId $Tenant -CheckId $CheckId -Subject $Subject -Check $Check -Status $Status -Expected $Expected -Actual $Actual -Detail $Detail)
        }
        function Get-Change { param($Current, $Previous) @(Compare-ContractReviewFindings -Current $Current -Previous $Previous).ForEach({ "$($_.Finding.checkId) $($_.Finding.subject): $($_.Change)$(if ($_.Gone) { ' (gone)' })" }) }
        $script:Match = New-Row 'DevicesMatch' 'OK'
        $script:Dup = New-Row 'DuplicateSerial' 'Review' -Subject 'S1' -Actual '2 CIs'
    }

    It 'calls a finding new, still open or resolved' {
        Get-Change @($Match, $Dup) @($Match) | Should -Be @('DevicesMatch x: ', 'DuplicateSerial S1: New')
        Get-Change @($Match, $Dup) @((New-Row 'DuplicateSerial' 'Mismatch' -Subject 'S1' -Check 'Other text')) | Should -Contain 'DuplicateSerial S1: Still open'
        Get-Change @($Match) @($Dup) | Should -Contain 'DuplicateSerial S1: Resolved (gone)'
        Get-Change @((New-Row 'UserServiceUnits' 'OK' 'User Service Review')) @((New-Row 'UserServiceUnits' 'Mismatch' 'User Service Review')) | Should -Be @('UserServiceUnits x: Resolved')
        Get-Change @((New-Row 'LicenseUnassigned' 'Info' 'License Review')) @((New-Row 'LicenseUnassigned' 'Mismatch' 'License Review')) | Should -Be @('LicenseUnassigned x: Resolved')
    }

    It 'does not call findings of a tenant or section that was not checked resolved, or new: <Case>' -ForEach @(
        @{ Case = 'tenant not in the run'; Section = 'Device Review'; CheckId = 'DuplicateSerial'; Failed = @{ CheckId = 'DevicesMatch'; Status = 'OK'; Tenant = 'tenant-b' } }
        @{ Case = 'tenant failed'; Section = 'PC Service Review'; CheckId = 'PcServiceInactiveCi'; Failed = @{ CheckId = 'TenantFailed'; Status = 'Error'; Section = 'User Service Review' } }
        @{ Case = 'link turned off'; Section = 'PC Service Review'; CheckId = 'PcServiceInactiveCi'; Failed = @{ CheckId = 'TenantLinks'; Status = 'Info'; Section = 'User Service Review' } }
        @{ Case = 'no managed contract any more'; Section = 'Devices not on contract'; CheckId = 'DeviceNotOnContract'; Failed = @{ CheckId = 'MicrosoftLicenseNone'; Status = 'OK'; Section = 'Microsoft License Review' } }
        @{ Case = 'run from before the Device Review'; Section = 'Device Review'; CheckId = 'DuplicateSerial'; Failed = @{ CheckId = 'PcServiceUnits'; Status = 'OK'; Section = 'PC Service Review' } }
        @{ Case = 'Autopilot not read'; Section = 'Device Review'; CheckId = 'AutopilotNoCi'; Failed = @{ CheckId = 'AutopilotRead'; Status = 'Error' } }
        @{ Case = 'Autopilot empty'; Section = 'Device Review'; CheckId = 'ManagedPcNotInAutopilot'; Failed = @{ CheckId = 'AutopilotEmpty'; Status = 'Review' } }
        @{ Case = 'users cache missing'; Section = 'User Service Review'; CheckId = 'UserLicenseDirect'; Failed = @{ CheckId = 'UsersCache'; Status = 'Error'; Section = 'User Service Review' } }
        @{ Case = 'service off the link'; Section = 'PC Service Review'; CheckId = 'PcServiceUnits'; Failed = @{ CheckId = 'DevicesMatch'; Status = 'OK' } }
        @{ Case = 'tenant no longer in CIPP'; Section = 'License Review'; CheckId = 'LicenseUnassigned'; Failed = @{ CheckId = 'LicenseUnassigned'; Status = 'OK'; Section = 'License Review'; Subject = 'none'; Tenant = 'tenant-b' } }
        @{ Case = 'license cache missing'; Section = 'License Review'; CheckId = 'LicenseUnassigned'; Failed = @{ CheckId = 'LicenseCache'; Status = 'Error'; Section = 'License Review' } }
        @{ Case = 'license review failed'; Section = 'License Review'; CheckId = 'LicenseUnassigned'; Failed = @{ CheckId = 'LicenseReviewFailed'; Status = 'Error'; Section = 'License Review'; Tenant = '' } }
        @{ Case = 'Microsoft cache missing'; Section = 'Microsoft License Review'; CheckId = 'MicrosoftLicenseUnits'; Failed = @{ CheckId = 'MicrosoftLicenseCache'; Status = 'Error'; Section = 'Microsoft License Review' } }
        @{ Case = 'Microsoft contract off the link'; Section = 'Microsoft License Review'; CheckId = 'MicrosoftLicenseUnmapped'; Failed = @{ CheckId = 'MicrosoftLicenseNoContract'; Status = 'Info'; Section = 'Microsoft License Review' } }
        @{ Case = 'group service off the link'; Section = 'Group License Review'; CheckId = 'GroupServiceUnits'; Failed = @{ CheckId = 'MicrosoftLicenseNone'; Status = 'OK'; Section = 'Microsoft License Review' } }
    ) {
        $Open = New-Row $CheckId 'Mismatch' $Section -Subject 'S1'
        $Other = New-Row @Failed
        Get-Change @($Other) @($Open) | Should -Contain "$CheckId S1: Not checked now (gone)"
        Get-Change @($Open) @($Other) | Should -Contain "$CheckId S1: Not checked before"
    }

    It 'handles a check that fails under the same key, and errors' {
        $Bad = New-Row 'GroupServiceUnits' 'Mismatch' 'Group License Review'
        $Err = New-Row 'GroupServiceUnits' 'Error' 'Group License Review'
        Get-Change @($Err) @($Bad) | Should -Be @('GroupServiceUnits x: Not checked now')
        Get-Change @($Bad) @($Err) | Should -Be @('GroupServiceUnits x: Not checked before')
        Get-Change @($Err) @($Err) | Should -Be @('GroupServiceUnits x: Still open')
        Get-Change @($Err) @($Match) | Should -Be @('GroupServiceUnits x: New')
        Get-Change @((New-Row 'GroupServiceUnits' 'OK' 'Group License Review')) @($Err) | Should -Be @('GroupServiceUnits x: Resolved')
    }

    It 'does not call N-central findings resolved when N-central was not compared' {
        $Nc = New-Row 'NcentralWorkstations' 'Review' 'PC Service Review'
        $NcOff = New-Row 'NcentralWorkstations' 'Info' 'PC Service Review'
        $Stale = New-Row 'DeviceNotOnContract' 'Review' 'Devices not on contract' -Check 'Contoso: spare with stale N-central ID'
        $Spare = New-Row 'DeviceNotOnContract' 'OK' 'Devices not on contract' -Check 'Contoso: spare'
        Get-Change @($NcOff, $Spare) @($Nc, $Stale) | Should -Be @('NcentralWorkstations x: Not checked now', 'DeviceNotOnContract x: Not checked now')
        Get-Change @($Nc, $Stale) @($NcOff, $Spare) | Should -Be @('NcentralWorkstations x: Not checked before', 'DeviceNotOnContract x: Not checked before')
    }

    It 'changes the signature only when something that matters changes' {
        $Sign = { param($Row) Get-ContractReviewFindingSignature -Finding $Row }
        & $Sign (New-Row 'UserServiceUnits' 'Mismatch' -Expected 5 -Actual 4 -Check 'from 2030-04-01') | Should -Be (& $Sign (New-Row 'UserServiceUnits' 'Mismatch' -Expected '5' -Actual '4' -Check 'from 2030-05-01'))
        & $Sign (New-Row 'UserServiceUnits' 'Mismatch' -Expected 5 -Actual 4) | Should -Not -Be (& $Sign (New-Row 'UserServiceUnits' 'Mismatch' -Expected 6 -Actual 4))
        & $Sign (New-Row 'AutopilotNoCi' 'Mismatch' -Actual 'PC-1, serial S1') | Should -Be (& $Sign (New-Row 'AutopilotNoCi' 'Mismatch' -Actual 'serial S1'))
        $NcAB = New-Row 'NcentralWorkstations' 'Review' -Detail 'In N-central but not an active CI on contract: PC-A, PC-B.'
        & $Sign $NcAB | Should -Be (& $Sign (New-Row 'NcentralWorkstations' 'Review' -Detail 'In N-central but not an active CI on contract: PC-B, PC-A.'))
        & $Sign $NcAB | Should -Not -Be (& $Sign (New-Row 'NcentralWorkstations' 'Review' -Detail 'In N-central but not an active CI on contract: PC-A, PC-C.'))
    }
}

Describe 'Contract Review changes and acknowledgements' {
    BeforeEach {
        $script:Run = '2510000000000000001'
        $script:Older = '2510000000000000002'
        $script:Oldest = '2510000000000000003'
        $script:RunState = 'Complete'
        $script:Finding = [pscustomobject](New-ContractReviewFinding -RunId $script:Run -Section 'License Review' -Scope 'Contoso' -TenantId 'tenant-a' -CheckId 'LicenseUnassigned' -Subject 'sku-a' -Check 'Plan A: unassigned' -Status 'Mismatch' -Expected 0 -Actual 2)
        $script:Before = $script:Finding.PSObject.Copy()
        $script:Acks = @()
        $script:HasOlder = $true
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Write-LogMessage {}
        Mock Get-CIPPDbItem {}
        Mock Get-CIPPTenantLookup { @{} }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'ContractReviewRuns' {
                    if ($Filter -match 'RowKey gt') {
                        if ($script:HasOlder) { [pscustomobject]@{ RowKey = $script:Oldest; startedAt = 'oldest' }; [pscustomobject]@{ RowKey = $script:Older; startedAt = 'older' } }
                    } else { [pscustomobject]@{ RowKey = $script:Run; state = $script:RunState } }
                }
                'ContractReviewFindings' { if ($Filter -match $script:Run) { $script:Finding } elseif ($Filter -match $script:Older) { $script:Before } }
                'ContractReviewAcknowledgements' { $script:Acks }
            }
        }
        function Get-Findings { @((Invoke-ListContractReviewFindings -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{ runId = $script:Run } })).Body) }
        function Invoke-Acknowledge { param($Reason = 'Agreed', $RunId = $script:Run) Invoke-ExecContractReviewAcknowledge -Request ([pscustomobject]@{ Params = @{}; Headers = @{ 'x-ms-client-principal-name' = 'someone' }; Body = [pscustomobject]@{ runId = $RunId; findingKey = $script:Finding.RowKey; reason = $Reason } }) }
    }

    It 'compares with the latest finished run before this one, and shows what changed' {
        $script:Before.actual = 1
        $Row = (Get-Findings)[0]
        $Row.previousRunId | Should -Be $script:Older
        $Row.change | Should -Be 'Still open'
        $Row.changed | Should -BeTrue
        $Row.before | Should -Be 'Mismatch, expected 0, actual 1'
    }

    It 'compares nothing for <Case>' -ForEach @(@{ Case = 'the first run'; Older = $false; State = 'Complete' }, @{ Case = 'a run that is not finished'; Older = $true; State = 'Running' }) {
        $script:HasOlder = $Older
        $script:RunState = $State
        $Rows = Get-Findings
        $Rows.Count | Should -Be 1
        $Rows[0].change | Should -Be ''
        $Rows[0].previousRunId | Should -Be ''
    }

    It 'lists a resolved finding that is gone' {
        $script:Finding = [pscustomobject](New-ContractReviewFinding -RunId $script:Run -Section 'License Review' -Scope 'Contoso' -TenantId 'tenant-a' -CheckId 'LicenseUnassigned' -Subject 'none' -Check 'No unassigned licenses' -Status 'OK')
        $Gone = (Get-Findings).Where({ $_.gone })
        $Gone.Count | Should -Be 1
        $Gone[0].change | Should -Be 'Resolved'
        $Gone[0].check | Should -Be 'Plan A: unassigned'
    }

    It 'acknowledges a finding with who and why, until its values change' {
        (Invoke-Acknowledge).StatusCode | Should -Be 200
        $script:Written[0].acknowledgedBy | Should -Be 'someone'
        $script:Acks = @([pscustomobject]$script:Written[0])
        $Row = (Get-Findings)[0]
        $Row.acknowledged | Should -BeTrue
        $Row.acknowledgedReason | Should -Be 'Agreed'

        $script:Finding.actual = 3
        $Row = (Get-Findings)[0]
        $Row.acknowledged | Should -BeFalse
        $Row.acknowledgedReason | Should -Be 'Agreed'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'no reason'; Reason = '  '; Status = 'Mismatch'; Code = 400 }
        @{ Case = 'an error'; Reason = 'Agreed'; Status = 'Error'; Code = 400 }
        @{ Case = 'a finding that is OK'; Reason = 'Agreed'; Status = 'OK'; Code = 400 }
    ) {
        $script:Finding.status = $Status
        (Invoke-Acknowledge -Reason $Reason).StatusCode | Should -Be $Code
        $script:Written.Count | Should -Be 0
    }

    It 'refuses a malformed run id and answers 404 for an unknown finding' {
        (Invoke-Acknowledge -RunId "1' or '1").StatusCode | Should -Be 400
        (Invoke-Acknowledge -RunId '2510000000000000009').StatusCode | Should -Be 404
    }

    It 'never shows an error as acknowledged' {
        $null = Invoke-Acknowledge
        $script:Acks = @([pscustomobject]$script:Written[0])
        $script:Finding.status = 'Error'
        $script:Acks[0].signature = Get-ContractReviewFindingSignature -Finding $script:Finding
        (Get-Findings)[0].acknowledged | Should -BeFalse
    }

    It 'removes an acknowledgement, and answers 404 when there is none' {
        Mock Remove-AzDataTableEntity {}
        $Request = [pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ findingKey = $script:Finding.RowKey } }
        (Invoke-ExecRemoveContractReviewAcknowledgement -Request $Request).StatusCode | Should -Be 404
        $script:Acks = @([pscustomobject]@{ PartitionKey = 'finding'; RowKey = $script:Finding.RowKey; check = 'x'; scope = 'y' })
        (Invoke-ExecRemoveContractReviewAcknowledgement -Request $Request).StatusCode | Should -Be 200
        Should -Invoke Remove-AzDataTableEntity -Times 1
    }

    It 'ends an acknowledgement when its finding is resolved, so it shows if it comes back' {
        $null = Invoke-Acknowledge
        $script:Acks = @([pscustomobject]$script:Written[0])
        $script:Written.Clear()
        $Kept = $script:Finding
        $Finish = [pscustomobject]@{ Parameters = [pscustomobject]@{ RunId = $script:Run; CustomerIds = @() } }
        Push-ContractReviewFinish -Item $Finish
        $script:Written.Where({ $_.resolvedAt }).Count | Should -Be 0

        # Another tenant's finding: this one was not checked.
        $script:Finding = [pscustomobject](New-ContractReviewFinding -RunId $script:Run -Section 'License Review' -Scope 'Fabrikam' -TenantId 'tenant-b' -CheckId 'LicenseUnassigned' -Subject 'none' -Check 'None' -Status 'OK')
        Push-ContractReviewFinish -Item $Finish
        $script:Written.Where({ $_.resolvedAt }).Count | Should -Be 0

        $script:Finding = [pscustomobject](New-ContractReviewFinding -RunId $script:Run -Section 'License Review' -Scope 'Contoso' -TenantId 'tenant-a' -CheckId 'LicenseUnassigned' -Subject 'none' -Check 'None' -Status 'OK')
        Push-ContractReviewFinish -Item $Finish
        $Ended = $script:Written.Where({ $_.resolvedAt })
        $Ended.Count | Should -Be 1
        $Ended[0].RowKey | Should -Be $Kept.RowKey

        $script:Acks[0].resolvedAt = $Ended[0].resolvedAt
        $script:Finding = $Kept
        $Row = (Get-Findings)[0]
        $Row.acknowledged | Should -BeFalse
        $Row.acknowledgedReason | Should -Be 'Agreed'
    }
}

Describe 'Contract Review product endpoints' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Sku = 'aaaaaaaa-0000-4000-8000-000000000001'
        Mock Write-LogMessage {}
        Mock Get-Tenants { if (-not $TenantFilter -or $TenantFilter -eq $script:Domain) { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } } }
        Mock Get-AutotaskServices { foreach ($Id in $Ids) { if ($Id -lt 900) { [pscustomobject]@{ id = $Id; name = "Service $Id" } } } }
        Mock Get-CIPPLicenseSkuName { [pscustomobject]@{ skuId = $script:Sku; displayName = 'Plan A' } }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
        Mock Remove-AzDataTableEntity { $script:Removed = $Entity }
        function Invoke-Endpoint { param($Name, $Body = @{}) & $Name -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]$Body; Query = [pscustomobject]@{} }) }
    }

    It 'saves a default mapping with the names from Autotask' {
        $Response = Invoke-Endpoint 'Invoke-ExecSetContractReviewProduct' @{ skuId = $script:Sku.ToUpperInvariant(); serviceIds = @([pscustomobject]@{ value = 401; label = 'x' }, 402, 401) }
        $Response.StatusCode | Should -Be 200
        $script:Written[0].PartitionKey | Should -Be 'default'
        $script:Written[0].RowKey | Should -BeExactly "sku-$($script:Sku)"
        $script:Written[0].name | Should -Be 'Plan A'
        $script:Written[0].serviceIds | Should -Be '[401,402]'
        $script:Written[0].serviceNames | Should -Be '["Service 401","Service 402"]'
    }

    It 'saves an override under the tenant, and marks a product or service with its reason' {
        (Invoke-Endpoint 'Invoke-ExecSetContractReviewProduct' @{ tenantFilter = $script:Domain; skuId = $script:Sku; notBilled = $true; reason = ' Included. ' }).StatusCode | Should -Be 200
        $script:Written[0].PartitionKey | Should -Be $script:TenantId
        $script:Written[0].notBilled | Should -BeTrue
        $script:Written[0].reason | Should -Be 'Included.'
        $script:Written[0].serviceIds | Should -Be '[]'
        (Invoke-Endpoint 'Invoke-ExecSetContractReviewProduct' @{ serviceId = [pscustomobject]@{ value = 403 }; reason = 'Other software.' }).StatusCode | Should -Be 200
        $script:Written[1].PartitionKey | Should -Be 'default'
        $script:Written[1].RowKey | Should -Be 'service-403'
        $script:Written[1].name | Should -Be 'Service 403'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'no product'; Body = @{ serviceIds = @(401) }; Status = 400 }
        @{ Case = 'a product id that is not a skuId'; Body = @{ skuId = 'Plan A'; serviceIds = @(401) }; Status = 400 }
        @{ Case = 'a product without services'; Body = @{ skuId = 'aaaaaaaa-0000-4000-8000-000000000001' }; Status = 400 }
        @{ Case = 'a service that is not an id'; Body = @{ skuId = 'aaaaaaaa-0000-4000-8000-000000000001'; serviceIds = @(401, 'x') }; Status = 400 }
        @{ Case = 'a service Autotask does not have'; Body = @{ skuId = 'aaaaaaaa-0000-4000-8000-000000000001'; serviceIds = @(999) }; Status = 400 }
        @{ Case = 'not billed without a reason'; Body = @{ skuId = 'aaaaaaaa-0000-4000-8000-000000000001'; notBilled = $true; reason = ' ' }; Status = 400 }
        @{ Case = 'not billed with services'; Body = @{ skuId = 'aaaaaaaa-0000-4000-8000-000000000001'; notBilled = $true; reason = 'x'; serviceIds = @(401) }; Status = 400 }
        @{ Case = 'a service mark without a reason'; Body = @{ serviceId = 403 }; Status = 400 }
        @{ Case = 'a service mark for one tenant'; Body = @{ serviceId = 403; reason = 'x'; tenantFilter = 'contoso.onmicrosoft.com' }; Status = 400 }
        @{ Case = 'a tenant that is not found'; Body = @{ skuId = 'aaaaaaaa-0000-4000-8000-000000000001'; serviceIds = @(401); tenantFilter = 'fabrikam.com' }; Status = 404 }
    ) {
        (Invoke-Endpoint 'Invoke-ExecSetContractReviewProduct' $Body).StatusCode | Should -Be $Status
        $script:Written.Count | Should -Be 0
    }

    It 'removes only the override of the tenant asked for, and answers 404 when there is none' {
        Mock Get-CIPPAzDataTableEntity { $script:Filter = $Filter; [pscustomobject]@{ PartitionKey = $script:TenantId; RowKey = "sku-$($script:Sku)"; name = 'Plan A' } }
        (Invoke-Endpoint 'Invoke-ExecRemoveContractReviewProduct' @{ skuId = $script:Sku; tenantFilter = $script:Domain }).StatusCode | Should -Be 200
        $script:Filter | Should -Be "PartitionKey eq '$($script:TenantId)' and RowKey eq 'sku-$($script:Sku)'"
        $script:Removed.RowKey | Should -Be "sku-$($script:Sku)"
        (Invoke-Endpoint 'Invoke-ExecRemoveContractReviewProduct' @{ skuId = $script:Sku; tenantFilter = 'fabrikam.com' }).StatusCode | Should -Be 404
        Mock Get-CIPPAzDataTableEntity {}
        (Invoke-Endpoint 'Invoke-ExecRemoveContractReviewProduct' @{ skuId = $script:Sku }).StatusCode | Should -Be 404
        (Invoke-Endpoint 'Invoke-ExecRemoveContractReviewProduct').StatusCode | Should -Be 400
        Should -Invoke Remove-AzDataTableEntity -Times 1 -Exactly
    }

    It 'lists owned products and saved mappings, with each tenant resolved' {
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'ContractReviewLinks' {
                    [pscustomobject]@{ PartitionKey = $script:TenantId; RowKey = '1001'; contractId = 5001; userServiceIds = '[201]'; userSkuIds = "[`"$($script:Bp)`"]"; enabled = $true }
                    [pscustomobject]@{ PartitionKey = '00000000-0000-4000-8000-000000000009'; RowKey = '1009'; enabled = $true }
                }
                'ContractReviewProducts' {
                    [pscustomobject]@{ PartitionKey = 'default'; RowKey = "sku-$($script:Sku)"; name = 'Old name'; notBilled = $false; serviceIds = '[401]'; serviceNames = '["Service 401"]' }
                    [pscustomobject]@{ PartitionKey = $script:TenantId; RowKey = "sku-$($script:Sku)"; name = 'Old name'; notBilled = $true; reason = 'Included.'; serviceIds = '[]'; serviceNames = '[]' }
                    [pscustomobject]@{ PartitionKey = 'default'; RowKey = 'sku-dddddddd-0000-4000-8000-000000000004'; name = 'Not owned'; notBilled = $false; serviceIds = '[402]'; serviceNames = '["Service 402"]' }
                    [pscustomobject]@{ PartitionKey = 'default'; RowKey = 'service-403'; name = 'Other software'; notBilled = $true; reason = 'Not Microsoft.' }
                }
            }
        }
        Mock Get-CIPPDbItem {
            foreach ($Item in @(
                    @{ License = 'Plan A'; skuId = $script:Sku; TotalLicenses = '5'; CountAvailable = '0' }
                    @{ License = 'Plan B'; skuId = 'bbbbbbbb-0000-4000-8000-000000000002'; TotalLicenses = '2'; CountAvailable = '0' }
                    @{ License = 'Free'; skuId = 'cccccccc-0000-4000-8000-000000000003'; TotalLicenses = '10000'; CountAvailable = '9990' }
                    @{ License = 'User plan'; skuId = $script:Bp; TotalLicenses = '3'; CountAvailable = '0' }
                )) {
                [pscustomobject]@{ RowKey = "LicenseOverview-$($Item.skuId)"; Data = ($Item | ConvertTo-Json -Compress) }
            }
        }
        $Response = Invoke-Endpoint 'Invoke-ListContractReviewProducts'
        $Response.StatusCode | Should -Be 200
        $Rows = @{}
        foreach ($Row in $Response.Body) { $Rows[$Row.name] = $Row }
        @($Rows.Keys | Sort-Object) | Should -Be @('Not owned', 'Other software', 'Plan A', 'Plan B', 'User plan')
        $Rows['Plan A'].status | Should -Be 'Mapped'
        $Rows['Plan A'].serviceNames | Should -Be 'Service 401'
        $Rows['Plan A'].overrides | Should -Be 1
        $Rows['Plan A'].tenants[0].status | Should -Be 'Not billed'
        $Rows['Plan A'].tenants[0].setBy | Should -Be 'Override'
        $Rows['Plan A'].tenants[0].licensesOwned | Should -Be 5
        $Rows['Plan B'].status | Should -Be 'Unmapped'
        $Rows['User plan'].status | Should -Be 'In User Service Review'
        @($Rows['Not owned'].tenants).Count | Should -Be 0
        $Rows['Other software'].status | Should -Be 'Not a Microsoft license'
        $Rows['Other software'].reason | Should -Be 'Not Microsoft.'
        Should -Invoke Get-CIPPDbItem -Times 1 -Exactly
    }
}

Describe 'Microsoft contracts on links' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Write-LogMessage {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-AzureBillingAutotaskNames {
            if ($ContractId -eq 6999) { throw [System.ArgumentException]::new('Contract 6999 is not an active recurring contract of Autotask company 1001.') }
            [pscustomobject]@{ companyName = 'Contoso Ltd'; contractName = if ($ContractId) { "Contract $ContractId" } }
        }
        Mock Get-AutotaskServices { foreach ($Id in $Ids) { [pscustomobject]@{ id = $Id } } }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
        function Invoke-SetLink {
            param($Body)
            $Body.tenantFilter = $script:Domain
            $Body.companyId = 1001
            Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]$Body })
        }
    }

    It 'saves a Microsoft-only link without a managed contract' {
        (Invoke-SetLink @{ contractId = $null; microsoftContractIds = @(6001, [pscustomobject]@{ value = 6002 }, 6001) }).StatusCode | Should -Be 200
        $script:Written[0].microsoftContractIds | Should -Be '[6001,6002]'
        $script:Written[0].microsoftContractNames | Should -Be '["Contract 6001","Contract 6002"]'
        $script:Written[0].ContainsKey('contractId') | Should -BeFalse
        Should -Invoke Get-AutotaskServices -Times 0 -Exactly
    }

    It 'saves the managed and Microsoft contracts together, one Microsoft contract as a list' {
        (Invoke-SetLink @{ contractId = 5001; pcServiceIds = @(301); microsoftContractIds = @(6001) }).StatusCode | Should -Be 200
        $script:Written[0].contractId | Should -Be 5001
        $script:Written[0].contractName | Should -Be 'Contract 5001'
        $script:Written[0].microsoftContractIds | Should -Be '[6001]'
        $script:Written[0].microsoftContractNames | Should -Be '["Contract 6001"]'
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'no contract at all'; Body = @{ microsoftContractIds = @() } }
        @{ Case = 'services without the managed contract'; Body = @{ microsoftContractIds = @(6001); userServiceIds = @(201) } }
        @{ Case = 'a managed contract without services'; Body = @{ contractId = 5001; microsoftContractIds = @(6001) } }
        @{ Case = 'a Microsoft contract that is not an id'; Body = @{ microsoftContractIds = @('abc') } }
        @{ Case = 'a managed contract that is not an id'; Body = @{ contractId = 'abc'; microsoftContractIds = @(6001) } }
        @{ Case = 'a Microsoft contract of another company'; Body = @{ microsoftContractIds = @(6999) } }
    ) {
        (Invoke-SetLink $Body).StatusCode | Should -Be 400
        $script:Written.Count | Should -Be 0
    }

    It 'lists links with and without Microsoft contracts' {
        Mock Get-CIPPAzDataTableEntity {
            New-Link
            [pscustomobject]@{ PartitionKey = $script:TenantId; RowKey = '1002'; companyName = 'Contoso Labs'; microsoftContractIds = '[6001]'; microsoftContractNames = '["Microsoft"]'; enabled = $true }
        }
        $Response = Invoke-ListContractReviewLinks -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })
        $Response.Body[0].contractNames | Should -Be 'Contoso Ltd Managed Services'
        $Json = ConvertTo-Json -InputObject $Response.Body[0].companies -Depth 5 -Compress
        $Json | Should -BeLike '*"microsoftContractIds":`[`],"microsoftContractNames":`[`]*"microsoftContractIds":`[6001`],"microsoftContractNames":`["Microsoft"`]*'
    }
}

Describe 'Group License Review' {
    BeforeAll {
        $script:GroupId = 'aaaaaaaa-1111-4000-8000-000000000001'
        $script:GroupId2 = 'bbbbbbbb-1111-4000-8000-000000000002'
        function New-GroupLink {
            param([long]$CompanyId = 1001, [long[]]$Microsoft = @(6001), [switch]$Managed, [string[]]$Groups = @($script:GroupId), [long]$Service = 701)
            $Link = if ($Managed) { New-Link -CompanyId $CompanyId } else { New-Link -CompanyId $CompanyId -User @() -Pc @() }
            if (-not $Managed) { $Link.PSObject.Properties.Remove('contractId'); $Link.PSObject.Properties.Remove('contractName') }
            $Link | Add-Member -NotePropertyMembers @{
                microsoftContractIds   = ConvertTo-Json -InputObject @($Microsoft) -Compress
                microsoftContractNames = ConvertTo-Json -InputObject @(foreach ($Id in $Microsoft) { "Software $Id" }) -Compress
            }
            if ($Service) { $Link | Add-Member -NotePropertyName groupServices -NotePropertyValue (ConvertTo-Json -Depth 4 -Compress -InputObject @(@{ serviceId = $Service; serviceName = 'Saved VPN'; groups = @(foreach ($Id in $Groups) { @{ id = $Id; name = 'Saved group' } }) })) }
            $Link
        }
        function New-PlainGroup {
            param([string]$Id = $script:GroupId, [string]$Name = 'VPN users', [object[]]$Members = @('u1', 'u2'), [switch]$Dynamic, [switch]$NoMembers)
            $Group = [ordered]@{ id = $Id; displayName = $Name; assignedLicenses = @(); groupTypes = @(if ($Dynamic) { 'DynamicMembership' }) }
            if (-not $NoMembers -and -not $Dynamic) { $Group.members = @(foreach ($Member in $Members) { if ($Member -is [string]) { @{ '@odata.type' = '#microsoft.graph.user'; id = $Member; userPrincipalName = "$Member@contoso.com" } } else { $Member } }) }
            [pscustomobject]@{ PartitionKey = $script:Domain; RowKey = "Groups-$Id"; Data = ($Group | ConvertTo-Json -Depth 5 -Compress) }
        }
        function Get-GroupRows { $script:Written.Where({ $_.section -eq 'Group License Review' }) }
    }

    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Links = @(New-GroupLink)
        $script:Mappings = @()
        $script:Owned = @()
        $script:Groups = @(New-PlainGroup)
        $script:CacheTimestamp = [datetimeoffset]::UtcNow.AddHours(-2)
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-04-30' 2 -ContractId 6001)
        Mock Write-LogMessage {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-CIPPAzDataTableEntity { switch ($Context) { 'ContractReviewLinks' { $script:Links } 'ContractReviewProducts' { $script:Mappings } } }
        Mock Get-AutotaskServices { foreach ($Id in $Ids) { [pscustomobject]@{ id = $Id; name = "Service $Id" } } }
        Mock Get-AutotaskContractServiceUnits { @($script:UnitRows).Where({ $_.contractID -eq $ContractId -and (-not $ServiceIds -or $ServiceIds -contains $_.serviceID) }) }
        Mock Get-AutotaskConfigurationItems {}
        Mock Get-NcentralDevices {}
        Mock Get-CIPPDbItem {
            if ($CountsOnly) { if ($Type -ne 'Groups') { [pscustomobject]@{ Timestamp = [datetimeoffset]::UtcNow } } elseif ($script:CacheTimestamp) { [pscustomobject]@{ RowKey = 'Groups-Count'; Timestamp = $script:CacheTimestamp } } }
            elseif ($Type -eq 'Groups') { $script:Groups }
            elseif ($Type -eq 'LicenseOverview') { $script:Owned }
            elseif ($Type -eq 'Users') { New-UserRow 'u1' -ByGroup }
        }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
    }

    It 'is OK when members equal units, also on a link with only a software contract' {
        Invoke-TenantReview
        $Rows = @(Get-GroupRows)
        $Rows.Count | Should -Be 1
        $Rows[0].checkId | Should -Be 'GroupServiceUnits'
        $Rows[0].status | Should -Be 'OK'
        $Rows[0].subject | Should -Be '701'
        $Rows[0].check | Should -Be 'VPN users members = Service 701 units from 2030-04-01'
        $Rows[0].expected | Should -Be 2
        $Rows[0].actual | Should -Be 2
        $Rows[0].companyId | Should -Be '1001'
    }

    It 'adds nothing for links without the setting' {
        $script:Links = @(New-GroupLink -Service 0)
        Invoke-TenantReview
        @(Get-GroupRows).Count | Should -Be 0
        Should -Invoke Get-CIPPDbItem -Times 0 -Exactly -ParameterFilter { $Type -eq 'Groups' }
    }

    It 'asks to <Word> when there are <Units> units' -ForEach @(
        @{ Word = 'increase'; Units = 1; Action = 'Increase Service 701 from 1 to 2, effective the date each member was added.' }
        @{ Word = 'decrease'; Units = 5; Action = 'Decrease Service 701 from 5 to 2, effective 2030-04-01 (1st of the following month).' }
        @{ Word = 'increase'; Units = 0; Action = 'Increase Service 701 from 0 to 2, effective the date each member was added.' }
    ) {
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-04-30' $Units -ContractId 6001)
        Invoke-TenantReview
        @(Get-GroupRows)[0].status | Should -Be 'Mismatch'
        @(Get-GroupRows)[0].action | Should -Be $Action
    }

    It 'reviews when the units of today match and a change is already scheduled' {
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-03-31' 2 -ContractId 6001; New-UnitRow 701 '2030-04-01' '2030-04-30' 3 -ContractId 6001)
        Invoke-TenantReview
        @(Get-GroupRows)[0].status | Should -Be 'Review'
        @(Get-GroupRows)[0].detail | Should -Be 'Scheduled change already on the contract: 2 now -> 3 from 2030-04-01.'
    }

    It 'counts a member of several groups once, and leaves out members that are not users' {
        $script:Links = @(New-GroupLink -Groups $script:GroupId, $script:GroupId2)
        $script:Groups = @(
            New-PlainGroup
            New-PlainGroup -Id $script:GroupId2 -Name 'VPN admins' -Members 'u2', 'u3', @{ '@odata.type' = '#microsoft.graph.device'; id = 'd1' }, @{ '@odata.type' = '#microsoft.graph.group'; id = 'g1' }
        )
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-04-30' 3 -ContractId 6001)
        Invoke-TenantReview
        $Row = @(Get-GroupRows)[0]
        $Row.status | Should -Be 'OK'
        $Row.check | Should -BeLike 'VPN admins, VPN users members*'
        $Row.detail | Should -Be 'Not counted: 2 member(s) that are not users, such as devices or nested groups.'
    }

    It 'counts an empty group as 0' {
        $script:Groups = @(New-PlainGroup -Members @())
        Invoke-TenantReview
        @(Get-GroupRows)[0].status | Should -Be 'Mismatch'
        @(Get-GroupRows)[0].expected | Should -Be 0
    }

    It 'reports an Error instead of a count when <Case>' -ForEach @(
        @{ Case = 'a group is not in the cache'; Text = '*Saved group is not in the reporting cache*'; Act = { $script:Groups = @() } }
        @{ Case = 'a group is dynamic'; Text = '*VPN users is a dynamic group*'; Act = { $script:Groups = @(New-PlainGroup -Dynamic) } }
        @{ Case = 'the members could not be read'; Text = '*members of VPN users are not all*'; Act = { $script:Groups = @(New-PlainGroup -NoMembers) } }
        @{ Case = 'one of two groups is missing'; Text = '*Saved group is not in*'; Act = { $script:Links = @(New-GroupLink -Groups $script:GroupId, $script:GroupId2) } }
        @{ Case = 'the service is off the contract'; Text = 'No units for Service 701*'; Act = { $script:UnitRows = @() } }
    ) {
        . $Act
        Invoke-TenantReview
        $Rows = @(Get-GroupRows)
        $Rows.Count | Should -Be 1
        $Rows[0].checkId | Should -Be 'GroupServiceUnits'
        $Rows[0].subject | Should -Be '701'
        $Rows[0].status | Should -Be 'Error'
        $Rows[0].Contains('expected') | Should -BeFalse
        $Rows[0].detail | Should -BeLike $Text
    }

    It 'pools the groups and units of companies sharing the tenant' {
        $script:Links = @(New-GroupLink; New-GroupLink -CompanyId 1002 -Microsoft 6002 -Groups $script:GroupId2)
        $script:Groups = @(New-PlainGroup; New-PlainGroup -Id $script:GroupId2 -Name 'Labs VPN' -Members 'u2', 'u3')
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-04-30' 2 -ContractId 6001; New-UnitRow 701 '2030-03-01' '2030-04-30' 1 -ContractId 6002)
        Invoke-TenantReview
        $Rows = @(Get-GroupRows)
        $Rows.Count | Should -Be 1
        $Rows[0].status | Should -Be 'OK'
        $Rows[0].companyId | Should -Be ''
        $Rows[0].detail | Should -BeLike 'Units: Software 600? 2; Software 600? 1.'
    }

    It 'adds up the managed and the software contract' {
        $script:Links = @(New-GroupLink -Managed)
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-04-30' 1; New-UnitRow 701 '2030-03-01' '2030-04-30' 1 -ContractId 6001; New-UnitRow 201 '2030-03-01' '2030-04-30' 0; New-UnitRow 301 '2030-03-01' '2030-04-30' 0)
        Invoke-TenantReview
        @(Get-GroupRows)[0].status | Should -Be 'OK'
    }

    It 'reports a missing or old groups cache once (managed: <Managed>, missing: <Missing>)' -ForEach @(
        @{ Managed = $false; Missing = $true; Count = 1 }
        @{ Managed = $false; Missing = $false; Count = 2 }
        @{ Managed = $true; Missing = $true; Count = 0 }
        @{ Managed = $true; Missing = $false; Count = 1 }
    ) {
        $script:Links = @(New-GroupLink -Managed:$Managed)
        $script:CacheTimestamp = if ($Missing) { $null } else { [datetimeoffset]::UtcNow.AddHours(-40) }
        Invoke-TenantReview
        @(Get-GroupRows).Count | Should -Be $Count
        $script:Written.Where({ $_.checkId -eq 'GroupsCache' }).Count | Should -Be 1
    }

    It 'does not report the service again as an unmapped or a Microsoft service' {
        $Sku = 'cccccccc-0000-4000-8000-000000000003'
        $script:Mappings = @([pscustomobject]@{ PartitionKey = 'default'; RowKey = "sku-$Sku"; name = 'Plan C'; notBilled = $false; serviceIds = '[701]'; serviceNames = '["Service 701"]' })
        $Data = @{ License = 'Plan C'; skuId = $Sku; CountAvailable = '0'; TotalLicenses = '9' } | ConvertTo-Json -Compress
        $script:Owned = @([pscustomobject]@{ RowKey = "LicenseOverview-$Sku"; Data = $Data })
        Invoke-TenantReview
        @(Get-GroupRows)[0].status | Should -Be 'OK'
        $script:Written.Where({ $_.section -eq 'Microsoft License Review' }).checkId | Should -Be @('MicrosoftLicenseNone')
        $script:Written.Clear()
        $script:Mappings = @()
        Invoke-TenantReview
        $script:Written.checkId | Should -Not -Contain 'MicrosoftServiceUnmapped'
        $script:Written.Clear()
        $script:Links = @(New-GroupLink -Service 0)
        Invoke-TenantReview
        $script:Written.Where({ $_.checkId -eq 'MicrosoftServiceUnmapped' })[0].action | Should -BeLike '*Services billed by group*'
    }

    It 'still compares a product with its other services' {
        $Sku = 'cccccccc-0000-4000-8000-000000000003'
        $script:Mappings = @([pscustomobject]@{ PartitionKey = 'default'; RowKey = "sku-$Sku"; name = 'Plan C'; notBilled = $false; serviceIds = '[701,702]'; serviceNames = '["Service 701","Service 702"]' })
        $Data = @{ License = 'Plan C'; skuId = $Sku; CountAvailable = '0'; TotalLicenses = '9' } | ConvertTo-Json -Compress
        $script:Owned = @([pscustomobject]@{ RowKey = "LicenseOverview-$Sku"; Data = $Data })
        $script:UnitRows = @(New-UnitRow 701 '2030-03-01' '2030-04-30' 2 -ContractId 6001; New-UnitRow 702 '2030-03-01' '2030-04-30' 9 -ContractId 6001)
        Invoke-TenantReview
        $Row = $script:Written.Where({ $_.checkId -eq 'MicrosoftLicenseUnits' })[0]
        $Row.status | Should -Be 'OK'
        $Row.check | Should -Be 'Plan C licenses = Service 702 units from 2030-04-01'
    }

    It 'keeps the other findings when it fails' {
        Mock Get-AutotaskServices { throw 'Autotask is down' } -ParameterFilter { $Ids -contains 701 -and @($Ids).Count -eq 1 }
        $script:Mappings = @([pscustomobject]@{ PartitionKey = 'default'; RowKey = 'service-701'; notBilled = $true })
        $script:UnitRows = @()
        Invoke-TenantReview
        @(Get-GroupRows).checkId | Should -Be @('GroupReviewFailed')
        $script:Written.Where({ $_.section -eq 'Microsoft License Review' }).Count | Should -BeGreaterThan 0
    }
}

Describe 'Services billed by group on links' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        Mock Write-LogMessage {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; displayName = 'Contoso'; defaultDomainName = $script:Domain } }
        Mock Get-AzureBillingAutotaskNames { [pscustomobject]@{ companyName = 'Contoso Ltd'; contractName = "Contract $ContractId" } }
        Mock Get-AutotaskServices { foreach ($Id in $Ids) { [pscustomobject]@{ id = $Id; name = "Service $Id" } } }
        Mock Get-AutotaskContractServices { if ($ContractId -eq 5001) { [pscustomobject]@{ id = 201 }; [pscustomobject]@{ id = 702 } } else { [pscustomobject]@{ id = 701 } } }
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add($Row) } }
        function Invoke-SetGroupLink {
            param($Entries, $Extra = @{})
            $Body = @{ tenantFilter = $script:Domain; companyId = 1001; contractId = 5001; userServiceIds = @(201); microsoftContractIds = @(6001); groupServices = $Entries } + $Extra
            Invoke-ExecSetContractReviewLink -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = ($Body | ConvertTo-Json -Depth 6 | ConvertFrom-Json) })
        }
        $script:Group = @{ id = 'AAAAAAAA-1111-4000-8000-000000000001'; name = 'VPN users' }
    }

    It 'saves services of either contract with their groups, and lists them back' {
        (Invoke-SetGroupLink @(@{ serviceId = 701; groups = @($script:Group, $script:Group) }, @{ serviceId = 702; groups = @($script:Group) })).StatusCode | Should -Be 200
        $script:Written[0].groupServices | Should -Be '[{"serviceId":701,"serviceName":"Service 701","groups":[{"id":"aaaaaaaa-1111-4000-8000-000000000001","name":"VPN users"}]},{"serviceId":702,"serviceName":"Service 702","groups":[{"id":"aaaaaaaa-1111-4000-8000-000000000001","name":"VPN users"}]}]'
        $Saved = [pscustomobject]$script:Written[0]
        Mock Get-CIPPAzDataTableEntity { $Saved; New-Link -CompanyId 1002 }
        $Response = Invoke-ListContractReviewLinks -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Query = [pscustomobject]@{} })
        $Companies = $Response.Body[0].companies
        @($Companies[0].groupServices).Count | Should -Be 2
        ConvertTo-Json -InputObject $Companies[0].groupServices -Depth 4 -Compress | Should -Be $script:Written[0].groupServices
        @($Companies[1].groupServices).Count | Should -Be 0
        # What the list returns can be saved again, and turned off and on.
        (Invoke-SetGroupLink $Companies[0].groupServices @{ enabled = $false }).StatusCode | Should -Be 200
        $script:Written[1].groupServices | Should -Be $script:Written[0].groupServices
    }

    It 'does not store or look up anything when the link has none' {
        (Invoke-SetGroupLink $null).StatusCode | Should -Be 200
        $script:Written[0].ContainsKey('groupServices') | Should -BeFalse
        Should -Invoke Get-AutotaskContractServices -Times 0 -Exactly
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'a service that is not an id'; Entries = @(@{ serviceId = 'x'; groups = @('aaaaaaaa-1111-4000-8000-000000000001') }) }
        @{ Case = 'a group that is not a GUID'; Entries = @(@{ serviceId = 701; groups = @(@{ id = 'VPN users' }) }) }
        @{ Case = 'a service without groups'; Entries = @(@{ serviceId = 701; groups = @() }) }
        @{ Case = 'a service listed twice'; Entries = @(@{ serviceId = 701; groups = @('aaaaaaaa-1111-4000-8000-000000000001') }, @{ serviceId = 701; groups = @('aaaaaaaa-1111-4000-8000-000000000001') }) }
        @{ Case = 'a service that is also a user service'; Entries = @(@{ serviceId = 201; groups = @('aaaaaaaa-1111-4000-8000-000000000001') }) }
        @{ Case = 'a service that is on none of the contracts'; Entries = @(@{ serviceId = 703; groups = @('aaaaaaaa-1111-4000-8000-000000000001') }) }
    ) {
        (Invoke-SetGroupLink $Entries).StatusCode | Should -Be 400
        $script:Written.Count | Should -Be 0
    }

    It 'lets a link be turned off after its service came off the contract' {
        (Invoke-SetGroupLink @(@{ serviceId = 703; groups = @($script:Group) }) @{ enabled = $false }).StatusCode | Should -Be 200
        $script:Written[0].groupServices | Should -BeLike '*703*'
    }
}

Describe 'Get-AutotaskContractServiceUnits' {
    It 'filters by contract, services and date range, and returns UTC dates' {
        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource { $script:Query = $SearchQuery; [pscustomobject]@{ id = 1; contractID = 5001; serviceID = 201; startDate = '2030-03-07T00:00:00Z'; endDate = '2030-03-31T00:00:00Z'; units = 4 } }
        $Rows = @(Get-AutotaskContractServiceUnits -ContractId 5001 -ServiceIds 201, 202 -From ([datetime]'2030-03-10') -To ([datetime]'2030-04-01'))
        $Rows[0].startDate | Should -Be ([datetime]'2030-03-07')
        $Rows[0].endDate | Should -Be ([datetime]'2030-03-31')
        $Filter = ($script:Query | ConvertFrom-Json).filter
        ($Filter | Where-Object field -EQ 'serviceID').value | Should -Be @(201, 202)
        ($Filter | Where-Object field -EQ 'endDate').value | Should -Be '2030-03-10'
        ($Filter | Where-Object field -EQ 'startDate').value | Should -Be '2030-04-01'
    }

    It 'reads every service on the contract when none is given' {
        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource { $script:Query = $SearchQuery }
        $null = Get-AutotaskContractServiceUnits -ContractId 5001 -From ([datetime]'2030-03-10') -To ([datetime]'2030-04-01')
        ($script:Query | ConvertFrom-Json).filter.field | Should -Be @('contractID', 'endDate', 'startDate')
    }
}

Describe 'Get-AutotaskContractServices' {
    It 'reads the contract services and names them from the services' {
        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource { $script:Query = $SearchQuery; [pscustomobject]@{ id = 1; contractID = 5001; serviceID = 201 }; [pscustomobject]@{ id = 2; contractID = 5001; serviceID = 201 }; [pscustomobject]@{ id = 3; contractID = 5001; serviceID = 301 } }
        Mock Get-AutotaskServices { [pscustomobject]@{ id = 201; name = 'Managed User'; isActive = $true }; [pscustomobject]@{ id = 301; name = 'Managed PC'; isActive = $true } }
        $Rows = @(Get-AutotaskContractServices -ContractId 5001)
        $Rows.Count | Should -Be 2
        $Rows[0].PSObject.Properties.Name | Should -Be @('id', 'name')
        Should -Invoke Get-AutotaskServices -Times 1 -ParameterFilter { ($Ids -join ',') -eq '201,301' }
        $Filter = @(($script:Query | ConvertFrom-Json).filter)
        $Filter[0].field | Should -Be 'contractID'
        $Filter[0].value | Should -Be 5001
    }

    It 'returns nothing for a contract without services' {
        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource {}
        Mock Get-AutotaskServices {}
        @(Get-AutotaskContractServices -ContractId 5001).Count | Should -Be 0
        Should -Invoke Get-AutotaskServices -Times 0
    }
}

Describe 'Autotask query shapes' {
    BeforeEach {
        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource { $script:Query = $SearchQuery }
    }

    It 'sends the filter as an array, also with a single condition' {
        $null = Get-AutotaskServices
        ($script:Query | ConvertFrom-Json -NoEnumerate).filter.GetType().IsArray | Should -BeTrue
        $null = Get-AutotaskServices -Ids 201
        $Filter = @(($script:Query | ConvertFrom-Json).filter)
        $Filter[0].op | Should -Be 'in'
        $script:Query | Should -BeLike '*"value":`[201`]*'
        $null = Get-AutotaskConfigurationItems -CompanyId 1001
        $script:Query | Should -BeLike '{"filter":`[*'
    }

    It 'asks for the active configuration item categories' {
        Mock Get-AutotaskAPIResource { $script:Resource = $Resource; $script:Query = $SearchQuery; [pscustomobject]@{ id = 7; name = 'Laptop'; isActive = $true; nickname = '' } }
        $Rows = @(Get-AutotaskConfigurationItemCategories)
        $script:Resource | Should -Be 'ConfigurationItemCategories'
        @(($script:Query | ConvertFrom-Json).filter)[0].field | Should -Be 'isActive'
        $Rows[0].PSObject.Properties.Name | Should -Be @('id', 'name')
    }

    It 'asks for active items without a contract service, limited to the categories given' {
        $null = Get-AutotaskConfigurationItems -CompanyId 1001 -NoContract -CategoryIds 7
        $Filter = @(($script:Query | ConvertFrom-Json).filter)
        ($Filter | Where-Object field -EQ 'contractServiceID').op | Should -Be 'notExist'
        ($Filter | Where-Object field -EQ 'isActive').value | Should -BeTrue
        @(($Filter | Where-Object field -EQ 'configurationItemCategoryID').value) | Should -Be @(7)
    }
}

Describe 'Scheduled contract review' {
    BeforeAll {
        function New-AutotaskAPIResource { [CmdletBinding()] param($Resource, $Body) }
        function Get-CIPPHostname { param($Headers) }
        function Get-NormalizedError { param($Message) $Message }
        function Add-CIPPScheduledTask { param($Task, $Hidden, $Headers) }
        function Get-AutotaskCompanies { param($queryObj) }

        function Invoke-Check {
            param([string]$Now, [int]$Day = 20, [string]$TaskId)
            Invoke-ContractReviewScheduledCheck -DayOfMonth $Day -TaskId $TaskId -Now ([datetime]::ParseExact($Now, 'yyyy-MM-dd HH:mm', $null))
        }
    }

    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $script:Claim = $null
        $script:Run = $null
        $script:Running = @()
        $script:Task = $null
        Mock Write-LogMessage {}
        Mock Add-CIPPAzDataTableEntity { foreach ($Row in @($Entity)) { $script:Written.Add([pscustomobject]@{ Row = $Row; OperationType = $OperationType }) } }
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -like "*PartitionKey eq 'schedule'*") { $script:Claim }
            elseif ($Filter -like "*state eq 'Running'*") { $script:Running }
            elseif ($Filter -like "*PartitionKey eq 'run' and RowKey eq*") { $script:Run }
            elseif ($Filter -like "*PartitionKey eq 'ScheduledTask'*") { $script:Task }
        }
        Mock Start-ContractReviewRun { [pscustomobject]@{ RunId = '2510000000000000100'; TenantCount = 3; CompareDate = $CompareDate.ToString('yyyy-MM-dd') } }
        Mock New-ContractReviewTicket { 'Raised Autotask ticket T1 (id 1).' }
    }

    It 'does nothing before the review day, and says when the review runs' {
        Invoke-Check -Now '2030-03-10 14:00' | Should -Be 'Not due: the next contract review runs on 2030-03-20.'
        Should -Invoke Start-ContractReviewRun -Times 0
        $script:Written.Count | Should -Be 0
    }

    It 'claims the month and starts a scheduled review on the review day' {
        $Result = Invoke-Check -Now '2030-03-20 14:00'
        $Result | Should -Match 'Started this month''s contract review of 3 linked tenants'
        $Claim = $script:Written.Where({ $_.Row.PartitionKey -eq 'schedule' })[0]
        $Claim.Row.RowKey | Should -Be '2030-03'
        $Claim.OperationType | Should -Be 'Add'
        Should -Invoke Start-ContractReviewRun -Times 1 -ParameterFilter { $Trigger -eq 'Scheduled' -and $ScheduleMonth -eq '2030-03' -and $CompareDate -eq [datetime]'2030-04-01' }
        $script:Written.Where({ $_.Row.runId -eq '2510000000000000100' }).Count | Should -Be 1
    }

    It 'catches up at the first check after a missed review day' {
        Invoke-Check -Now '2030-03-27 14:00' | Should -Match '^Started'
    }

    It 'runs on the last day of a month shorter than the review day' -ForEach @(
        @{ Now = '2030-02-27 14:00'; Day = 31; Expected = 'Not due: the next contract review runs on 2030-02-28.' }
        @{ Now = '2030-02-28 14:00'; Day = 31; Expected = 'Started*' }
        @{ Now = '2032-02-28 14:00'; Day = 30; Expected = 'Not due: the next contract review runs on 2032-02-29.' }
        @{ Now = '2032-02-29 14:00'; Day = 30; Expected = 'Started*' }
        @{ Now = '2030-04-30 14:00'; Day = 31; Expected = 'Started*' }
    ) {
        Invoke-Check -Now $Now -Day $Day | Should -BeLike $Expected
    }

    It 'does not start a second review in a month that already had one' {
        $script:Claim = [pscustomobject]@{ PartitionKey = 'schedule'; RowKey = '2030-03'; runId = '2510000000000000100'; claimedAt = '2030-03-31T14:00:00Z' }
        $script:Run = [pscustomobject]@{ PartitionKey = 'run'; RowKey = '2510000000000000100'; state = 'Complete'; startedAt = '2030-03-31T14:00:00Z' }
        Invoke-Check -Now '2030-03-31 14:00' -Day 31 | Should -Be 'Already reviewed this month (run 2510000000000000100). The next contract review runs on 2030-04-30.'
        Should -Invoke Start-ContractReviewRun -Times 0
    }

    It 'leaves a review that is still running alone' {
        $script:Claim = [pscustomobject]@{ PartitionKey = 'schedule'; RowKey = '2030-03'; runId = '2510000000000000100' }
        $script:Run = [pscustomobject]@{ PartitionKey = 'run'; RowKey = '2510000000000000100'; state = 'Running'; startedAt = '2030-03-20T13:00:00Z' }
        Invoke-Check -Now '2030-03-20 15:00' | Should -Match 'is still running'
        Should -Invoke New-ContractReviewTicket -Times 0
        Should -Invoke Start-ContractReviewRun -Times 0
    }

    It 'raises one ticket for a review stuck for more than 6 hours, and none after that' {
        $script:Claim = [pscustomobject]@{ PartitionKey = 'schedule'; RowKey = '2030-03'; runId = '2510000000000000100' }
        $script:Run = [pscustomobject]@{ PartitionKey = 'run'; RowKey = '2510000000000000100'; state = 'Running'; startedAt = '2030-03-20T05:00:00Z' }
        Invoke-Check -Now '2030-03-20 14:00' | Should -Match 'did not finish'
        Should -Invoke New-ContractReviewTicket -Times 1 -ParameterFilter { $RunId -eq '2510000000000000100' -and $Failure -like '*6 hours*' }
        $script:Written.Where({ $_.Row.failureTicket }).Count | Should -Be 1
        $script:Written.Where({ $_.Row.state -eq 'Failed' }).Count | Should -Be 1

        $script:Claim | Add-Member -NotePropertyName failureTicket -NotePropertyValue 'Raised Autotask ticket T1 (id 1).'
        Invoke-Check -Now '2030-03-21 14:00' | Should -Match 'a ticket was raised'
        Should -Invoke New-ContractReviewTicket -Times 1
        Should -Invoke Start-ContractReviewRun -Times 0
    }

    It 'does not start when another check claimed the month first' {
        Mock Add-CIPPAzDataTableEntity { if ($OperationType -eq 'Add') { $script:Claim = [pscustomobject]@{ RowKey = '2030-03' }; throw 'EntityAlreadyExists' } }
        Invoke-Check -Now '2030-03-20 14:00' | Should -Match 'another check already started'
        Should -Invoke Start-ContractReviewRun -Times 0
    }

    It 'waits while a review someone started by hand is running' {
        $script:Running = @([pscustomobject]@{ PartitionKey = 'run'; RowKey = '1'; startedBy = 'tech@example.com' })
        Invoke-Check -Now '2030-03-20 14:00' | Should -Match 'started by tech@example.com is still running'
        $script:Written.Count | Should -Be 0
    }

    It 'raises a ticket when the review cannot start' {
        Mock Start-ContractReviewRun { throw 'The table is not reachable.' }
        Invoke-Check -Now '2030-03-20 14:00' | Should -Match 'could not start: The table is not reachable'
        Should -Invoke New-ContractReviewTicket -Times 1 -ParameterFilter { $Failure -like '*could not start*' }
        $script:Written.Where({ $_.Row.failureTicket }).Count | Should -Be 1
    }

    It 'refuses to run as part of an All Tenants or tenant group task' -ForEach @(
        @{ Task = [pscustomobject]@{ RowKey = 't1'; Tenant = 'AllTenants' } }
        @{ Task = [pscustomobject]@{ RowKey = 't1'; Tenant = 'contoso.onmicrosoft.com'; TenantGroup = '{"value":"g1"}' } }
    ) {
        $script:Task = $Task
        Invoke-Check -Now '2030-03-20 14:00' -TaskId 't1' | Should -Match '^Not run: this task is set to All Tenants or a tenant group'
        $script:Written.Count | Should -Be 0
        Should -Invoke Start-ContractReviewRun -Times 0
    }

    It 'runs from a single-tenant task' {
        $script:Task = [pscustomobject]@{ RowKey = 't1'; Tenant = 'contoso.onmicrosoft.com' }
        Invoke-Check -Now '2030-03-20 14:00' -TaskId 't1' | Should -Match '^Started'
    }

    It 'the scheduler command uses the review day from the settings and always returns a result' {
        Mock Invoke-ContractReviewScheduledCheck { "day $DayOfMonth" }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ config = '{"ContractReview":{"scheduleDayOfMonth":5}}' } }
        Invoke-ContractReviewScheduledRun -TenantFilter 'contoso.onmicrosoft.com' | Should -Be 'day 5'
        Invoke-ContractReviewScheduledRun -DayOfMonth 9 | Should -Be 'day 9'
        Mock Get-CIPPAzDataTableEntity { }
        Invoke-ContractReviewScheduledRun | Should -Be 'day 20'
        Mock Invoke-ContractReviewScheduledCheck { throw 'boom' }
        Invoke-ContractReviewScheduledRun | Should -Be 'The scheduled contract review check failed: boom'
    }
}

Describe 'Contract Review ticket' {
    BeforeAll {
        function Get-AutotaskAPIResource { [CmdletBinding()] param($Resource, $SearchQuery, $ID) }
        function New-AutotaskAPIResource { [CmdletBinding()] param($Resource, $Body) }
        function Get-CIPPHostname { param($Headers) }
        function Get-NormalizedError { param($Message) $Message }
        $script:TicketSettings = [pscustomobject]@{ ticketCompanyId = '0'; ticketQueueId = '40'; ticketIssueTypeId = '71'; ticketSubIssueTypeId = '701'; ticketTitlePrefix = '' }
    }

    BeforeEach {
        Mock Write-LogMessage {}
        Mock Get-AutotaskToken {}
        Mock Get-CIPPHostname { 'cipp.example.com' }
        Mock New-AutotaskAPIResource { $script:Sent = $Body; [pscustomobject]@{ itemId = 77 } }
        Mock Get-AutotaskAPIResource { [pscustomobject]@{ ticketNumber = 'T20300320.0001' } }
        Mock Get-AutotaskTicketFieldPicklists { [pscustomobject]@{ name = 'priority'; picklistValues = @([pscustomobject]@{ value = 1; isActive = $true; isDefaultValue = $false }; [pscustomobject]@{ value = 2; isActive = $true; isDefaultValue = $true }) } }
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ PartitionKey = 'run'; RowKey = '2510000000000000100'; compareDate = '2030-04-01'; tenantCount = 3; scheduleMonth = '2030-03' } }
        Mock Get-ContractReviewRunSummary {
            [pscustomobject]@{
                PreviousRunAt = '2030-02-20T14:00:00Z'
                ByStatus      = [ordered]@{ Mismatch = 2; Review = 5; Error = 1; Info = 1; OK = 10 }
                Changes       = [ordered]@{ New = 3; 'Still open' = 4; Resolved = 2; 'Not checked' = 0 }
                Acknowledged  = 1
                Errors        = @('Contoso Ltd: Review failed')
            }
        }
        $script:Sent = $null
    }

    It 'raises nothing until a company and queue are chosen' {
        New-ContractReviewTicket -RunId '2510000000000000100' -Settings ([pscustomobject]@{ ticketCompanyId = '' }) | Should -BeLike 'No ticket raised*'
        Should -Invoke New-AutotaskAPIResource -Times 0
    }

    It 'raises the summary ticket with the counts and a link to the run' {
        New-ContractReviewTicket -RunId '2510000000000000100' -Settings $script:TicketSettings | Should -Be 'Raised Autotask ticket T20300320.0001 (id 77).'
        $script:Sent.CompanyID | Should -Be 0
        $script:Sent.QueueID | Should -Be 40
        $script:Sent.IssueType | Should -Be 71
        $script:Sent.SubIssueType | Should -Be 701
        $script:Sent.Status | Should -Be 1
        $script:Sent.Priority | Should -Be 2
        $script:Sent.Title | Should -Be 'Contract Review 2030-03: 3 new, 7 open, 1 errors'
        $script:Sent.Description | Should -Match 'Resolved: 2'
        $script:Sent.Description | Should -Match 'Acknowledged \(hidden until they change\): 1'
        $script:Sent.Description | Should -Match 'Contoso Ltd: Review failed'
        $script:Sent.Description | Should -Match ([regex]::Escape('https://cipp.example.com/tools/contract-review/run?runId=2510000000000000100'))
    }

    It 'keeps the description and title within the Autotask limits' {
        Mock Get-ContractReviewRunSummary {
            [pscustomobject]@{ PreviousRunAt = ''; ByStatus = [ordered]@{ Error = 500 }; Changes = [ordered]@{ New = 0; 'Still open' = 0 }; Acknowledged = 0; Errors = @(1..500 | ForEach-Object { 'X' * 300 }) }
        }
        $Settings = [pscustomobject]@{ ticketCompanyId = '0'; ticketQueueId = '40'; ticketPriority = '1'; ticketTitlePrefix = ('P' * 300) }
        $null = New-ContractReviewTicket -RunId '2510000000000000100' -Settings $Settings
        $script:Sent.Description.Length | Should -BeLessOrEqual 8000
        $script:Sent.Title.Length | Should -BeLessOrEqual 255
        $script:Sent.Priority | Should -Be 1
        Should -Invoke Get-AutotaskTicketFieldPicklists -Times 0
    }

    It 'says when the review did not finish' {
        $null = New-ContractReviewTicket -RunId '2510000000000000100' -Failure 'It was still running after 6 hours.' -Settings $script:TicketSettings
        $script:Sent.Title | Should -Be 'Contract Review 2030-03: the scheduled review did not finish'
        $script:Sent.Description | Should -Match 'still running after 6 hours'
        Should -Invoke Get-ContractReviewRunSummary -Times 0
    }

    It 'returns the Autotask error instead of throwing' {
        Mock New-AutotaskAPIResource { throw 'Queue is not valid.' }
        New-ContractReviewTicket -Test -Settings $script:TicketSettings | Should -Be 'Failed to raise the Autotask ticket: Queue is not valid.'
    }

    It 'a scheduled run raises its ticket once when it finishes; a run started by hand does not' -ForEach @(
        @{ Trigger = 'Scheduled'; TicketResult = ''; Expected = 1 }
        @{ Trigger = 'Scheduled'; TicketResult = 'Raised Autotask ticket T1 (id 1).'; Expected = 0 }
        @{ Trigger = 'Manual'; TicketResult = ''; Expected = 0 }
    ) {
        Mock Get-CIPPDbItem {}
        Mock Add-CIPPAzDataTableEntity {}
        Mock New-ContractReviewTicket { 'Raised Autotask ticket T1 (id 1).' }
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -like "*RowKey eq '9'*") { [pscustomobject]@{ PartitionKey = 'run'; RowKey = '9'; trigger = $Trigger; ticketResult = $TicketResult } }
            elseif ($Filter -like "*PartitionKey eq '9'*") { [pscustomobject]@{ section = 'License Review'; status = 'OK' } }
        }
        Push-ContractReviewFinish -Item ([pscustomobject]@{ Parameters = [pscustomobject]@{ RunId = '9'; CustomerIds = @() } })
        Should -Invoke New-ContractReviewTicket -Times $Expected
    }
}

Describe 'Contract Review schedule endpoint' {
    BeforeAll {
        function Add-CIPPScheduledTask { param($Task, $Hidden, $Headers) }
    }

    BeforeEach {
        Mock Write-LogMessage {}
        Mock Get-Tenants { [pscustomobject]@{ customerId = $script:TenantId; defaultDomainName = $script:Domain } }
        Mock Get-CIPPAzDataTableEntity {}
        Mock Add-CIPPScheduledTask { $script:Created = $Task; 'Successfully added task: Contract Review (monthly).' }
        Mock Set-ContractReviewSettings { $script:Saved = $Settings }
        $script:Created = $null
    }

    It 'creates one daily task on the chosen tenant' {
        $Response = Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ Action = 'CreateSchedule'; tenantFilter = [pscustomobject]@{ value = $script:Domain; label = 'Contoso' } } })
        $Response.StatusCode | Should -Be 200
        $script:Created.Command.value | Should -Be 'Invoke-ContractReviewScheduledRun'
        $script:Created.Recurrence | Should -Be '1d'
        $script:Created.TenantFilter | Should -Be $script:Domain
        Should -Invoke Add-CIPPScheduledTask -Times 1 -ParameterFilter { $Hidden -eq $false }
    }

    It 'refuses All Tenants and tenant groups' -ForEach @(
        @{ Tenant = 'AllTenants' }
        @{ Tenant = [pscustomobject]@{ value = 'g1'; type = 'Group' } }
        @{ Tenant = '' }
    ) {
        $Response = Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ Action = 'CreateSchedule'; tenantFilter = $Tenant } })
        $Response.StatusCode | Should -Be 400
        Should -Invoke Add-CIPPScheduledTask -Times 0
    }

    It 'refuses a second task' {
        Mock Get-CIPPAzDataTableEntity { [pscustomobject]@{ PartitionKey = 'ScheduledTask'; RowKey = 't1'; Name = 'Contract Review (monthly)' } }
        $Response = Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ Action = 'CreateSchedule'; tenantFilter = $script:Domain } })
        $Response.StatusCode | Should -Be 400
        Should -Invoke Add-CIPPScheduledTask -Times 0
    }

    It 'saves the review day and the ticket ids and names' {
        $Body = [pscustomobject]@{
            Action             = 'SaveSettings'
            dayOfMonth         = 20
            ticketCompany      = [pscustomobject]@{ value = '0'; label = 'Our company' }
            ticketQueue        = [pscustomobject]@{ value = '40'; label = 'Front desk' }
            ticketIssueType    = [pscustomobject]@{ value = '71'; label = 'Admin' }
            ticketSubIssueType = [pscustomobject]@{ value = '701'; label = 'Billing' }
            ticketPriority     = [pscustomobject]@{ value = '2'; label = 'Normal' }
            ticketTitlePrefix  = ' [Billing] '
        }
        (Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })).StatusCode | Should -Be 200
        $script:Saved.scheduleDayOfMonth | Should -Be 20
        $script:Saved.ticketCompanyId | Should -Be '0'
        $script:Saved.ticketQueueName | Should -Be 'Front desk'
        $script:Saved.ticketSubIssueTypeId | Should -Be '701'
        $script:Saved.ticketPriority | Should -Be '2'
        $script:Saved.ticketTitlePrefix | Should -Be '[Billing]'
    }

    It 'refuses a bad review day or a company without a queue' -ForEach @(
        @{ Body = [pscustomobject]@{ Action = 'SaveSettings'; dayOfMonth = 32 } }
        @{ Body = [pscustomobject]@{ Action = 'SaveSettings'; dayOfMonth = 20; ticketCompany = [pscustomobject]@{ value = '0' } } }
        @{ Body = [pscustomobject]@{ Action = 'SaveSettings'; dayOfMonth = 20; ticketCompany = [pscustomobject]@{ value = '0' }; ticketQueue = [pscustomobject]@{ value = '40' } } }
        @{ Body = [pscustomobject]@{ Action = 'SaveSettings'; dayOfMonth = 20; ticketQueue = [pscustomobject]@{ value = 'Front desk' } } }
        @{ Body = [pscustomobject]@{ Action = 'Delete' } }
    ) {
        (Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = $Body })).StatusCode | Should -Be 400
        Should -Invoke Set-ContractReviewSettings -Times 0
    }

    It 'the test ticket reports missing settings as a bad request' {
        Mock New-ContractReviewTicket { 'No ticket raised: choose the Autotask company and queue for the ticket on the Contract Review Settings tab.' }
        (Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ Action = 'TestTicket' } })).StatusCode | Should -Be 400
        Mock New-ContractReviewTicket { 'Raised Autotask ticket T1 (id 1).' }
        $Response = Invoke-ExecContractReviewSchedule -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ Action = 'TestTicket' } })
        $Response.StatusCode | Should -Be 200
        $Response.Body.Results | Should -Be 'Raised Autotask ticket T1 (id 1).'
    }
}
