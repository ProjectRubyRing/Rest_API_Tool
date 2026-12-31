#requires -Version 5.1
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
. (Join-Path $PSScriptRoot 'lib\Report.ps1')

function Show-ApiHistory {
    param($Ui, [object[]]$Items)
    $Ui.Saved = $Items
    $Ui.History.Items.Clear()
    $i = 0
    foreach ($item in $Items) {
        $i++
        $label = '{0:00}   {1}   {2}' -f $i, $item.Method, (Get-ReportUrl ([uri]$item.Url))
        $null = $Ui.History.Items.Add($label)
    }
    if (!$i) { $null = $Ui.History.Items.Add('履歴はありません') }
    $Ui.History.SelectedIndex = 0
    $Ui.Restore.IsEnabled = $Ui.History.IsEnabled = ($i -gt 0)
}

function Show-ApiInput {
    param($Ui, $Item)
    $Ui.Secret.Clear()
    $Ui.User.Clear()
    if (!$Item) {
        $Item = [pscustomobject]@{
            Method = 'GET'; Url = ''; Query = ''; Headers = ''; Body = ''
            ContentType = 'application/json'; Auth = 'なし'; CheckDns = $true; Timeout = '30'
        }
    }
    $Ui.Method.SelectedItem = $Item.Method
    $Ui.Auth.SelectedItem = $Item.Auth
    $Ui.CheckDns.IsChecked = $Item.CheckDns
    # 証明書の検証方法は履歴から復元しない。
    $Ui.RevocationMode.SelectedValue = 'Default'
    foreach ($name in 'Url','Query','Headers','ContentType','Body','Timeout') { $Ui[$name].Text = $Item.$name }
    $Ui.RequestTabs.SelectedIndex = 0
    if ($Item.Auth -ne 'なし') { $Ui.RequestTabs.SelectedIndex = 3 }
}

function Get-ApiInput {
    param($Ui)
    [pscustomobject]@{
        Method = $Ui.Method.SelectedItem; Url = $Ui.Url.Text.Trim()
        Query = $Ui.Query.Text; Headers = $Ui.Headers.Text; Body = $Ui.Body.Text
        ContentType = $Ui.ContentType.Text; Auth = $Ui.Auth.SelectedItem
        User = $Ui.User.Text; Secret = $Ui.Secret.Password
        Timeout = $Ui.Timeout.Text.Trim(); CheckDns = $Ui.CheckDns.IsChecked
        RevocationMode = $Ui.RevocationMode.SelectedValue
    }
}

