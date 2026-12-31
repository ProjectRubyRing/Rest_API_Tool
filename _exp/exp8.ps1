$Root = Split-Path $PSScriptRoot -Parent
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ps="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$rows=foreach($i in 0..12){ foreach($v in 'old','new'){ $r=$Root; if($v -eq 'old'){$r="$Root\_old"}; $w=[Diagnostics.Stopwatch]::StartNew(); $o=& $ps -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File "$PSScriptRoot\startup.ps1" $r $env:TEMP; $x=$o -split ' '; if($i){ [pscustomobject]@{V=$v;Load=[int]$x[0];Window=[int]$x[1];Loaded=[int]$x[2];Rendered=[int]$x[3];Total=$w.ElapsedMilliseconds} } } }
foreach($g in ($rows | group V)){ $m=foreach($n in 'Load','Window','Loaded','Rendered','Total'){ $s=@($g.Group.$n | sort); "$n=$($s[[int]($s.Count/2)])" }; "=====$($g.Name) median of $($g.Count): $($m -join ' ')" }
