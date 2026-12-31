#requires -Version 5.1
. (Join-Path $PSScriptRoot 'Storage.ps1')
. (Join-Path $PSScriptRoot 'ErrorText.ps1')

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
    if ($Result.Error) { $status = Format-ApiError $Result.Error }
    elseif ($Result.Code) { $status = "HTTP $($Result.Code)" }
    elseif ($dns.State -eq '失敗') { $status = '名前解決に失敗（HTTP は未送信）' }
    else { $status = "DNS 確認: $($dns.State)（HTTP は未送信）" }
    if ($Result.Truncated) { $status += '（本文は先頭の 2 MiB のみ）' }
    $method = $Result.Method
    if ($Result.DnsOnly) { $method = 'なし（DNS 確認のみ）' }
    $urlNote = ''
    if ($Result.Uri.Query) { $urlNote = 'クエリの値は *** に置き換えています。' }

    # 各行を独立した配列として返し、テキスト版と Excel の測定値を共通化する。
    ,@('実行日時', $Result.Started, "この PC の時刻（UTC$($Result.Started.ToString('zzz'))）")
    ,@('結果', $status, '詳しくは「分析」を参照してください。')
    ,@('HTTP メソッド', $method, '')
    ,@('対象 URL', (Get-ReportUrl $Result.Uri), $urlNote)
    if ($Result.Sent) {
        $sizeNote = ''
        if ($Result.Expanded) { $sizeNote = "$($Result.Expanded) で圧縮された $($Result.ReceivedBytes.ToString('N0')) バイトを受信し、展開した後のサイズ" }
        if ($Result.Truncated) { $sizeNote = '本文が上限を超えたため、保持した分だけのサイズ' }
        elseif ($Result.Error -and $Result.Bytes) { $sizeNote = '通信が中断するまでに受信したサイズ' }
        $format = ''
        if ($Result.Encoding -eq 'Base64') { $format = 'Base64（テキストではないデータ）' }
        elseif ($Result.Encoding) { $format = "テキスト（文字コード: $($Result.Encoding)）" }
        $codeNote = ''
        if (!$Result.Code) { $codeNote = 'サーバーから応答を受け取っていません。' }
        ,@('HTTP ステータス', $Result.Code, $codeNote)
        ,@('HTTP 所要時間 (ms)', $Result.HttpMs, '送信の開始から、本文を受信し終えるか中断するまで。事前の DNS 確認は含みません。')
        ,@('ヘッダー受信まで (ms)', $Result.HeaderMs, '送信の開始から、応答ヘッダーを受け取るまで')
        ,@('タイムアウト設定 (秒)', $Result.Timeout, 'HTTP 通信全体の制限時間')
        ,@('本文サイズ (バイト)', $Result.Bytes, $sizeNote)
        ,@('本文の表示形式', $format, '')
        ,@('Content-Type', $Result.ResponseHeaders['Content-Type'], 'サーバーが示した本文の形式')
    }
    ,@('DNS 対象ホスト', $dns.Name, '')
    $dnsError = ''
    if ($dns.Error) { $dnsError = Format-ApiError $dns.Error }
    ,@('DNS 結果', $dns.State, $dnsError)
    ,@('DNS 所要時間 (ms)', $dns.Ms, 'この PC での名前解決にかかった時間。キャッシュや hosts ファイルを使った場合も含みます。')
    foreach ($ip in $dns.Addresses) {
        $family = 'IPv4'
        if ($ip.Contains(':')) { $family = 'IPv6' }
        ,@("$family アドレス", $ip, '実際の接続先とは異なる場合があります（プロキシの利用時など）。')
    }
}

function Format-ApiAnalysis {
    param($Result)
    $lines = foreach ($item in $Result.Findings) {
        "【$($item.Level)】$($item.Fact)"
        "原因・影響: $($item.Cause)"
        "次の確認: $($item.Next)"
        ''
    }
    $lines -join "`r`n"
}

function Format-ApiReport {
    param($Result)
    $text = @('REST API 実行レポート','','■ 実行概要')
    foreach ($row in (Get-ReportSummary $Result)) {
        $value = $row[1]
        if ($value -is [datetime]) { $value = $value.ToString('yyyy-MM-dd HH:mm:ss zzz') }
        if ($null -eq $value -or "$value" -eq '') { $value = '—' }
        if ($value -is [int] -or $value -is [long]) { $value = $value.ToString('#,##0') }
        $text += "$($row[0]): $value"
    }
    if ($Result.Dns.Error) { $text += "DNS エラー: $(Format-ApiError $Result.Dns.Error)" }
    $text += @('', '■ 応答の分析', (Format-ApiAnalysis $Result))
    $text -join "`r`n"
}

