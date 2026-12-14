# Pester tests for Arrow Azure Billing (Fulcra migration plan 04a): the Consumption Detail V2 export parser,
# the export state machine (Queued -> Requested -> Parsed) and the fetch endpoint's guards.

BeforeAll {
    $BackendRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSCommandPath))
    $script:AzureBillingFiles = @(
        Get-ChildItem (Join-Path $BackendRoot 'Modules/CippExtensions/Public/AzureBilling') -Filter *.ps1
        Get-ChildItem (Join-Path $BackendRoot 'Modules/CIPPHTTP/Public/Entrypoints/HTTP Functions/Tools/Azure-Billing') -Filter *.ps1
        Get-Item (Join-Path $BackendRoot 'Modules/CIPPCore/Public/Entrypoints/Timer Functions/Start-AzureBillingExportPoller.ps1')
    )

    function Get-CIPPTable { param([string]$TableName) @{ Context = $TableName } }
    function Get-CIPPAzDataTableEntity { [CmdletBinding()] param($Context, $Filter, $Property) }
    function Add-CIPPAzDataTableEntity { [CmdletBinding()] param($Context, $Entity, [switch]$Force) }
    function Update-AzDataTableEntity { [CmdletBinding()] param($Context, $Entity, $OperationType, [switch]$Force) }
    function Remove-AzDataTableEntity { [CmdletBinding()] param($Context, $Entity, [switch]$Force) }
    function New-CIPPAzStorageRequest { [CmdletBinding()] param($Service, $Resource, $Component, $QueryParams, $Method, $Body, $ContentType) }
    function Get-ExtensionAPIKey { param($Extension) }
    function Get-AutotaskToken { param($Configuration) }
    function Get-AutotaskAPIResource { [CmdletBinding()] param($Resource, $SearchQuery, $ID) }
    function New-AutotaskAPIResource { [CmdletBinding()] param($Resource, $ParentId, $Body) }
    function Get-NormalizedError { param($Message) $Message }
    function Get-CippBulkStatusCode {
        param([int]$Total, [int]$Failed)
        if ($Failed -le 0) { return [System.Net.HttpStatusCode]::OK }
        if ($Failed -ge $Total) { return [System.Net.HttpStatusCode]::InternalServerError }
        [System.Net.HttpStatusCode]::MultiStatus
    }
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

    foreach ($File in $script:AzureBillingFiles) { . $File.FullName }

    $script:Header = @('Usage Start date', 'Customer Xsp Ref', 'Customer Name', 'Resource Group', 'Country currency code', 'Country reseller total', 'Country customer total')

    # A minimal XLSX: one sheet, inline strings (or a shared string table), numbers as numbers.
    function New-TestXlsx {
        param([object[][]]$Rows, [switch]$SharedStrings)
        $Shared = [System.Collections.Generic.List[string]]::new()
        $Sheet = [System.Text.StringBuilder]::new('<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>')
        $RowNumber = 0
        foreach ($Row in $Rows) {
            $RowNumber++
            $null = $Sheet.Append("<row r=`"$RowNumber`">")
            for ($i = 0; $i -lt $Row.Count; $i++) {
                $Ref = "$([char](65 + $i))$RowNumber"
                $Value = $Row[$i]
                if ($null -eq $Value) { continue }
                if ($Value -is [string]) {
                    $Escaped = [System.Security.SecurityElement]::Escape($Value)
                    if ($SharedStrings) {
                        $Shared.Add($Escaped)
                        $null = $Sheet.Append("<c r=`"$Ref`" t=`"s`"><v>$($Shared.Count - 1)</v></c>")
                    } else {
                        $null = $Sheet.Append("<c r=`"$Ref`" t=`"inlineStr`"><is><t>$Escaped</t></is></c>")
                    }
                } else {
                    $null = $Sheet.Append("<c r=`"$Ref`"><v>$([string]::Format([System.Globalization.CultureInfo]::InvariantCulture, '{0}', $Value))</v></c>")
                }
            }
            $null = $Sheet.Append('</row>')
        }
        $null = $Sheet.Append('</sheetData></worksheet>')
        $Stream = [System.IO.MemoryStream]::new()
        $Zip = [System.IO.Compression.ZipArchive]::new($Stream, [System.IO.Compression.ZipArchiveMode]::Create, $true)
        $Parts = @{ 'xl/workbook.xml' = '<workbook/>'; 'xl/worksheets/sheet1.xml' = $Sheet.ToString() }
        if ($SharedStrings) {
            $Parts['xl/sharedStrings.xml'] = '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">' + (($Shared | ForEach-Object { "<si><t>$_</t></si>" }) -join '') + '</sst>'
        }
        foreach ($Name in $Parts.Keys) {
            $Writer = [System.IO.StreamWriter]::new($Zip.CreateEntry($Name).Open())
            $Writer.Write($Parts[$Name])
            $Writer.Dispose()
        }
        $Zip.Dispose()
        , $Stream.ToArray()
    }
    # Excel serial dates for November 2026
    $script:Nov01 = [datetime]::new(2026, 11, 1).ToOADate()
    $script:Nov30 = [datetime]::new(2026, 11, 30).ToOADate()
    $script:Config = [pscustomobject]@{
        AzureBilling = [pscustomobject]@{ Enabled = $true; APIHost = 'https://arrow.example'; PollSeconds = 10 }
    }
}

Describe 'ConvertFrom-ArrowConsumptionExport' {
    It 'totals buy and sell per resource group, grouping case-insensitively' {
        $Bytes = New-TestXlsx -Rows @(
            $script:Header,
            @($script:Nov01, 'XSP1', 'Customer A', 'rg-web', 'USD', 1.5, 1.68),
            @($script:Nov30, 'XSP1', 'Customer A', 'RG-WEB', 'USD', 0.25, 0.28),
            @($script:Nov01, 'XSP1', 'Customer A', 'rg-data', 'USD', 2, 2.24)
        )
        $Result = ConvertFrom-ArrowConsumptionExport -Bytes $Bytes
        $Result.LineCount | Should -Be 3
        $Result.SellTotal | Should -Be 4.2d
        $Result.BuyTotal | Should -Be 3.75d
        $Result.Groups.Count | Should -Be 2
        $Web = $Result.Groups | Where-Object group -EQ 'rg-web'
        $Web.sell | Should -Be 1.96d
        $Web.buy | Should -Be 1.75d
        $Web.lineCount | Should -Be 2
        $Web.customerRef | Should -Be 'XSP1'
        $Result.UsageMin | Should -Be '2026-11-01'
        $Result.UsageMax | Should -Be '2026-11-30'
        $Result.Currencies | Should -Be @('USD')
    }

    It 'puts rows without a resource group under N/A' {
        $Bytes = New-TestXlsx -Rows @(
            $script:Header,
            @($script:Nov01, 'XSP1', 'Customer A', '', 'USD', 1, 1.12),
            @($script:Nov01, 'XSP1', 'Customer A', 'null', 'USD', 1, 1.12)
        )
        $Result = ConvertFrom-ArrowConsumptionExport -Bytes $Bytes
        $Result.Groups.Count | Should -Be 1
        $Result.Groups[0].group | Should -Be 'N/A'
        $Result.Groups[0].sell | Should -Be 2.24d
    }

    It 'counts blank and null prices as 0 and reports them' {
        $Bytes = New-TestXlsx -Rows @(
            $script:Header,
            @($script:Nov01, 'XSP1', 'Customer A', 'rg-web', 'USD', 'null', 'null'),
            @($script:Nov01, 'XSP1', 'Customer A', 'rg-web', 'USD', 1, 1.12)
        )
        $Result = ConvertFrom-ArrowConsumptionExport -Bytes $Bytes
        $Result.BadPriceCount | Should -Be 1
        $Result.SellTotal | Should -Be 1.12d
    }

    It 'reads the request column names and a shared string table' {
        $Bytes = New-TestXlsx -SharedStrings -Rows @(
            @('Resource Group', 'Total buy price', 'Total sell price'),
            @('rg-web', 1, 1.12)
        )
        $Result = ConvertFrom-ArrowConsumptionExport -Bytes $Bytes
        $Result.Groups[0].group | Should -Be 'rg-web'
        $Result.SellTotal | Should -Be 1.12d
    }

    It 'finds columns by header name, in any order' {
        $Bytes = New-TestXlsx -Rows @(
            @('Country customer total', 'Resource Group', 'Country reseller total'),
            @(1.12, 'rg-web', 1)
        )
        $Result = ConvertFrom-ArrowConsumptionExport -Bytes $Bytes
        $Result.SellTotal | Should -Be 1.12d
        $Result.BuyTotal | Should -Be 1d
    }

    It 'refuses a file without the price columns' {
        $Bytes = New-TestXlsx -Rows @(@('Resource Group', 'UOM'), @('rg-web', 'Hours'))
        { ConvertFrom-ArrowConsumptionExport -Bytes $Bytes } | Should -Throw '*missing column*'
    }

    It 'returns zero totals for an empty file and for a header-only file' {
        (ConvertFrom-ArrowConsumptionExport -Bytes ([byte[]]::new(0))).LineCount | Should -Be 0
        $HeaderOnly = ConvertFrom-ArrowConsumptionExport -Bytes (New-TestXlsx -Rows @(, $script:Header))
        $HeaderOnly.LineCount | Should -Be 0
        $HeaderOnly.Groups.Count | Should -Be 0
    }
}

Describe 'Update-AzureBillingExports' {
    BeforeEach {
        $script:Updates = [System.Collections.Generic.List[object]]::new()
        $script:Added = [System.Collections.Generic.List[object]]::new()
        $script:Removed = [System.Collections.Generic.List[object]]::new()
        $script:Blobs = [System.Collections.Generic.List[object]]::new()
        $script:Run = [pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'run'; fetchState = 'Requested'; sendState = 'None' }
        $script:Exports = @()
        Mock Get-ExtensionAPIKey { 'stored' }
        Mock Write-LogMessage {}
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'AzBillingRuns' { $script:Run }
                'AzBillingExports' { $script:Exports }
                'AzBillingRawCharges' { @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9 - old-rg' }) }
            }
        }
        Mock Update-AzDataTableEntity { $script:Updates.Add(@{ Table = $Context; Entity = $Entity }) }
        Mock Add-CIPPAzDataTableEntity { $script:Added.Add(@{ Table = $Context; Entity = $Entity }) }
        Mock Remove-AzDataTableEntity { $script:Removed.Add(@{ Table = $Context; Entity = $Entity }) }
        Mock New-CIPPAzStorageRequest {
            if ($Component -eq 'list') { return @([pscustomobject]@{ Name = 'azbilling' }) }
            $script:Blobs.Add(@{ Resource = $Resource; Length = $Body.Length })
        }
    }

    It 'requests a queued export for the whole month with every column' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; customerRef = 'XSP1'; status = 'Queued'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { $script:Posted = $Body; [pscustomobject]@{ StatusCode = 200; Json = [pscustomobject]@{ ref = 'ref-1' }; Text = '' } }

        $Result = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'

        $script:Posted.customer | Should -Be 'XSP1'
        $script:Posted.licenseRef | Should -Be 'XSP9'
        $script:Posted.dateStart | Should -Be '2026-11-01'
        $script:Posted.dateEnd | Should -Be '2026-11-30'
        $script:Posted.columns.Count | Should -Be 29
        $Final = $script:Updates | Where-Object { $_.Table -eq 'AzBillingExports' -and $_.Entity.status }
        $Final.Entity.status | Should -Be 'Requested'
        $Final.Entity.ref | Should -Be 'ref-1'
        $Result.Run.fetchState | Should -Be 'Requested'
    }

    It 'claims the export with its ETag before calling Arrow' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; customerRef = 'XSP1'; status = 'Queued'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { [pscustomobject]@{ StatusCode = 200; Json = [pscustomobject]@{ ref = 'ref-1' }; Text = '' } }
        $null = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        $script:Updates[0].Entity.ETag | Should -Be 'e1'
    }

    It 'leaves the export alone when another check has claimed it' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; customerRef = 'XSP1'; status = 'Queued'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'stale' })
        Mock Update-AzDataTableEntity { if ($Entity.ETag) { throw 'Precondition failed' } }
        Mock Invoke-ArrowRequest {}
        $null = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        Should -Invoke Invoke-ArrowRequest -Times 0
    }

    It 'does not check an export again before PollSeconds have passed' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; status = 'Requested'; ref = 'ref-1'; createdAt = [datetime]::UtcNow.ToString('o'); nextCheckAt = [datetime]::UtcNow.AddSeconds(30).ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest {}
        $null = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        Should -Invoke Invoke-ArrowRequest -Times 0
    }

    It 'keeps a queued export queued while Arrow says a similar export is running (423)' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; customerRef = 'XSP1'; status = 'Queued'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { [pscustomobject]@{ StatusCode = 423; Json = $null; Text = 'similar export running' } }
        $Result = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        ($script:Updates | Where-Object { $_.Entity.status }).Count | Should -Be 0
        $Result.Exports[0].status | Should -Be 'Queued'
    }

    It 'stays Requested while the file is not ready' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; status = 'Requested'; ref = 'ref-1'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { [pscustomobject]@{ StatusCode = 404; Json = $null; Text = 'not found' } }
        $Result = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        $Result.Exports[0].status | Should -Be 'Requested'
        $Result.Run.fetchState | Should -Be 'Requested'
    }

    It 'downloads a ready file to blob, replaces the license raw charges, and marks the month Ready' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; customerRef = 'XSP1'; customer = 'Customer A'; subscription = 'Sub A'; status = 'Requested'; ref = 'ref-1'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { [pscustomobject]@{ StatusCode = 200; Json = [pscustomobject]@{ status = 200; data = [pscustomobject]@{ signedUrl = 'https://files.example/x.xlsx?sig=1' } }; Text = '' } }
        $script:File = New-TestXlsx -Rows @(
            $script:Header,
            @($script:Nov30, 'XSP1', 'Customer A', 'rg-web', 'USD', 1, 1.12),
            @($script:Nov01, 'XSP1', 'Customer A', '', 'USD', 2, 2.24)
        )
        Mock Invoke-WebRequest { $script:DownloadHeaders = $Headers; [pscustomobject]@{ StatusCode = 200; RawContentStream = [System.IO.MemoryStream]::new($script:File) } }

        $Result = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'

        $script:DownloadHeaders | Should -BeNullOrEmpty
        $script:Blobs.Resource | Should -Be 'azbilling/2026-11/XSP9/ref-1-1.xlsx'
        $script:Removed[0].Entity.RowKey | Should -Be 'XSP9 - old-rg'
        $Rows = @($script:Added | Where-Object Table -EQ 'AzBillingRawCharges' | ForEach-Object { $_.Entity })
        $Rows.RowKey | Sort-Object | Should -Be @('XSP9 - NA', 'XSP9 - rg-web')
        ($Rows | Where-Object group -EQ 'N/A').totalCustomer | Should -Be 2.24
        ($Rows | Where-Object group -EQ 'rg-web').totalReseller | Should -Be 1
        $Result.Exports[0].status | Should -Be 'Parsed'
        $Result.Exports[0].lineCount | Should -Be 2
        $Result.Run.fetchState | Should -Be 'Ready'
        $Result.Run.sellTotal | Should -Be 3.36
        $Result.Run.usageMax | Should -Be '2026-11-30'
        $Result.Run.reachesMonthEnd | Should -BeTrue
    }

    It 'marks the export Failed when the download fails, and the month Failed when nothing is pending' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; status = 'Requested'; ref = 'ref-1'; createdAt = [datetime]::UtcNow.ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { [pscustomobject]@{ StatusCode = 200; Json = [pscustomobject]@{ data = [pscustomobject]@{ signedUrl = 'https://files.example/x.xlsx' } }; Text = '' } }
        Mock Invoke-WebRequest { [pscustomobject]@{ StatusCode = 403; RawContentStream = [System.IO.MemoryStream]::new() } }
        $Result = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        $Result.Exports[0].status | Should -Be 'Failed'
        $Result.Exports[0].error | Should -BeLike '*403*'
        $Result.Run.fetchState | Should -Be 'Failed'
    }

    It 'gives up on an export Arrow has not finished after 6 hours' {
        $script:Exports = @([pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'XSP9'; status = 'Requested'; ref = 'ref-1'; createdAt = [datetime]::UtcNow.AddHours(-7).ToString('o'); ETag = 'e1' })
        Mock Invoke-ArrowRequest { [pscustomobject]@{ StatusCode = 404; Json = $null; Text = '' } }
        $Result = Update-AzureBillingExports -Configuration $script:Config -Month '2026-11'
        $Result.Exports[0].status | Should -Be 'Failed'
    }

    It 'throws not-found when the month was never fetched' {
        $script:Run = $null
        { Update-AzureBillingExports -Configuration $script:Config -Month '2026-11' } | Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException])
    }
}

Describe 'Invoke-ExecAzureBillingFetch' {
    BeforeEach {
        Mock Write-LogMessage {}
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'Extensionsconfig' { [pscustomobject]@{ config = '{"AzureBilling":{"Enabled":true,"APIHost":"https://arrow.example"}}' } }
                'AzBillingRuns' { $script:Run }
            }
        }
        Mock Get-AzureBillingToken { @{} }
        Mock Update-AzureBillingExports {}
    }

    It 'refuses a malformed month' {
        $Response = Invoke-ExecAzureBillingFetch -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ billMonth = '2026-13' } })
        [int]$Response.StatusCode | Should -Be 400
    }

    It 'refuses a month that has not finished' {
        $Response = Invoke-ExecAzureBillingFetch -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ billMonth = [datetime]::UtcNow.ToString('yyyy-MM') } })
        [int]$Response.StatusCode | Should -Be 400
    }

    It 'refuses a month already sent to Autotask, even with force' {
        $script:Run = [pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'run'; fetchState = 'Ready'; sendState = 'Sent'; sentAt = '2026-12-05'; sentBy = 'someone' }
        $Response = Invoke-ExecAzureBillingFetch -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ billMonth = '2026-11'; force = $true } })
        [int]$Response.StatusCode | Should -Be 409
        Should -Invoke Get-AzureBillingToken -Times 0
    }

    It 'only checks a fetch already started unless force is set' {
        $script:Run = [pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'run'; fetchState = 'Requested'; sendState = 'None' }
        Mock Update-AzureBillingExports { [pscustomobject]@{ Run = $script:Run; Exports = @(); PollSeconds = 10 } }
        $Response = Invoke-ExecAzureBillingFetch -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ billMonth = '2026-11' } })
        [int]$Response.StatusCode | Should -Be 200
        Should -Invoke Get-AzureBillingToken -Times 0
        Should -Invoke Update-AzureBillingExports -Times 1
    }

    It 'answers with one summary line, not the run and its files' {
        $script:Run = [pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'run'; fetchState = 'Ready'; sendState = 'None'; sellTotal = 1234.564321; usageMax = [datetime]::new(2026, 11, 30, 0, 0, 0, [System.DateTimeKind]::Utc) }
        Mock Update-AzureBillingExports { [pscustomobject]@{ Run = $script:Run; Exports = @(1..9 | ForEach-Object { [pscustomobject]@{ status = 'Parsed'; error = '' } }); PollSeconds = 10 } }
        $Response = Invoke-ExecAzureBillingFetch -Request ([pscustomobject]@{ Params = @{}; Headers = @{}; Body = [pscustomobject]@{ billMonth = '2026-11' } })
        @($Response.Body.Keys) | Should -Be @('Results')
        @($Response.Body.Results).Count | Should -Be 1
        $Response.Body.Results[0].resultText | Should -Be 'Using the Azure usage already fetched for 2026-11. All 9 files are in: Arrow sell $1234.56, usage up to 2026-11-30.'
        $Response.Body.Results[0].state | Should -Be 'success'
    }
}

Describe 'Get-AzureBillingMappedCharges' {
    BeforeAll {
        function New-RawRow { param($License, $Customer, $Group, $Sell, $Buy = 1) [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = $License; customerRef = $Customer; customer = "Customer $Customer"; subscription = 'Sub'; group = $Group; totalCustomer = $Sell; totalReseller = $Buy } }
        $script:Settings = [pscustomobject]@{ BillingCodeId = 900; ChargeNameTemplate = 'Azure - {rg}' }
        $script:Links = @(
            [pscustomobject]@{ RowKey = 'CUST1'; companyId = 10; contractId = 100; markupPct = 0; billable = $true; enabled = $true }
            [pscustomobject]@{ RowKey = 'CUST2'; companyId = 20; contractId = 200; enabled = $false }
            [pscustomobject]@{ RowKey = 'CUST3'; companyId = 30; contractId = 300; sumGroup = $true; markupPct = 5 }
            [pscustomobject]@{ RowKey = 'CUST6'; companyId = 60; contractId = 600; markupPct = 10; markupMethod = 'recover' }
            [pscustomobject]@{ RowKey = 'CUST7'; companyId = 70; contractId = 700; markupPct = 100; markupMethod = 'recover' }
        )
        $script:Overrides = @(
            [pscustomobject]@{ PartitionKey = 'LIC1'; RowKey = '*'; contractId = 101 }
            [pscustomobject]@{ PartitionKey = 'LIC1'; RowKey = 'APP'; markupPct = 10 }
            [pscustomobject]@{ PartitionKey = 'LIC1'; RowKey = 'OLD'; exclude = $true }
        )
        function Get-Resolved { param($Rows, $Previous) @(Get-AzureBillingMappedCharges -RawRows $Rows -Customers $script:Links -Overrides $script:Overrides -Configuration $script:Settings -PreviousGroups $Previous) }
    }

    It 'applies the customer default, then the license override, then the exact override' {
        $R = Get-Resolved -Rows @((New-RawRow 'LIC1' 'CUST1' 'app' 12), (New-RawRow 'LIC1' 'CUST1' 'web' 5), (New-RawRow 'LIC9' 'CUST1' 'web' 5))
        $R[0].status | Should -Be 'Mapped'
        $R[0].contractId | Should -Be 101
        $R[0].mappedBy | Should -Be 'override'
        $R[0].markupSource | Should -Be 'override'
        $R[1].contractId | Should -Be 101
        $R[1].mappedBy | Should -Be 'subscription'
        $R[1].markupSource | Should -Be 'inherited'
        $R[2].contractId | Should -Be 100
        $R[2].mappedBy | Should -Be 'customer'
    }

    It 'prices 12.00 with a 10% markup at 13.20 (sell basis)' {
        $R = Get-Resolved -Rows @(New-RawRow 'LIC1' 'CUST1' 'APP' 12)
        $R[0].price | Should -Be 13.20d
        $R[0].markupPct | Should -Be 10
    }

    It 'prices 100.00 at 10% as 110.00 (add) or 111.11 (recover), and an override uses the customer formula' {
        $R = Get-Resolved -Rows @((New-RawRow 'LIC9' 'CUST1' 'a' 100), (New-RawRow 'LIC6' 'CUST6' 'a' 100), (New-RawRow 'LIC1' 'CUST1' 'APP' 100))
        $R[0].price | Should -Be 100.00d
        $R[0].markupMethod | Should -Be 'add'
        $R[1].price | Should -Be 111.11d
        $R[1].markupMethod | Should -Be 'recover'
        $R[2].price | Should -Be 110.00d
    }

    It 'leaves a recover markup of 100% unmapped' {
        $R = Get-Resolved -Rows @(New-RawRow 'LIC7' 'CUST7' 'a' 5)
        $R[0].status | Should -Be 'Unmapped'
        $R[0].reason | Should -Match 'below 100%'
    }

    It 'never sends Marketplace, excluded, disabled or unlinked usage' {
        $R = Get-Resolved -Rows @((New-RawRow 'LIC1' 'CUST1' 'Marketplace-ABC' 9), (New-RawRow 'LIC1' 'CUST1' 'old' 9), (New-RawRow 'LIC2' 'CUST2' 'x' 9), (New-RawRow 'LIC5' 'CUST5' 'x' 9))
        $R.status | Should -Be @('Informational', 'Excluded', 'Disabled', 'Unmapped')
        $R[3].reason | Should -Match 'not linked'
    }

    It 'reports a missing billing code as unmapped' {
        $R = @(Get-AzureBillingMappedCharges -RawRows @(New-RawRow 'LIC9' 'CUST1' 'web' 5) -Customers $script:Links -Configuration ([pscustomobject]@{}))
        $R[0].status | Should -Be 'Unmapped'
        $R[0].reason | Should -Match 'billing code'
    }

    It 'gives summed resource groups one charge key and name per customer and contract' {
        $R = Get-Resolved -Rows @((New-RawRow 'LIC3' 'CUST3' 'a' 10), (New-RawRow 'LIC4' 'CUST3' 'b' 20))
        $R[0].chargeKey | Should -Be $R[1].chargeKey
        $R[0].chargeName | Should -Be 'Azure - All resource groups'
        $R[1].price | Should -Be 21.00d
    }

    It 'names charges with the upper-case group key, NA for a blank group' {
        $R = Get-Resolved -Rows @((New-RawRow 'LIC9' 'CUST1' 'my-Rg' 1), (New-RawRow 'LIC9' 'CUST1' 'N/A' 1), (New-RawRow 'LIC9' 'CUST1' '' 1))
        $R.chargeName | Should -Be @('Azure - MY-RG', 'Azure - NA', 'Azure - NA')
    }

    It 'flags a resource group billed by default and not seen before as new' {
        $Previous = [System.Collections.Generic.HashSet[string]]::new([string[]]@('LIC9|OLDRG'))
        $R = Get-Resolved -Rows @((New-RawRow 'LIC9' 'CUST1' 'oldrg' 1), (New-RawRow 'LIC9' 'CUST1' 'newrg' 1), (New-RawRow 'LIC1' 'CUST1' 'app' 1)) -Previous $Previous
        $R.isNew | Should -Be @($false, $true, $false)
    }
}

Describe 'Invoke-ExecAzureBillingMigrateMappings' {
    BeforeAll {
        Mock Write-LogMessage {}
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'Extensionsconfig' { [pscustomobject]@{ config = '{"AzureBilling":{"Enabled":true}}' } }
                'AzBillingRuns' { [pscustomobject]@{ PartitionKey = '2030-01'; RowKey = 'run' } }
                'AzBillingExports' {
                    [pscustomobject]@{ PartitionKey = '2030-01'; RowKey = 'LIC1'; customerRef = 'CUST1'; customer = 'Customer One' }
                    [pscustomobject]@{ PartitionKey = '2030-01'; RowKey = 'LIC2'; customerRef = 'CUST2'; customer = 'Customer Two' }
                    [pscustomobject]@{ PartitionKey = '2030-01'; RowKey = 'LIC3'; customerRef = 'CUST3'; customer = 'Customer Three' }
                }
                'AzBillingRawCharges' {
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC1'; customerRef = 'CUST1'; group = 'web'; totalCustomer = 10.004; totalReseller = 9 }
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC1'; customerRef = 'CUST1'; group = 'off'; totalCustomer = 3; totalReseller = 2 }
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC1'; customerRef = 'CUST1'; group = 'brandnew'; totalCustomer = 1; totalReseller = 1 }
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC2'; customerRef = 'CUST2'; group = 'a'; totalCustomer = 4; totalReseller = 3 }
                }
                'AzureBillingMapping' {
                    foreach ($Rg in 'WEB', 'API', 'NA') { [pscustomobject]@{ PartitionKey = 'LIC1'; paxResourceGroupName = $Rg; atCustId = 10; contractId = 100; billableToAccount = $true; markup = ''; isEnabled = ''; allocationCodeId = 900; chargeName = 'Azure'; appendGroup = $true } }
                    [pscustomobject]@{ PartitionKey = 'LIC1'; paxResourceGroupName = 'OFF'; atCustId = 10; contractId = 100; billableToAccount = $true; markup = ''; isEnabled = $false; allocationCodeId = 900; chargeName = 'Azure'; appendGroup = $true }
                    [pscustomobject]@{ PartitionKey = 'LIC2'; paxResourceGroupName = 'A'; atCustId = 20; contractId = 200; billableToAccount = $false; markup = '0.1'; isEnabled = ''; allocationCodeId = 900; chargeName = 'Azure'; appendGroup = $true }
                    [pscustomobject]@{ PartitionKey = 'LIC2'; paxResourceGroupName = 'B'; atCustId = 21; contractId = 210; billableToAccount = $true; markup = ''; isEnabled = ''; allocationCodeId = 900; chargeName = 'Azure'; appendGroup = $true }
                    [pscustomobject]@{ PartitionKey = 'LIC3'; paxResourceGroupName = 'C'; atCustId = 30; contractId = 300; billableToAccount = $true; markup = ''; isEnabled = ''; allocationCodeId = 900; chargeName = 'Azure'; appendGroup = $true }
                    [pscustomobject]@{ PartitionKey = 'RETIRED'; paxResourceGroupName = 'X'; atCustId = 40; contractId = 400; billableToAccount = $true; markup = ''; isEnabled = ''; allocationCodeId = 900; chargeName = 'Azure'; appendGroup = $true }
                }
            }
        }
        function Invoke-Migrate { param($Body) Invoke-ExecAzureBillingMigrateMappings -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecAzureBillingMigrateMappings' }; Headers = @{}; Body = [pscustomobject]$Body }) }
        function Get-AutotaskCompanies { @([pscustomobject]@{ id = 10; companyName = 'Ten Co' }, [pscustomobject]@{ id = 20; companyName = 'Twenty Co' }) }
        function Get-AutotaskCompanyContracts { param($CompanyId) [pscustomobject]@{ id = [long]$CompanyId * 10; contractName = "Contract of $CompanyId" } }
    }

    BeforeEach {
        $script:Added = [System.Collections.Generic.List[object]]::new()
        Mock Add-CIPPAzDataTableEntity { $script:Added.Add(@{ Table = $Context; Entity = $Entity }) }
    }

    It 'previews links and overrides without saving' {
        $R = Invoke-Migrate @{ skipCustomerRefs = @('CUST3') }
        $R.StatusCode | Should -Be 200
        $script:Added.Count | Should -Be 0
        $R.Body.Counts.activeLicenseRows | Should -Be 7
        $R.Body.Counts.inactiveLicenseRows | Should -Be 1
        $R.Body.Settings.ChargeNameTemplate | Should -Be 'Azure - {rg}'
        $Links = @($R.Body.Links)
        $Links.RowKey | Should -Be @('CUST1', 'CUST2')
        $Links[0].contractId | Should -Be 100
        $Links[1].ContainsKey('contractId') | Should -BeFalse
        ($R.Body.Customers | Where-Object customerRef -EQ 'CUST3').action | Should -Be 'Skipped'
    }

    It 'turns a disabled old row into an exclude override and a split customer into full overrides' {
        $R = Invoke-Migrate @{}
        $Overrides = @($R.Body.Overrides)
        ($Overrides | Where-Object { $_.RowKey -eq 'OFF' }).exclude | Should -BeTrue
        $A = $Overrides | Where-Object { $_.PartitionKey -eq 'LIC2' -and $_.RowKey -eq 'A' }
        $A.contractId | Should -Be 200
        $A.billable | Should -BeFalse
        $A.markupPct | Should -Be 10
        ($R.Body.Customers | Where-Object customerRef -EQ 'CUST1').redundant | Should -Be 3
    }

    It 'matches the old charges except a resource group the old mappings never billed' {
        $R = Invoke-Migrate @{}
        $Different = @($R.Body.Comparison | Where-Object { -not $_.same })
        $Different.group | Should -Be @('brandnew')
        $Web = $R.Body.Comparison | Where-Object group -EQ 'web'
        $Web.newPrice | Should -Be 10.00d
        $Web.newName | Should -Be 'Azure - WEB'
        ($R.Body.Comparison | Where-Object group -EQ 'a').newPrice | Should -Be 4.40d
    }

    It 'saves links and overrides when dryRun is false' {
        $R = Invoke-Migrate @{ dryRun = $false }
        $R.Body.Saved | Should -BeTrue
        ($script:Added | Where-Object Table -EQ 'AzBillingCustomers').Entity.Count | Should -Be 3
        ($script:Added | Where-Object Table -EQ 'AzBillingOverrides').Entity.Count | Should -Be 3
        $Link = ($script:Added | Where-Object Table -EQ 'AzBillingCustomers').Entity | Where-Object { $_.RowKey -eq 'CUST1' }
        $Link.companyName | Should -Be 'Ten Co'
        $Link.contractName | Should -Be 'Contract of 10'
        $Split = ($script:Added | Where-Object Table -EQ 'AzBillingOverrides').Entity | Where-Object { $_.PartitionKey -eq 'LIC2' -and $_.RowKey -eq 'A' }
        $Split.companyName | Should -Be 'Twenty Co'
    }

    It 'still saves the ids when the Autotask names cannot be read' {
        Mock Get-AutotaskCompanies { throw 'Autotask is down' }
        $R = Invoke-Migrate @{ dryRun = $false }
        $R.Body.Saved | Should -BeTrue
        $Link = ($script:Added | Where-Object Table -EQ 'AzBillingCustomers').Entity | Where-Object { $_.RowKey -eq 'CUST1' }
        $Link.contractId | Should -Be 100
        $Link.ContainsKey('companyName') | Should -BeFalse
    }
}

Describe 'Invoke-ListAzureBillingCustomers' {
    BeforeAll {
        Mock Write-LogMessage {}
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'Extensionsconfig' { [pscustomobject]@{ config = '{"AzureBilling":{"Enabled":true,"BillingCodeId":900}}' } }
                'AzBillingCustomers' { [pscustomobject]@{ PartitionKey = 'customer'; RowKey = 'CUST1'; customer = 'One'; companyId = 10; contractId = 100; markupPct = 0; billable = $true; enabled = $true } }
                'AzBillingOverrides' { [pscustomobject]@{ PartitionKey = 'LIC1'; RowKey = 'WEB'; group = 'web'; customerRef = 'CUST1'; markupPct = 5 } }
                'AzBillingRuns' { [pscustomobject]@{ PartitionKey = '2030-01'; RowKey = 'run' } }
                'AzBillingExports' { [pscustomobject]@{ PartitionKey = '2030-01'; RowKey = 'LIC1'; customerRef = 'CUST1'; customer = 'One' } }
                'AzBillingRawCharges' { [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC1'; customerRef = 'CUST1'; customer = 'One'; group = 'web'; totalCustomer = 10; totalReseller = 9 } }
            }
        }
    }

    It 'returns one resource group and one override as lists, not single objects' {
        $R = Invoke-ListAzureBillingCustomers -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListAzureBillingCustomers' }; Headers = @{}; Query = @{} })
        $R.StatusCode | Should -Be 200
        $Json = ConvertTo-Json -InputObject $R.Body -Depth 10 -Compress
        $Json | Should -Match '"groups":\[\{'
        $Json | Should -Match '"overrides":\[\{'
        $R.Body[0].overrideCount | Should -Be 1
    }
}

Describe 'Azure Billing override endpoints' {
    BeforeAll {
        Mock Write-LogMessage {}
        function Get-AutotaskCompanyContracts { param($CompanyId) [pscustomobject]@{ id = 500; contractName = 'Hosting' } }
        function Get-AutotaskCompanies { param($queryObj) if ($queryObj.filter[0].value -eq 1) { [pscustomobject]@{ id = 1; companyName = 'Company One' } } }
        function Invoke-Endpoint { param($Name, $Body) & $Name -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = $Name }; Headers = @{}; Body = [pscustomobject]$Body }) }
    }

    BeforeEach {
        $script:Added = [System.Collections.Generic.List[object]]::new()
        Mock Add-CIPPAzDataTableEntity { $script:Added.Add($Entity) }
        Mock Get-CIPPAzDataTableEntity -ParameterFilter { $Context -eq 'AzBillingExports' } {
            [pscustomobject]@{ PartitionKey = '2026-10'; RowKey = 'LIC1'; customerRef = 'OLD1'; customer = 'Old' }
            [pscustomobject]@{ PartitionKey = '2026-11'; RowKey = 'LIC1'; customerRef = 'CUST1'; customer = 'One' }
        }
    }

    It 'refuses a license that belongs to another customer, or that was never fetched' {
        $R = Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'LIC1'; group = '*'; customerRef = 'OLD1'; exclude = $true }
        $R.StatusCode | Should -Be 400
        $R.Body.Results | Should -BeLike '*belongs to Arrow customer CUST1 (One)*'
        Mock Get-CIPPAzDataTableEntity -ParameterFilter { $Context -eq 'AzBillingExports' } {}
        $R = Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'LIC9'; group = '*'; customerRef = 'CUST1'; exclude = $true }
        $R.StatusCode | Should -Be 400
        $R.Body.Results | Should -BeLike '*not in any Arrow fetch*'
        $script:Added.Count | Should -Be 0
    }

    It 'stores only the fields given, under the upper-case group key' {
        $R = Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'lic1'; group = 'My-Rg'; customerRef = 'CUST1'; markupPct = 7.5 }
        $R.StatusCode | Should -Be 200
        $script:Added[0].PartitionKey | Should -Be 'LIC1'
        $script:Added[0].RowKey | Should -Be 'MY-RG'
        $script:Added[0].markupPct | Should -Be 7.5
        $script:Added[0].ContainsKey('contractId') | Should -BeFalse
        $script:Added[0].ContainsKey('billable') | Should -BeFalse
    }

    It 'refuses an override that changes nothing, a bad markup and a contract of another company' {
        (Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'LIC1'; group = '*'; customerRef = 'CUST1' }).StatusCode | Should -Be 400
        (Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'LIC1'; group = '*'; customerRef = 'CUST1'; markupPct = 'ten' }).StatusCode | Should -Be 400
        (Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'LIC1'; group = '*'; customerRef = 'CUST1'; companyId = 1; contractId = 999 }).StatusCode | Should -Be 400
        (Invoke-Endpoint 'Invoke-ExecSetAzureBillingCustomer' @{ customerRef = 'CUST1'; companyId = 1; contractId = 999 }).StatusCode | Should -Be 400
        (Invoke-Endpoint 'Invoke-ExecSetAzureBillingCustomer' @{ customerRef = 'CUST1'; companyId = 1; contractId = 500; markupMethod = 'divide' }).StatusCode | Should -Be 400
        (Invoke-Endpoint 'Invoke-ExecSetAzureBillingCustomer' @{ customerRef = 'CUST1'; companyId = 1; contractId = 500; markupPct = 100; markupMethod = 'recover' }).StatusCode | Should -Be 400
        $script:Added.Count | Should -Be 0
    }

    It 'saves a customer link with a contract of its company' {
        $R = Invoke-Endpoint 'Invoke-ExecSetAzureBillingCustomer' @{ customerRef = 'CUST1'; companyId = 1; contractId = 500; markupPct = 0 }
        $R.StatusCode | Should -Be 200
        $script:Added[0].contractId | Should -Be 500
        $script:Added[0].markupMethod | Should -Be 'add'
        $script:Added[0].companyName | Should -Be 'Company One'
        $script:Added[0].contractName | Should -Be 'Hosting'
        $script:Added[0].enabled | Should -BeTrue
        $script:Added[0].sumGroup | Should -BeFalse
    }

    It 'stores the Autotask names, not names sent in the request, and refuses an unknown company' {
        $R = Invoke-Endpoint 'Invoke-ExecSetAzureBillingOverride' @{ licenseRef = 'LIC1'; group = 'Web'; customerRef = 'CUST1'; companyId = 1; companyName = '1'; contractId = 500; contractName = '500' }
        $R.StatusCode | Should -Be 200
        $script:Added[0].companyName | Should -Be 'Company One'
        $script:Added[0].contractName | Should -Be 'Hosting'
        $R = Invoke-Endpoint 'Invoke-ExecSetAzureBillingCustomer' @{ customerRef = 'CUST1'; companyId = 2; contractId = 500 }
        $R.StatusCode | Should -Be 400
        $R.Body.Results | Should -BeLike '*Autotask company 2 was not found*'
    }

    It 'returns 404 when removing an override that does not exist' {
        Mock Get-CIPPAzDataTableEntity {}
        (Invoke-Endpoint 'Invoke-ExecRemoveAzureBillingOverride' @{ licenseRef = 'LIC1'; group = 'x' }).StatusCode | Should -Be 404
    }
}

Describe 'Get-AzureBillingSentCharges' {
    It 'reads a month NG never sent from the old record, splitting customer and group from the row key' {
        Mock Get-CIPPAzDataTableEntity {
            if ($Context -eq 'AzureBillingChargesSent') {
                [pscustomobject]@{ PartitionKey = '2030-01-28'; RowKey = 'CUST1 - WEB - EU'; Customer = 'Customer One'; ContractId = 100; cost = 9; price = '10.08' }
            }
        }
        $R = @(Get-AzureBillingSentCharges -Month '2030-01')
        $R.Count | Should -Be 1
        $R[0].month | Should -Be '2030-01'
        $R[0].source | Should -Be 'Legacy'
        $R[0].customerRef | Should -Be 'CUST1'
        $R[0].group | Should -Be 'WEB - EU'
        $R[0].price | Should -Be 10.08d
        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Context -eq 'AzureBillingChargesSent' -and $Filter -eq "PartitionKey eq '2030-01-28'" } -Times 1 -Exactly
    }

    It 'prefers NG rows for a month NG sent, and leaves test runs out of the full list' {
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'AzBillingRunCharges' { [pscustomobject]@{ PartitionKey = '2030-02'; RowKey = 'LIC1|WEB'; customerRef = 'CUST1'; cost = 1; price = 2; status = 'Sent' } }
                'AzureBillingChargesSent' {
                    [pscustomobject]@{ PartitionKey = '2030-01-28'; RowKey = 'CUST1 - WEB'; cost = 1; price = 1 }
                    [pscustomobject]@{ PartitionKey = '2030-02-28'; RowKey = 'CUST1 - WEB'; cost = 1; price = 1 }
                }
            }
        }
        $R = @(Get-AzureBillingSentCharges)
        $R.month | Should -Be @('2030-02', '2030-01')
        $R.source | Should -Be @('NG', 'Legacy')
        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Context -eq 'AzBillingRunCharges' -and $Filter -eq "PartitionKey lt 'A'" } -Times 1 -Exactly
    }
}

Describe 'Invoke-ListAzureBillingSentCharges' {
    BeforeAll {
        Mock Write-LogMessage {}
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'AzBillingCustomers' { [pscustomobject]@{ RowKey = 'CUST1'; companyId = 10; companyName = 'One Inc'; contractId = 100; contractName = 'Hosting' } }
                'AzBillingOverrides' { [pscustomobject]@{ PartitionKey = 'LIC1'; RowKey = 'WEB'; companyId = 10; contractId = 101; contractName = 'Projects' } }
                'AzBillingRunCharges' {
                    [pscustomobject]@{ PartitionKey = '2030-02'; RowKey = 'LIC1|WEB'; customerRef = 'CUST1'; customer = 'One'; group = 'WEB'; companyId = '10'; contractId = '101'; cost = 1; price = 2; status = 'Sent'; autotaskChargeId = '5114'; markupMethod = 'add' }
                    [pscustomobject]@{ PartitionKey = '2030-02'; RowKey = 'CUST1|100|SUM'; customerRef = 'CUST1'; customer = 'One'; group = ''; companyId = '10'; contractId = '100'; cost = 1; price = 2; status = 'Failed'; error = 'Contract inactive' }
                }
                'AzureBillingChargesSent' { [pscustomobject]@{ PartitionKey = '2030-01-28'; RowKey = 'CUST1 - WEB'; Customer = 'One'; ContractId = 100; cost = 1; price = 1 } }
            }
        }
        function Invoke-Sent { param($Query) Invoke-ListAzureBillingSentCharges -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ListAzureBillingSentCharges' }; Headers = @{}; Query = $Query }) }
    }

    It 'lists every month newest first, with names from the links and the old record company from its contract' {
        $R = Invoke-Sent @{}
        $R.StatusCode | Should -Be 200
        $R.Body.month | Should -Be @('2030-02', '2030-02', '2030-01')
        $R.Body[0].group | Should -Be 'All resource groups'
        $R.Body[0].status | Should -Be 'Failed'
        $R.Body[0].error | Should -Be 'Contract inactive'
        $R.Body[1].contractName | Should -Be 'Projects'
        $R.Body[1].autotaskChargeId | Should -Be '5114'
        $R.Body[2].source | Should -Be 'Legacy'
        $R.Body[2].companyName | Should -Be 'One Inc'
        $R.Body[2].contractName | Should -Be 'Hosting'
    }

    It 'reads one month, and refuses a bad month' {
        (Invoke-Sent @{ month = '2030-01' }).StatusCode | Should -Be 200
        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Context -eq 'AzBillingRunCharges' -and $Filter -eq "PartitionKey eq '2030-01'" } -Times 1 -Exactly
        (Invoke-Sent @{ month = 'Jan' }).StatusCode | Should -Be 400
    }
}

Describe 'Invoke-ExecGetAzureBillingCharges' {
    BeforeAll {
        Mock Write-LogMessage {}
        function Invoke-Review { param($Body) Invoke-ExecGetAzureBillingCharges -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecGetAzureBillingCharges' }; Headers = @{}; Body = [pscustomobject]$Body }) }
        $script:ReviewRun = [pscustomobject]@{ PartitionKey = '2030-02'; RowKey = 'run'; fetchState = 'Ready'; sendState = 'None' }
    }

    BeforeEach {
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'AzBillingRuns' { $script:ReviewRun }
                'Extensionsconfig' { [pscustomobject]@{ config = '{"AzureBilling":{"BillingCodeId":900}}' } }
                'AzBillingCustomers' {
                    [pscustomobject]@{ RowKey = 'CUST1'; customer = 'Customer One'; companyId = 10; contractId = 100 }
                    [pscustomobject]@{ RowKey = 'CUST3'; customer = 'Customer Three'; companyId = 30; contractId = 300; sumGroup = $true }
                }
                'AzBillingRawCharges' {
                    if ($Filter -eq "PartitionKey eq '2030-02'") {
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC1'; customerRef = 'CUST1'; customer = 'Customer One'; group = 'web'; totalCustomer = 12; totalReseller = 10 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC1'; customerRef = 'CUST1'; customer = 'Customer One'; group = 'new'; totalCustomer = 3; totalReseller = 2 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC3'; customerRef = 'CUST3'; customer = 'Customer Three'; group = 'a'; totalCustomer = 5; totalReseller = 4 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC3'; customerRef = 'CUST3'; customer = 'Customer Three'; group = 'b'; totalCustomer = 6; totalReseller = 5 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC9'; customerRef = 'CUST9'; customer = 'Customer Nine'; group = 'x'; totalCustomer = 7; totalReseller = 6 }
                    }
                }
                'AzureBillingRawCharges' {
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC1'; group = 'WEB' }
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC3'; group = 'A' }
                    [pscustomobject]@{ PartitionKey = '2030-01'; licenseRef = 'LIC3'; group = 'B' }
                }
                'AzureBillingChargesSent' {
                    if ($Filter -eq "PartitionKey eq '2030-01-28'") {
                        [pscustomobject]@{ PartitionKey = '2030-01-28'; RowKey = 'CUST1 - WEB'; Customer = 'Customer One'; cost = 8; price = 10 }
                        [pscustomobject]@{ PartitionKey = '2030-01-28'; RowKey = 'CUST2 - OLD'; Customer = 'Customer Two'; cost = 3; price = 4 }
                    }
                }
            }
        }
    }

    It 'refuses a malformed month, a month never fetched and a fetch that has not finished' {
        (Invoke-Review @{ billMonth = '2030-13' }).StatusCode | Should -Be 400
        $script:ReviewRun.fetchState = 'Requested'
        (Invoke-Review @{ billMonth = '2030-02' }).StatusCode | Should -Be 400
        $script:ReviewRun.fetchState = 'Ready'
        Mock Get-CIPPAzDataTableEntity {}
        (Invoke-Review @{ billMonth = '2030-02' }).StatusCode | Should -Be 404
    }

    It 'builds one send charge per charge key and totals each status' {
        $R = Invoke-Review @{ billMonth = '2030-02' }
        $R.StatusCode | Should -Be 200
        $Send = @($R.Body.sendCharges)
        $Send.chargeKey | Should -Be @('LIC1|WEB', 'LIC1|NEW', 'CUST3|300|SUM')
        $Send[2].price | Should -Be 11.00d
        $Send[2].groups | Should -Be @('LIC3|A', 'LIC3|B')
        $R.Body.totals.price | Should -Be 26.00d
        $R.Body.totals.unmappedSell | Should -Be 7d
        $R.Body.totals.statusCounts.Mapped | Should -Be 4
        $R.Body.totals.statusCounts.Unmapped | Should -Be 1
        $R.Body.testMode.enabled | Should -BeFalse
    }

    It 'flags groups not in the previous month, read from the old record when NG has none' {
        $R = Invoke-Review @{ billMonth = '2030-02' }
        ($R.Body.sendCharges | Where-Object chargeKey -EQ 'LIC1|NEW').isNew | Should -BeTrue
        ($R.Body.sendCharges | Where-Object chargeKey -EQ 'LIC1|WEB').isNew | Should -BeFalse
        Should -Invoke Get-CIPPAzDataTableEntity -ParameterFilter { $Context -eq 'AzureBillingRawCharges' -and $Filter -eq "PartitionKey eq '2030-01'" } -Times 1 -Exactly
    }

    It 'compares each customer with the charges sent last month, largest change first' {
        $R = Invoke-Review @{ billMonth = '2030-02' }
        $R.Body.previousSource | Should -Be 'Legacy'
        $C = @($R.Body.comparison)
        $C.customerRef | Should -Be @('CUST3', 'CUST1', 'CUST2')
        $C[0].lastMonth | Should -BeNullOrEmpty
        $C[0].changePct | Should -BeNullOrEmpty
        $C[1].lastMonth | Should -Be 10d
        $C[1].thisMonth | Should -Be 15d
        $C[1].changePct | Should -Be 50.0d
        $C[2].thisMonth | Should -Be 0d
        $C[2].change | Should -Be (-4d)
    }

    It 'reports a month the old tool already sent' {
        $R = Invoke-Review @{ billMonth = '2030-01' }
        $R.StatusCode | Should -Be 200
        $R.Body.run.sentSource | Should -Be 'Legacy'
        $R.Body.run.sentTotal | Should -Be 14d
    }
}

Describe 'Invoke-ExecAzureBillingSend' {
    BeforeAll {
        Mock Write-LogMessage {}
        function Invoke-Send { param($Body) Invoke-ExecAzureBillingSend -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecAzureBillingSend' }; Headers = @{ 'x-ms-client-principal-name' = 'tech@example.test' }; Body = [pscustomobject]$Body }) }
    }

    BeforeEach {
        [System.Environment]::SetEnvironmentVariable('WEBSITE_INSTANCE_ID', 'instance1')
        $script:ConfigJson = '{"AzureBilling":{"Enabled":true,"BillingCodeId":900}}'
        $script:Runs = @{ '2030-02' = @{ PartitionKey = '2030-02'; RowKey = 'run'; fetchState = 'Ready'; sendState = 'None'; reachesMonthEnd = $true; totalsStable = $true; usageMax = '2030-02-28'; ETag = 'e1' } }
        $script:ChargeRows = [ordered]@{}
        $script:Legacy = @()
        $script:EtagConflict = $false
        $script:FailContract = $null
        $script:Found = @()
        $script:Posted = [System.Collections.Generic.List[object]]::new()
        $script:NextId = 5000

        Mock Get-AutotaskToken {}
        Mock Get-AutotaskAPIResource { $script:Found }
        Mock New-AutotaskAPIResource {
            if ("$ParentId" -eq "$script:FailContract") { throw 'Autotask refused the charge.' }
            $script:Posted.Add(@{ ParentId = $ParentId; Body = $Body })
            $script:NextId++
            [pscustomobject]@{ itemId = $script:NextId }
        }
        Mock Get-CIPPAzDataTableEntity {
            $Pk = if ($Filter -match "PartitionKey eq '([^']+)'") { $Matches[1] }
            switch ($Context) {
                'Extensionsconfig' { [pscustomobject]@{ config = $script:ConfigJson } }
                'AzBillingRuns' { if ($script:Runs[$Pk]) { [pscustomobject]$script:Runs[$Pk] } }
                'AzBillingRunCharges' { foreach ($Row in $script:ChargeRows.Values) { if ($Row.PartitionKey -eq $Pk) { [pscustomobject]$Row } } }
                'AzBillingCustomers' {
                    [pscustomobject]@{ RowKey = 'CUST1'; customer = 'Customer One'; companyId = 10; contractId = 100 }
                    [pscustomobject]@{ RowKey = 'CUST3'; customer = 'Customer Three'; companyId = 30; contractId = 300; sumGroup = $true }
                }
                'AzBillingRawCharges' {
                    if ($Pk -eq '2030-02') {
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC1'; customerRef = 'CUST1'; customer = 'Customer One'; group = 'web'; totalCustomer = 12; totalReseller = 10 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC1'; customerRef = 'CUST1'; customer = 'Customer One'; group = 'new'; totalCustomer = 3; totalReseller = 2 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC3'; customerRef = 'CUST3'; customer = 'Customer Three'; group = 'a'; totalCustomer = 5; totalReseller = 4 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC3'; customerRef = 'CUST3'; customer = 'Customer Three'; group = 'b'; totalCustomer = 6; totalReseller = 5 }
                        [pscustomobject]@{ PartitionKey = '2030-02'; licenseRef = 'LIC9'; customerRef = 'CUST9'; customer = 'Customer Nine'; group = 'x'; totalCustomer = 7; totalReseller = 6 }
                    }
                }
                'AzureBillingChargesSent' { $script:Legacy }
            }
        }
        Mock Add-CIPPAzDataTableEntity {
            foreach ($Item in @($Entity)) {
                if ($Context -eq 'AzBillingRunCharges') { $script:ChargeRows["$($Item.PartitionKey)|$($Item.RowKey)"] = @{} + $Item }
                if ($Context -eq 'AzBillingRuns') { $script:Runs[$Item.PartitionKey] = @{ ETag = 'new' } + $Item }
            }
        }
        Mock Update-AzDataTableEntity {
            if ($Entity.ETag -and $script:EtagConflict) { throw 'Precondition failed' }
            $Target = if ($Context -eq 'AzBillingRuns') { $script:Runs[$Entity.PartitionKey] } else { $script:ChargeRows["$($Entity.PartitionKey)|$($Entity.RowKey)"] }
            foreach ($Key in $Entity.Keys) { if ($Key -ne 'ETag') { $Target[$Key] = $Entity[$Key] } }
        }
        Mock Remove-AzDataTableEntity {
            foreach ($Item in @($Entity)) {
                if ($Context -eq 'AzBillingRunCharges') { $script:ChargeRows.Remove("$($Item.PartitionKey)|$($Item.RowKey)") }
                if ($Context -eq 'AzBillingRuns') { $script:Runs.Remove($Item.PartitionKey) }
            }
        }
    }

    AfterEach {
        [System.Environment]::SetEnvironmentVariable('WEBSITE_INSTANCE_ID', $null)
    }

    It 'sends one Autotask charge per charge key and marks the month Sent' {
        $R = Invoke-Send @{ billMonth = '2030-02' }
        $R.StatusCode | Should -Be 200
        $R.Body.sendState | Should -Be 'Sent'
        $R.Body.sentTotal | Should -Be 26d
        $script:Posted.Count | Should -Be 3
        $Web = ($script:Posted | Where-Object { $_.Body.name -eq 'Azure - WEB' }).Body
        $Web.contractID | Should -Be 100
        $Web.billingCodeID | Should -Be 900
        $Web.unitCost | Should -Be 10d
        $Web.unitPrice | Should -Be 12d
        $Web.datePurchased | Should -Be '2030-02-28T00:00:00'
        $Web.chargeType | Should -Be 1
        $Web.status | Should -Be 6
        ($script:Posted | Where-Object { $_.ParentId -eq '300' }).Body.unitPrice | Should -Be 11d
        $script:Runs['2030-02'].sendState | Should -Be 'Sent'
        $script:Runs['2030-02'].sentBy | Should -Be 'tech@example.test'
        @($script:ChargeRows.Values | Where-Object { $_.status -eq 'Sent' -and $_.autotaskChargeId }).Count | Should -Be 3
    }

    It 'refuses a month already sent, and a send already running' {
        $null = Invoke-Send @{ billMonth = '2030-02' }
        $script:Posted.Clear()
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 409
        $script:Runs['2030-02'].sendState = 'Sending'
        $script:Runs['2030-02'].sendStartedAt = [datetime]::UtcNow.ToString('o')
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 409
        $script:Posted.Count | Should -Be 0
    }

    It 'refuses a month the old billing tool already sent' {
        $script:Legacy = @([pscustomobject]@{ PartitionKey = '2030-02-28'; RowKey = 'CUST1 - WEB'; Customer = 'Customer One'; cost = 10; price = 12 })
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 409
        Should -Invoke New-AutotaskAPIResource -Times 0 -Exactly
    }

    It 'refuses a month whose usage may not be final' {
        $script:Runs['2030-02'].totalsStable = $null
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 400
        Should -Invoke New-AutotaskAPIResource -Times 0 -Exactly
    }

    It 'only sends in test mode when not hosted in Azure' {
        [System.Environment]::SetEnvironmentVariable('WEBSITE_INSTANCE_ID', $null)
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 400
        Should -Invoke New-AutotaskAPIResource -Times 0 -Exactly
        $script:Runs['2030-02'].sendState | Should -Be 'None'
    }

    It 'redirects every charge to the test contract and leaves the real month unsent' {
        [System.Environment]::SetEnvironmentVariable('WEBSITE_INSTANCE_ID', $null)
        $script:ConfigJson = '{"AzureBilling":{"Enabled":true,"BillingCodeId":900,"TestContractId":777}}'
        $script:Runs['2030-02'].totalsStable = $null
        $R = Invoke-Send @{ billMonth = '2030-02' }
        $R.StatusCode | Should -Be 200
        $R.Body.testMode | Should -BeTrue
        $script:Posted.ParentId | Sort-Object -Unique | Should -Be '777'
        $script:Posted.Body.contractID | Sort-Object -Unique | Should -Be 777
        $script:Posted.Body.name | Should -Be @('[TEST] Azure - WEB', '[TEST] Azure - NEW', '[TEST] Azure - All resource groups')
        $script:Runs['2030-02'].sendState | Should -Be 'None'
        $script:Runs['TEST-2030-02'].sendState | Should -Be 'Sent'
        $script:Runs['TEST-2030-02'].testContractId | Should -Be '777'
        @($script:ChargeRows.Keys | Where-Object { $_ -notlike 'TEST-2030-02|*' }).Count | Should -Be 0
        ($script:ChargeRows['TEST-2030-02|LIC1|WEB']).mappedContractId | Should -Be '100'
    }

    It 'refuses a test send of a month already billed, by the old tool or by CIPP' {
        [System.Environment]::SetEnvironmentVariable('WEBSITE_INSTANCE_ID', $null)
        $script:ConfigJson = '{"AzureBilling":{"Enabled":true,"BillingCodeId":900,"TestContractId":777}}'
        $script:Legacy = @([pscustomobject]@{ PartitionKey = '2030-02-28'; RowKey = 'CUST1 - WEB'; Customer = 'Customer One'; cost = 10; price = 12 })
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 409
        $script:Legacy = @()
        foreach ($State in 'Sent', 'Sending', 'Partial') {
            $script:Runs['2030-02'].sendState = $State
            (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 409
        }
        Should -Invoke New-AutotaskAPIResource -Times 0 -Exactly
        $script:Runs.ContainsKey('TEST-2030-02') | Should -BeFalse
    }

    It 'marks the month Partial when a charge fails, then retries only that charge' {
        $script:FailContract = 300
        $R = Invoke-Send @{ billMonth = '2030-02' }
        $R.StatusCode | Should -Be 207
        $R.Body.sendState | Should -Be 'Partial'
        $script:ChargeRows['2030-02|CUST3|300|SUM'].status | Should -Be 'Failed'
        $script:Posted.Count | Should -Be 2

        $script:FailContract = $null
        $script:Posted.Clear()
        $R = Invoke-Send @{ billMonth = '2030-02' }
        $R.StatusCode | Should -Be 200
        $R.Body.sendState | Should -Be 'Sent'
        $R.Body.sentTotal | Should -Be 26d
        $script:Posted.Count | Should -Be 1
        $script:Posted[0].ParentId | Should -Be '300'
        Should -Invoke Get-AutotaskAPIResource -Times 1 -Exactly
    }

    It 'does not create a charge again when Autotask already has it' {
        $script:Runs['2030-02'].sendState = 'Partial'
        $script:ChargeRows['2030-02|LIC1|WEB'] = @{ PartitionKey = '2030-02'; RowKey = 'LIC1|WEB'; status = 'Pending'; contractId = '100'; billingCodeId = '900'; billable = $true; chargeName = 'Azure - WEB'; cost = 10.0; price = 12.0; datePurchased = '2030-02-28T00:00:00' }
        # Invoke-RestMethod turns Autotask's ISO dates into local DateTime values.
        $script:Found = @([pscustomobject]@{ id = 4242; name = 'Azure - WEB'; datePurchased = [datetime]::new(2030, 2, 28, 0, 0, 0, [System.DateTimeKind]::Utc).ToLocalTime() })
        $R = Invoke-Send @{ billMonth = '2030-02' }
        $R.Body.sendState | Should -Be 'Sent'
        Should -Invoke New-AutotaskAPIResource -Times 0 -Exactly
        $script:ChargeRows['2030-02|LIC1|WEB'].autotaskChargeId | Should -Be '4242'
    }

    It 'refuses when another send claims the month first' {
        $script:EtagConflict = $true
        (Invoke-Send @{ billMonth = '2030-02' }).StatusCode | Should -Be 409
        Should -Invoke New-AutotaskAPIResource -Times 0 -Exactly
    }
}

Describe 'Invoke-ExecAzureBillingResetTest' {
    BeforeAll {
        Mock Write-LogMessage {}
        function Invoke-Reset { param($Body) Invoke-ExecAzureBillingResetTest -Request ([pscustomobject]@{ Params = @{ CIPPEndpoint = 'ExecAzureBillingResetTest' }; Headers = @{}; Body = [pscustomobject]$Body }) }
    }

    BeforeEach {
        $script:Removed = [System.Collections.Generic.List[object]]::new()
        Mock Remove-AzDataTableEntity { $script:Removed.Add(@{ Table = $Context; Entity = $Entity }) }
        Mock Get-CIPPAzDataTableEntity {
            switch ($Context) {
                'AzBillingRuns' { if ($Filter -eq "PartitionKey eq 'TEST-2030-02' and RowKey eq 'run'") { [pscustomobject]@{ PartitionKey = 'TEST-2030-02'; RowKey = 'run'; sendState = 'Sent' } } }
                'AzBillingRunCharges' {
                    if ($Filter -eq "PartitionKey eq 'TEST-2030-02'") {
                        [pscustomobject]@{ PartitionKey = 'TEST-2030-02'; RowKey = 'LIC1|WEB'; status = 'Sent'; autotaskChargeId = '5001'; chargeName = '[TEST] Azure - WEB'; contractId = '777' }
                        [pscustomobject]@{ PartitionKey = 'TEST-2030-02'; RowKey = 'LIC1|NEW'; status = 'Failed'; chargeName = '[TEST] Azure - NEW'; contractId = '777' }
                    }
                }
            }
        }
    }

    It 'clears only the test send and lists the test charges to delete in Autotask' {
        $R = Invoke-Reset @{ billMonth = '2030-02' }
        $R.StatusCode | Should -Be 200
        $R.Body.autotaskChargeIds | Should -Be @('5001')
        $R.Body.Results | Should -Match '5001'
        foreach ($Call in $script:Removed) { foreach ($Item in @($Call.Entity)) { $Item.PartitionKey | Should -Be 'TEST-2030-02' } }
        $script:Removed.Count | Should -Be 2
    }

    It 'returns 404 when no test send is recorded' {
        (Invoke-Reset @{ billMonth = '2030-03' }).StatusCode | Should -Be 404
        $script:Removed.Count | Should -Be 0
    }
}

Describe 'Azure Billing history protection (D-043)' {
    It 'names a legacy AzureBilling* table only in the read-only legacy reader' {
        foreach ($File in $script:AzureBillingFiles) {
            if ($File.Name -eq 'Get-AzureBillingLegacyRows.ps1') { continue }
            $Content = Get-Content -Path $File.FullName -Raw
            $Content | Should -Not -Match 'AzureBilling(Mapping|RawCharges|ChargesSent|UnmappedCharges|NoDataSubscriptions)' -Because $File.Name
        }
    }

    It 'never writes from the legacy reader' {
        $Content = Get-Content -Path ($script:AzureBillingFiles | Where-Object Name -EQ 'Get-AzureBillingLegacyRows.ps1').FullName -Raw
        $Content | Should -Not -Match '(Add|Update|Remove)-(CIPP)?AzDataTable|New-CIPPAzStorageRequest'
    }
}

Describe 'Get-AzureBillingLegacyRows' {
    It 'returns text the old tool stored as binary as the original text' {
        Mock Get-CIPPAzDataTableEntity {
            [pscustomobject]@{ PartitionKey = '2026-10'; RowKey = 'XSP1 - INTERNAL'; licenseRef = 'XSP1'; group = [System.Convert]::FromBase64String('INTERNAL'); totalCustomer = 1.5 }
            [pscustomobject]@{ PartitionKey = '2026-10'; RowKey = 'XSP1 - rg-web'; licenseRef = 'XSP1'; group = 'rg-web'; totalCustomer = 2.5 }
        }

        $Rows = @(Get-AzureBillingLegacyRows -Table RawCharges -Filter "PartitionKey eq '2026-10'")

        $Rows.Count | Should -Be 2
        $Rows[0].group | Should -BeOfType [string]
        $Rows[0].group | Should -BeExactly 'INTERNAL'
        $Rows[1].group | Should -BeExactly 'rg-web'
        $Rows[0].totalCustomer | Should -Be 1.5
    }

    It 'lets the review flag new resource groups when last month has binary groups' {
        Mock Get-CIPPAzDataTableEntity {
            if ($Filter -eq "PartitionKey eq '2026-10'" -and $Context -eq 'AzureBillingRawCharges') {
                [pscustomobject]@{ PartitionKey = '2026-10'; RowKey = 'XSP1 - IOTC'; licenseRef = 'XSP1'; group = [System.Convert]::FromBase64String('IOTC') }
            }
        }
        Mock Get-AzureBillingMappedCharges { @() }

        { Get-AzureBillingSendCharges -Month '2026-11' -FlagNew } | Should -Not -Throw
        Should -Invoke Get-AzureBillingMappedCharges -Times 1 -ParameterFilter { $PreviousGroups.Contains('XSP1|IOTC') }
    }
}

Describe 'Get-AzureBillingPrice' {
    It 'recovers a tax on the price exactly' {
        foreach ($Pct in 5, 10, 11.5, 20) {
            $Price = Get-AzureBillingPrice -Sell 1234.56 -MarkupPct $Pct -MarkupMethod recover
            [decimal]::Round($Price * (1 - $Pct / 100), 2) | Should -BeIn @(1234.55d, 1234.56d, 1234.57d)
        }
    }

    It 'adds exactly n% on top' {
        Get-AzureBillingPrice -Sell 1234.56 -MarkupPct 10 | Should -Be 1358.02d
        Get-AzureBillingPrice -Sell 1234.56 -MarkupPct 0 -MarkupMethod recover | Should -Be 1234.56d
    }
}