function Show-ApiResult {
    param($Ui, $Result)
    $Ui.Last = $Result
    $Ui.ResultTabs.SelectedIndex = 0
    $Ui.Empty.Visibility = 'Visible'
    foreach ($name in 'Response','ResponseHeaders','Analysis','Dns') { $Ui[$name].Clear() }
    if (!$Result) {
        $Ui.Metrics.Text = '未実行'
        $Ui.EmptyTitle.Text = 'レスポンスを待っています'
        $Ui.EmptyDetail.Text = 'URL を入力し、送信を押してください。'
        $Ui.SaveExcel.IsEnabled = $Ui.SaveText.IsEnabled = $false
        return
    }

    $dns = $Result.Dns
    $details = @("対象ホスト　$($dns.Name)", "確認結果　$($dns.State)")
    if ($null -ne $dns.Ms) { $details += "所要時間　$($dns.Ms) ms" }
    if ($dns.Error) { $details += "エラー　$(Format-ApiError $dns.Error)" }
    foreach ($address in $dns.Addresses) {
        if ($address.Contains(':')) { $details += "IPv6　$address" }
        else { $details += "IPv4　$address" }
    }
    if ($dns.State -eq 'IP 直接指定') { $details += @('', 'IP アドレスが指定されたため、名前解決を省略しました。') }
    elseif ($dns.State -eq '未実施') { $details += @('', '送信前の DNS 確認はオフです。') }
    else { $details += @('', 'この PC での名前解決結果です。キャッシュや hosts ファイルが使われる場合があります。') }
    $Ui.Dns.Text = $details -join "`r`n"
    $Ui.Analysis.Text = Format-ApiAnalysis $Result
    $Ui.ResponseHeaders.Text = ($Result.ResponseHeaders.GetEnumerator() | ForEach-Object {
        "$($_.Key): $($_.Value)"
    }) -join "`r`n"
    # 表示の途中でスクロールバーが現れると、全文の折り返しがやり直しになり画面が固まる。
    $Ui.Response.VerticalScrollBarVisibility = 'Auto'
    if ($Result.Body.Length -gt 20000) { $Ui.Response.VerticalScrollBarVisibility = 'Visible' }
    $Ui.Response.Text = $Result.Body
    if ($Result.Body) { $Ui.Empty.Visibility = 'Collapsed' }
    else {
        $Ui.EmptyTitle.Text = '受信本文なし'
        $Ui.EmptyDetail.Text = '分析または DNS タブで詳細を確認できます。'
    }
    $status = "DNS $($dns.State)"
    $Ui.Metrics.Text = $status
    if (!$Result.Sent) { $Ui.ResultTabs.SelectedIndex = 3 }
    if ($Result.Code) {
        $Ui.Metrics.Text = "HTTP $($Result.Code)     $($Result.HttpMs) ms"
        if ($null -ne $Result.Bytes) { $Ui.Metrics.Text += "     $($Result.Bytes.ToString('N0')) B" }
        $issues = @($Result.Findings | Where-Object { $_.Level -ne '情報' }).Count
        $status += "　　重要・注意 $issues 件"
        if ($issues) { $Ui.ResultTabs.SelectedIndex = 2 }
        if ($Result.Truncated) { $status += '　本文は先頭部分のみ（最大 2 MiB）' }
        if ($Result.Encoding -eq 'Base64') { $status += '　Base64 表示' }
    }
    if ($Result.Error -or $dns.State -in '失敗','中止') {
        $Ui.ResultTabs.SelectedIndex = 2
        if ($Result.Error) {
            $Ui.Metrics.Text = Format-ApiError $Result.Error
            if ($Result.Code) { $Ui.Metrics.Text = "HTTP $($Result.Code)　$($Ui.Metrics.Text)" }
            if ($null -ne $Result.HttpMs) { $Ui.Metrics.Text += "     $($Result.HttpMs) ms" }
        }
        if (!$Result.Sent) { $status += '　HTTP 未送信' }
    }
    foreach ($name in 'Response','ResponseHeaders','Analysis','Dns') { $Ui[$name].ScrollToHome() }
    $Ui.Status.Text = "$($Result.Started.ToString('HH:mm:ss'))　$status"
}

function Show-ApiActivity {
    param($Ui, [bool]$Busy)
    foreach ($name in 'Inputs','Endpoint','Options','HistoryBar','DnsButton','IncludeBody') {
        $Ui[$name].IsEnabled = !$Busy
    }
    $Ui.SaveExcel.IsEnabled = $Ui.SaveText.IsEnabled = (!$Busy -and $null -ne $Ui.Last)
    if ($Busy -and $Ui.Action -ne 'Export') {
        $Ui.Cancel.Visibility = 'Visible'
        $Ui.Send.Visibility = 'Collapsed'
        $Ui.Cancel.IsEnabled = $true
    } else {
        $Ui.Cancel.Visibility = 'Collapsed'
        $Ui.Send.Visibility = 'Visible'
        $Ui.Send.IsEnabled = !$Busy
    }
}

