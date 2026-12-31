#requires -Version 5.1
Add-Type -AssemblyName System.Net.Http
. (Join-Path $PSScriptRoot 'Analysis.ps1')

function Get-ApiUri {
    param([string]$Url, [string]$Query)

    $Url = $Url.Trim()
    $uri = $null
    if ($Url -match '[\x00-\x20\\#]' -or $Url -notmatch '^https?://' -or
        -not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$uri) -or
        -not $uri.Host -or $uri.UserInfo -or $uri.Port -lt 1) {
        throw [IO.InvalidDataException]::new('http:// または https:// から始まる URL を指定してください。空白・認証情報・フラグメントは使用できません。')
    }

    $lineNo = 0
    $extra = foreach ($line in ($Query -split '\r\n?|\n')) {
        $lineNo++
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $pair = $line -split '=', 2
        if ($pair.Count -ne 2 -or -not $pair[0].Trim()) {
            throw [IO.InvalidDataException]::new("クエリの $lineNo 行目を「名前=値」の形式にしてください。")
        }
        [Uri]::EscapeDataString($pair[0].Trim()) + '=' + [Uri]::EscapeDataString($pair[1])
    }
    if ($extra) {
        $separator = '?'
        if ($uri.Query) { $separator = '&' }
        if ($uri.Query -eq '?' -or ($uri.Query -and $Url.EndsWith('&'))) { $separator = '' }
        $uri = [uri]($Url + $separator + ($extra -join '&'))
    }
    return $uri
}

function ConvertTo-ApiMessage {
    param($Request, [uri]$Uri)

    $method = $Request.Method
    if ($method -cnotin 'GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS') {
        throw [IO.InvalidDataException]::new('HTTP メソッドを一覧から選択してください。')
    }
    if ($method -in 'GET','HEAD' -and $Request.Body.Length -gt 0) {
        throw [IO.InvalidDataException]::new("$method ではボディを送信できません。ボディを空にするか、メソッドを変更してください。")
    }
    $message = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($method), $Uri)
    try {
        $type = $Request.ContentType.Trim()
        $lineNo = 0
        $typeOverride = $false
        $headers = foreach ($line in ($Request.Headers -split '\r\n?|\n')) {
            $lineNo++
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            if ($line -notmatch "^([A-Za-z0-9!#`$%&'*+.^_``|~-]+):[ \t]*([^\x00-\x08\x0A-\x1F\x7F]*)$") {
                throw [IO.InvalidDataException]::new("ヘッダーの $lineNo 行目を「名前: 値」の形式にしてください。")
            }
            $name, $value = $Matches[1], $Matches[2].Trim()
            if ($name -in 'Host','Content-Length','Transfer-Encoding','Connection','Proxy-Authorization','Upgrade','Expect') {
                throw [IO.InvalidDataException]::new("ヘッダーの $lineNo 行目は通信側で管理するため指定できません。")
            }
            if ($name -eq 'Content-Type') {
                if ($typeOverride -or -not $value) { throw [IO.InvalidDataException]::new('Content-Type は値を指定し、1 行だけ記入してください。') }
                $type = $value
                $typeOverride = $true
            } else {
                [pscustomobject]@{ Name = $name; Value = $value; Line = $lineNo }
            }
        }

        if ($Request.Body.Length -gt 0 -or $typeOverride -or $method -in 'POST','PUT','PATCH') {
            if ($method -in 'GET','HEAD') { throw [IO.InvalidDataException]::new("$method では Content-Type を外し、必要に応じて Accept を指定してください。") }
            $encoding = [Text.Encoding]::UTF8
            $media = $null
            if ($type) {
                if ($type -match '[\r\n]' -or -not [Net.Http.Headers.MediaTypeHeaderValue]::TryParse($type, [ref]$media)) {
                    throw [IO.InvalidDataException]::new('Content-Type の形式を確認してください。')
                }
                if ($media.CharSet) {
                    try { $encoding = [Text.Encoding]::GetEncoding($media.CharSet.Trim('"')) }
                    catch [ArgumentException] { throw [IO.InvalidDataException]::new('Content-Type の文字コードを確認してください。') }
                }
            }
            $encoder = $encoding.Clone()
            $encoder.EncoderFallback = [Text.EncoderFallback]::ExceptionFallback
            $message.Content = [Net.Http.ByteArrayContent]::new($encoder.GetBytes($Request.Body))
            $message.Content.Headers.ContentType = $media
        }

        foreach ($item in $headers) {
            if ($item.Name -eq 'Authorization' -and ($Request.Auth -ne 'なし' -or $message.Headers.Contains('Authorization'))) {
                throw [IO.InvalidDataException]::new('Authorization は認証タブまたはヘッダーに 1 つだけ指定してください。')
            }
            try {
                if ($item.Name -like 'Content-*' -and $null -ne $message.Content) {
                    $message.Content.Headers.Add($item.Name, $item.Value)
                } else {
                    $message.Headers.Add($item.Name, $item.Value)
                }
            } catch {
                throw [IO.InvalidDataException]::new("ヘッダーの $($item.Line) 行目の名前・値・メソッドの組み合わせを確認してください。")
            }
        }

        if ($Request.Auth -ne 'なし') {
            if (-not $Request.Secret) { throw [IO.InvalidDataException]::new('認証タブでトークンまたはパスワードを入力してください。') }
            switch ($Request.Auth) {
                'Basic' {
                    if (-not $Request.User -or $Request.User -match '[:\r\n]') { throw [IO.InvalidDataException]::new('Basic 認証のユーザー名を確認してください。') }
                    $credential = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Request.User + ':' + $Request.Secret))
                }
                'Bearer' {
                    if ($Request.Secret -match '\s') { throw [IO.InvalidDataException]::new('Bearer のトークンを空白なしで指定してください。') }
                    $credential = $Request.Secret
                }
                default { throw [IO.InvalidDataException]::new('認証方式を確認してください。') }
            }
            $message.Headers.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new($Request.Auth, $credential)
        }
        return $message
    } catch {
        $message.Dispose()
        throw
    }
}

