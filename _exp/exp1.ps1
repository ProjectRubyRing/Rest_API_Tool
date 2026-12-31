param([string]$Root = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\RawServer.cs"))
. "$Root\RestApiTool.ps1"
. "$Root\lib\Api.ps1"
function Sec($n) { "`n===== $n" }
function Try-It($label, [scriptblock]$b) { try { & $b } catch { "$label EXCEPTION [$($_.Exception.GetType().Name)] base=[$($_.Exception.GetBaseException().GetType().FullName)] $($_.Exception.GetBaseException().Message)" } }
$srv = [RawServer]::new(); $ep = "http://127.0.0.1:$($srv.Port)"
function Req($route, $method='GET') { [pscustomobject]@{ Url="$ep/$route"; Query=''; Method=$method; Timeout='10'; CheckDns=$false; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' } }
function Last { $x=$null; $all=$srv.Requests.ToArray(); $all[$all.Length-1] }
function Show($r) { "Sent=$($r.Sent) Code=$($r.Code) Error=[$($r.Error)] Enc=$($r.Encoding) Bytes=$($r.Bytes) CharsetWarning=$($r.CharsetWarning) Trunc=$($r.Truncated) Body=[$(if($r.Body.Length -gt 80){$r.Body.Substring(0,80)}else{$r.Body})]"; foreach($f in $r.Findings){"   - [$($f.Level)] $($f.Fact)"} }
$u8=[Text.Encoding]::UTF8
Sec 'E0 env'
$PSVersionTable.PSVersion.ToString(); [Environment]::OSVersion.VersionString
(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full').Release
"SecurityProtocol=$([Net.ServicePointManager]::SecurityProtocol) Expect100=$([Net.ServicePointManager]::Expect100Continue) Nagle=$([Net.ServicePointManager]::UseNagleAlgorithm) culture=$([cultureinfo]::CurrentCulture) ACP=$([Text.Encoding]::Default.WebName)"
Sec 'E1 mislabelled gzip'
$srv.Route('/badgzip',"HTTP/1.1 500 Internal Server Error`r`nContent-Type: application/json`r`nContent-Encoding: gzip",$u8.GetBytes('{"error":"plain"}'))
Try-It 'badgzip' { Show (Invoke-ApiCheck (Req badgzip)) }
Sec 'E2 zlib deflate'
$ms=[IO.MemoryStream]::new(); $ms.WriteByte(0x78); $ms.WriteByte(0x9c); $d=[IO.Compression.DeflateStream]::new($ms,[IO.Compression.CompressionMode]::Compress,$true); $raw=$u8.GetBytes('{"ok":true,"v":"zlib"}'); $d.Write($raw,0,$raw.Length); $d.Dispose(); $ms.Write([byte[]](0,0,0,0),0,4)
$srv.Route('/zlib',"HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Encoding: deflate",$ms.ToArray())
Try-It 'zlib' { Show (Invoke-ApiCheck (Req zlib)) }
Sec 'E3 accept-encoding'
foreach($v in 'identity','br','gzip;q=0'){ $q=Req ok; $q.Headers="Accept-Encoding: $v"; Try-It $v { $null=Invoke-ApiCheck $q; ((Last).Head -split "`r`n" | ? {$_ -like 'Accept-Enc*'}) } }
Sec 'E3b default headers POST'
$q=Req ok POST; $q.Body='{"a":1}'; $null=Invoke-ApiCheck $q; (Last).Head
Sec 'E4 non-ascii header'
$q=Req ok; $q.Headers="X-Name: 東京`r`nX-Ok: 1"; Try-It 'jp' { $null=Invoke-ApiCheck $q; (Last).Head; ($u8.GetBytes(((Last).Head -split "`r`n" | ? {$_ -like 'X-Name*'})) | % { $_.ToString('x2') }) -join ' ' }
$q.Headers="X-Name: a$([char]0x010d)$([char]0x010a)X-Evil: injected"; Try-It 'inject' { $null=Invoke-ApiCheck $q; (Last).Head }
Sec 'E5 tls alert'
$tls=[RawServer]::new(); $tls.RawReply=[byte[]](0x15,3,3,0,2,2,0x28)
$q=Req ok; $q.Url="https://127.0.0.1:$($tls.Port)/"; Try-It 'tls-alert' { Show (Invoke-ApiCheck $q) }
$tls2=[RawServer]::new(); $tls2.RawReply=$u8.GetBytes("HTTP/1.1 400 Bad Request`r`nContent-Length: 0`r`n`r`n")
$q.Url="https://127.0.0.1:$($tls2.Port)/"; Try-It 'tls-plainhttp' { Show (Invoke-ApiCheck $q) }
$cert=New-SelfSignedCertificate -DnsName localhost -CertStoreLocation Cert:\CurrentUser\My
$sl=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0); $sl.Start(); $sp=$sl.LocalEndpoint.Port
$ps=[PowerShell]::Create(); $null=$ps.AddScript({param($sl,$cert) $c=$sl.AcceptTcpClient(); $s=[Net.Security.SslStream]::new($c.GetStream()); try{$s.AuthenticateAsServer($cert); $b=[byte[]]::new(100); $null=$s.Read($b,0,100)}catch{}; $c.Close()}).AddArgument($sl).AddArgument($cert); $h=$ps.BeginInvoke()
$q.Url="https://localhost:$sp/"; Try-It 'selfsigned' { Show (Invoke-ApiCheck $q) }
$sl.Stop()
Sec 'E6 POST latency, server without 100-continue'
$srv.Send100=$false
foreach($mode in 'default','noexpect','noexpect+nonagle'){ if($mode -ne 'default'){[Net.ServicePointManager]::Expect100Continue=$false}; if($mode -like '*nonagle'){[Net.ServicePointManager]::UseNagleAlgorithm=$false}
 $t=foreach($i in 1..8){$q=Req ok POST; $q.Body='{"a":1}'; (Invoke-ApiCheck $q).HttpMs}; "$mode : $($t -join ',')" }
[Net.ServicePointManager]::Expect100Continue=$true; [Net.ServicePointManager]::UseNagleAlgorithm=$true
$srv.Send100=$true
$t=foreach($i in 1..8){$q=Req ok POST; $q.Body='{"a":1}'; (Invoke-ApiCheck $q).HttpMs}; "default, server sends 100 : $($t -join ',')"
$t=foreach($i in 1..8){$q=Req ok; (Invoke-ApiCheck $q).HttpMs}; "GET : $($t -join ',')"
Sec 'E7 url fidelity'
foreach($p in 'a%2Fb','a%2fb','a./b','a/../b','a//b','~x%7Ey','p?q=%E3%81%82','p?q=あ','p?q=%27%28','p?q=a+b%20c','p?u=http%3A%2F%2Fx%2F','p?x=%zz','p;v=1/x','%E3%81%82/あ','a%5Cb','p?a=1&&b','p?','p?[1]={x}|"'){ $q=Req $p; Try-It $p { $null=Invoke-ApiCheck $q; "$p  ->  $(((Last).Head -split "`r`n")[0])" } }
$q=Req 'p?'; $q.Query="a=1"; $null=Invoke-ApiCheck $q; ((Last).Head -split "`r`n")[0]
$q=Req 'p?x=1&'; $q.Query="a=1"; $null=Invoke-ApiCheck $q; ((Last).Head -split "`r`n")[0]
Sec 'E10 truncated japanese'
$srv.Route('/bigja',"HTTP/1.1 200 OK`r`nContent-Type: text/plain; charset=utf-8",$u8.GetBytes('あ'*700000))
Try-It 'bigja' { $r=Invoke-ApiCheck (Req bigja); Show $r; $r.Body.EndsWith([string][char]0xfffd) }
Sec 'E11 charsets'
$srv.Route('/u16be',"HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf-16",[byte[]](0xfe,0xff)+[Text.Encoding]::BigEndianUnicode.GetBytes('{"a":"日本"}'))
$srv.Route('/utf8name',"HTTP/1.1 200 OK`r`nContent-Type: application/json; charset=utf8",$u8.GetBytes('{"a":"日本"}'))
$srv.Route('/sjisxml',"HTTP/1.1 200 OK`r`nContent-Type: application/xml",[Text.Encoding]::GetEncoding(932).GetBytes('<?xml version="1.0" encoding="Shift_JIS"?><a>日本語</a>'))
$srv.Route('/sjishtml',"HTTP/1.1 200 OK`r`nContent-Type: text/html",[Text.Encoding]::GetEncoding(932).GetBytes('<html><head><meta charset="Shift_JIS"><title>エラー</title></head></html>'))
$srv.Route('/xlsx',"HTTP/1.1 200 OK`r`nContent-Type: application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",[IO.File]::ReadAllBytes("$Root\lib\ReportTemplate.xlsx"))
$srv.Route('/latinhdr',"HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nX-Msg: 日本語`r`nX-Empty:`r`nCache-Control:`r`nSet-Cookie: a=1; Expires=Wed, 21 Oct 2026 07:28:00 GMT`r`nSet-Cookie: b=2",$u8.GetBytes('{}'))
foreach($p in 'u16be','utf8name','sjisxml','sjishtml','xlsx'){ Try-It $p { "-- $p"; Show (Invoke-ApiCheck (Req $p)) } }
Try-It 'latinhdr' { $r=Invoke-ApiCheck (Req latinhdr); $r.ResponseHeaders.GetEnumerator() | % { "[$($_.Key)] = [$($_.Value)]" }; Export-ApiReport $r "$env:TEMP\e.xlsx"; $a=[IO.Compression.ZipFile]::OpenRead("$env:TEMP\e.xlsx"); $rd=[IO.StreamReader]::new($a.GetEntry('xl/worksheets/sheet3.xml').Open()); $x=[xml]$rd.ReadToEnd(); $a.Dispose(); $x.worksheet.sheetData.row | select -skip 4 | % { $_.InnerText } }
$gz=[IO.MemoryStream]::new(); $g=[IO.Compression.GZipStream]::new($gz,[IO.Compression.CompressionMode]::Compress,$true); $g.Write($raw,0,$raw.Length); $g.Dispose()
$srv.Route('/gz',"HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Encoding: gzip",$gz.ToArray())
Try-It 'gz' { $r=Invoke-ApiCheck (Req gz); Show $r; $r.ResponseHeaders.GetEnumerator() | % { "[$($_.Key)] = [$($_.Value)]" } }
Sec 'E14 sjis emoji body'
$q=Req ok POST; $q.ContentType='text/plain; charset=shift_jis'; $q.Body='絵文字📝'; Try-It 'emoji' { Show (Invoke-ApiCheck $q) }
Sec 'E15 long query'
$q=Req ok; $q.Query='a='+('x'*70000); Try-It 'long1' { Show (Invoke-ApiCheck $q) }
$q.Query=(1..3000 | % { "key$_=" + ('v'*30) }) -join "`n"; Try-It 'long2' { Show (Invoke-ApiCheck $q) }
Sec 'E13 array 1200'
$items=1..1200 | % { '{"id":'+$_+',"success":'+$(if($_ -eq 3){'false'}else{'true'})+'}' }
Get-JsonDiagnostic -Body ('{"results":['+($items -join ',')+']}') -Code 200 | % { "$($_.Level) $($_.Fact)" }
Sec 'E13b misc json'
foreach($j in '{"errorCode":"0000","message":"OK"}','{"status":"fail"}','{"status":"NG"}','{"success":false}','{"a":1}x',"{'a':1}",'{a:1}','[1,2,]','{"a":1e999}','{"a":01}'){ "$j => " + ((Get-JsonDiagnostic -Body $j -Code 200 | % Fact) -join ' / ') }
Sec 'E13c text log'
$srv.Route('/log',"HTTP/1.1 200 OK`r`nContent-Type: text/plain",$u8.GetBytes("[INFO] started`n[WARN] x")); Show (Invoke-ApiCheck (Req log))
$srv.Route('/ndjson',"HTTP/1.1 200 OK`r`nContent-Type: application/x-ndjson",$u8.GetBytes("{`"a`":1}`n{`"a`":2}")); Show (Invoke-ApiCheck (Req ndjson))
$srv.Route('/spring',"HTTP/1.1 500 X`r`nContent-Type: application/json",$u8.GetBytes('{"status":500,"error":"Internal Server Error","trace":"java.lang.NullPointerException\n\tat com.example.Foo.bar(Foo.java:12)\n\tat java.base/java.lang.Thread.run(Thread.java:840)"}')); Show (Invoke-ApiCheck (Req spring))
Sec 'E12 regex blank lines'
foreach($n in 5000,10000,20000){ $b='start'+("`n"*$n)+'end'; $w=[Diagnostics.Stopwatch]::StartNew(); $null = $b -match '(?im)(?:\bstack trace:|\btraceback \(most recent call last\)|^\s*at [\w.$]+\([^)]{0,200}:\d+\)|\bSQLSTATE\[)'; "$n blank lines: $($w.ElapsedMilliseconds) ms" }
Sec 'E21 resend on dropped keepalive'
foreach($m in 'GET','POST'){ $before=$srv.Requests.Count; $q=Req ok $m; if($m -eq 'POST'){$q.Body='{}'}; $null=Invoke-ApiCheck $q; $q.Url="$ep/drop"; Try-It "drop $m" { Show (Invoke-ApiCheck $q) }; "$m requests seen: $($srv.Requests.Count-$before) conns: $(($srv.Requests.ToArray() | select -last ($srv.Requests.Count-$before) | % { "$($_.Conn):$(($_.Head -split ' ')[1])" }) -join ' ')" }
Sec 'E22 IDN'
try { Add-Content "$env:SystemRoot\System32\drivers\etc\hosts" "`r`n127.0.0.1 xn--wgv71a119e.example`r`n127.0.0.1 日本語.example" -Encoding ASCII; $q=Req ok; $q.CheckDns=$true; $q.Url="http://日本語.example:$($srv.Port)/ok"; Try-It 'idn' { $r=Invoke-ApiCheck $q; "$($r.Dns.Name) $($r.Dns.State)"; Show $r; ((Last).Head -split "`r`n")|?{$_ -like 'Host*'} } } catch { "hosts: $_" }
Sec 'E32 typed header acceptance'
foreach($hh in 'User-Agent: my/app/1.0','User-Agent: Mozilla/5.0 (Windows NT 10.0; Win64; x64)','If-None-Match: abc','Authorization: AWS4-HMAC-SHA256 Credential=AK/20260101/ap-northeast-1/execute-api/aws4_request, SignedHeaders=host;x-amz-date, Signature=abc','Authorization: rawtoken:abc','Accept: application/json;q=0.9,*/*','Accept: json','Cookie: a=1; b=2','X-Empty:','Date: 2026-01-01','Referer: /x y','Range: bytes=0-10','From: x','Expires: 0','X-Dup: 1'+"`n"+'X-Dup: 2','Accept-Language: ja,en;q=0.5','Cache-Control: no-cache','Pragma: no-cache','If-Modified-Since: yesterday','Via: x','Origin: http://a'){ $q=Req ok; $q.Headers=$hh; try { $null=Invoke-ApiCheck $q; $n=($hh -split ':')[0]; "OK   $($hh -replace "`n",'\n') => $((((Last).Head -split "`r`n")|?{$_ -like "$n*"}) -join ' | ')" } catch { "NG   $hh => $($_.Exception.GetBaseException().Message)" } }
Remove-Item "Cert:\CurrentUser\My\$($cert.Thumbprint)" -ErrorAction SilentlyContinue
