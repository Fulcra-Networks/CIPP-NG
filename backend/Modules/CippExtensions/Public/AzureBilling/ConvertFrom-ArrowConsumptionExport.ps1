function ConvertFrom-ArrowConsumptionExport {
    <#
    .SYNOPSIS
        Reads an Arrow Consumption Detail V2 export (XLSX) and totals it by resource group.
    .DESCRIPTION
        Fulcra custom extension (migration plan 04a). Streams the first worksheet with XmlReader, so no Excel
        module is needed and large files are never held as row objects. Columns are found by header name.
        Arrow names the totals 'Country customer total' (sell) and 'Country reseller total' (buy) in the file,
        not the request names 'Total sell price' / 'Total buy price'; both are accepted.
        Blank resource groups become 'N/A'. Resource groups are grouped case-insensitively, as the old fork did.
        Rows whose price is blank or 'null' count as 0 and are counted in BadPriceCount.
    .PARAMETER Bytes
        The file as downloaded from Arrow. An empty file means a license with no usage.
    .FUNCTIONALITY
        Internal
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [byte[]]$Bytes
    )

    $Invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $NumberStyle = [System.Globalization.NumberStyles]::Float
    $Groups = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $Currencies = [System.Collections.Generic.HashSet[string]]::new()
    $LineCount = 0
    $BadPriceCount = 0
    $SellTotal = [decimal]0
    $BuyTotal = [decimal]0
    $UsageMin = $null
    $UsageMax = $null

    if ($Bytes.Length -gt 0) {
        $Zip = [System.IO.Compression.ZipArchive]::new([System.IO.MemoryStream]::new($Bytes), [System.IO.Compression.ZipArchiveMode]::Read)
        try {
            $Shared = [System.Collections.Generic.List[string]]::new()
            $SharedEntry = $Zip.GetEntry('xl/sharedStrings.xml')
            if ($SharedEntry) {
                $Reader = [System.Xml.XmlReader]::Create($SharedEntry.Open())
                try {
                    $Text = $null
                    while (-not $Reader.EOF) {
                        if ($Reader.NodeType -eq [System.Xml.XmlNodeType]::Element -and $Reader.LocalName -eq 'si') {
                            if ($Reader.IsEmptyElement) { $Shared.Add('') } else { $Text = [System.Text.StringBuilder]::new() }
                            $null = $Reader.Read()
                        } elseif ($Reader.NodeType -eq [System.Xml.XmlNodeType]::Element -and $Reader.LocalName -eq 't' -and $null -ne $Text) {
                            $null = $Text.Append($Reader.ReadElementContentAsString())
                        } elseif ($Reader.NodeType -eq [System.Xml.XmlNodeType]::Element -and $Reader.LocalName -eq 'rPh') {
                            $Reader.Skip()
                        } elseif ($Reader.NodeType -eq [System.Xml.XmlNodeType]::EndElement -and $Reader.LocalName -eq 'si') {
                            $Shared.Add($Text.ToString())
                            $Text = $null
                            $null = $Reader.Read()
                        } else {
                            $null = $Reader.Read()
                        }
                    }
                } finally { $Reader.Dispose() }
            }

            $Sheet = $null
            foreach ($Entry in $Zip.Entries) {
                if ($Entry.FullName -match '^xl/worksheets/sheet\d+\.xml$' -and ($null -eq $Sheet -or $Entry.FullName -lt $Sheet.FullName)) { $Sheet = $Entry }
            }
            if (-not $Sheet) { throw 'The Arrow export has no worksheet.' }

            $Columns = $null
            $Needed = $null
            $Cells = $null
            $Reader = [System.Xml.XmlReader]::Create($Sheet.Open())
            try {
                $Column = -1
                $CellType = $null
                $ElementNode = [System.Xml.XmlNodeType]::Element
                $EndElementNode = [System.Xml.XmlNodeType]::EndElement
                while (-not $Reader.EOF) {
                    $NodeType = $Reader.NodeType
                    if ($NodeType -eq $ElementNode) {
                        $Name = $Reader.LocalName
                        if ($Name -eq 'c') {
                            $Ref = $Reader.GetAttribute('r')
                            if ($Ref) {
                                $Column = -1
                                foreach ($Char in $Ref.ToCharArray()) {
                                    $Code = [int]$Char
                                    if ($Code -ge 65 -and $Code -le 90) { $Column = ($Column + 1) * 26 + $Code - 65 } else { break }
                                }
                            } else {
                                $Column++
                            }
                            if ($null -ne $Needed -and ($Column -ge $Needed.Length -or -not $Needed[$Column])) {
                                $Reader.Skip()
                                continue
                            }
                            $CellType = $Reader.GetAttribute('t')
                            $null = $Reader.Read()
                        } elseif ($Name -eq 'v' -or $Name -eq 't') {
                            $Value = $Reader.ReadElementContentAsString()
                            if ($null -ne $Cells -and $Column -ge 0) {
                                $Cells[$Column] = if ($CellType -eq 's') { $Shared[[int]$Value] } else { $Value }
                            }
                        } elseif ($Name -eq 'row') {
                            $Cells = if ($Reader.IsEmptyElement) { $null } else { [System.Collections.Generic.Dictionary[int, string]]::new() }
                            $Column = -1
                            $null = $Reader.Read()
                        } else {
                            $null = $Reader.Read()
                        }
                        continue
                    }
                    if ($NodeType -eq $EndElementNode -and $null -ne $Cells -and $Reader.LocalName -eq 'row') {
                        if ($null -eq $Columns) {
                            $Columns = @{}
                            foreach ($Pair in $Cells.GetEnumerator()) { $Columns["$($Pair.Value)".Trim()] = $Pair.Key }
                            $Missing = foreach ($Name in 'Resource Group', 'Country customer total|Total sell price', 'Country reseller total|Total buy price') {
                                $Found = $false
                                foreach ($Alias in $Name -split '\|') { if ($Columns.ContainsKey($Alias)) { $Found = $true } }
                                if (-not $Found) { $Name -replace '\|', ' or ' }
                            }
                            if ($Missing) { throw "The Arrow export is missing column(s): $($Missing -join ', ')" }
                            $RgCol = $Columns['Resource Group']
                            $SellCol = if ($Columns.ContainsKey('Country customer total')) { $Columns['Country customer total'] } else { $Columns['Total sell price'] }
                            $BuyCol = if ($Columns.ContainsKey('Country reseller total')) { $Columns['Country reseller total'] } else { $Columns['Total buy price'] }
                            $DateCol = if ($Columns.ContainsKey('Usage Start date')) { $Columns['Usage Start date'] } else { -1 }
                            $CustRefCol = if ($Columns.ContainsKey('Customer Xsp Ref')) { $Columns['Customer Xsp Ref'] } else { -1 }
                            $CustNameCol = if ($Columns.ContainsKey('Customer Name')) { $Columns['Customer Name'] } else { -1 }
                            $CurrencyCol = if ($Columns.ContainsKey('Country currency code')) { $Columns['Country currency code'] } else { -1 }
                            $Needed = [bool[]]::new(([System.Linq.Enumerable]::Max([int[]]@($Cells.Keys))) + 1)
                            foreach ($Index in $RgCol, $SellCol, $BuyCol, $DateCol, $CustRefCol, $CustNameCol, $CurrencyCol) {
                                if ($Index -ge 0 -and $Index -lt $Needed.Length) { $Needed[$Index] = $true }
                            }
                        } else {
                            $LineCount++
                            $Sell = [decimal]0
                            $Buy = [decimal]0
                            $SellText = "$($Cells[$SellCol])".Trim()
                            $BuyText = "$($Cells[$BuyCol])".Trim()
                            $SellOk = [decimal]::TryParse($SellText, $NumberStyle, $Invariant, [ref]$Sell)
                            $BuyOk = [decimal]::TryParse($BuyText, $NumberStyle, $Invariant, [ref]$Buy)
                            if (-not $SellOk -or -not $BuyOk) { $BadPriceCount++ }
                            $SellTotal += $Sell
                            $BuyTotal += $Buy

                            $Rg = "$($Cells[$RgCol])".Trim()
                            if (-not $Rg -or $Rg -eq 'null') { $Rg = 'N/A' }
                            $Group = $Groups[$Rg]
                            if ($null -eq $Group) {
                                $Group = @{
                                    group       = $Rg
                                    customerRef = if ($CustRefCol -ge 0) { "$($Cells[$CustRefCol])".Trim() } else { '' }
                                    customer    = if ($CustNameCol -ge 0) { "$($Cells[$CustNameCol])".Trim() } else { '' }
                                    lineCount   = 0
                                    sell        = [decimal]0
                                    buy         = [decimal]0
                                }
                                $Groups[$Rg] = $Group
                            }
                            $Group.lineCount++
                            $Group.sell += $Sell
                            $Group.buy += $Buy

                            if ($CurrencyCol -ge 0 -and $Cells[$CurrencyCol]) { $null = $Currencies.Add("$($Cells[$CurrencyCol])".Trim()) }
                            if ($DateCol -ge 0 -and $Cells[$DateCol]) {
                                $DateText = "$($Cells[$DateCol])".Trim()
                                $Serial = 0.0
                                $Day = [datetime]::MinValue
                                $Usage = if ([double]::TryParse($DateText, $NumberStyle, $Invariant, [ref]$Serial) -and $Serial -gt 20000 -and $Serial -lt 80000) {
                                    [datetime]::FromOADate($Serial).Date
                                } elseif ([datetime]::TryParse($DateText, $Invariant, [System.Globalization.DateTimeStyles]::None, [ref]$Day)) {
                                    $Day.Date
                                } else { $null }
                                if ($null -ne $Usage) {
                                    if ($null -eq $UsageMin -or $Usage -lt $UsageMin) { $UsageMin = $Usage }
                                    if ($null -eq $UsageMax -or $Usage -gt $UsageMax) { $UsageMax = $Usage }
                                }
                            }
                        }
                        $Cells = $null
                    }
                    $null = $Reader.Read()
                }
            } finally { $Reader.Dispose() }
            if ($null -eq $Columns) { throw 'The Arrow export has no header row.' }
        } finally { $Zip.Dispose() }
    }

    [pscustomobject]@{
        LineCount     = $LineCount
        SellTotal     = $SellTotal
        BuyTotal      = $BuyTotal
        BadPriceCount = $BadPriceCount
        UsageMin      = if ($UsageMin) { $UsageMin.ToString('yyyy-MM-dd') } else { $null }
        UsageMax      = if ($UsageMax) { $UsageMax.ToString('yyyy-MM-dd') } else { $null }
        Currencies    = @($Currencies)
        Groups        = @(foreach ($Group in $Groups.Values) { [pscustomobject]$Group })
    }
}