function Get-ApiHeaderMap {
    param($Message)
    $values = [ordered]@{}
    foreach ($item in $Message.Headers) { $values[$item.Key] = $item.Value -join ', ' }
    if ($null -ne $Message.Content) {
        foreach ($item in $Message.Content.Headers) { $values[$item.Key] = $item.Value -join ', ' }
    }
    return $values
}

function Resolve-ApiHost {
    param([uri]$Uri, [int]$Timeout, [Threading.CancellationToken]$Token = [Threading.CancellationToken]::None)
    $dns = [pscustomobject]@{
        Name = $Uri.IdnHost; State = '未実施'; Addresses = @(); Ms = $null; Error = ''
    }
    if (!$Timeout) { return $dns }
    $ip = $null
    if ([ipaddress]::TryParse($dns.Name, [ref]$ip)) {
        $dns.State = 'IP 直接指定'
        $dns.Addresses = @($ip.IPAddressToString)
        return $dns
    }

    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $task = [Net.Dns]::GetHostAddressesAsync($dns.Name)
        if (!$task.Wait($Timeout * 1000, $Token)) {
            $dns.State = '失敗'
            $dns.Error = 'タイムアウト'
        } else {
            $dns.Addresses = @($task.Result | ForEach-Object { $_.IPAddressToString } | Select-Object -Unique)
            if ($dns.Addresses.Count) { $dns.State = '成功' }
            else { $dns.State = '失敗'; $dns.Error = 'アドレスなし' }
        }
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($Token.IsCancellationRequested) { $dns.State = '中止' }
        elseif ($cause -is [Net.Sockets.SocketException]) {
            $dns.State = '失敗'
            $dns.Error = [string]$cause.SocketErrorCode
        } else { throw }
    } finally {
        $dns.Ms = $clock.ElapsedMilliseconds
    }
    return $dns
}

function Convert-ApiResponse {
    param($Result, [byte[]]$Bytes, $Media, [string]$ContentEncoding)
    $Result.Bytes = $Bytes.Length
    if (!$Bytes.Length) { return }
    if (($ContentEncoding -and $ContentEncoding -ne 'identity') -or
        $Media.MediaType -match '^(image/(?!svg)|audio/|video/|application/(octet-stream|zip|pdf|gzip|protobuf))') {
        $Result.Encoding = 'Base64'
        $Result.Body = [Convert]::ToBase64String($Bytes)
        return
    }

    $encoding = [Text.Encoding]::UTF8
    if ($Media.CharSet) {
        try { $encoding = [Text.Encoding]::GetEncoding($Media.CharSet.Trim('"')) }
        catch [ArgumentException] { $Result.CharsetWarning = $true }
    } elseif ($Bytes.Length -ge 2) {
        if ($Bytes[0] -eq 255 -and $Bytes[1] -eq 254) { $encoding = [Text.Encoding]::Unicode }
        if ($Bytes[0] -eq 254 -and $Bytes[1] -eq 255) { $encoding = [Text.Encoding]::BigEndianUnicode }
    }
    $Result.Encoding = $encoding.WebName
    $Result.Body = $encoding.GetString($Bytes).TrimStart([char]0xfeff)
    if ($Result.Body.Contains([char]0xfffd)) { $Result.CharsetWarning = $true }
}

