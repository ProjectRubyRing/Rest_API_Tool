#requires -Version 5.1
Add-Type -AssemblyName System.Net.Http
. (Join-Path $PSScriptRoot 'Analysis.ps1')

function Get-ApiEncoding {
    param([string]$Name)
    # Java や古いサーバーが使う名前には、.NET Framework が知らないものがある。
    $label = $Name.Trim(' "''')
    switch -Regex ($label) {
        '^utf8$' { $label = 'utf-8'; break }
        '^(windows-31j|cswindows31j|cp932|ms932|x-ms-cp932)$' { $label = 'shift_jis'; break }
        '^(eucjp|x-euc-jp)$' { $label = 'euc-jp'; break }
    }
    [Text.Encoding]::GetEncoding($label)
}

function Get-ApiUri {
    param([string]$Url, [string]$Query)

    $Url = $Url.Trim()
    $uri = $null
    if ($Url -match '[\x00-\x20\\#]|^https?://[^/?]*@' -or $Url -notmatch '^https?://' -or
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
        try { [Uri]::EscapeDataString($pair[0].Trim()) + '=' + [Uri]::EscapeDataString($pair[1]) }
        catch { throw [IO.InvalidDataException]::new("クエリの $lineNo 行目を URL に変換できません。長すぎる値や壊れた文字がないか確認してください。") }
    }
    if ($extra) {
        $separator = '?'
        if ($uri.Query) { $separator = '&' }
        if ($uri.Query -eq '?' -or ($uri.Query -and $Url.EndsWith('&'))) { $separator = '' }
        if (-not [Uri]::TryCreate($Url + $separator + ($extra -join '&'), [UriKind]::Absolute, [ref]$uri)) {
            throw [IO.InvalidDataException]::new('クエリを加えた URL が長すぎます。クエリを短くするか、API が対応していれば POST の本文で送ってください。')
        }
    }
    return $uri
}