function Get-ReportFragment {
    param([string]$Text, [int]$Width)
    # 折り返し後も行高の上限に収まる長さにする。改行とサロゲートペアを分断しない。
    $tenLines = [regex]'^(?:[^\n]*\n){10}'
    $offset = 0
    while ($offset -lt $Text.Length) {
        $count = [Math]::Min($Width * 5, $Text.Length - $offset)
        $lines = $tenLines.Match($Text, $offset, $count)
        if ($lines.Success) { $count = $lines.Length }
        elseif ($offset + $count -lt $Text.Length) {
            $last = $Text[$offset + $count - 1]
            if ([char]::IsHighSurrogate($last) -or $last -eq "`r") { $count-- }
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
    $styles = $Sheet.Styles[$styleIndex]
    $height = 26
    $cells = ''
    for ($i = 0; $i -lt $styles.Length; $i++) {
        $v = $Values[$i]
        if ($null -eq $v -or "$v" -eq '') { $v = '—' }
        $cell = '<x:c r="' + [char](65 + $i) + $index + '" s="' + $styles[$i] + '"'
        if ($v -is [datetime]) { $v = $v.ToOADate() }
        if ($v -is [ValueType]) {
            $cells += $cell + '><x:v>' + $v.ToString([Globalization.CultureInfo]::InvariantCulture) + '</x:v></x:c>'
            continue
        }
        # 信頼できない応答は常に文字列セル。Excel 独自のエスケープもリテラルとして保持する。
        $text = [string]$v
        if ($text.Contains('_')) { $text = $text -replace '_(?=x[0-9a-f]{4}_)', '_x005F_' }
        $text = $text -replace '[\x00-\x08\x0b\x0c\x0e-\x1f\ufffe\uffff]', '�'
        $cells += $cell + ' t="inlineStr"><x:is><x:t xml:space="preserve">' +
            $text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace("`r", '&#xD;') + '</x:t></x:is></x:c>'

        # 日本語などは半角 2 文字分の幅とみなし、折り返しと改行の数から行の高さを決める。
        $units = $text.Length + ([Text.Encoding]::UTF8.GetByteCount($text) - $text.Length) / 2
        $lines = [Math]::Ceiling($units / ($Sheet.Widths[$i] * 0.87)) + $text.Split("`n").Length - 1
        $height = [Math]::Max($height, [int]($lines * 17 + 9))
    }
    $null = $Sheet.Rows.Append('<x:row r="' + $index + '" ht="' + [Math]::Min($height, 405) + '" customHeight="1">' + $cells + '</x:row>')
}

function Write-ReportSheet {
    param($Archive, [int]$Number, $Result, [bool]$IncludeBody)
    $entry = $Archive.GetEntry("xl/worksheets/sheet$Number.xml")
    $stream = $entry.Open()
    try {
        $xml = [xml]::new()
        $xml.Load($stream)
        $prototypes = @($xml.worksheet.sheetData.row | Select-Object -Skip 4)
        $sheet = @{
            Widths = @($xml.worksheet.cols.col | ForEach-Object { [int]$_.width })
            Styles = @($prototypes | ForEach-Object { ,@($_.c | ForEach-Object { $_.s }) })
            Index = 5
            Rows = [Text.StringBuilder]::new()
        }
        foreach ($prototype in $prototypes) { $null = $xml.worksheet.sheetData.RemoveChild($prototype) }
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
                        if (!$value) { $value = '（値なし）' }
                        foreach ($part in (Get-ReportFragment $value 85)) { Add-ReportRow $sheet @($direction, $name, $part) }
                    }
                }
                if ($sheet.Index -eq 5) { Add-ReportRow $sheet @('—', '記録したヘッダーはありません。', '—') }
            }
            4 {
                if (!$Result.Body) { Add-ReportRow $sheet @('—', '受信した本文はありません。') }
                elseif (!$IncludeBody) { Add-ReportRow $sheet @('—', '「Excel に本文を含める」がオフのため、本文は出力していません。') }
                else {
                    $sequence = 1
                    foreach ($part in (Get-ReportFragment $Result.Body 115)) {
                        Add-ReportRow $sheet @($sequence, $part)
                        $sequence++
                    }
                }
            }
        }
        # 大きな本文では XML の部品を 1 つずつ作ると遅いため、行は文字列で組み立てて差し込む。
        $content = $xml.OuterXml
        $position = $content.IndexOf('</x:sheetData>')
        if ($position -lt 0) { throw 'ひな型の形式が正しくありません。' }
        $bytes = [Text.UTF8Encoding]::new($false).GetBytes($content.Insert($position, $sheet.Rows.ToString()))
        $stream.SetLength(0)
        $stream.Write($bytes, 0, $bytes.Length)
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
    # 起動を遅らせないよう、出力するときに初めて読み込む。
    Add-Type -AssemblyName System.IO.Compression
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
