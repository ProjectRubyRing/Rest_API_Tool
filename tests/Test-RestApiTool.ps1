#requires -Version 5.1
$ErrorActionPreference = 'Stop'
$base = Split-Path $PSScriptRoot -Parent
. (Join-Path $base 'RestApiTool.ps1')
. (Join-Path $base 'lib\Api.ps1')
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem

$count = 0
function Assert-ApiTest {
    param([bool]$Condition, [string]$Description)
    if (!$Condition) { throw "失敗　$Description" }
    $script:count++
    Write-Output "OK  $Description"
}

function Assert-ApiCase {
    param([string]$Description, [scriptblock]$Run)
    $passed = & $Run
    Assert-ApiTest ($passed -is [bool] -and $passed) $Description
}

function Get-InputMessage {
    param([scriptblock]$Run)
    try { $null = & $Run; '' } catch [IO.InvalidDataException] { $_.Exception.GetBaseException().Message }
}

function Assert-InvalidInput {
    param([scriptblock]$Run, [string]$Description)
    $blocked = $false
    try { $null = & $Run } catch [IO.InvalidDataException] { $blocked = $true }
    Assert-ApiTest $blocked $Description
}

function Get-TestRequest {
    param([string]$Route)
    [pscustomobject]@{
        Url = "$endpoint/$Route"; Query = ''; Method = 'GET'; Timeout = '5'; CheckDns = $true
        Headers = ''; ContentType = 'application/json'; Body = ''; Auth = 'なし'; User = ''; Secret = ''
    }
}

function Get-TestTlsValidation {
    param([string[]]$Flags, [string]$Errors = 'RemoteCertificateChainErrors', [string]$Mode = 'BestEffort')
    $statuses = foreach ($flag in $Flags) {
        $status = [Security.Cryptography.X509Certificates.X509ChainStatus]::new()
        $status.Status = $flag
        $status
    }
    $handler = [Net.Http.HttpClientHandler]::new()
    try {
        $policy = Set-ApiTlsPolicy $handler $Mode
        $null = $policy.Validate($Errors, @($statuses))
        $policy.Result
    } finally { $handler.Dispose() }
}

function Invoke-TestTlsCheck {
    param($Request, $Validation, [string]$Failure, [string]$WindowsError)
    # 接続先に送信せず、失効確認後の切断や HTTP 成功を再現する。
    function Invoke-ApiHttp {
        param($Message, $Result, $Timeout, $Token)
        $Result.Sent = $true
        $Result.Tls = $Validation
        $Result.Error = $Failure
        $Result.WindowsError = $WindowsError
        if (!$Failure) { $Result.Code = 204; $Result.Bytes = $Result.ReceivedBytes = 0 }
    }
    Invoke-ApiCheck $Request
}

function Get-TestSheet {
    param($FilePath, $Part)
    $archive = [IO.Compression.ZipFile]::OpenRead($FilePath)
    try {
        $doc = [xml]::new()
        $inputStream = $archive.GetEntry("xl/$Part.xml").Open()
        try { $doc.Load($inputStream) } finally { $inputStream.Dispose() }
        $doc.DocumentElement
    } finally { $archive.Dispose() }
}

function Invoke-FailedLookup {
    function Resolve-ApiHost {
        [pscustomobject]@{ Name = 'localhost'; State = '失敗'; Addresses = @(); Ms = 2; Error = 'HostNotFound' }
    }
    Invoke-ApiCheck (Get-TestRequest ok)
}

function Wait-ApiUi {
    param($Ui)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while ($Ui.Worker) {
        if ($watch.Elapsed.TotalSeconds -gt 20) { throw '画面の処理が時間内に終了しませんでした。' }
        $Ui.Window.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle)
        Start-Sleep -Milliseconds 40
    }
}

function Invoke-UiButton {
    param($Button)
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
}

