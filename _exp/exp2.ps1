param([string]$Root = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\RawServer.cs"))
. "$Root\RestApiTool.ps1"
. "$Root\lib\Api.ps1"
function Sec($n) { "`n===== $n" }
function Try-It($label, [scriptblock]$b) { try { & $b } catch { "$label EXCEPTION [$($_.Exception.GetType().Name)] base=[$($_.Exception.GetBaseException().GetType().FullName)] $($_.Exception.GetBaseException().Message)" } }
$srv = [RawServer]::new(); $ep = "http://127.0.0.1:$($srv.Port)"; $u8=[Text.Encoding]::UTF8
function Req($route, $method='GET') { [pscustomobject]@{ Url="$ep/$route"; Query=''; Method=$method; Timeout='10'; CheckDns=$false; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' } }
function Ms([scriptblock]$b) { $w=[Diagnostics.Stopwatch]::StartNew(); $null = . $b; [Math]::Round($w.Elapsed.TotalMilliseconds) }
$tmp = Join-Path $env:TEMP ([guid]::NewGuid().ToString('N')); $null=[IO.Directory]::CreateDirectory($tmp)
Sec 'E17 excel export'
$json = [Text.StringBuilder]::new('['); $i=0; while($json.Length -lt 1900000){ $i++; $null=$json.Append("`n  {`n    `"id`": $i,`n    `"name`": `"商品 $i`",`n    `"ok`": true`n  },") }; $pretty=$json.ToString().TrimEnd(',')+"`n]"
$srv.Route('/a',"HTTP/1.1 200 OK`r`nContent-Type: text/plain",$u8.GetBytes('A'*2MB)); $srv.Route('/pretty',"HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8",$u8.GetBytes($pretty)); $srv.Route('/min',"HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8",$u8.GetBytes(($pretty -replace '\n *','')))
$srv.Route('/small',"HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-8",$u8.GetBytes('{"ok":true}'))
$srv.Route('/lines',"HTTP/1.1 200 OK`r`nContent-Type: text/plain",$u8.GetBytes("x`n"*200000))
$res=@{}
foreach($p in 'small','a','min','pretty','lines'){ $w=[Diagnostics.Stopwatch]::StartNew(); $res[$p]=Invoke-ApiCheck (Req $p); "$p check total $($w.ElapsedMilliseconds) ms, http $($res[$p].HttpMs) ms bytes $($res[$p].Bytes)" }
foreach($p in 'small','small','small','a','min','pretty','lines'){ $f="$tmp\$p.xlsx"; $t=Ms { Export-ApiReport $res[$p] $f -IncludeBody }; "$p export $t ms, $([IO.FileInfo]::new($f).Length) bytes" }
Sec 'E8 history size'
$h="$tmp\history.dat"
foreach($n in 1..4){ $q=Req ok POST; $q.Body=('x'*1000000)+$n; Try-It "save $n" { $t=Ms { $script:s=Update-ApiHistory $h $q }; "save $n ok $t ms count=$(@($s).Count) file=$([IO.FileInfo]::new($h).Length)" } }
Try-It 'read' { $r=@(Read-ApiHistory $h); "read ok $($r.Count)" }
Remove-Item $h -Force
foreach($size in 200,20000){ foreach($n in 1..30){ $q=Req ok POST; $q.Body=('{"k":"値"}'*[int]($size/9))+$n; $null=Update-ApiHistory $h $q }; $t=foreach($n in 31..35){$q.Body="$n"+$q.Body; Ms { Update-ApiHistory $h $q }}; "30 items body $size chars: save $($t -join ',') ms; read $(Ms { Read-ApiHistory $h }) ms"; Remove-Item $h -Force }
function Wait-Ui($Ui){ while($Ui.Worker){ $Ui.Window.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle); Start-Sleep -Milliseconds 5 } }
function Click($b){ $b.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent)) }
function NewUi { $w=Get-ApiWindow $h; $w.WindowStartupLocation='Manual'; $w.Left=$w.Top=0; $w.ShowInTaskbar=$w.ShowActivated=$false; $w.Show(); $w.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle); $w }
Sec 'E18 click to result'
$win=NewUi; $ui=$win.Tag
foreach($rem in $false,$true){ $ui.Remember.IsChecked=$rem; $ui.CheckDns.IsChecked=$false; $t=foreach($i in 1..8){ $ui.Url.Text="$ep/small?i=$i"; Ms { Click $ui.Send; Wait-Ui $ui } ; "($($ui.Last.HttpMs))" }; "remember=$rem click->done ms (http ms): $($t -join ' ')" }
Sec 'E19 ui display'
$ui.Remember.IsChecked=$false
foreach($p in 'small','pretty','min','a','lines'){ $ui.Url.Text="$ep/$p"; $t=Ms { Click $ui.Send; Wait-Ui $ui }; $t2=Ms { Show-ApiResult $ui $ui.Last; $ui.ResultTabs.SelectedIndex=0; $win.UpdateLayout(); $win.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle) }; "$p click->done $t ms; redisplay on body tab $t2 ms"; Show-ApiResult $ui $null }
Sec 'E9 corrupted history + send'
[IO.File]::WriteAllText($h,'invalid'); $ui.Remember.IsChecked=$true; $ui.Url.Text="$ep/small"; Click $ui.Send; Wait-Ui $ui; "Last code=[$($ui.Last.Code)] status=[$($ui.Status.Text)]"
$lk=[IO.File]::Open("$h.lock",'OpenOrCreate','ReadWrite','None'); Remove-Item $h; Click $ui.Send; Wait-Ui $ui; "locked: Last code=[$($ui.Last.Code)] status=[$($ui.Status.Text)]"; $lk.Dispose()
Sec 'E1ui bad gzip in ui'
$srv.Route('/badgzip',"HTTP/1.1 500 Internal Server Error`r`nContent-Type: application/json`r`nContent-Encoding: gzip",$u8.GetBytes('{"error":"plain"}'))
$ui.Method.SelectedItem='POST'; $ui.Body.Text='{}'; $ui.Url.Text="$ep/badgzip"; Click $ui.Send; Wait-Ui $ui; "Last=[$($ui.Last)] metrics=[$($ui.Metrics.Text)] status=[$($ui.Status.Text)] history=$(@($ui.Saved).Count) requests reached server"
Sec 'E33 close during failing export'
$ui.Method.SelectedItem='GET'; $ui.Body.Text=''; $ui.Url.Text="$ep/small"; Click $ui.Send; Wait-Ui $ui
Invoke-ApiWork -Ui $ui -Action Export -Path 'Q:\no\such\x.xlsx'; $win.Close(); Wait-Ui $ui; "visible after close: $($win.IsVisible) status=[$($ui.Status.Text)]"
Sec 'E20 startup'
$sc="$PSScriptRoot\startup.ps1"
foreach($i in 1..4){ $w=[Diagnostics.Stopwatch]::StartNew(); $o=& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File $sc $Root $tmp; "startup $i : $($w.ElapsedMilliseconds) ms total; $($o -join ' ')" }
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
