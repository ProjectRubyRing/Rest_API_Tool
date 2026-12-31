$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\RawServer.cs"))
. "$Root\RestApiTool.ps1"
. "$Root\lib\Api.ps1"
function Sec($n) { "`n===== $n" }
function Try-It($label, [scriptblock]$b) { try { & $b } catch { "$label EXCEPTION [$($_.Exception.GetType().Name)] base=[$($_.Exception.GetBaseException().GetType().FullName)] $($_.Exception.GetBaseException().Message)" } }
$srv = [RawServer]::new(); $ep = "http://127.0.0.1:$($srv.Port)"; $u8=[Text.Encoding]::UTF8
function Req($route, $method='GET') { [pscustomobject]@{ Url="$ep/$route"; Query=''; Method=$method; Timeout='10'; CheckDns=$false; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' } }
Sec 'history made by the old version'
$h=Join-Path $env:TEMP 'compat.dat'; Remove-Item $h -ErrorAction SilentlyContinue
$old = "powershell.exe"; $mk="`$ErrorActionPreference='Stop'; . '$Root\_old\lib\Report.ps1'; `$r=[pscustomobject]@{Method='POST';Url='https://a.example/x?y=1';Query='q=日本';Headers='X-A: 1';ContentType='application/json';Body='{`"a`":`"東京📝`"}';Auth='Bearer';Timeout='30';CheckDns=`$true}; `$null=Update-ApiHistory '$h' `$r; `$r.Method='PUT'; `$null=Update-ApiHistory '$h' `$r"
$enc=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($mk)); $null = & powershell.exe -NoProfile -EncodedCommand $enc 2>$null
$r=@(Read-ApiHistory $h); "new reads old: $($r.Count) $($r[0].Method) $($r[0].Body) $($r[0].Query) CheckDns=$($r[0].CheckDns)"
$q=[pscustomobject]@{Method='PUT';Url='https://a.example/x?y=1';Query='q=日本';Headers='X-A: 1';ContentType='application/json';Body='{"a":"東京📝"}';Auth='Bearer';Timeout='30';CheckDns=$true}
$s=@(Update-ApiHistory $h $q); "same request merged: $($s.Count)"
$rd="`$ErrorActionPreference='Stop'; [Console]::OutputEncoding=[Text.Encoding]::UTF8; . '$Root\_old\lib\Report.ps1'; `$r=@(Read-ApiHistory '$h'); `"old reads new: `$(`$r.Count) `$(`$r[0].Method) `$(`$r[0].Body)`""; & powershell.exe -NoProfile -EncodedCommand ([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($rd)))
Remove-Item $h
Sec 'huge gzip stops early'
$rnd=[Random]::new(1); $sb=[Text.StringBuilder]::new(); foreach($i in 1..400000){ $null=$sb.Append($rnd.Next().ToString()).Append(',') }; $plain=$u8.GetBytes($sb.ToString()*4)
$gz=[IO.MemoryStream]::new(); $g=[IO.Compression.GZipStream]::new($gz,[IO.Compression.CompressionMode]::Compress,$true); $g.Write($plain,0,$plain.Length); $g.Dispose()
$srv.Route('/hugegz',"HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`nContent-Encoding: gzip",$gz.ToArray()); $w=[Diagnostics.Stopwatch]::StartNew(); $x=Invoke-ApiCheck (Req hugegz); "plain=$($plain.Length) gz=$($gz.Length) received=$($x.ReceivedBytes) kept=$($x.Bytes) trunc=$($x.Truncated) http=$($x.HttpMs) total=$($w.ElapsedMilliseconds) ms error=[$($x.Error)]"; $x.Findings | % { "  [$($_.Level)] $($_.Fact)" }
Sec 'overwrite on FAT32 / exFAT / share'
foreach($fs in 'fat32','exfat','ntfs'){ $v="$env:TEMP\$fs.vhd"; @("create vdisk file=`"$v`" maximum=200 type=expandable","select vdisk file=`"$v`"",'attach vdisk','create partition primary',"format fs=$fs quick",'assign letter=W') | Set-Content "$env:TEMP\d.txt" -Encoding ASCII; $null=diskpart /s "$env:TEMP\d.txt"; Start-Sleep 1
 Try-It $fs { Write-ApiFile 'W:\a.bin' ([byte[]](1,2)); Write-ApiFile 'W:\a.bin' ([byte[]](3)); "$fs $((Get-Volume W).FileSystem): overwrite ok, bytes=$([IO.File]::ReadAllBytes('W:\a.bin') -join ','), files=$((Get-ChildItem W:\ -File).Count)" }
 @("select vdisk file=`"$v`"",'detach vdisk') | Set-Content "$env:TEMP\d.txt" -Encoding ASCII; $null=diskpart /s "$env:TEMP\d.txt"; }
Try-It 'share' { $d="$env:TEMP\sh"; $null=mkdir $d -Force; $null=New-SmbShare -Name rat -Path $d -FullAccess Everyone; Write-ApiFile '\\localhost\rat\a.bin' ([byte[]](1,2)); Write-ApiFile '\\localhost\rat\a.bin' ([byte[]](3)); "share overwrite ok $([IO.File]::ReadAllBytes("$d\a.bin") -join ',')"; Remove-SmbShare rat -Force }
Sec 'errors'
$q=Req ok; $q.Url='http://127.0.0.1:1/x'; Try-It refused { $x=Invoke-ApiCheck $q; "$($x.Error)"; $x.Findings | % { "  [$($_.Level)] $($_.Fact) | $($_.Cause) | $($_.Next)" } }
$q=Req drop; Try-It drop { $x=Invoke-ApiCheck $q; "$($x.Error)"; $x.Findings | % { "  [$($_.Level)] $($_.Fact) | $($_.Cause) | $($_.Next)" } }
$q=Req ok; $q.Url='http://no-such-host.invalid/'; $q.CheckDns=$true; Try-It dns { $x=Invoke-ApiCheck $q; $x.Findings | % { "  [$($_.Level)] $($_.Fact) | $($_.Cause) | $($_.Next)" }; Format-ApiReport $x }
$srv.Route('/short',"HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nConnection: close",$u8.GetBytes('{"a":1}'),$true,50); Try-It short { $x=Invoke-ApiCheck (Req short); "error=[$($x.Error)]"; $x.Findings | % { "  [$($_.Level)] $($_.Fact) | $($_.Cause) | $($_.Next)" } }
foreach($v in 'Accept:','X-Empty:','Expires: 0','Content-Language: ja'){ $q=Req ok; $q.Headers=$v; Try-It $v { $null=Invoke-ApiCheck $q; "$v sent: $((($srv.Requests.ToArray()[-1].Head -split "`r`n")|?{$_ -like "$($v.Split(':')[0])*"}) -join '|')" } }