$work = Join-Path $PSScriptRoot ([guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($work)
$book = Join-Path $work '結果 ファイル.xlsx'
$report = Join-Path $work '結果.txt'
$history = Join-Path $work 'history.dat'
$window = $null
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$listener.Start()
$endpoint = 'http://127.0.0.1:' + $listener.LocalEndpoint.Port
$requests = [Collections.Concurrent.ConcurrentQueue[object]]::new()
$server = [PowerShell]::Create()
$null = $server.AddCommand((Join-Path $PSScriptRoot 'Loopback.ps1')).AddArgument($listener).AddArgument($requests)
$handle = $server.BeginInvoke()
try {
    foreach ($file in (Get-ChildItem -LiteralPath $base,(Join-Path $base 'lib'),$PSScriptRoot -File -Filter '*.ps1')) {
        $issues = $tokens = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$issues)
        Assert-ApiTest (!$issues) "PowerShell 構文 $($file.Name)"
    }

    $restore = Join-Path $base 'lib\restore_ReportTemplate.ps1'
    $template = Join-Path $base 'lib\ReportTemplate.xlsx'
    & $restore -OutPath $book
    Assert-ApiTest ((Get-FileHash -LiteralPath $book).Hash -eq (Get-FileHash -LiteralPath $template).Hash) '復元したひな型と配布版のバイト単位の一致'
    [IO.File]::WriteAllText($report, 'AA==')
    Assert-InvalidInput { & $restore -Base64Path $report -OutPath $book } 'ブックでない復元データを拒否'
    Assert-ApiTest ((Get-FileHash -LiteralPath $book).Hash -eq (Get-FileHash -LiteralPath $template).Hash) '復元失敗時に既存のひな型を保護'

    $request = Get-TestRequest ok
    $request.Url = 'http://localhost:' + $listener.LocalEndpoint.Port + '/ok'
    $result = Invoke-ApiCheck $request -DnsOnly
    Assert-ApiTest ($result.Dns.State -eq '成功' -and $result.Dns.Addresses.Count -gt 0 -and !$result.Sent -and !$requests.Count) 'DNS 単独確認、HTTP 未送信'
    Export-ApiReport $result $book
    $xml = Get-TestSheet $book 'worksheets/sheet1'
    Assert-ApiTest ($xml.InnerText.Contains($result.Dns.Addresses[0]) -and $xml.InnerText.Contains('DNS 確認のみ')) 'DNS 単独の Excel'
    $result = Invoke-FailedLookup
    Assert-ApiTest (!$result.Sent -and !$requests.Count -and $result.Findings[0].Fact.Contains('HostNotFound')) '事前 DNS 失敗時の送信停止と原因記録'
    Assert-ApiCase '中止済みなら IP 直接指定でも DNS 確認の成功とせず、HTTP も送信しない' {
        $canceled = [Threading.CancellationToken]::new($true)
        $result = Invoke-ApiCheck (Get-TestRequest ok) -DnsOnly -Token $canceled
        $send = Invoke-ApiCheck (Get-TestRequest ok) -Token $canceled
        $result.Dns.State -eq '中止' -and $result.Error -eq 'Canceled' -and !$send.Sent -and !$requests.Count
    }
    Assert-InvalidInput { Get-ApiUri 'file:///C:/test' } 'HTTP 以外の拒否'
    Assert-InvalidInput { Get-ApiUri 'https://user@example.invalid/' } 'URL 認証情報の拒否'
    Assert-InvalidInput { Get-ApiUri 'https://@example.invalid/' } '空のユーザー情報を含む URL の拒否'
    Assert-InvalidInput { Get-ApiUri "$endpoint/" '=value' } 'クエリの空キー'
    $request.Body = 'x'
    Assert-InvalidInput { Invoke-ApiCheck $request } 'GET ボディの誤送信防止'
    $request.Body = ''
    $request.Headers = 'Content-Length: 123'
    Assert-InvalidInput { Invoke-ApiCheck $request } '手動の Content-Length 拒否'
    $request.Headers = "Accept: application/json`ninvalid"
    Assert-InvalidInput { Invoke-ApiCheck $request } '不正なヘッダー行'
    $request.Timeout = '0'
    Assert-InvalidInput { Invoke-ApiCheck $request } 'タイムアウトの下限'
    $request.Timeout = '301'
    Assert-InvalidInput { Invoke-ApiCheck $request } 'タイムアウトの上限'
    $request = Get-TestRequest ok
    $request.Method = 'POST'
    $request.ContentType = 'text/plain; name="東京"'
    Assert-InvalidInput { ConvertTo-ApiMessage $request $request.Url } 'ボディ欄から直接指定した Content-Type の文字も検査'
    $request.ContentType = 'text/plain; charset=utf-8; charset=shift_jis'
    Assert-InvalidInput { ConvertTo-ApiMessage $request $request.Url } 'charset の二重指定を拒否'

    # 証明書ストアを変更せず、.NET が通知する状態の組み合わせを検証する。
    $globalCallback = [Net.ServicePointManager]::ServerCertificateValidationCallback
    $globalRevocation = [Net.ServicePointManager]::CheckCertificateRevocationList
    foreach ($mode in 'Default','Strict','BestEffort') {
        $handler = [Net.Http.HttpClientHandler]::new()
        try {
            $original = $handler.CheckCertificateRevocationList
            $policy = Set-ApiTlsPolicy $handler $mode
            Assert-ApiTest ($handler.CheckCertificateRevocationList -eq ($original -or $mode -ne 'Default')) "HTTPS 失効確認の設定 $mode"
            $accepted = $handler.ServerCertificateCustomValidationCallback.Invoke($null, $null, $null, 'RemoteCertificateNotAvailable')
            Assert-ApiTest (!$accepted -and !$policy.Result.Accepted) "証明書がない接続を拒否 $mode"
        } finally { $handler.Dispose() }
    }
    Assert-ApiTest ([Net.ServicePointManager]::ServerCertificateValidationCallback -eq $globalCallback -and
        [Net.ServicePointManager]::CheckCertificateRevocationList -eq $globalRevocation) 'TLS 設定が他の通信に影響しない'
    Assert-ApiTest ((Get-TestTlsValidation -Errors None).Accepted -and (Get-TestTlsValidation -Errors None -Mode Strict).Accepted) '正常な証明書を許可'
    foreach ($flag in 'OfflineRevocation','RevocationStatusUnknown','RevocationStatusUnknown, OfflineRevocation') {
        Assert-ApiTest ((Get-TestTlsValidation $flag).Accepted -and !(Get-TestTlsValidation $flag -Mode Strict).Accepted -and
            !(Get-TestTlsValidation $flag -Mode Default).Accepted) "失効状況不明だけならベストエフォートでのみ許可 $flag"
    }
    foreach ($flag in 'Revoked','UntrustedRoot','PartialChain','NotTimeValid','NotValidForUsage','NotSignatureValid','Revoked, OfflineRevocation') {
        Assert-ApiTest (!(Get-TestTlsValidation @('RevocationStatusUnknown',$flag)).Accepted) "失効状況不明にほかのエラーが伴えば拒否 $flag"
    }
    Assert-ApiTest (!(Get-TestTlsValidation 'OfflineRevocation' 'RemoteCertificateChainErrors, RemoteCertificateNameMismatch').Accepted) 'ホスト名不一致があれば拒否'
    Assert-ApiTest (!(Get-TestTlsValidation).Accepted -and !(Get-TestTlsValidation NoError).Accepted) '原因が不明な証明書チェーンエラーは拒否'
    Assert-ApiCase '同じリクエストの再接続で失効確認の警告を消さず、新たな証明書エラーも拒否する' {
        $handler = [Net.Http.HttpClientHandler]::new()
        try {
            $policy = Set-ApiTlsPolicy $handler BestEffort
            $status = [Security.Cryptography.X509Certificates.X509ChainStatus]::new()
            $status.Status = 'OfflineRevocation'
            $policy.Validate('RemoteCertificateChainErrors', @($status)) -and
                $policy.Validate('None', @()) -and $policy.Result.RevocationUnknownOnly -and
                !$policy.Validate('RemoteCertificateNameMismatch', @()) -and !$policy.Result.Accepted
        } finally { $handler.Dispose() }
    }
    Assert-ApiCase '別スレッドで期限切れの自己署名証明書を拒否し、複数の原因を保持' {
        $handler = [Net.Http.HttpClientHandler]::new()
        $key = [Security.Cryptography.RSA]::Create(2048)
        $chain = [Security.Cryptography.X509Certificates.X509Chain]::new()
        $cert = $null
        try {
            $issuer = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=localhost', $key,
                [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
            $cert = $issuer.CreateSelfSigned([DateTimeOffset]::Now.AddHours(-2), [DateTimeOffset]::Now.AddHours(-1))
            $null = $chain.Build($cert)
            $policy = Set-ApiTlsPolicy $handler BestEffort
            $validate = $handler.ServerCertificateCustomValidationCallback
            $pending = $validate.BeginInvoke($null, $cert, $chain, 'RemoteCertificateChainErrors', $null, $null)
            !$validate.EndInvoke($pending) -and $policy.Result.ChainStatus.HasFlag([Security.Cryptography.X509Certificates.X509ChainStatusFlags]::UntrustedRoot) -and
                $policy.Result.ChainStatus.HasFlag([Security.Cryptography.X509Certificates.X509ChainStatusFlags]::NotTimeValid)
        } finally {
            $handler.Dispose()
            $chain.Dispose()
            if ($cert) { $cert.Dispose() }
            $key.Dispose()
        }
    }

    $request = Get-TestRequest ok
    $request.Url = $request.Url.Replace('http:', 'https:')
    $result = Invoke-TestTlsCheck $request $null 'ConnectionClosed'
    $text = Format-ApiReport $result
    Assert-ApiTest ($result.RevocationMode -eq 'Default' -and $text.Contains('ConnectionClosed') -and $text.Contains('失効確認が原因かは分かりません')) '従来の入力でも接続の切断を失効確認の失敗と断定しない'
    $result = Invoke-TestTlsCheck $request $null 'ReceiveFailure' '0x80092013'
    Assert-ApiTest ((Format-ApiAnalysis $result).Contains('0x80092013') -and $result.Findings.Cause.Contains('失効状況')) 'Windows が返した失効確認失敗のコードを残す'
    $request | Add-Member -NotePropertyName RevocationMode -NotePropertyValue 'invalid'
    Assert-InvalidInput { Invoke-TestTlsCheck $request } '未知の失効確認設定を拒否'
    $request.RevocationMode = 'Strict'
    $result = Invoke-TestTlsCheck $request (Get-TestTlsValidation OfflineRevocation -Mode Strict) 'TrustFailure'
    Assert-ApiTest ($result.Findings[0].Level -eq '重要' -and $result.Findings[0].Next.Contains('CRL') -and $result.Findings[0].Next.Contains('ベストエフォート')) '必須で失効確認に失敗した場合の対処を案内'
    $request.RevocationMode = 'BestEffort'
    $result = Invoke-TestTlsCheck $request (Get-TestTlsValidation @('Revoked','RevocationStatusUnknown')) 'TLS'
    Assert-ApiTest ($result.Findings[0].Cause.Contains('失効済み') -and !(Format-ApiAnalysis $result).Contains('続行')) '失効済みの証明書には続行を勧めない'
    $result = Invoke-TestTlsCheck $request (Get-TestTlsValidation -Errors None) 'ConnectionClosed'
    Assert-ApiTest ($result.Findings.Count -eq 1 -and $result.Findings[0].Cause.Contains('証明書は受け入れられています')) '証明書の受け入れ後に切断された場合を区別'
    $result = Invoke-TestTlsCheck $request (Get-TestTlsValidation RevocationStatusUnknown)
    Export-ApiReport $result $book
    $text = Format-ApiReport $result
    Assert-ApiTest ($result.Findings[0].Level -eq '注意' -and $text.Contains('HTTP 204') -and $text.Contains('RevocationStatusUnknown') -and
        (Get-TestSheet $book 'worksheets/sheet1').InnerText.Contains('ベストエフォート') -and
        (Get-TestSheet $book 'worksheets/sheet2').InnerText.Contains('失効状況')) '確認不能で続行した場合は成功時もテキストと Excel に警告'
    $result = Invoke-ApiCheck $request -DnsOnly
    Assert-ApiTest (!$result.RevocationMode -and !$result.Sent -and !$requests.Count) 'DNS 単独確認には HTTPS の設定を適用しない'

    $request = Get-TestRequest 'ok?existing=1'
    $request.Url = $request.Url.Replace('127.0.0.1','localhost')
    $request.Method = 'POST'
    $request.Query = "q=日本`r`nq=a+b &c=d`nempty="
    $request.Body = '{"name":"東京"}'
    $request.Headers = "X-Demo: urn:sample`nAccept: application/json"
    $request.Auth = 'Bearer'
    $request.Secret = [Guid]::NewGuid().ToString('N')
    $result = Invoke-ApiCheck $request
    $received = $requests.ToArray()[0]
    Assert-ApiTest ($result.Dns.State -eq '成功' -and $result.Code -eq 200 -and $result.Body.Contains('日本語の応答')) '事前 DNS と POST の日本語レスポンス'
    Assert-ApiTest ($received.Headers.Contains('POST /ok?existing=1&q=%E6%97%A5%E6%9C%AC&q=a%2Bb%20%26c%3Dd&empty= HTTP/1.1')) '既存クエリ、重複、空値、特殊文字'
    Assert-ApiTest ($received.Headers.Contains("Authorization: Bearer $($request.Secret)") -and $received.Headers.Contains('X-Demo: urn:sample') -and $received.Body -ceq $request.Body) 'Bearer、任意ヘッダー、UTF-8 ボディ'
    $request.Headers += "`nAuthorization: other"
    Assert-InvalidInput { Invoke-ApiCheck $request } '認証の二重指定'
    $request.Headers = ''
    $request.Secret += "`n"
    Assert-InvalidInput { ConvertTo-ApiMessage $request $request.Url } '末尾に改行を含む Bearer トークンを拒否'

    $request = Get-TestRequest 'error?filter=not-in-report'
    $request.CheckDns = $false
    $request.Method = 'PATCH'
    $request.Body = '{"test":1}'
    $request.Auth = 'Basic'
    $request.User = 'test'
    $request.Secret = [Guid]::NewGuid().ToString()
    $request.Headers = "Content-Type: application/merge-patch+json`nX-Api-Key: not-in-report"
    $result = Invoke-ApiCheck $request
    $received = $requests.ToArray()[1]
    Assert-ApiTest ($received.Headers.Contains('Authorization: Basic ') -and $received.Headers.Contains('Content-Type: application/merge-patch+json')) 'Basic と Content-Type の明示指定'
    Assert-ApiTest ($result.Code -eq 429 -and $result.Dns.State -eq '未実施' -and $result.Body.Contains('上限') -and $result.ResponseHeaders['Retry-After'] -eq '60') 'HTTP エラー本文、ヘッダー、DNS 無効化'
    $facts = $result.Findings.Fact -join ' '
    Assert-ApiTest ($facts.Contains('Retry-After') -and $facts.Contains('$.errors') -and $facts.Contains('$.success')) 'レート制限と JSON のエラー検出'
    Assert-ApiTest ($facts.Contains('X-Request-Id')) 'ログと照合できる ID の案内'
    $diagnostics = @(Get-JsonDiagnostic -Body '{"status":401,"error":"invalid_token"}' -Code 200 -ProblemDetails)
    Assert-ApiTest ($diagnostics[0].Fact.Contains('401') -and $diagnostics[1].Fact.Contains('invalid_token')) 'Problem Details と HTTP の不一致、認証エラーの識別'
    $message = Get-JsonDiagnostic '{"detail":"upstream timed out (private text)"}' 502
    Assert-ApiTest ($message.Fact.Contains('タイムアウト') -and !$message.Fact.Contains('private text')) '本文中の時間切れを原文の転載なしで分析'

    Export-ApiReport $result $book -IncludeBody
    Export-ApiReport $result $report
    $summary = Get-TestSheet $book 'worksheets/sheet1'
    $analysis = Get-TestSheet $book 'worksheets/sheet2'
    $headers = Get-TestSheet $book 'worksheets/sheet3'
    $body = Get-TestSheet $book 'worksheets/sheet4'
    $styles = Get-TestSheet $book 'styles'
    Assert-ApiTest ($summary.InnerText.Contains('HTTP 429') -and $analysis.InnerText.Contains('60 秒') -and $body.InnerText.Contains('上限')) 'Excel の概要・分析・本文'
    Assert-ApiTest ($headers.InnerText.Contains('test-429') -and ($summary.InnerText + $headers.InnerText) -notmatch 'not-in-report|omit-me|Basic ') 'Excel のクエリ値・認証ヘッダー・Cookie を非表示'
    Assert-ApiTest ($styles.OuterXml.Contains('Meiryo UI') -and $headers.OuterXml.Contains('state="frozen"')) 'Meiryo UI と見出し固定'
    $text = [IO.File]::ReadAllText($report)
    Assert-ApiTest ($text.Contains('HTTP 429') -and $text.Contains('DNS 結果') -and !$text.Contains('not-in-report')) 'テキスト分析レポート'
    Assert-ApiTest ($text.Contains('重要 1 件、注意 3 件') -and $summary.InnerText.Contains('重要 1 件、注意 3 件') -and !$text.Contains('呼び出し回数の上限です')) 'テキストと Excel で指摘件数が一致し、テキストには本文を含めない'
    $result.Body = '=1+1' + "`r`n" + '📝 & < > " ' + ('あ' * 33000) + '文末'
    Export-ApiReport $result $book -IncludeBody
    $xml = Get-TestSheet $book 'worksheets/sheet4'
    $parts = $xml.SelectNodes('//*[local-name()="c" and starts-with(@r,"B") and @t="inlineStr"]')
    Assert-ApiTest (($parts.InnerText -join '') -ceq $result.Body -and !$xml.SelectNodes('//*[local-name()="f"]').Count) '長文分割・改行・Unicode・数式として扱わないこと'
    Assert-ApiCase '分割位置にある絵文字と改行を保ち、制御文字と Excel 固有の表記を安全に保存' {
        $result.Body = ('a' * 574) + '📝' + ('b' * 572) + "`r`n" + ("行`n" * 31) + "`0_x000D_"
        Export-ApiReport $result $book -IncludeBody
        $xml = Get-TestSheet $book 'worksheets/sheet4'
        $rows = @($xml.sheetData.row | Select-Object -Skip 4)
        $parts = @($rows | ForEach-Object { $_.c[1].InnerText })
        $numbers = @($rows | ForEach-Object { $_.c[0].InnerText })
        ($parts -join '') -ceq $result.Body.Replace("`0_x000D_", '�_x005F_x000D_') -and
            $parts[1].StartsWith('📝') -and $parts[2].StartsWith("`r`n") -and ($numbers -join ',') -ceq (1..$parts.Count -join ',')
    }
    $result.Body = '文末'
    Export-ApiReport $result $book
    Assert-ApiTest (!(Get-TestSheet $book 'worksheets/sheet4').InnerText.Contains('文末')) '本文を除外する設定'
    $locked = [IO.File]::Open($book, 'Open', 'Read', 'None')
    $blocked = $false
    try { Export-ApiReport $result $book -IncludeBody }
    catch [IO.IOException], [UnauthorizedAccessException] { $blocked = $true }
    finally { $locked.Dispose() }
    Assert-ApiTest ($blocked -and !(Get-TestSheet $book 'worksheets/sheet4').InnerText.Contains('文末')) '使用中の出力先の保護'

    $null = Update-ApiHistory $history $request
    $beforeHash = (Get-FileHash -LiteralPath $history).Hash
    $null = Update-ApiHistory $history $request
    Assert-ApiTest ((Get-FileHash -LiteralPath $history).Hash -eq $beforeHash) '直前と同じ履歴は再暗号化・再書き込みしない'
    $loaded = @(Read-ApiHistory $history)
    Assert-ApiTest ($loaded.Count -eq 1 -and $loaded[0].Body -ceq $request.Body -and $loaded[0].Url -ceq $request.Url) '暗号化履歴の重複排除と復元'
    Assert-ApiTest (!$loaded[0].Secret -and !$loaded[0].User -and $loaded[0].Headers -notmatch 'X-Api-Key' -and ![IO.File]::ReadAllText($history).Contains('http:')) '秘密情報の履歴除外と平文保存の防止'
    foreach ($n in 1..31) {
        $request.Query = "page=$n"
        $null = Update-ApiHistory $history $request
    }
    $loaded = @(Read-ApiHistory $history)
    Assert-ApiTest ($loaded.Count -eq 30 -and $loaded[0].Query -ceq 'page=31' -and $loaded[-1].Query -ceq 'page=2') '履歴の件数上限と順番'
    Update-ApiHistory $history -Clear
    Assert-ApiTest (![IO.File]::Exists($history)) '履歴消去'
    [IO.File]::WriteAllText($history, 'invalid')
    $blocked = $false
    try { $null = Update-ApiHistory $history $request }
    catch [Security.Cryptography.CryptographicException] { $blocked = $true }
    Assert-ApiTest ($blocked -and [IO.File]::ReadAllText($history) -ceq 'invalid') '読み出せない履歴を上書きしない'
    foreach ($json in '{"Version":1}','{"Version":1,"Requests":[{"Url":"invalid"}]}') {
        $protected = [Security.Cryptography.ProtectedData]::Protect(
            [Text.Encoding]::UTF8.GetBytes($json), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        [IO.File]::WriteAllBytes($history, $protected)
        $beforeHash = (Get-FileHash -LiteralPath $history).Hash
        Assert-InvalidInput { Update-ApiHistory $history $request } '復号できても項目が壊れている履歴を拒否'
        Assert-ApiTest ((Get-FileHash -LiteralPath $history).Hash -eq $beforeHash) '形式が不正な履歴を上書きしない'
    }
    Update-ApiHistory $history -Clear

    $result = Invoke-ApiCheck (Get-TestRequest partial)
    $facts = $result.Findings.Fact -join ' '
    Assert-ApiTest ($facts.Contains('$.results[2].success') -and !$facts.Contains('.error')) '200 応答の部分失敗と空エラーの区別'
    $result = Invoke-ApiCheck (Get-TestRequest redirect)
    Assert-ApiTest ($result.Code -eq 302) 'リダイレクトを追跡しない'
    $result = Invoke-ApiCheck (Get-TestRequest invalid)
    Assert-ApiTest (($result.Findings.Fact -join ' ').Contains('JSON として解析できません')) '不完全な JSON'
    $result = Invoke-ApiCheck (Get-TestRequest html)
    Assert-ApiTest (($result.Findings.Fact -join ' ').Contains('HTML')) 'HTML 応答の検出'
    $result = Invoke-ApiCheck (Get-TestRequest empty)
    Assert-ApiTest ($result.Code -eq 204 -and $result.Bytes -eq 0 -and $result.Findings.Count -eq 1) '204 で空本文の誤検出なし'
    $request = Get-TestRequest ok
    $request.Method = 'HEAD'
    $result = Invoke-ApiCheck $request
    Assert-ApiTest ($result.Code -eq 200 -and $result.Bytes -eq 0 -and $result.Findings.Count -eq 1) 'HEAD の本文なし'
    $result = Invoke-ApiCheck (Get-TestRequest binary)
    Assert-ApiTest ($result.Encoding -eq 'Base64' -and $result.Body -ceq 'AAEC/w==') 'バイナリ応答'
    $result = Invoke-ApiCheck (Get-TestRequest gzip)
    Assert-ApiTest ($result.Body.Contains('日本語の応答') -and $result.Findings.Count -eq 1) 'gzip 展開とサイズ誤検出の防止'
    Assert-ApiCase '圧縮方式と受信サイズの記録' { $result.ResponseHeaders['Content-Encoding'] -eq 'gzip' -and $result.ReceivedBytes -eq [int]$result.ResponseHeaders['Content-Length'] -and $result.ReceivedBytes -ne $result.Bytes }
    Assert-ApiCase 'レポートで展開前の受信サイズと展開後の本文サイズを区別' {
        $text = Format-ApiReport $result
        $text.Contains("展開前の本文 (バイト): $($result.ReceivedBytes)") -and $text.Contains("保持した本文 (バイト): $($result.Bytes)")
    }
    $result = Invoke-ApiCheck (Get-TestRequest incomplete)
    Assert-ApiTest (($result.Findings.Fact -join ' ').Contains('Content-Length')) '宣言したサイズより短い応答を検出'
    $result = Invoke-ApiCheck (Get-TestRequest big)
    Assert-ApiTest ($result.Truncated -and $result.Bytes -eq 2MB) '応答サイズ上限超過'
    $result = Invoke-ApiCheck (Get-TestRequest exact)
    Assert-ApiTest (!$result.Truncated -and $result.Bytes -eq 2MB) '応答サイズ上限ちょうど'
    $request = Get-TestRequest slow
    $request.Timeout = '1'
    $result = Invoke-ApiCheck $request
    Assert-ApiTest ($result.Error -eq 'Timeout' -and $result.Code -eq 200) 'ヘッダー受信後の本文タイムアウト'
    $text = Format-ApiReport $result
    Assert-ApiTest ($text.Contains('HTTP 200') -and $text.Contains('タイムアウト') -and $text.Contains('本文は受信できませんでした') -and $text -notmatch 'HTTP 200 OK|誤った長さ') '中断した受信を成功やサーバーの長さの誤りと断定しない'

    # 送信内容が入力どおりであること
    Assert-ApiCase '入力した Accept-Encoding を書き換えない' {
        $request = Get-TestRequest ok
        $request.Headers = 'Accept-Encoding: identity'
        $null = Invoke-ApiCheck $request
        $requests.ToArray()[-1].Headers.Contains("Accept-Encoding: identity`r`n")
    }
    Assert-ApiCase '独自形式の Authorization を入力どおりに送る' {
        $request = Get-TestRequest ok
        $request.Headers = 'Authorization: AWS4-HMAC-SHA256 Credential=sample/scope, SignedHeaders=host;x-amz-date, Signature=sample'
        $null = Invoke-ApiCheck $request
        $requests.ToArray()[-1].Headers.Contains($request.Headers)
    }
    Assert-ApiCase 'POST で Expect を送らず、待ち時間を作らない' {
        $request = Get-TestRequest ok
        $request.Method = 'POST'
        $request.Body = '{}'
        $null = Invoke-ApiCheck $request
        $requests.ToArray()[-1].Headers -notmatch 'Expect:'
    }
    Assert-ApiCase '日本語のホスト名を Punycode で送る' {
        $request = Get-TestRequest ok
        $request.Url = 'https://日本語.example/a%2Fb?q=%E6%9D%B1'
        $message = ConvertTo-ApiMessage $request (Get-ApiUri $request.Url)
        try { $message.RequestUri.AbsoluteUri -ceq 'https://xn--wgv71a119e.example/a%2Fb?q=%E6%9D%B1' } finally { $message.Dispose() }
    }
    Assert-ApiCase '文字化けするヘッダー値と行の追加を拒否' {
        $request = Get-TestRequest ok
        $before = $requests.Count
        $messages = foreach ($value in '東京', ('a' + [char]0x010d + [char]0x010a + 'X-Added: 1')) {
            $request.Headers = "X-Name: $value"
            Get-InputMessage { Invoke-ApiCheck $request }
        }
        @($messages -match '1 行目').Count -eq 2 -and $requests.Count -eq $before
    }
    Assert-ApiCase '文字コードで表せないボディと長すぎるクエリの説明' {
        $request = Get-TestRequest ok
        $request.Method = 'POST'
        $request.ContentType = 'text/plain; charset=Windows-31J'
        $request.Body = '絵文字 📝'
        $first = Get-InputMessage { Invoke-ApiCheck $request }
        $second = Get-InputMessage { Get-ApiUri $request.Url ('a=' + 'x' * 70000) }
        $third = Get-InputMessage { Get-ApiUri $request.Url ((1..3000 | ForEach-Object { "key$_=" + 'v' * 30 }) -join "`n") }
        $first.Contains('shift_jis') -and $second.Contains('1 行目') -and $third.Contains('長すぎ')
    }
    foreach ($method in 'POST','DELETE') {
        Assert-ApiCase "$method は応答なしで切断されても再送しない" {
            $request = Get-TestRequest drop
            $request.Method = $method
            $before = $requests.Count
            $result = Invoke-ApiCheck $request
            $result.Sent -and $result.Error -and $requests.Count -eq $before + 1
        }
    }

    # 応答を正しく読めること
    Assert-ApiCase '展開できない gzip でもステータスと本文を残す' {
        $result = Invoke-ApiCheck (Get-TestRequest bad-gzip)
        $result.Code -eq 500 -and $result.Body.Contains('圧縮なし') -and ($result.Findings.Fact -join ' ').Contains('展開できません')
    }
    Assert-ApiCase 'zlib 形式の deflate を展開' {
        $result = Invoke-ApiCheck (Get-TestRequest deflate)
        $result.Body.Contains('日本語の応答') -and $result.Findings.Count -eq 1
    }
    Assert-ApiCase '末尾の欠けた gzip を正常な応答と判定しない' {
        $result = Invoke-ApiCheck (Get-TestRequest short-gzip)
        $result.Code -eq 200 -and $result.ExpandFailed -eq 'gzip' -and ($result.Findings.Fact -join ' ').Contains('展開できません')
    }
    Assert-ApiCase '圧縮すると 2 MiB を超える本文も展開後のサイズで判定' {
        $result = Invoke-ApiCheck (Get-TestRequest exact-gzip)
        $result.ReceivedBytes -gt 2MB -and $result.Bytes -eq 2MB -and !$result.Truncated -and !$result.ExpandFailed
    }
    Assert-ApiCase '展開後に 2 MiB を超えた本文の打ち切り' {
        $result = Invoke-ApiCheck (Get-TestRequest big-gzip)
        $result.Truncated -and $result.Bytes -eq 2MB -and !$result.ExpandFailed
    }
    foreach ($pair in @('windows-31j','髙橋①'), @('utf8','日本語'), @('utf16','東京'), @('utf32be','東京'), @('xml','東京'), @('html-meta','受付停止')) {
        Assert-ApiCase "文字コードの判定 $($pair[0])" {
            $result = Invoke-ApiCheck (Get-TestRequest $pair[0])
            $result.Body.Contains($pair[1]) -and !$result.CharsetWarning -and ($result.Findings.Fact -join ' ') -notmatch '文字コード'
        }
    }
    Assert-ApiCase '未対応の charset の代わりに使用した文字コードを正しく案内' {
        $result = Invoke-ApiCheck (Get-TestRequest unknown-charset)
        $result.Body.Contains('受付停止') -and ($result.Findings.Fact -join ' ') -match 'shift_jis' -and ($result.Findings.Fact -join ' ') -notmatch 'UTF-8'
    }
    Assert-ApiCase '本文に元からある置換文字とデコード時の置換を区別' {
        !(Invoke-ApiCheck (Get-TestRequest replacement)).CharsetWarning -and (Invoke-ApiCheck (Get-TestRequest invalid-utf8)).CharsetWarning
    }
    Assert-ApiCase '不正なバイトがある場合も、打ち切った末尾の日本語は置換しない' {
        $result = Invoke-ApiCheck (Get-TestRequest ok) -DnsOnly
        Convert-ApiResponse $result ([byte[]]@(65,0xff,66,0xe3,0x81)) $null '' -InputTruncated
        $result.CharsetWarning -and $result.Body -ceq 'A�B'
    }
    Assert-ApiCase '上限で切れた日本語を文字化けと判定しない' {
        $result = Invoke-ApiCheck (Get-TestRequest big-ja)
        $result.Truncated -and !$result.CharsetWarning -and $result.Body.EndsWith('あ')
    }
    Assert-ApiCase 'Excel などのバイナリを文字列として扱わない' { (Invoke-ApiCheck (Get-TestRequest excel)).Encoding -eq 'Base64' }

    # 分析
    Assert-ApiCase 'ログ形式のテキストを JSON の誤りとしない' { (Invoke-ApiCheck (Get-TestRequest log)).Findings.Count -eq 1 }
    Assert-ApiCase '形式が未指定のログに JSON の構文エラーを出さない' {
        $facts = (Invoke-ApiCheck (Get-TestRequest log-no-type)).Findings.Fact -join ' '
        $facts.Contains('Content-Type') -and !$facts.Contains('JSON')
    }
    Assert-ApiCase 'JSON に入った Java のスタックトレースを検出' { ((Invoke-ApiCheck (Get-TestRequest trace)).Findings.Fact -join ' ').Contains('スタックトレース') }
    Assert-ApiCase '件数の多い配列でも要素の失敗を検出' { ((Invoke-ApiCheck (Get-TestRequest many)).Findings.Fact -join ' ').Contains('$.results[2].success が false') }
    Assert-ApiCase '成功を示すエラーコードと仕様外の JSON の区別' {
        !(Get-JsonDiagnostic '{"errorCode":"0000","error":""}' 200) -and (Get-JsonDiagnostic "{'a':1}" 200).Fact.Contains('解析できません')
    }
    foreach ($sample in '{"data":{success:false}}','[{"ok":false,"n":01}]','{"x":NaN}',"{`"x`":`"a`nb`"}") {
        Assert-ApiTest ((Get-JsonDiagnostic $sample 200).Fact -like '*解析できません*') 'JSON の入れ子や値に含まれる不正な記法を検出'
    }
    Assert-ApiCase 'JSON の特殊な項目名や文字列をデータとして扱う' {
        $sample = '{"__type":"Item","Keys":"{bad:1}","count":0,"psbase":-1.2e+3,"nested":[[{"success":false}]]}'
        (Get-JsonDiagnostic $sample 200).Fact.Contains('$.nested[0][0].success')
    }
    Assert-ApiCase '長い文字列でも末尾のエラー、複数の値、後続の失敗を見落とさない' {
        $long = 'a' * 65536
        $sample = '{"data":"' + $long + '","message":"' + $long + ' timed out","error":"' + ('0' * 65536) + '","ok":false}'
        $facts = (Get-JsonDiagnostic $sample 200).Fact -join ' '
        $facts.Contains('タイムアウト') -and !$facts.Contains('$.error') -and $facts.Contains('$.ok が false')
    }
    Assert-ApiCase '長い項目名とエスケープを含む値を正しく解析し、不正なエスケープは拒否' {
        $long = 'b' * 65536
        $sample = '{"' + $long + '":{"message":"' + $long + '\nETIMEDOUT"}}'
        (Get-JsonDiagnostic $sample 200).Fact.Contains('$[…].message') -and
            (Get-JsonDiagnostic ($sample.Replace('\n','\q')) 200).Fact.Contains('解析できません')
    }
    Assert-ApiCase 'Problem Details でも独自の失敗ステータスと認証エラーを検出' {
        $facts = (Get-JsonDiagnostic '{"status":"failed","error_code":"invalid_token"}' 200 -ProblemDetails).Fact -join ' '
        $facts.Contains('$.status') -and $facts.Contains('invalid_token')
    }
    Assert-ApiCase 'JSON の調査件数に上限を設け、未確認の項目があることを明示' {
        $sample = '[' + ('{"id":0},' * 999) + '{"success":false},{"ok":false}]'
        $facts = (Get-JsonDiagnostic $sample 200).Fact -join ' '
        $facts.Contains('$[999].success') -and !$facts.Contains('$[1000].ok') -and $facts.Contains('途中まで')
    }
    Assert-ApiCase 'Retry-After の日時をこの PC の時刻で表示し、解釈できない値と区別' {
        $result = Invoke-ApiCheck (Get-TestRequest error)
        $date = [DateTimeOffset]::new(2028,1,3,18,15,0,[TimeSpan]::Zero)
        $result.ResponseHeaders['Retry-After'] = $date.ToString('r')
        $first = (Get-ApiAnalysis $result).Fact -join ' '
        $result.ResponseHeaders['Retry-After'] = 'unknown'
        $second = (Get-ApiAnalysis $result).Fact -join ' '
        $first.Contains($date.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz')) -and $second.Contains('読み取れません')
    }
    Assert-ApiCase '空行の多い本文でも分析が止まらない' {
        $watch = [Diagnostics.Stopwatch]::StartNew()
        $null = Invoke-ApiCheck (Get-TestRequest blank-lines)
        $watch.Elapsed.TotalSeconds -lt 5
    }
    $result = Invoke-ApiCheck (Get-TestRequest blank-id)
    Assert-ApiCase 'UTF-8 の受信ヘッダーを読める形で示す' { $result.ResponseHeaders['X-Message'] -ceq '受付完了' }
    Assert-ApiCase '値のない許可ヘッダーもレポートに残す' {
        Export-ApiReport $result $book
        (Get-TestSheet $book 'worksheets/sheet3').InnerText.Contains('X-Request-Id（値なし）')
    }
    Assert-ApiCase 'Keys というヘッダーがあっても全項目を処理し、機密値を出力しない' {
        $result = Invoke-ApiCheck (Get-TestRequest custom-headers)
        Export-ApiReport $result $book
        $sheet = Get-TestSheet $book 'worksheets/sheet3'
        $result.ResponseHeaders['X-Message'] -ceq '東京' -and $sheet.InnerText.Contains('Keys（非表示）') -and
            $sheet.InnerText.Contains('X-RateLimit-Remaining0') -and $sheet.InnerText.Contains('X-RateLimit-Token（非表示）') -and !$sheet.InnerText.Contains('private-')
    }

    # 履歴
    Assert-ApiCase '認証に使う独自ヘッダーを履歴から除く' {
        $request = Get-TestRequest ok
        $request.Headers = "X-Auth: a`nX-Session-Id: b`nX-Credential: c`nX-Author: taro`nAuthorization: d"
        $saved = @(Update-ApiHistory $history $request)
        $saved[0].Headers -ceq 'X-Author: taro'
    }
    Update-ApiHistory $history -Clear

    $window = Get-ApiWindow $history
    $window.WindowStartupLocation = 'Manual'
    $window.Left = $window.Top = -20000
    $window.ShowInTaskbar = $window.ShowActivated = $false
    $window.Show()
    $app = $window.Tag
    Assert-ApiTest (!$app.RevocationMode.IsEnabled -and $app.RevocationMode.SelectedValue -eq 'Default') 'HTTPS 失効確認の初期値'
    $app.Url.Text = $endpoint.Replace('http:', 'https:')
    $app.RevocationMode.SelectedValue = 'BestEffort'
    Assert-ApiTest ($app.RevocationMode.IsEnabled -and (Get-ApiInput $app).RevocationMode -ceq 'BestEffort') '画面から HTTPS のベストエフォートを選択'
    Invoke-UiButton $app.Reset
    Assert-ApiTest ($app.RevocationMode.SelectedValue -eq 'Default') '入力クリア時に HTTPS の既定へ戻す'
    $app.Url.Text = 'invalid'
    Invoke-UiButton $app.Send
    Wait-ApiUi $app
    Assert-ApiTest ($app.Analysis.Text.Contains('https://') -and !$app.SaveExcel.IsEnabled) '画面の入力エラー表示'
    $app.Url.Text = "$endpoint/error"
    Assert-ApiTest (!$app.RevocationMode.IsEnabled) 'HTTP では失効確認の設定欄を無効化'
    $app.Query.Text = 'keyword=テスト'
    $app.Method.SelectedItem = 'PUT'
    $app.Body.Text = '{"value":"試験"}'
    $app.Auth.SelectedItem = 'Bearer'
    $app.Secret.Password = [Guid]::NewGuid().ToString('N')
    Invoke-UiButton $app.Send
    Wait-ApiUi $app
    Assert-ApiTest ($app.Last.Code -eq 429 -and $app.Response.Text.Contains('上限') -and $app.Restore.IsEnabled -and $app.SaveExcel.IsEnabled) '画面から送信、結果表示と履歴保存'
    Assert-ApiTest ($app.Analysis.Text.Contains('$.success') -and $app.Analysis.Text.Contains('次に確認すること') -and $app.ResultTabs.SelectedIndex -eq 2) '画面のバックグラウンド処理でも JSON の指摘を表示'
    Invoke-ApiWork -Ui $app -Action Export -Path $book
    Wait-ApiUi $app
    Assert-ApiTest ($app.Status.Text.Contains('保存しました') -and (Get-TestSheet $book 'worksheets/sheet4').InnerText.Contains('上限')) '画面の非同期 Excel 出力'
    Invoke-UiButton $app.Reset
    $before = $requests.Count
    $app.RevocationMode.SelectedValue = 'BestEffort'
    Invoke-UiButton $app.Restore
    Assert-ApiTest ($app.RevocationMode.SelectedValue -eq 'Default' -and !$app.Saved[0].PSObject.Properties['RevocationMode']) '履歴に失効確認方法を保存せず、読み込み時にも引き継がない'
    Assert-ApiTest ($app.Body.Text.Contains('試験') -and $app.Query.Text.Contains('テスト') -and $app.Auth.SelectedItem -eq 'Bearer' -and !$app.Secret.Password -and $before -eq $requests.Count) '画面で履歴を復元、自動再送なし'
    Invoke-UiButton $app.DnsButton
    Wait-ApiUi $app
    Assert-ApiTest ($app.Dns.Text.Contains('IP 直接指定') -and !$app.Last.Sent) '画面で DNS 単独実行'
    Invoke-UiButton $app.Reset
    $app.Url.Text = "$endpoint/slow"
    $app.Remember.IsChecked = $false
    $before = $requests.Count
    Invoke-UiButton $app.Send
    # ヘッダー読み取り中にテストサーバーを切断せず、応答を待っている間に中止する。
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($requests.Count -eq $before -and $wait.ElapsedMilliseconds -lt 5000) { Start-Sleep -Milliseconds 10 }
    Assert-ApiTest ($requests.Count -eq $before + 1) '中止対象のリクエストをサーバーが受信'
    Invoke-UiButton $app.Cancel
    Wait-ApiUi $app
    Assert-ApiTest ($app.Last.Error -eq 'Canceled' -and $app.Send.IsEnabled) '中止とボタン復帰'
    Assert-ApiCase '履歴を読めなくても、送信結果を失わず警告する' {
        [IO.File]::WriteAllText($history, 'invalid')
        $app.Remember.IsChecked = $true
        $app.Url.Text = "$endpoint/ok"
        Invoke-UiButton $app.Send
        Wait-ApiUi $app
        $app.Last.Code -eq 200 -and $app.Status.Text.Contains('履歴を読み取れない') -and [IO.File]::ReadAllText($history) -ceq 'invalid'
    }
    Assert-ApiCase '大きな本文では表示前からスクロールバーを出す' {
        $app.Remember.IsChecked = $false
        $app.Url.Text = "$endpoint/exact"
        Invoke-UiButton $app.Send
        Wait-ApiUi $app
        $app.Response.Text.Length -eq 2MB -and $app.Response.VerticalScrollBarVisibility -eq 'Visible'
    }
    Assert-ApiCase '終了操作中に保存が失敗したら画面を残す' {
        Invoke-ApiWork -Ui $app -Action Export -Path (Join-Path $work 'missing\report.xlsx')
        $window.Close()
        Wait-ApiUi $app
        $window.IsVisible -and $app.Status.Text.Contains('保存できませんでした')
    }
    Write-Output "合計 $count 件が成功しました。"
} finally {
    if ($window) { $window.Close() }
    $listener.Stop()
    try {
        if (!$handle.AsyncWaitHandle.WaitOne(5000)) { throw 'ローカルサーバー終了待ちがタイムアウトしました。' }
        $null = $server.EndInvoke($handle)
    } finally {
        $server.Dispose()
        foreach ($file in $book, $report, $history, ($history + '.lock')) { [IO.File]::Delete($file) }
        [IO.Directory]::Delete($work)
    }
}
