#requires -Version 5.1
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
. (Join-Path $PSScriptRoot 'Storage.ps1')

function Get-ReportUrl {
    param([uri]$Uri)
    $base = $Uri.GetLeftPart([UriPartial]::Path)
    if (!$Uri.Query) { return $base }
    $query = foreach ($pair in ($Uri.Query.Substring(1) -split '&')) {
        if ($pair.Contains('=')) { ($pair -split '=', 2)[0] + '=***' } else { '***' }
    }
    $base + '?' + ($query -join '&')
}

function Get-ReportSummary {
    param($Result)
    $dns = $Result.Dns
    $status = 'HTTP 未送信'
    if ($Result.Error) { $status = $Result.Error }
    elseif ($Result.Code) { $status = "HTTP $($Result.Code)" }
    if ($Result.Truncated) { $status += '（本文は先頭 2 MiB）' }
    $method = $Result.Method
    if ($Result.DnsOnly) { $method = 'DNS 確認のみ' }

    # 各行を独立した配列として返し、画面・テキスト版と Excel の測定値を共通化する。
    ,@('実行日時', $Result.Started, ('端末の現地時刻 ' + $Result.Started.ToString('zzz')))
    ,@('結果', $status, '詳細は分析を参照')
    ,@('メソッド', $method, '')
    ,@('対象 URL', (Get-ReportUrl $Result.Uri), 'クエリの値は非表示')
    if ($Result.Sent) {
        ,@('HTTP ステータス', $Result.Code, '応答ヘッダー受信時のコード')
        ,@('HTTP 所要時間 (ms)', $Result.HttpMs, '事前の DNS 確認を除く')
        ,@('ヘッダー受信 (ms)', $Result.HeaderMs, 'HTTP 開始から応答ヘッダー受信まで')
        ,@('タイムアウト (秒)', $Result.Timeout, 'HTTP 全体の設定値')
        ,@('本文サイズ (bytes)', $Result.Bytes, '展開後に保持したバイト数')
        ,@('本文の表示形式', $Result.Encoding, '')
        ,@('Content-Type', $Result.ResponseHeaders['Content-Type'], '受信したメディアタイプ')
    }
    ,@('DNS 対象', $dns.Name, 'URL のホスト')
    ,@('DNS 結果', $dns.State, $dns.Error)
    ,@('DNS 所要時間 (ms)', $dns.Ms, '端末の名前解決。キャッシュや hosts を含む')
    foreach ($ip in $dns.Addresses) {
        $family = 'IPv4'
        if ($ip.Contains(':')) { $family = 'IPv6' }
        ,@($family, $ip, '実際の HTTP 接続先は異なる場合があります。')
    }
}

function Format-ApiAnalysis {
    param($Result)
    $lines = foreach ($item in $Result.Findings) {
        "【$($item.Level)】$($item.Fact)"
        $item.Cause
        "確認　$($item.Next)"
        ''
    }
    $lines -join "`r`n"
}

function Format-ApiReport {
    param($Result)
    $text = @('REST API　実行レポート','')
    foreach ($row in (Get-ReportSummary $Result)) {
        $value = $row[1]
        if ($value -is [datetime]) { $value = $value.ToString('yyyy-MM-dd HH:mm:ss zzz') }
        if ($null -eq $value -or "$value" -eq '') { $value = '—' }
        $text += "$($row[0])　$value"
    }
    if ($Result.Dns.Error) { $text += "DNS エラー　$($Result.Dns.Error)" }
    $text += @('', '応答分析', '', (Format-ApiAnalysis $Result))
    $text -join "`r`n"
}

function Get-ReportFragment {
    param([string]$Text, [int]$Width)
    # 折り返し後も行高の上限に収まる長さにする。改行とサロゲートペアを分断しない。
    $offset = 0
    while ($offset -lt $Text.Length) {
        $count = [Math]::Min($Width * 5, $Text.Length - $offset)
        $block = $Text.Substring($offset, $count)
        $lines = [regex]::Match($block, '^(?:[^\n]*\n){10}')
        if ($lines.Success) { $count = $lines.Length }
        if ($offset + $count -lt $Text.Length -and
            ([char]::IsHighSurrogate($Text[$offset + $count - 1]) -or $Text[$offset + $count - 1] -eq "`r")) {
            $count--
        }
        $Text.Substring($offset, $count)
        $offset += $count
    }
}

function Add-ReportRow {
    param($Sheet, [object[]]$Values)
    $index = $Sheet.Index++
    # ひな型は 5～6 行が文字列、概要の 7～8 行が数値、9～10 行が日時。各組は白と灰色。
    $styleIndex = ($index - 5) % 2
    if ($Values[1] -is [datetime]) { $styleIndex += 4 }
    elseif ($Values[1] -is [int] -or $Values[1] -is [long]) { $styleIndex += 2 }
    $row = $Sheet.Templates[$styleIndex].CloneNode($true)
    $row.SetAttribute('r', [string]$index)
    $height = 26
    for ($i = 0; $i -lt $row.ChildNodes.Count; $i++) {
        $cell = $row.ChildNodes[$i]
        $cell.SetAttribute('r', [string][char](65 + $i) + $index)
        $v = $Values[$i]
        if ($null -eq $v -or "$v" -eq '') { $v = '—' }
        if ($v -is [datetime]) { $v = $v.ToOADate() }
        if ($v -is [ValueType]) {
            $number = $Sheet.Xml.CreateElement('x', 'v', $cell.NamespaceURI)
            $number.InnerText = $v.ToString([Globalization.CultureInfo]::InvariantCulture)
            $null = $cell.AppendChild($number)
            continue
        }
        # 信頼できない応答は常に文字列セル。Excel 独自のエスケープもリテラルとして保持する。
        $text = $v -replace '_(?=x[0-9a-f]{4}_)', '_x005F_' -replace '[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]', '�'
        $cell.SetAttribute('t', 'inlineStr')
        $inline = $Sheet.Xml.CreateElement('x', 'is', $cell.NamespaceURI)
        $content = $Sheet.Xml.CreateElement('x', 't', $cell.NamespaceURI)
        $content.SetAttribute('xml:space', 'preserve')
        $content.InnerText = $text
        $null = $inline.AppendChild($content)
        $null = $cell.AppendChild($inline)

        $units = ($text -replace '[^\x00-\x7f]', 'xx').Length
        $lines = [Math]::Ceiling($units / ($Sheet.Widths[$i] * 0.87)) + [regex]::Matches($text, '\n').Count
        $height = [Math]::Max($height, [int]($lines * 17 + 9))
    }
    $row.SetAttribute('ht', [string][Math]::Min($height, 405))
    $null = $Sheet.Data.AppendChild($row)
}

