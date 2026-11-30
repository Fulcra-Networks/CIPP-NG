# Pester tests for the LOCAL PATCHes in the vendored AutotaskAPI module (Fulcra custom).
# Get-AutotaskAPIResource used to rename the shared Tickets route, so a ticket create after a ticket read
# posted to /V1.0/Tickets/{PARENTID}. A non-JSON error body then made the error handler throw a JSON parse
# error instead of reporting the HTTP failure.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    Import-Module (Join-Path $BackendRoot 'Modules/AutotaskAPI/1.2.2/AutotaskAPI.psd1') -Force
    InModuleScope AutotaskAPI {
        $Script:AutotaskAuthHeader = @{ UserName = 'api' }
        Add-AutotaskBaseURI -BaseURI 'https://webservices2.autotask.net/atservicesrest' 6>$null
    }
}

AfterAll {
    Remove-Module AutotaskAPI -Force -ErrorAction SilentlyContinue
}

Describe 'AutotaskAPI local patches' {
    BeforeEach {
        $script:Uris = [System.Collections.Generic.List[string]]::new()
        Mock Invoke-RestMethod -ModuleName AutotaskAPI {
            $script:Uris.Add("$Method $Uri")
            if ($Method -eq 'post') { [pscustomobject]@{ itemId = 1 } } else { [pscustomobject]@{ item = [pscustomobject]@{ id = 1; status = 5 } } }
        }
    }

    It 'still posts a new ticket to /Tickets after a ticket has been read' {
        $null = Get-AutotaskAPIResource -Resource Tickets -ID 106534
        $null = New-AutotaskAPIResource -Resource Tickets -Body ([pscustomobject]@{ Title = 't' })
        $null = Get-AutotaskAPIResource -Resource Tickets -ID 106535

        $script:Uris[0] | Should -Match '^Get \S+/V1\.0/Tickets/106534$'
        $script:Uris[1] | Should -Match '^post \S+/V1\.0/Tickets$'
        $script:Uris[2] | Should -Match '^Get \S+/V1\.0/Tickets/106535$'
    }

    It 'reports the HTTP failure when the error body is not JSON' {
        Mock Invoke-RestMethod -ModuleName AutotaskAPI {
            $Record = [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('Response status code does not indicate success: 404 (Not Found).'), 'x', 'InvalidOperation', $null)
            $Record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new("<html>`n<body>`n</body>`n</html>`n- not json")
            throw $Record
        }
        { New-AutotaskAPIResource -Resource Tickets -Body ([pscustomobject]@{ Title = 't' }) -ErrorAction Stop } | Should -Throw '*404 (Not Found)*'
    }

    It 'still surfaces the API errors from a JSON body' {
        Mock Invoke-RestMethod -ModuleName AutotaskAPI {
            $Record = [System.Management.Automation.ErrorRecord]::new([System.Exception]::new('400'), 'x', 'InvalidOperation', $null)
            $Record.ErrorDetails = [System.Management.Automation.ErrorDetails]::new('{"errors":["Queue is invalid"]}')
            throw $Record
        }
        { New-AutotaskAPIResource -Resource Tickets -Body ([pscustomobject]@{ Title = 't' }) -ErrorAction Stop } | Should -Throw 'API Error: Queue is invalid'
    }
}
