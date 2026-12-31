$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\RawServer.cs")); Add-Type -AssemblyName System.Net.Http
$srv = [RawServer]::new(); $ep = "http://127.0.0.1:$($srv.Port)"; $u8=[Text.Encoding]::UTF8
foreach($n in 7,1000,20000,100000,300000){ $srv.Route("/s$n","HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nConnection: close",$u8.GetBytes('x'*$n),$true,($n+10)) }
foreach($auto in 0,3){ foreach($size in 16384,65536,4096,256){ foreach($n in 7,1000,20000,100000,300000){
 $h=[Net.Http.HttpClientHandler]::new(); $h.AutomaticDecompression=[Net.DecompressionMethods]$auto; $c=[Net.Http.HttpClient]::new($h); $r=$c.GetAsync("$ep/s$n",1).GetAwaiter().GetResult(); $s=$r.Content.ReadAsStreamAsync().GetAwaiter().GetResult(); $b=[byte[]]::new($size); $t=0; $err=''
 try { while($true){ $k=$s.ReadAsync($b,0,$b.Length); $k.Wait(); if(!$k.Result){break}; $t+=$k.Result } } catch { $e=$_.Exception.GetBaseException(); $err="$($e.GetType().Name): $($e.Message)" }
 "auto=$auto buffer=$size sent=$n of $($n+10) kept=$t $err"; $c.Dispose() } } }
foreach($r in "$Root\_old",$Root){ . "$r\lib\Api.ps1"; foreach($n in 7,20000,300000){ $x=Invoke-ApiCheck ([pscustomobject]@{ Url="$ep/s$n"; Query=''; Method='GET'; Timeout='10'; CheckDns=$false; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' }); "$(Split-Path $r -Leaf) sent=$n kept=$($x.Bytes) error=[$($x.Error)] :: $($x.Findings.Fact -join ' / ')" } }
