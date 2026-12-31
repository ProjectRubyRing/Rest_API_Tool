# 新しいプロセスで最初の POST (100-continue を返さないサーバー)
param([string]$Root = (Split-Path $PSScriptRoot -Parent), [int]$Child = 0)
$ErrorActionPreference = 'Stop'
if(!$Child){ foreach($i in 1..3){ foreach($m in 1,2,3){ & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -File $PSCommandPath $Root $m } }; return }
Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\RawServer.cs"))
. "$Root\lib\Api.ps1"
$srv=[RawServer]::new(); $srv.Send100=$false; $ep="http://127.0.0.1:$($srv.Port)"
$q=[pscustomobject]@{ Url="$ep/ok"; Query=''; Method='GET'; Timeout='10'; CheckDns=$false; Headers=''; ContentType='application/json'; Body=''; Auth='なし'; User=''; Secret='' }
$null=Invoke-ApiCheck $q; $q.Method='POST'; $q.Body='{"a":1}'
$srv2=[RawServer]::new(); $srv2.Send100=$false; $q.Url="http://127.0.0.1:$($srv2.Port)/ok"
if($Child -ge 2){[Net.ServicePointManager]::Expect100Continue=$false}; if($Child -ge 3){[Net.ServicePointManager]::UseNagleAlgorithm=$false}
$t=foreach($i in 1..5){(Invoke-ApiCheck $q).HttpMs}
"mode=$Child (1=default 2=noexpect 3=+nonagle): $($t -join ',') ms"
