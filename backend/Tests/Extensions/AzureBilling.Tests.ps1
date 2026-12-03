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
}

Describe 'Azure Billing history protection (D-043)' {
    It 'never names a legacy AzureBilling* table' {
        foreach ($File in $script:AzureBillingFiles) {
            $Content = Get-Content -Path $File.FullName -Raw
            $Content | Should -Not -Match "TableName\s+'?AzureBilling" -Because $File.Name
        }
    }
}
