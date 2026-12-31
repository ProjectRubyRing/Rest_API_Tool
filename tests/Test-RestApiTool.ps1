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
    Assert-ApiTest ([bool]$passed) $Description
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

    $request = Get-TestRequest ok
    $request.Url = 'http://localhost:' + $listener.LocalEndpoint.Port + '/ok'
    $result = Invoke-ApiCheck $request -DnsOnly
    Assert-ApiTest ($result.Dns.State -eq '成功' -and $result.Dns.Addresses.Count -gt 0 -and !$result.Sent -and !$requests.Count) 'DNS 単独確認、HTTP 未送信'
    Export-ApiReport $result $book
    $xml = Get-TestSheet $book 'worksheets/sheet1'
    Assert-ApiTest ($xml.InnerText.Contains($result.Dns.Addresses[0]) -and $xml.InnerText.Contains('DNS 確認のみ')) 'DNS 単独の Excel'
    $result = Invoke-FailedLookup
    Assert-ApiTest (!$result.Sent -and !$requests.Count -and $result.Findings[0].Fact.Contains('HostNotFound')) '事前 DNS 失敗時の送信停止と原因記録'
    Assert-InvalidInput { Get-ApiUri 'file:///C:/test' } 'HTTP 以外の拒否'
    Assert-InvalidInput { Get-ApiUri 'https://user@example.invalid/' } 'URL 認証情報の拒否'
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
    $result.Body = '=1+1' + "`r`n" + '📝 & < > " ' + ('あ' * 33000) + '文末'
    Export-ApiReport $result $book -IncludeBody
    $xml = Get-TestSheet $book 'worksheets/sheet4'
    $parts = $xml.SelectNodes('//*[local-name()="c" and starts-with(@r,"B") and @t="inlineStr"]')
    Assert-ApiTest (($parts.InnerText -join '') -ceq $result.Body -and !$xml.SelectNodes('//*[local-name()="f"]').Count) '長文分割・改行・Unicode・数式として扱わないこと'
    Export-ApiReport $result $book
    Assert-ApiTest (!(Get-TestSheet $book 'worksheets/sheet4').InnerText.Contains('文末')) '本文を除外する設定'
    $locked = [IO.File]::Open($book, 'Open', 'Read', 'None')
    $blocked = $false
    try { Export-ApiReport $result $book -IncludeBody }
    catch [IO.IOException], [UnauthorizedAccessException] { $blocked = $true }
    finally { $locked.Dispose() }
    Assert-ApiTest ($blocked -and !(Get-TestSheet $book 'worksheets/sheet4').InnerText.Contains('文末')) '使用中の出力先の保護'

    $null = Update-ApiHistory $history $request
    $null = Update-ApiHistory $history $request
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
    foreach ($pair in @('windows-31j','髙橋①'), @('utf8','日本語'), @('utf16','東京'), @('xml','東京'), @('html-meta','受付停止')) {
        Assert-ApiCase "文字コードの判定 $($pair[0])" {
            $result = Invoke-ApiCheck (Get-TestRequest $pair[0])
            $result.Body.Contains($pair[1]) -and !$result.CharsetWarning -and ($result.Findings.Fact -join ' ') -notmatch '文字コード'
        }
    }
    Assert-ApiCase '上限で切れた日本語を文字化けと判定しない' {
        $result = Invoke-ApiCheck (Get-TestRequest big-ja)
        $result.Truncated -and !$result.CharsetWarning -and $result.Body.EndsWith('あ')
    }
    Assert-ApiCase 'Excel などのバイナリを文字列として扱わない' { (Invoke-ApiCheck (Get-TestRequest excel)).Encoding -eq 'Base64' }

    # 分析
    Assert-ApiCase 'ログ形式のテキストを JSON の誤りとしない' { (Invoke-ApiCheck (Get-TestRequest log)).Findings.Count -eq 1 }
    Assert-ApiCase 'JSON に入った Java のスタックトレースを検出' { ((Invoke-ApiCheck (Get-TestRequest trace)).Findings.Fact -join ' ').Contains('スタックトレース') }
    Assert-ApiCase '件数の多い配列でも要素の失敗を検出' { ((Invoke-ApiCheck (Get-TestRequest many)).Findings.Fact -join ' ').Contains('$.results[2].success が false') }
    Assert-ApiCase '成功を示すエラーコードと仕様外の JSON の区別' {
        !(Get-JsonDiagnostic '{"errorCode":"0000","error":""}' 200) -and (Get-JsonDiagnostic "{'a':1}" 200).Fact.Contains('解析できません')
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
    $app.Url.Text = 'invalid'
    Invoke-UiButton $app.Send
    Wait-ApiUi $app
    Assert-ApiTest ($app.Analysis.Text.Contains('https://') -and !$app.SaveExcel.IsEnabled) '画面の入力エラー表示'
    $app.Url.Text = "$endpoint/error"
    $app.Query.Text = 'keyword=テスト'
    $app.Method.SelectedItem = 'PUT'
    $app.Body.Text = '{"value":"試験"}'
    $app.Auth.SelectedItem = 'Bearer'
    $app.Secret.Password = [Guid]::NewGuid().ToString('N')
    Invoke-UiButton $app.Send
    Wait-ApiUi $app
    Assert-ApiTest ($app.Last.Code -eq 429 -and $app.Response.Text.Contains('上限') -and $app.Restore.IsEnabled -and $app.SaveExcel.IsEnabled) '画面から送信、結果表示と履歴保存'
    Invoke-ApiWork -Ui $app -Action Export -Path $book
    Wait-ApiUi $app
    Assert-ApiTest ($app.Status.Text.Contains('保存しました') -and (Get-TestSheet $book 'worksheets/sheet4').InnerText.Contains('上限')) '画面の非同期 Excel 出力'
    Invoke-UiButton $app.Reset
    $before = $requests.Count
    Invoke-UiButton $app.Restore
    Assert-ApiTest ($app.Body.Text.Contains('試験') -and $app.Query.Text.Contains('テスト') -and $app.Auth.SelectedItem -eq 'Bearer' -and !$app.Secret.Password -and $before -eq $requests.Count) '画面で履歴を復元、自動再送なし'
    Invoke-UiButton $app.DnsButton
    Wait-ApiUi $app
    Assert-ApiTest ($app.Dns.Text.Contains('IP 直接指定') -and !$app.Last.Sent) '画面で DNS 単独実行'
    Invoke-UiButton $app.Reset
    $app.Url.Text = "$endpoint/slow"
    $app.Remember.IsChecked = $false
    Invoke-UiButton $app.Send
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