function Invoke-ApiHttp {
    param($Message, $Result, [int]$Timeout, [Threading.CancellationToken]$Token)

    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseCookies = $false
    $handler.AutomaticDecompression = [Net.DecompressionMethods]'GZip, Deflate'
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [Threading.Timeout]::InfiniteTimeSpan
    $source = [Threading.CancellationTokenSource]::CreateLinkedTokenSource($Token, [Threading.CancellationToken]::None)
    $source.CancelAfter($Timeout * 1000)
    $response = $null
    $data = [IO.MemoryStream]::new()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $Result.Sent = $true
    try {
        $send = $client.SendAsync($Message, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $source.Token)
        $send.Wait($source.Token)
        $response = $send.Result
        $Result.HeaderMs = $clock.ElapsedMilliseconds
        $Result.Code = [int]$response.StatusCode
        $Result.ResponseHeaders = Get-ApiHeaderMap $response

        # .NET Framework のストリームは ReadAsync の中止を即時に処理しないことがある。
        # 本文を待つ時間にも同じ期限を適用し、1 バイト余分に読んで上限ちょうどと区別する。
        $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $buffer = [byte[]]::new(16384)
        $limit = 2MB
        while ($data.Length -le $limit) {
            $read = $stream.ReadAsync($buffer, 0, [Math]::Min($buffer.Length, [int]($limit + 1 - $data.Length)), $source.Token)
            $read.Wait($source.Token)
            if (!$read.Result) { break }
            $data.Write($buffer, 0, $read.Result)
        }
        if ($data.Length -gt $limit) {
            $data.SetLength($limit)
            $Result.Truncated = $true
        }
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($Token.IsCancellationRequested) { $Result.Error = 'Canceled' }
        elseif ($source.IsCancellationRequested) { $Result.Error = 'Timeout' }
        elseif ($cause -is [Net.Sockets.SocketException]) { $Result.Error = [string]$cause.SocketErrorCode }
        elseif ($cause -is [System.Security.Authentication.AuthenticationException]) { $Result.Error = 'TLS' }
        elseif ($cause -is [Net.WebException]) { $Result.Error = [string]$cause.Status }
        elseif ($cause -is [Net.Http.HttpRequestException] -or $cause -is [IO.IOException]) { $Result.Error = $cause.GetType().Name }
        else { throw }
    } finally {
        $Result.HttpMs = $clock.ElapsedMilliseconds
        try {
            if ($null -ne $response) {
                Convert-ApiResponse -Result $Result -Bytes $data.ToArray() -Media $response.Content.Headers.ContentType `
                    -ContentEncoding ($response.Content.Headers.ContentEncoding -join ',')
            }
        } finally {
            $data.Dispose()
            if ($null -ne $response) { $response.Dispose() }
            $client.Dispose()
            $source.Dispose()
        }
    }
}

function Invoke-ApiCheck {
    param($Request, [switch]$DnsOnly, [Threading.CancellationToken]$Token = [Threading.CancellationToken]::None)
    if ($Request.Timeout -notmatch '^[0-9]{1,3}$' -or [int]$Request.Timeout -notin 1..300) {
        throw [IO.InvalidDataException]::new('タイムアウトには 1 ～ 300 秒の整数を指定してください。')
    }
    $message = $null
    if ($DnsOnly) {
        $uri = Get-ApiUri $Request.Url
    } else {
        $uri = Get-ApiUri $Request.Url $Request.Query
        $message = ConvertTo-ApiMessage $Request $uri
    }
    try {
        $result = [pscustomobject]@{
            Started = [datetime]::Now; Uri = $uri; Method = $Request.Method; Timeout = [int]$Request.Timeout
            DnsOnly = $DnsOnly.IsPresent; Dns = $null; Sent = $false; Error = ''
            RequestHeaders = [ordered]@{}; ResponseHeaders = [ordered]@{}
            Code = $null; HttpMs = $null; HeaderMs = $null
            Bytes = $null; Body = ''; Encoding = ''; CharsetWarning = $false; Truncated = $false
            Findings = @()
        }
        $dnsTimeout = 0
        if ($DnsOnly -or $Request.CheckDns) { $dnsTimeout = [Math]::Min(10, $result.Timeout) }
        $result.Dns = Resolve-ApiHost -Uri $uri -Timeout $dnsTimeout -Token $Token
        if (!$DnsOnly -and $result.Dns.State -notin '失敗','中止') {
            if ($Token.IsCancellationRequested) { $result.Error = 'Canceled' }
            else {
                $result.RequestHeaders = Get-ApiHeaderMap $message
                Invoke-ApiHttp -Message $message -Result $result -Timeout $result.Timeout -Token $Token
            }
        }
        $result.Findings = @(Get-ApiAnalysis $result)
        return $result
    } finally {
        if ($null -ne $message) { $message.Dispose() }
    }
}