function Get-ApiRequestUri {
    param([uri]$Uri)
    # 日本語のホスト名は、そのままだと Host ヘッダーで文字化けするため、通信には Punycode を使う。
    if ($Uri.HostNameType -ne 'Dns' -or $Uri.IdnHost -eq $Uri.Host) { return $Uri }
    $builder = [UriBuilder]::new($Uri)
    $builder.Host = $Uri.IdnHost
    return $builder.Uri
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
    $message = [Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($method), (Get-ApiRequestUri $Uri))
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
            if ($value -cmatch '[^\t\x20-\x7e\xa0-\xff]') {
                throw [IO.InvalidDataException]::new("ヘッダーの $lineNo 行目に、日本語などそのままでは送れない文字があります。API の仕様に合わせてエンコードした値を入力してください。")
            }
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
                # ボディ欄で直接指定した値も、ヘッダー欄と同じ文字の制限を受ける。
                if ($type -cmatch '[^\t\x20-\x7e\xa0-\xff]') {
                    throw [IO.InvalidDataException]::new('Content-Type にそのまま送れない文字があります。改行や日本語を含めずに指定してください。')
                }
                if (-not [Net.Http.Headers.MediaTypeHeaderValue]::TryParse($type, [ref]$media)) {
                    throw [IO.InvalidDataException]::new('Content-Type の形式を確認してください。')
                }
                if (@($media.Parameters | Where-Object { $_.Name -eq 'charset' }).Count -gt 1) {
                    throw [IO.InvalidDataException]::new('Content-Type の charset は 1 つだけ指定してください。')
                }
                if ($media.CharSet) {
                    try { $encoding = Get-ApiEncoding $media.CharSet }
                    catch [ArgumentException] { throw [IO.InvalidDataException]::new('Content-Type の charset に指定した文字コードには対応していません。') }
                }
            }
            $encoder = $encoding.Clone()
            $encoder.EncoderFallback = [Text.EncoderFallback]::ExceptionFallback
            try { $content = $encoder.GetBytes($Request.Body) }
            catch [Text.EncoderFallbackException] {
                throw [IO.InvalidDataException]::new("ボディに、文字コード $($encoding.WebName) では送れない文字があります。文字を直すか、Content-Type の charset を変更してください。")
            }
            $message.Content = [Net.Http.ByteArrayContent]::new($content)
            $message.Content.Headers.ContentType = $media
        }

        $hasAuthorization = $Request.Auth -ne 'なし'
        foreach ($item in $headers) {
            if ($item.Name -eq 'Authorization') {
                if ($hasAuthorization) { throw [IO.InvalidDataException]::new('Authorization は認証タブまたはヘッダーに 1 つだけ指定してください。') }
                $hasAuthorization = $true
            }
            # 独自の Authorization や引用符のない ETag なども、ライブラリの書式検査で断らず入力どおりに送る。
            $target = $message.Headers
            $added = $target.TryAddWithoutValidation($item.Name, $item.Value)
            if (!$added -and $null -ne $message.Content) {
                $target = $message.Content.Headers
                $added = $target.TryAddWithoutValidation($item.Name, $item.Value)
            }
            if (!$added -or !$target.Contains($item.Name)) {
                throw [IO.InvalidDataException]::new("ヘッダーの $($item.Line) 行目は送信できません。値が空でないか、このメソッドで使えるヘッダーかを確認してください。")
            }
        }
        # 応答は自分で展開する。利用者が指定した Accept-Encoding は書き換えない。
        if (!$message.Headers.Contains('Accept-Encoding')) {
            $null = $message.Headers.TryAddWithoutValidation('Accept-Encoding', 'gzip, deflate')
        }
        # 100 Continue に応じないサーバーでは、本文の送信前に最大 350 ms 待たされるため使わない。
        $message.Headers.ExpectContinue = $false

        if ($Request.Auth -ne 'なし') {
            if (-not $Request.Secret) { throw [IO.InvalidDataException]::new('認証タブでトークンまたはパスワードを入力してください。') }
            switch ($Request.Auth) {
                'Basic' {
                    if (-not $Request.User -or $Request.User -match '[:\r\n]') { throw [IO.InvalidDataException]::new('Basic 認証のユーザー名を確認してください。') }
                    $credential = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Request.User + ':' + $Request.Secret))
                }
                'Bearer' {
                    if ($Request.Secret -cnotmatch '^[\x21-\x7e]+\z') { throw [IO.InvalidDataException]::new('Bearer のトークンは、先頭の Bearer を除き、空白や全角文字を含めずに入力してください。') }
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

function Get-ApiResponseHeader {
    param($Response)
    $values = Get-ApiHeaderMap $Response
    # 日本語を UTF-8 のまま入れるサーバーがある。.NET は 1 バイトずつ読むため、読めるものは戻す。
    $strict = [Text.UTF8Encoding]::new($false, $true)
    # 応答に Keys というヘッダーがある場合も、辞書のキー一覧を取得する。
    foreach ($name in @($values.get_Keys())) {
        if ($values[$name] -cmatch '[\x80-\xff]' -and $values[$name] -cnotmatch '[^\x00-\xff]') {
            try { $values[$name] = $strict.GetString([Text.Encoding]::GetEncoding(28591).GetBytes($values[$name])) }
            catch [Text.DecoderFallbackException] { continue }
        }
    }
    return $values
}

function Resolve-ApiHost {
    param([uri]$Uri, [int]$Timeout, [Threading.CancellationToken]$Token = [Threading.CancellationToken]::None)
    $dns = [pscustomobject]@{
        Name = $Uri.IdnHost; State = '未実施'; Addresses = @(); Ms = $null; Error = ''
    }
    if ($Token.IsCancellationRequested) { $dns.State = '中止'; return $dns }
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

function Expand-ApiBody {
    param([byte[]]$Bytes, [string]$Coding, [int]$Limit, [int]$Count = $Bytes.Length, [switch]$Probe)
    $source = [IO.MemoryStream]::new($Bytes, 0, $Count, $false)
    $plain = [IO.MemoryStream]::new()
    $stream = $null
    $failed = $false
    try {
        if ($Coding -match 'gzip$') { $stream = [IO.Compression.GZipStream]::new($source, [IO.Compression.CompressionMode]::Decompress) }
        else {
            # deflate は zlib 形式が仕様どおりだが、2 バイトの見出しを付けないサーバーもある。
            if ($Count -ge 2 -and ($Bytes[0] -band 15) -eq 8 -and ($Bytes[0] * 256 + $Bytes[1]) % 31 -eq 0) { $source.Position = 2 }
            $stream = [IO.Compression.DeflateStream]::new($source, [IO.Compression.CompressionMode]::Decompress)
        }
        $buffer = [byte[]]::new(65536)
        try {
            while ($plain.Length -le $Limit) {
                $read = $stream.Read($buffer, 0, [Math]::Min($buffer.Length, [int]($Limit + 1 - $plain.Length)))
                if (!$read) { break }
                $plain.Write($buffer, 0, $read)
            }
        } catch [IO.InvalidDataException] { $failed = $true }
        # 受信中は上限を超えたときだけ結果を返す。途中のデータはコピーしない。
        if ($Probe -and $plain.Length -le $Limit) { return }
        # .NET Framework の GZipStream は末尾が欠けていても例外を出さないことがある。
        # 完全に読み終えたときだけ gzip の ISIZE（圧縮前の長さ）と照合する。
        if ($Coding -match 'gzip$' -and $plain.Length -le $Limit -and
            ($Count -lt 18 -or [BitConverter]::ToUInt32($Bytes, $Count - 4) -ne $plain.Length)) {
            $failed = $true
        }
        [pscustomobject]@{ Bytes = $plain.ToArray(); Failed = $failed }
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
        $plain.Dispose()
        $source.Dispose()
    }
}

function Test-ApiBinary {
    param([byte[]]$Bytes, $Media)
    $type = $Media.MediaType
    if ($type -match '^(image/(?!svg)|audio/|video/|font/|application/(octet-stream|zip|pdf|gzip|protobuf))') { return $true }
    if ($type -match '^text/|[/+](json|xml)$' -or $Media.CharSet) { return $false }
    if ([BitConverter]::ToString($Bytes, 0, [Math]::Min($Bytes.Length, 4)) -match '^(FF-FE|FE-FF|00-00-FE-FF|EF-BB-BF)') { return $false }
    # Excel など種類の多い形式は、テキストに現れない 0 のバイトで見分ける。
    return [Array]::IndexOf($Bytes, [byte]0, 0, [Math]::Min($Bytes.Length, 8192)) -ge 0
}

function Find-ApiEncoding {
    param([byte[]]$Bytes, $Media)
    $found = [pscustomobject]@{ Encoding = $null; Unsupported = '' }
    # BOM は charset の指定より確実なため、先に調べる。
    $head = [BitConverter]::ToString($Bytes, 0, [Math]::Min($Bytes.Length, 4))
    if ($head.StartsWith('EF-BB-BF')) { $found.Encoding = [Text.Encoding]::UTF8 }
    elseif ($head -eq 'FF-FE-00-00') { $found.Encoding = [Text.Encoding]::UTF32 }
    elseif ($head -eq '00-00-FE-FF') { $found.Encoding = [Text.UTF32Encoding]::new($true, $true) }
    elseif ($head.StartsWith('FF-FE')) { $found.Encoding = [Text.Encoding]::Unicode }
    elseif ($head.StartsWith('FE-FF')) { $found.Encoding = [Text.Encoding]::BigEndianUnicode }
    elseif ($Media.CharSet) {
        try { $found.Encoding = Get-ApiEncoding $Media.CharSet }
        catch [ArgumentException] { $found.Unsupported = $Media.CharSet.Trim('"') }
    }
    if ($found.Encoding) { return $found }

    # ヘッダーで分からなければ、XML 宣言と HTML の meta にある指定を使う。
    $found.Encoding = [Text.Encoding]::UTF8
    $start = [Text.Encoding]::ASCII.GetString($Bytes, 0, [Math]::Min($Bytes.Length, 1024))
    if ($start -match '^\s*<\?xml\s[^>]*?\bencoding\s*=\s*["'']([\w.:-]+)' -or
        ($start -match '^\s*<(!DOCTYPE\s+html|html\b)' -and $start -match '<meta\s[^>]*?\bcharset\s*=\s*["'']?([\w.:-]+)')) {
        try {
            $declared = Get-ApiEncoding $Matches[1]
            if ($declared.GetByteCount('<') -eq 1) { $found.Encoding = $declared }
        } catch [ArgumentException] { $found.Unsupported = $Matches[1] }
    }
    return $found
}

function ConvertFrom-ApiText {
    param([byte[]]$Bytes, [Text.Encoding]$Encoding, [bool]$Complete)
    if ($Complete) { return $Encoding.GetString($Bytes) }
    # 途中で切れた本文では、末尾に残った 1 文字の一部を文字化けとして表示しない。
    $chars = [char[]]::new($Encoding.GetMaxCharCount($Bytes.Length))
    $count = $Encoding.GetDecoder().GetChars($Bytes, 0, $Bytes.Length, $chars, 0, $false)
    return [string]::new($chars, 0, $count)
}

function Convert-ApiResponse {
    param($Result, [byte[]]$Bytes, $Media, [string]$ContentEncoding, $Expanded, [switch]$InputTruncated)
    $limit = 2MB
    $Result.ReceivedBytes = $Bytes.Length
    $Result.Truncated = $InputTruncated.IsPresent
    $binary = $false
    if ($Bytes.Length -and $ContentEncoding) {
        if ($ContentEncoding -in 'gzip','x-gzip','deflate') {
            if (!$Expanded) { $Expanded = Expand-ApiBody $Bytes $ContentEncoding $limit }
            if ($Expanded.Failed -and !$Result.Truncated -and !$Result.Error) { $Result.ExpandFailed = $ContentEncoding }
            if ($Expanded.Bytes.Length -or !$Expanded.Failed) {
                $Bytes = $Expanded.Bytes
                $Result.Expanded = $ContentEncoding
            } else {
                # 圧縮されていない本文に Content-Encoding だけが付いた場合は、そのまま読める。
                try { $binary = [Text.UTF8Encoding]::new($false, $true).GetString($Bytes).Contains("`0") }
                catch [Text.DecoderFallbackException] { $binary = $true }
            }
        } else { $binary = $true }
    }
    if ($Bytes.Length -gt $limit) {
        $Result.Truncated = $true
        [Array]::Resize([ref]$Bytes, $limit)
    }
    $Result.Bytes = $Bytes.Length
    if (!$Bytes.Length) { return }
    if ($binary -or (Test-ApiBinary $Bytes $Media)) {
        $Result.Encoding = 'Base64'
        $Result.Body = [Convert]::ToBase64String($Bytes)
        return
    }

    $charset = Find-ApiEncoding $Bytes $Media
    $Result.CharsetUnsupported = $charset.Unsupported
    $Result.Encoding = $charset.Encoding.WebName
    # 本文に元から含まれる U+FFFD と、変換に失敗した文字を区別する。
    $encoding = $charset.Encoding.Clone()
    $encoding.DecoderFallback = [Text.DecoderFallback]::ExceptionFallback
    $complete = !($Result.Truncated -or $Result.Error -or $Result.ExpandFailed)
    try { $text = ConvertFrom-ApiText $Bytes $encoding $complete }
    catch [Text.DecoderFallbackException] {
        $Result.CharsetWarning = $true
        $encoding.DecoderFallback = [Text.DecoderReplacementFallback]::new('�')
        $text = ConvertFrom-ApiText $Bytes $encoding $complete
    }
    $Result.Body = $text.TrimStart([char]0xfeff)
}

function Get-ApiErrorCode {
    param([Exception]$Exception)
    $code = ''
    for ($cause = $Exception; $cause; $cause = $cause.InnerException) {
        if ($cause -is [Net.Sockets.SocketException]) { return [string]$cause.SocketErrorCode }
        if ($cause -is [Security.Authentication.AuthenticationException]) { return 'TLS' }
        if ($cause -is [Net.WebException] -and $cause.Status -ne 'UnknownError') { $code = [string]$cause.Status }
    }
    if (!$code) { $code = $Exception.GetBaseException().GetType().Name }
    return $code
}

function Set-ApiTlsPolicy {
    param([Net.Http.HttpClientHandler]$Handler, [ValidateSet('Default','Strict','BestEffort')][string]$Mode)

    # TLS のコールバックは PowerShell の実行環境がないスレッドでも動く必要がある。
    if (!('RestApiTool.TlsPolicy' -as [type])) {
        Add-Type -LiteralPath (Join-Path $PSScriptRoot 'TlsPolicy.cs') -ReferencedAssemblies System.Net.Http.dll -ErrorAction Stop
    }
    # 既定では .NET の設定を引き継ぐ。ベストエフォートでも失効確認自体は実施する。
    if ($Mode -ne 'Default') { $Handler.CheckCertificateRevocationList = $true }
    [RestApiTool.TlsPolicy]::new($Handler, $Mode -eq 'BestEffort')
}

function Invoke-ApiHttp {
    param($Message, $Result, [int]$Timeout, [Threading.CancellationToken]$Token)

    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseCookies = $false
    $tls = $null
    if ($Message.RequestUri.Scheme -eq 'https') {
        try { $tls = Set-ApiTlsPolicy $handler $Result.RevocationMode }
        catch {
            $handler.Dispose()
            throw [IO.InvalidDataException]::new("HTTPS の証明書検証を準備できませんでした（$($_.Exception.GetBaseException().GetType().Name)）。lib\TlsPolicy.cs と .NET Framework の実行環境を確認してください。")
        }
    }
    $client = [Net.Http.HttpClient]::new($handler)
    $client.Timeout = [Threading.Timeout]::InfiniteTimeSpan
    $source = [Threading.CancellationTokenSource]::CreateLinkedTokenSource($Token, [Threading.CancellationToken]::None)
    $source.CancelAfter($Timeout * 1000)
    $response = $null
    $media = $null
    $coding = ''
    $expanded = $null
    $limit = $wireLimit = 2MB
    $data = [IO.MemoryStream]::new()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $Result.Sent = $true
    # ここから先は送信済みの可能性がある。何が起きても結果を残し、未送信と誤解させない。
    try {
        try {
            $send = $client.SendAsync($Message, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $source.Token)
            $send.Wait($source.Token)
            $response = $send.Result
            $Result.HeaderMs = $clock.ElapsedMilliseconds
            $Result.Code = [int]$response.StatusCode
            $Result.ResponseHeaders = Get-ApiResponseHeader $response
            $media = $response.Content.Headers.ContentType
            # aws-chunked は S3 の転送用の印で、本文の圧縮形式ではない。
            $coding = @($response.Content.Headers.ContentEncoding | Where-Object { $_ -notin 'identity','aws-chunked' }) -join ','

            # .NET Framework のストリームは ReadAsync の中止を即時に処理しないことがある。
            # 本文を待つ時間にも同じ期限を適用し、1 バイト余分に読んで上限ちょうどと区別する。
            $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $buffer = [byte[]]::new(65536)
            $compressed = $coding -in 'gzip','x-gzip','deflate'
            # 圧縮で少し大きくなるデータも、展開後の 2 MiB まで保持できるようにする。
            if ($compressed) { $wireLimit += 64KB }
            $probe = 64KB
            while ($data.Length -le $wireLimit) {
                $read = $stream.ReadAsync($buffer, 0, [Math]::Min($buffer.Length, [int]($wireLimit + 1 - $data.Length)), $source.Token)
                $read.Wait($source.Token)
                if (!$read.Result) { break }
                $data.Write($buffer, 0, $read.Result)
                if ($compressed -and $data.Length -ge $probe -and $data.Length -lt $wireLimit -and
                    $data.Length -ne $response.Content.Headers.ContentLength) {
                    # 展開後に上限を超えると分かった時点で、残りの受信をやめる。
                    $expanded = Expand-ApiBody $data.GetBuffer() $coding $limit -Count $data.Length -Probe
                    if ($expanded) { break }
                    $probe *= 2
                }
            }
        } catch {
            if ($Token.IsCancellationRequested) { $Result.Error = 'Canceled' }
            elseif ($source.IsCancellationRequested) { $Result.Error = 'Timeout' }
            else {
                $Result.Error = Get-ApiErrorCode $_.Exception
                if ($tls -and !$response) {
                    # 例外メッセージには URL などが含まれるため、Windows のコードだけを記録する。
                    for ($cause = $_.Exception; $cause; $cause = $cause.InnerException) {
                        if ($cause -is [ComponentModel.Win32Exception] -and $cause -isnot [Net.Sockets.SocketException]) {
                            $Result.WindowsError = '0x{0:X8}' -f $cause.NativeErrorCode
                            break
                        }
                    }
                }
            }
        }
        $Result.HttpMs = $clock.ElapsedMilliseconds
        if ($tls) { $Result.Tls = $tls.Result }
        if ($null -ne $response) {
            try {
                Convert-ApiResponse -Result $Result -Bytes $data.ToArray() -Media $media -ContentEncoding $coding `
                    -Expanded $expanded -InputTruncated:($data.Length -gt $wireLimit)
            }
            catch { if (!$Result.Error) { $Result.Error = Get-ApiErrorCode $_.Exception } }
        }
    } finally {
        $data.Dispose()
        if ($null -ne $response) { $response.Dispose() }
        $client.Dispose()
        $source.Dispose()
    }
}

function Invoke-ApiCheck {
    param($Request, [switch]$DnsOnly, [Threading.CancellationToken]$Token = [Threading.CancellationToken]::None)
    if ($Request.Timeout -notmatch '^[0-9]{1,3}\z' -or [int]$Request.Timeout -lt 1 -or [int]$Request.Timeout -gt 300) {
        throw [IO.InvalidDataException]::new('タイムアウトには 1 ～ 300 秒の整数を指定してください。')
    }
    $message = $null
    $mode = $null
    if ($DnsOnly) {
        $uri = Get-ApiUri $Request.Url
    } else {
        $uri = Get-ApiUri $Request.Url $Request.Query
        if ($uri.Scheme -eq 'https') {
            $mode = $Request.RevocationMode
            if ($null -eq $mode) { $mode = 'Default' }
            if ($mode -isnot [string] -or $mode -cnotin 'Default','Strict','BestEffort') {
                throw [IO.InvalidDataException]::new('HTTPS の失効確認方法を一覧から選択してください。')
            }
        }
        $message = ConvertTo-ApiMessage $Request $uri
    }
    try {
        $result = [pscustomobject]@{
            Started = [datetime]::Now; Uri = $uri; Method = $Request.Method; Timeout = [int]$Request.Timeout
            DnsOnly = $DnsOnly.IsPresent; Dns = $null; Sent = $false; Error = ''
            RevocationMode = $mode; Tls = $null; WindowsError = ''
            RequestHeaders = [ordered]@{}; ResponseHeaders = [ordered]@{}
            Code = $null; HttpMs = $null; HeaderMs = $null
            Bytes = $null; ReceivedBytes = $null; Expanded = ''; ExpandFailed = ''
            Body = ''; Encoding = ''; CharsetWarning = $false; CharsetUnsupported = ''; Truncated = $false
            Findings = @()
        }
        $dnsTimeout = 0
        if ($DnsOnly -or $Request.CheckDns) { $dnsTimeout = [Math]::Min(10, $result.Timeout) }
        $result.Dns = Resolve-ApiHost -Uri $uri -Timeout $dnsTimeout -Token $Token
        if ($result.Dns.State -eq '中止' -or ($Token.IsCancellationRequested -and $result.Dns.State -ne '失敗')) {
            $result.Error = 'Canceled'
        } elseif (!$DnsOnly -and $result.Dns.State -ne '失敗') {
            $result.RequestHeaders = Get-ApiHeaderMap $message
            Invoke-ApiHttp -Message $message -Result $result -Timeout $result.Timeout -Token $Token
        }
        try { $result.Findings = @(Get-ApiAnalysis $result) }
        catch {
            $result.Findings = @(Write-ApiFinding -Level '注意' -Fact '応答の分析を完了できませんでした。' -Cause "分析中に想定外のエラー（$($_.Exception.GetBaseException().GetType().Name)）が起きました。送受信の結果には影響しません。" -Next 'ステータス、ヘッダー、本文を直接確認してください。')
        }
        return $result
    } finally {
        if ($null -ne $message) { $message.Dispose() }
    }
}