function Start-ApiRunspace {
    param($Ui)
    # 部品の読み込みは一度だけ済ませ、2 回目以降の送信や出力では使い回す。
    if ($Ui.Runspace) { return }
    $Ui.Runspace = [RunspaceFactory]::CreateRunspace()
    $Ui.Runspace.Open()
    $Ui.Loader = [PowerShell]::Create()
    $Ui.Loader.Runspace = $Ui.Runspace
    $null = $Ui.Loader.AddScript({
        param($Lib)
        $ErrorActionPreference = 'Stop'
        . (Join-Path $Lib 'Api.ps1')
        . (Join-Path $Lib 'Report.ps1')
    }).AddArgument($Ui.Lib)
    $Ui.Loading = $Ui.Loader.BeginInvoke()
}

function Complete-ApiRunspace {
    param($Ui)
    Start-ApiRunspace $Ui
    if (!$Ui.Loader) { return }
    try { $null = $Ui.Loader.EndInvoke($Ui.Loading) }
    catch {
        $Ui.Runspace.Dispose()
        $Ui.Runspace = $null
        throw
    } finally {
        $Ui.Loader.Dispose()
        $Ui.Loader = $Ui.Loading = $null
    }
}

function Invoke-ApiWork {
    param($Ui, [ValidateSet('Send','Dns','Export')]$Action, [string]$Path)
    if ($Ui.Worker) { return }
    $Ui.Action = $Action
    $Ui.Path = $Path
    $inputData = $Ui.Last
    if ($Action -eq 'Export') {
        $Ui.Status.Text = 'レポートを保存しています…'
    } else {
        $inputData = Get-ApiInput $Ui
        Show-ApiResult $Ui $null
        $Ui.EmptyTitle.Text = '実行中'
        $Ui.EmptyDetail.Text = '中止ボタンで処理を止められます。'
        $Ui.Metrics.Text = '実行中'
        $Ui.Status.Text = '通信処理を実行しています…'
    }
    Show-ApiActivity $Ui $true
    $Ui.CancelSource = [Threading.CancellationTokenSource]::new()
    $Ui.Worker = [PowerShell]::Create()
    try {
        Complete-ApiRunspace $Ui
        $Ui.Worker.Runspace = $Ui.Runspace
        # ブロックは固定し、URL や本文を含む全入力を引数として渡す。
        $null = $Ui.Worker.AddScript({
            param($Mode, $Data, $Token, $Remember, $HistoryPath, $OutputPath, $IncludeBody)
            if ($Mode -eq 'Export') {
                Export-ApiReport $Data $OutputPath -IncludeBody:$IncludeBody
                return
            }
            $result = Invoke-ApiCheck $Data -DnsOnly:($Mode -eq 'Dns') -Token $Token
            $operation = [pscustomobject]@{ Result = $result; Saved = $null; Warning = '' }
            if ($Remember -and $result.Sent) {
                try { $operation.Saved = @(Update-ApiHistory $HistoryPath $Data) }
                catch [Security.Cryptography.CryptographicException], [IO.InvalidDataException] {
                    $operation.Warning = '履歴を読み取れないため、今回の内容は保存していません。「履歴を消去」を押すと、次回から保存できます。'
                } catch {
                    $operation.Warning = '履歴を保存できません。ファイルの権限・使用状況を確認してください。'
                }
            }
            $operation
        }, $true).AddArgument($Action).AddArgument($inputData).AddArgument(
            $Ui.CancelSource.Token).AddArgument($Ui.Remember.IsChecked).AddArgument(
            $Ui.HistoryPath).AddArgument($Path).AddArgument($Ui.IncludeBody.IsChecked)
        $Ui.Pending = $Ui.Worker.BeginInvoke()
        $Ui.Timer.Start()
    } catch {
        Close-ApiWork $Ui
        $Ui.Status.Text = '処理を開始できませんでした。PowerShell の実行環境を確認してください。'
    }
}

function Close-ApiWork {
    param($Ui)
    $Ui.Timer.Stop()
    $Ui.Worker.Dispose()
    $Ui.CancelSource.Dispose()
    $Ui.Worker = $Ui.Pending = $Ui.CancelSource = $null
    Show-ApiActivity $Ui $false
    if ($Ui.Closing) { $Ui.Window.Close() }
}

