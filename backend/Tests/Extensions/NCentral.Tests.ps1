# Pester tests for the read-only N-central extension: signing in with the API-user JWT, holding the access token,
# and reading every page of a list. All data is made up.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))

    function Get-ExtensionAPIKey { param($Extension) }
    function Get-NormalizedError { param($Message) $Message }
    function Write-LogMessage { param($API, $tenant, $message, $sev, $LogData, $headers) }

    foreach ($File in 'Get-NcentralToken', 'Invoke-NcentralRequest', 'Get-NcentralCustomers', 'Get-NcentralDevices') {
        . (Join-Path $BackendRoot "Modules/CippExtensions/Public/NCentral/$File.ps1")
    }

    $script:Config = [pscustomobject]@{ Enabled = $true; ApiHost = 'rmm.example.com' }
    function New-AuthResponse {
        param([string]$Token = 'access-1', $Seconds = 3600)
        [pscustomobject]@{ tokens = [pscustomobject]@{ access = [pscustomobject]@{ token = $Token; type = 'Bearer'; expirySeconds = $Seconds }; refresh = [pscustomobject]@{ token = 'refresh-1' } } }
    }
}

Describe 'Get-NcentralToken' {
    BeforeEach {
        $script:NcentralAccessToken = $null
        $script:Calls = [System.Collections.Generic.List[object]]::new()
        Mock Get-ExtensionAPIKey { 'jwt-1' }
        Mock Write-LogMessage {}
        Mock Invoke-RestMethod { $script:Calls.Add(@{ Method = $Method; Uri = $Uri; Headers = $Headers }); New-AuthResponse }
    }

    It 'posts the JWT as the bearer token to /api/auth/authenticate and returns the access token' {
        $Auth = Get-NcentralToken -Configuration $script:Config
        $Auth.Token | Should -Be 'access-1'
        $Auth.ApiHost | Should -Be 'rmm.example.com'
        $script:Calls[0].Method | Should -Be 'Post'
        $script:Calls[0].Uri | Should -Be 'https://rmm.example.com/api/auth/authenticate'
        $script:Calls[0].Headers.Authorization | Should -Be 'Bearer jwt-1'
    }

    It 'holds the access token until shortly before it expires' {
        $null = Get-NcentralToken -Configuration $script:Config
        $null = Get-NcentralToken -Configuration $script:Config
        $script:Calls.Count | Should -Be 1
        $null = Get-NcentralToken -Configuration $script:Config -Force
        $script:Calls.Count | Should -Be 2
    }

    It 'signs in again for a new JWT or a new host' {
        $null = Get-NcentralToken -Configuration $script:Config
        Mock Get-ExtensionAPIKey { 'jwt-2' }
        $null = Get-NcentralToken -Configuration $script:Config
        $null = Get-NcentralToken -Configuration ([pscustomobject]@{ ApiHost = 'other.example.com' })
        $script:Calls.Count | Should -Be 3
    }

    It 'signs in again when the token is about to expire' {
        Mock Invoke-RestMethod { $script:Calls.Add(@{ Uri = $Uri }); New-AuthResponse -Seconds 60 }
        $null = Get-NcentralToken -Configuration $script:Config
        $null = Get-NcentralToken -Configuration $script:Config
        $script:Calls.Count | Should -Be 2
    }

    It 'refuses an address that is not a bare host name' -ForEach @('', 'https://rmm.example.com', 'rmm.example.com/api') {
        { Get-NcentralToken -Configuration ([pscustomobject]@{ ApiHost = $_ }) } | Should -Throw
        $script:Calls.Count | Should -Be 0
    }

    It 'throws when no token is stored' {
        Mock Get-ExtensionAPIKey { $null }
        { Get-NcentralToken -Configuration $script:Config } | Should -Throw '*API token not found*'
    }

    It 'throws when N-central returns no access token' {
        Mock Invoke-RestMethod { [pscustomobject]@{ tokens = $null } }
        { Get-NcentralToken -Configuration $script:Config } | Should -Throw '*no access token*'
    }
}

Describe 'Invoke-NcentralRequest' {
    BeforeEach {
        $script:Uris = [System.Collections.Generic.List[string]]::new()
        Mock Get-NcentralToken { [pscustomobject]@{ ApiHost = 'rmm.example.com'; Token = 'access-1' } }
    }

    It 'follows totalPages and returns the rows of every page' {
        Mock Invoke-RestMethod {
            $script:Uris.Add($Uri)
            $Page = [int]([regex]::Match($Uri, 'pageNumber=(\d+)').Groups[1].Value)
            [pscustomobject]@{ data = @([pscustomobject]@{ customerId = $Page; customerName = "Customer $Page" }); pageNumber = $Page; totalPages = 3 }
        }
        $Rows = @(Get-NcentralCustomers -Configuration $script:Config)
        $Rows.customerId | Should -Be @(1, 2, 3)
        $script:Uris[0] | Should -Be 'https://rmm.example.com/api/customers?pageNumber=1&pageSize=1000'
        $script:Uris.Count | Should -Be 3
    }

    It 'stops at a short page when the response has no page count' {
        Mock Invoke-RestMethod { $script:Uris.Add($Uri); [pscustomobject]@{ data = @([pscustomobject]@{ deviceId = 1 }, [pscustomobject]@{ deviceId = 2 }) } }
        $Rows = @(Get-NcentralDevices -Configuration $script:Config -OrgUnitId 50)
        $Rows.Count | Should -Be 2
        $script:Uris.Count | Should -Be 1
        $script:Uris[0] | Should -BeLike 'https://rmm.example.com/api/org-units/50/devices?pageNumber=1&*'
    }

    It 'stops at an empty page' {
        Mock Invoke-RestMethod { $script:Uris.Add($Uri); [pscustomobject]@{ data = @(); totalPages = 5 } }
        @(Get-NcentralCustomers -Configuration $script:Config).Count | Should -Be 0
        $script:Uris.Count | Should -Be 1
    }

    It 'names the request in the error' {
        Mock Invoke-RestMethod { throw 'Service unavailable' }
        { Get-NcentralDevices -Configuration $script:Config -OrgUnitId 50 } | Should -Throw 'N-central request for org-units/50/devices failed: Service unavailable'
    }
}
