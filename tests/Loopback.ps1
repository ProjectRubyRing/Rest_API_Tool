#requires -Version 5.1
# 一度に 1 リクエストだけ受け付けるローカル HTTP サーバー。URL 予約や管理者権限は不要。
param($Listener, $Requests)
$ErrorActionPreference = 'Stop'
$utf8 = [Text.Encoding]::UTF8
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
            '/gzip' {
                $extra = "Content-Encoding: gzip`r`n"
                $memory = [IO.MemoryStream]::new()
                $compress = [IO.Compression.GZipStream]::new($memory, [IO.Compression.CompressionMode]::Compress, $true)
                $compress.Write($output, 0, $output.Length)
                $compress.Dispose()
                $output = $memory.ToArray()
                $memory.Dispose()
            }
        }
        $declared = $output.Length
        if ($route -eq '/incomplete') { $declared += 10 }
        $prelude = $utf8.GetBytes("HTTP/1.1 $status`r`nContent-Type: $type`r`nContent-Length: $declared`r`n" + $extra + "Connection: close`r`n`r`n")
        $stream.Write($prelude, 0, $prelude.Length)
        if ($route -eq '/slow') { Start-Sleep -Milliseconds 1800 }
        if (!$header.StartsWith('HEAD ')) { $stream.Write($output, 0, $output.Length) }
    } catch [IO.IOException] {
        if ($route -ne '/slow') { throw }
    } finally { $client.Dispose() }
}