function Complete-ApiWork {
    param($Ui)
    if (!$Ui.Pending.IsCompleted) { return }
    $Ui.Timer.Stop()
    try {
        # HadErrors は処理済みの例外でも true になる。失敗は EndInvoke の例外だけで判断する。
        $out = $Ui.Worker.EndInvoke($Ui.Pending)
        if ($Ui.Action -eq 'Export') {
            $Ui.Status.Text = "保存しました　$($Ui.Path)"
        } else {
            $operation = $out[0]
            Show-ApiResult $Ui $operation.Result
            if ($operation.Saved) { Show-ApiHistory $Ui $operation.Saved }
            if ($operation.Warning) { $Ui.Status.Text += "　$($operation.Warning)" }
        }
    } catch {
        $cause = $_.Exception.GetBaseException()
        if ($Ui.Action -eq 'Export') {
            $Ui.Status.Text = "保存できませんでした（$($cause.GetType().Name)）。保存先の権限や、同じ名前のファイルを Excel で開いていないかを確認してください。"
            # 終了の操作中に失敗した場合は、保存できたと思い込まないよう画面を残す。
            $Ui.Closing = $false
        } else {
            Show-ApiResult $Ui $null
            $failure = "実行できませんでした（$($cause.GetType().Name)）。URL・入力内容・通信環境を確認してください。"
            if ($cause -is [IO.InvalidDataException]) {
                $failure = $cause.Message
            }
            $Ui.Status.Text = $failure
            $Ui.Analysis.Text = $failure
            $Ui.ResultTabs.SelectedIndex = 2
        }
    } finally { Close-ApiWork $Ui }
}

function Show-ApiSaveDialog {
    param($Ui, [string]$Extension)
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.DefaultExt = ".$Extension"
    $dialog.Filter = 'Excel ブック (*.xlsx)|*.xlsx'
    if ($Extension -eq 'txt') { $dialog.Filter = '分析レポート (*.txt)|*.txt' }
    $dialog.FileName = 'REST_' + $Ui.Last.Started.ToString('yyyyMMdd_HHmmss') + ".$Extension"
    if ($dialog.ShowDialog($Ui.Window)) {
        if ([IO.Path]::GetExtension($dialog.FileName) -ne ".$Extension") {
            $Ui.Status.Text = "拡張子は .$Extension を指定してください。"
            return
        }
        Invoke-ApiWork -Ui $Ui -Action Export -Path $dialog.FileName
    }
}

