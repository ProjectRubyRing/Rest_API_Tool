param([string]$Root, [string]$Tag)
$ErrorActionPreference = 'Stop'
$Root=(Resolve-Path $Root).Path
[Console]::OutputEncoding = [Text.Encoding]::UTF8
. "$Root\RestApiTool.ps1"
. "$Root\lib\Api.ps1"
$listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0); $listener.Start(); $ep='http://localhost:'+$listener.LocalEndpoint.Port
$requests=[Collections.Concurrent.ConcurrentQueue[object]]::new(); $server=[PowerShell]::Create(); $null=$server.AddCommand((Join-Path (Split-Path $PSScriptRoot -Parent) 'tests\Loopback.ps1')).AddArgument($listener).AddArgument($requests); $null=$server.BeginInvoke()
function Req($route, $method='GET') { [pscustomobject]@{ Url="$ep/$route"; Query=''; Method=$method; Timeout='30'; CheckDns=$true; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' } }
function Dump($f,$name){ "BEGIN $name"; $b=[Convert]::ToBase64String([IO.File]::ReadAllBytes($f)); for($i=0;$i -lt $b.Length;$i+=4000){ $b.Substring($i,[Math]::Min(4000,$b.Length-$i)) }; "END $name" }
$q=Req 'error?keyword=sample' POST; $q.Query='page=1'; $q.Body='{"name":"東京"}'; $q.Headers="Accept: application/json`nX-Api-Key: sample"
$r=Invoke-ApiCheck $q
Export-ApiReport $r "$env:TEMP\a.xlsx" -IncludeBody; Dump "$env:TEMP\a.xlsx" "${Tag}_error.xlsx"
Export-ApiReport $r "$env:TEMP\a.txt"; Dump "$env:TEMP\a.txt" "${Tag}_error.txt"
$p=Invoke-ApiCheck (Req partial); Export-ApiReport $p "$env:TEMP\b.xlsx" -IncludeBody; Dump "$env:TEMP\b.xlsx" "${Tag}_partial.xlsx"
$p.Body = ('{"id":1,"名前":"東京 & <大阪>","memo":"_x0041_"}' + "`r`n") * 40 + ('あ' * 1500); $p.Findings=@(); Export-ApiReport $p "$env:TEMP\c.xlsx" -IncludeBody; Dump "$env:TEMP\c.xlsx" "${Tag}_long.xlsx"
$win=Get-ApiWindow "$env:TEMP\none.dat"; $win.WindowStartupLocation='Manual'; $win.Left=$win.Top=0; $win.Show(); $ui=$win.Tag
function Shot($name){ $win.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::ApplicationIdle); $c=$win.Content; $t=[Windows.Media.Imaging.RenderTargetBitmap]::new([int]$c.ActualWidth,[int]$c.ActualHeight,96,96,[Windows.Media.PixelFormats]::Pbgra32); $t.Render($c); $e=[Windows.Media.Imaging.PngBitmapEncoder]::new(); $e.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($t)); $fs=[IO.File]::Create("$env:TEMP\s.png"); $e.Save($fs); $fs.Dispose(); Dump "$env:TEMP\s.png" $name }
Show-ApiResult $ui $r; Shot "${Tag}_ui_analysis.png"
$ui.ResultTabs.SelectedIndex=0; Shot "${Tag}_ui_body.png"
$q=Req ok; $q.Url='http://127.0.0.1:1/'; $x=Invoke-ApiCheck $q; Show-ApiResult $ui $x; Shot "${Tag}_ui_refused.png"
$win.Close(); $listener.Stop()