function Write-ReportSheet {
    param($Archive, [int]$Number, $Result, [bool]$IncludeBody)
    $entry = $Archive.GetEntry("xl/worksheets/sheet$Number.xml")
    $xml = [xml]::new()
    $stream = $entry.Open()
    try {
        $xml.Load($stream)
        $sheet = @{
            Xml = $xml
            Data = $xml.worksheet.sheetData
            Widths = @($xml.worksheet.cols.col | ForEach-Object { [int]$_.width })
            Index = 5
            Templates = @($xml.worksheet.sheetData.row | Select-Object -Skip 4)
        }
        foreach ($prototype in $sheet.Templates) { $null = $sheet.Data.RemoveChild($prototype) }
        switch ($Number) {
            1 {
                foreach ($row in (Get-ReportSummary $Result)) {
                    if ($row[1] -is [string] -and $row[1].Length -gt 250) {
                        foreach ($part in (Get-ReportFragment $row[1] 50)) { Add-ReportRow $sheet @($row[0], $part, $row[2]) }
                    } else { Add-ReportRow $sheet $row }
                }
            }
            2 {
                foreach ($finding in $Result.Findings) {
                    Add-ReportRow $sheet @($finding.Level, $finding.Fact, $finding.Cause, $finding.Next)
                }
            }
            3 {
                foreach ($direction in '送信設定','受信') {
                    $headers = $Result.RequestHeaders
                    if ($direction -eq '受信') { $headers = $Result.ResponseHeaders }
                    foreach ($name in $headers.Keys) {
                        $value = '（非表示）'
                        if ($name -match '^(Content-(Type|Length|Encoding|Language)|Accept(-Encoding|-Language)?|Date|Allow|Retry-After|Cache-Control|Server|Vary|(X-)?RateLimit-\w+|X-(Request|Correlation)-Id|X-Amzn-RequestId|Traceparent|Transfer-Encoding)$') {
                            $value = $headers[$name]
                        }
                        foreach ($part in (Get-ReportFragment $value 85)) { Add-ReportRow $sheet @($direction, $name, $part) }
                    }
                }
                if ($sheet.Index -eq 5) { Add-ReportRow $sheet @('—', '記録なし', '—') }
            }
            4 {
                if (!$Result.Body) { Add-ReportRow $sheet @('—', '受信本文なし') }
                elseif (!$IncludeBody) { Add-ReportRow $sheet @('—', '設定により本文は出力していません。') }
                else {
                    $sequence = 1
                    foreach ($part in (Get-ReportFragment $Result.Body 115)) {
                        Add-ReportRow $sheet @($sequence, $part)
                        $sequence++
                    }
                }
            }
        }
        $stream.SetLength(0)
        $stream.Position = 0
        $settings = [Xml.XmlWriterSettings]::new()
        $settings.Encoding = [Text.UTF8Encoding]::new($false)
        $settings.NewLineHandling = 'Entitize'
        $writer = [Xml.XmlWriter]::Create($stream, $settings)
        try { $xml.Save($writer) } finally { $writer.Dispose() }
    } finally { $stream.Dispose() }
}

function Export-ApiReport {
    param($Result, [string]$Path, [switch]$IncludeBody)
    if ([IO.Path]::GetExtension($Path) -eq '.txt') {
        $utf8 = [Text.UTF8Encoding]::new($true)
        Write-ApiFile $Path ($utf8.GetPreamble() + $utf8.GetBytes((Format-ApiReport $Result)))
        return
    }
    if ([IO.Path]::GetExtension($Path) -ne '.xlsx') { throw '保存先には .xlsx または .txt を指定してください。' }
    $template = Join-Path $PSScriptRoot 'ReportTemplate.xlsx'
    if ([IO.Path]::GetFullPath($Path) -eq $template) { throw 'ひな型とは別のファイルに保存してください。' }
    $stream = [IO.MemoryStream]::new()
    try {
        $bytes = [IO.File]::ReadAllBytes($template)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Position = 0
        $archive = [IO.Compression.ZipArchive]::new($stream, 'Update', $true)
        try {
            foreach ($number in 1..4) {
                Write-ReportSheet -Archive $archive -Number $number -Result $Result -IncludeBody $IncludeBody.IsPresent
            }
        } finally { $archive.Dispose() }
        Write-ApiFile $Path $stream.ToArray()
    } finally { $stream.Dispose() }
}