function Get-ApiWindow {
    param([string]$HistoryPath = (Join-Path $env:LOCALAPPDATA 'RestApiTool\history.dat'))
    $source = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'RestApiTool.xaml'))
    $window = [Windows.Markup.XamlReader]::Parse($source)
    $window.Height = [Math]::Min($window.Height, [Windows.SystemParameters]::WorkArea.Height)
    $window.Width = [Math]::Min($window.Width, [Windows.SystemParameters]::WorkArea.Width)
    $ui = @{
        Window = $window; HistoryPath = $HistoryPath; Lib = (Join-Path $PSScriptRoot 'lib')
        Timer = [Windows.Threading.DispatcherTimer]::new()
    }
    $window.Tag = $ui
    foreach ($node in ([xml]$source).SelectNodes('//*[@Name]')) {
        $control = $window.FindName($node.Name)
        if ($control) { $ui[$node.Name] = $control }
    }
    $ui.Method.ItemsSource = [string[]]@('GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS')
    $ui.Auth.ItemsSource = [string[]]@('なし','Bearer','Basic')
    $ui.Url.Add_TextChanged({
        $app = [Windows.Window]::GetWindow($this).Tag
        $app.RevocationMode.IsEnabled = $this.Text.TrimStart() -match '^https://'
    })
    $ui.ContentType.ItemsSource = [string[]]@('application/json','application/x-www-form-urlencoded','text/plain','application/xml','application/merge-patch+json','application/json-patch+json')
    $ui.Auth.Add_SelectionChanged({
        $app = [Windows.Window]::GetWindow($this).Tag
        $app.Secret.Clear()
        $app.BasicUser.Visibility = 'Collapsed'
        $app.Credentials.Visibility = 'Collapsed'
        if ($this.SelectedItem -eq 'Basic') {
            $app.Credentials.Visibility = $app.BasicUser.Visibility = 'Visible'
            $app.SecretTitle.Text = 'パスワード'
        } elseif ($this.SelectedItem -eq 'Bearer') {
            $app.Credentials.Visibility = 'Visible'
            $app.SecretTitle.Text = 'トークン（Bearer を除く）'
        }
    })
    Show-ApiInput $ui $null
    try { Show-ApiHistory $ui @(Read-ApiHistory $HistoryPath) }
    catch {
        Show-ApiHistory $ui @()
        $ui.Status.Text = '履歴を開けません。元のファイルを保護するため上書きしません。'
    }

    $ui.Restore.Add_Click({
        $app = [Windows.Window]::GetWindow($this).Tag
        Show-ApiInput $app $app.Saved[$app.History.SelectedIndex]
        Show-ApiResult $app $null
        $app.Status.Text = '履歴を読み込みました。認証情報や機密ヘッダーを確認してから送信してください。'
    })
    $ui.ClearHistory.Add_Click({
        $app = [Windows.Window]::GetWindow($this).Tag
        if ([Windows.MessageBox]::Show($app.Window, '保存した履歴をすべて削除しますか？', '履歴の消去', 'YesNo', 'Question', 'No') -eq 'Yes') {
            try {
                Update-ApiHistory $app.HistoryPath -Clear
                Show-ApiHistory $app @()
                $app.Status.Text = '履歴を消去しました。'
            } catch { $app.Status.Text = '履歴を消去できません。権限・使用状況を確認してください。' }
        }
    })
    $ui.Reset.Add_Click({
        $app = [Windows.Window]::GetWindow($this).Tag
        Show-ApiInput $app $null
        Show-ApiResult $app $null
        $app.Status.Text = '準備完了'
    })
    $ui.Send.Add_Click({ Invoke-ApiWork ([Windows.Window]::GetWindow($this).Tag) Send })
    $ui.DnsButton.Add_Click({ Invoke-ApiWork ([Windows.Window]::GetWindow($this).Tag) Dns })
    $ui.Cancel.Add_Click({
        $app = [Windows.Window]::GetWindow($this).Tag
        $this.IsEnabled = $false
        $app.CancelSource.Cancel()
        $app.Status.Text = '中止しています…'
    })
    $ui.SaveText.Add_Click({ Show-ApiSaveDialog ([Windows.Window]::GetWindow($this).Tag) txt })
    $ui.SaveExcel.Add_Click({ Show-ApiSaveDialog ([Windows.Window]::GetWindow($this).Tag) xlsx })
    $ui.Timer.Tag = $ui
    $ui.Timer.Interval = [timespan]::FromMilliseconds(20)
    $ui.Timer.Add_Tick({ Complete-ApiWork $this.Tag })
    $window.Add_Closing({
        param($sourceWindow, $closingArgs)
        $app = $sourceWindow.Tag
        if ($app.Worker) {
            $closingArgs.Cancel = $true
            $app.Closing = $true
            $app.CancelSource.Cancel()
            $app.Status.Text = '処理の終了を待っています…'
        }
    })
    # 画面を表示した後に部品を読み込み、起動も最初の送信も待たせない。
    $window.Add_ContentRendered({ Start-ApiRunspace $this.Tag })
    $window.Add_Closed({
        # 初回実行の前に閉じた場合にも、先読み用の PowerShell を解放する。
        if ($this.Tag.Loader) { $this.Tag.Loader.Dispose() }
        if ($this.Tag.Runspace) { $this.Tag.Runspace.Dispose() }
    })
    return $window
}

if ($MyInvocation.InvocationName -ne '.') {
    $main = Get-ApiWindow
    $null = $main.ShowDialog()
}
