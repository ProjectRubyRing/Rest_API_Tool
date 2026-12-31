param([string]$Root = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\RawServer.cs"))
. "$Root\RestApiTool.ps1"
. "$Root\lib\Api.ps1"
function Sec($n) { "`n===== $n" }
$srv = [RawServer]::new(); $ep = "http://127.0.0.1:$($srv.Port)"; $u8=[Text.Encoding]::UTF8
function Req($route, $method='GET') { [pscustomobject]@{ Url="$ep/$route"; Query=''; Method=$method; Timeout='10'; CheckDns=$false; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' } }
Sec 'A resend per method (tool as is)'
foreach($c in @('GET',''),@('HEAD',''),@('OPTIONS',''),@('DELETE',''),@('DELETE','{}'),@('POST',''),@('POST','{}'),@('PUT',''),@('PATCH','{}'),@('OPTIONS','{}')){ $n=$srv.Requests.Count; $q=Req drop $c[0]; $q.Body=$c[1]; $r=Invoke-ApiCheck $q; "$($c[0]) body=[$($c[1])] -> $($srv.Requests.Count-$n) request(s) at server, error=$($r.Error)" }
Sec 'A2 with Connection: close'
function Raw($method,$body,$uri,[scriptblock]$tweak){ $h=[Net.Http.HttpClientHandler]::new(); $h.AllowAutoRedirect=$false; $h.UseCookies=$false; $c=[Net.Http.HttpClient]::new($h); $m=[Net.Http.HttpRequestMessage]::new([Net.Http.HttpMethod]::new($method),[uri]$uri); if($body -ne $null){$m.Content=[Net.Http.ByteArrayContent]::new($u8.GetBytes($body))}; . $tweak; $w=[Diagnostics.Stopwatch]::StartNew(); try{ $r=$c.SendAsync($m,1).GetAwaiter().GetResult(); "code $([int]$r.StatusCode) $($w.ElapsedMilliseconds) ms" }catch{ "ERR $($_.Exception.GetBaseException().GetType().Name) $($_.Exception.GetBaseException().Status) $($_.Exception.GetBaseException().Message)" } finally {$c.Dispose()} }
foreach($c in @('GET',$null),@('HEAD',$null),@('OPTIONS',$null),@('DELETE',$null),@('POST','{}')){ $n=$srv.Requests.Count; $o=Raw $c[0] $c[1] "$ep/drop" { $m.Headers.ConnectionClose=$true }; "$($c[0]) close=true -> $($srv.Requests.Count-$n) request(s); $o" }
$all=$srv.Requests.ToArray(); $all[-1].Head
$n=$srv.Requests.Count; $o=Raw GET $null "$ep/ok" { $m.Headers.ConnectionClose=$true }; "$o"; $srv.Requests.ToArray()[-1].Head
Sec 'B IDN punycode'
Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`r`n127.0.0.1 xn--wgv71a119e.example" -Encoding ASCII
$u=[uri]"http://日本語.example:$($srv.Port)/a%2Fb/?q=%E3%81%82&x=1+2"; $b=[UriBuilder]::new($u); $b.Host=$u.IdnHost; "$($b.Uri.AbsoluteUri) host=$($u.Host) idn=$($u.IdnHost)"; Raw GET $null $b.Uri {}; ($srv.Requests.ToArray()[-1].Head -split "`r`n")[0..1]
$u=[uri]"http://[::1]:80/x"; "$($u.Host) $($u.IdnHost)"; $u=[uri]"http://EXAMPLE.com/x"; "$($u.Host) $($u.IdnHost)"
Sec 'C TryAddWithoutValidation'
foreach($hh in 'User-Agent: my/app/1.0','If-None-Match: abc','Authorization: AWS4-HMAC-SHA256 Credential=AK/20260101/ap-northeast-1/execute-api/aws4_request, SignedHeaders=host;x-amz-date, Signature=abc','Authorization: rawtoken:abc','Accept: application/json;q=0.9,*/*','Accept: json','Accept:','Date: 2026-01-01','Referer: /x y','From: x','Expires: 0','If-Modified-Since: yesterday','Accept-Encoding: identity','Accept-Encoding: gzip;q=0','Content-Language: ja','X-J: é','User-Agent: 1/2 (a b) c','Range: 1-2','TE: trailers','Cookie: a=1'){ $k,$v=$hh -split ':',2; $o=Raw GET $null "$ep/ok" { $script:ok=$m.Headers.TryAddWithoutValidation($k,$v.Trim()); $script:map=(Get-ApiHeaderMap $m).GetEnumerator() | % { "$($_.Key)=$($_.Value)" } }; "$hh => $ok map=[$map] sent=[$((($srv.Requests.ToArray()[-1].Head -split "`r`n")|?{$_ -like "$k*"}) -join '|')] $o" }
Sec 'D charset names'
foreach($n in 'utf8','UTF8','sjis','shift-jis','x-sjis','windows-31j','cp932','ms932','euc-jp','eucjp','iso-2022-jp','latin1','ascii','us-ascii','unicode','utf-32','utf-16le','utf-16be','ISO-8859-1','none'){ try { "$n -> $([Text.Encoding]::GetEncoding($n).WebName)" } catch { "$n -> $($_.Exception.GetBaseException().GetType().Name)" } }
Sec 'E HadErrors'
foreach($s in '$ErrorActionPreference="Stop"; try { throw "x" } catch {}; 1','$ErrorActionPreference="Stop"; try { [IO.File]::ReadAllBytes("Z:\n") } catch {}; 1','$ErrorActionPreference="Stop"; try { Get-Item Z:\n } catch {}; 1','$ErrorActionPreference="Stop"; try { throw [IO.InvalidDataException]::new("a") } catch { $w=1 }; 1','function f { [CmdletBinding()] param() throw "x" }; try { f } catch {}; 1'){ $p=[PowerShell]::Create(); $null=$p.AddScript($s); $h=$p.BeginInvoke(); $o=$p.EndInvoke($h); "had=$($p.HadErrors) n=$($p.Streams.Error.Count) out=$o :: $s"; $p.Dispose() }
Sec 'F runspace overhead'
$sb={ param($Lib) . (Join-Path $Lib 'Api.ps1') }
foreach($i in 1..4){ $w=[Diagnostics.Stopwatch]::StartNew(); $p=[PowerShell]::Create(); $null=$p.AddScript('1').Invoke(); $a=$w.ElapsedMilliseconds; $null=$p.Commands.Clear(); $null=$p.AddScript($sb).AddArgument("$Root\lib").Invoke(); $b=$w.ElapsedMilliseconds; $p.Dispose(); "create+open $a ms, + load Api.ps1 $($b-$a) ms" }
$rs=[RunspaceFactory]::CreateRunspace(); $rs.Open(); $p=[PowerShell]::Create(); $p.Runspace=$rs; $null=$p.AddScript(". '$Root\lib\Api.ps1'").Invoke(); $p.Dispose()
$q=Req ok; foreach($i in 1..5){ $w=[Diagnostics.Stopwatch]::StartNew(); $p=[PowerShell]::Create(); $p.Runspace=$rs; $null=$p.AddScript('param($d) Invoke-ApiCheck $d').AddArgument($q); $h=$p.BeginInvoke(); $o=$p.EndInvoke($h); $p.Dispose(); "warm runspace check: $([math]::Round($w.Elapsed.TotalMilliseconds,1)) ms code=$($o[0].Code)" }
Sec 'G ui layout'
$json = [Text.StringBuilder]::new('['); $i=0; while($json.Length -lt 1900000){ $i++; $null=$json.Append("`n  {`n    `"id`": $i,`n    `"name`": `"商品 $i`",`n    `"ok`": true`n  },") }; $pretty=$json.ToString().TrimEnd(',')+"`n]"; $min=$pretty -replace '\n *',''
$win=Get-ApiWindow "$env:TEMP\none.dat"; $win.WindowStartupLocation='Manual'; $win.Left=$win.Top=0; $win.Show(); $ui=$win.Tag
function Pump($p){ $win.Dispatcher.Invoke([action]{}, [Windows.Threading.DispatcherPriority]::$p) }
Pump ApplicationIdle
foreach($sbv in 'Auto','Visible'){ foreach($n in 'pretty','min'){ $txt=(Get-Variable $n -ValueOnly); $ui.Response.Clear(); Pump ApplicationIdle; $ui.Response.VerticalScrollBarVisibility=$sbv; $w=[Diagnostics.Stopwatch]::StartNew(); $ui.Response.Text=$txt; $a=$w.ElapsedMilliseconds; Pump Render; $b=$w.ElapsedMilliseconds; $ui.Response.ScrollToHome(); $c=$w.ElapsedMilliseconds; Pump Render; $d=$w.ElapsedMilliseconds; Pump ApplicationIdle; "$sbv $n : set $a, render $b, scrollhome $c, render $d, idle $($w.ElapsedMilliseconds) ms" } }
$ui.Response.Clear(); $w=[Diagnostics.Stopwatch]::StartNew(); foreach($n in 'Response','ResponseHeaders','Analysis','Dns'){ $ui[$n].Clear() }; Pump ApplicationIdle; "clear $($w.ElapsedMilliseconds)"
$win.Close()
Sec 'H bat'
$d=Join-Path $env:TEMP 'bt'; $null=mkdir $d -Force; Copy-Item "$Root\RestApiTool.bat" $d; [IO.File]::WriteAllText("$d\RestApiTool.ps1",'Write-Output "ran"; exit 3'); $o='' | & cmd /c "$d\RestApiTool.bat" 2>&1; "exit=$LASTEXITCODE out=$o"; $x=[IO.File]::ReadAllBytes("$Root\RestApiTool.bat"); "CR count in checkout: $(@($x|?{$_ -eq 13}).Count)"
$lf=[IO.File]::ReadAllText("$Root\RestApiTool.bat").Replace("`r`n","`n"); [IO.File]::WriteAllText("$d\RestApiTool.bat",$lf); $o='' | & cmd /c "$d\RestApiTool.bat" 2>&1; "LF: exit=$LASTEXITCODE out=$o"
