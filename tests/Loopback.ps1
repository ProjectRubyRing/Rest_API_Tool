#requires -Version 5.1
# 一度に 1 リクエストだけ受け付けるローカル HTTP サーバー。URL 予約や管理者権限は不要。
param($Listener, $Requests)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.Encoding]::UTF8
$sjis = [Text.Encoding]::GetEncoding(932)
while ($true) {
    try { $client = $Listener.AcceptTcpClient() }
    catch [Net.Sockets.SocketException] { if (!$Listener.Server.IsBound) { return }; throw }
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 5000
        $stream.WriteTimeout = 5000
        $raw = [Text.StringBuilder]::new()
        while ($raw.Length -lt 32768) {
            $ch = $stream.ReadByte()
            if ($ch -lt 0) { break }
            $null = $raw.Append([char]$ch)
            if ($ch -eq 10 -and $raw.ToString().EndsWith("`r`n`r`n")) { break }
        }
        $header = $raw.ToString()
        if (!$header) { continue }
        if ($header -match 'Expect: 100-continue') {
            $interim = $utf8.GetBytes("HTTP/1.1 100 Continue`r`n`r`n")
            $stream.Write($interim, 0, $interim.Length)
        }
        $length = 0
        if ($header -match 'Content-Length: (\d+)') { $length = [int]$Matches[1] }
        $inputBytes = [byte[]]::new($length)
        $read = 0
        while ($read -lt $length) {
            $n = $stream.Read($inputBytes, $read, $length - $read)
            if (!$n) { break }
            $read += $n
        }
        $Requests.Enqueue([pscustomobject]@{ Headers = $header; Body = $utf8.GetString($inputBytes) })
        $status = '200 OK'
        $type = 'application/json; charset=utf-8'
        $extra = ''
        $output = $utf8.GetBytes('{"ok":true,"message":"日本語の応答"}')
        $route = ($header -split ' ')[1].Split('?')[0]
        switch ($route) {
            '/error' {
                $status = '429 Too Many Requests'
                $extra = "Retry-After: 60`r`nSet-Cookie: omit-me`r`nX-Request-Id: test-429`r`n"
                $type = 'application/problem+json'
                $output = $utf8.GetBytes('{"success":false,"errors":[{"message":"呼び出し回数の上限です。"}]}')
            }
            '/empty' { $status = '204 No Content'; $output = [byte[]]::new(0) }
            '/partial' { $output = $utf8.GetBytes('{"results":[{"error":false},{"errors":[]},{"success":false}]}') }
            '/redirect' { $status = '302 Found'; $extra = "Location: /ok`r`n" }
            '/invalid' { $output = $utf8.GetBytes('{"notComplete":') }
            '/html' { $type = 'text/html'; $output = $utf8.GetBytes('<html><title>Test</title></html>') }
            '/binary' { $type = 'application/octet-stream'; $output = [byte[]]@(0,1,2,255) }
            '/big' { $type = 'text/plain'; $output = $utf8.GetBytes(('A' * (2MB + 1))) }
            '/exact' { $type = 'text/plain'; $output = $utf8.GetBytes(('B' * 2MB)) }
            { $_ -in '/gzip','/short-gzip','/exact-gzip','/big-gzip' } {
                $extra = "Content-Encoding: gzip`r`n"
                if ($route -in '/exact-gzip','/big-gzip') {
                    $type = 'application/octet-stream'
                    if ($route -eq '/exact-gzip') {
                        $output = [byte[]]::new(2MB)
                        [Random]::new(42).NextBytes($output)
                    }
                    else { $output = [byte[]]::new(2MB + 1) }
                }
                $memory = [IO.MemoryStream]::new()
                $compress = [IO.Compression.GZipStream]::new($memory, [IO.Compression.CompressionMode]::Compress, $true)
                $compress.Write($output, 0, $output.Length)
                $compress.Dispose()
                $output = $memory.ToArray()
                $memory.Dispose()
                if ($route -eq '/short-gzip') { [Array]::Resize([ref]$output, $output.Length - 1) }
            }
            '/deflate' {
                $extra = "Content-Encoding: deflate`r`n"
                $memory = [IO.MemoryStream]::new()
                $memory.WriteByte(0x78)
                $memory.WriteByte(0x9c)
                $compress = [IO.Compression.DeflateStream]::new($memory, [IO.Compression.CompressionMode]::Compress, $true)
                $compress.Write($output, 0, $output.Length)
                $compress.Dispose()
                $output = $memory.ToArray()
                $memory.Dispose()
            }
            '/bad-gzip' { $status = '500 Internal Server Error'; $extra = "Content-Encoding: gzip`r`n"; $output = $utf8.GetBytes('{"message":"圧縮なし"}') }
            '/windows-31j' { $type = 'text/plain; charset=Windows-31J'; $output = $sjis.GetBytes('髙橋①の応答') }
            '/utf8' { $type = 'application/json; charset=utf8' }
            '/utf16' { $type = 'application/json; charset=utf-16'; $output = [byte[]](@(0xfe,0xff) + [Text.Encoding]::BigEndianUnicode.GetBytes('{"name":"東京"}')) }
            '/utf32be' {
                $type = ''
                $encoding = [Text.UTF32Encoding]::new($true, $true)
                $output = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes('東京'))
            }
            '/replacement' { $type = 'text/plain'; $output = $utf8.GetBytes('置換文字は � です') }
            '/invalid-utf8' { $type = 'text/plain'; $output = [byte[]]@(65,0xff,66) }
            '/xml' { $type = 'application/xml'; $output = $sjis.GetBytes('<?xml version="1.0" encoding="Shift_JIS"?><name>東京</name>') }
            '/html-meta' { $type = 'text/html'; $output = $sjis.GetBytes('<html><head><meta charset="Shift_JIS"><title>受付停止</title></head></html>') }
            '/unknown-charset' { $type = 'text/html; charset=unknown'; $output = $sjis.GetBytes('<html><meta charset="Shift_JIS"><title>受付停止</title></html>') }
            '/big-ja' { $type = 'text/plain; charset=utf-8'; $output = $utf8.GetBytes('あ' * 699051) }
            '/excel' { $type = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'; $output = [byte[]]@(0x50,0x4b,3,4,20,0,6,0) }
            '/log' { $type = 'text/plain'; $output = $utf8.GetBytes("[INFO] started`n[WARN] retry") }
            '/log-no-type' { $type = ''; $output = $utf8.GetBytes('[INFO] started') }
            '/custom-headers' { $extra = "Keys: private-value`r`nX-RateLimit-Token: private-token`r`nX-RateLimit-Remaining: 0`r`nX-Message: 東京`r`n" }
            '/trace' { $status = '500 Internal Server Error'; $output = $utf8.GetBytes('{"trace":"java.lang.IllegalStateException\n\tat java.base/java.lang.Thread.run(Thread.java:840)"}') }
            '/blank-lines' { $type = 'text/plain'; $output = $utf8.GetBytes('start' + "`n" * 30000 + 'end') }
            '/many' {
                $items = foreach ($n in 1..1200) { '{"id":' + $n + ',"success":' + ($n -ne 3).ToString().ToLowerInvariant() + '}' }
                $output = $utf8.GetBytes('{"results":[' + ($items -join ',') + ']}')
            }
            '/blank-id' { $extra = "X-Request-Id: `r`nX-Message: 受付完了`r`n" }
        }
        if ($route -eq '/drop') { continue }
        $declared = $output.Length
        if ($route -eq '/incomplete') { $declared += 10 }
        if ($type) { $extra = "Content-Type: $type`r`n" + $extra }
        $prelude = $utf8.GetBytes("HTTP/1.1 $status`r`nContent-Length: $declared`r`n" + $extra + "Connection: close`r`n`r`n")
        $stream.Write($prelude, 0, $prelude.Length)
        if ($route -eq '/slow') { Start-Sleep -Milliseconds 1800 }
        if (!$header.StartsWith('HEAD ')) { $stream.Write($output, 0, $output.Length) }
    } catch [IO.IOException] {
        if ($route -ne '/slow') { throw }
    } finally { $client.Dispose() }
}
