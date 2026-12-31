param($Root, $Tmp)
$w=[Diagnostics.Stopwatch]::StartNew()
. "$Root\RestApiTool.ps1"
$a=$w.ElapsedMilliseconds
$win=Get-ApiWindow (Join-Path $Tmp 'none.dat')
$b=$w.ElapsedMilliseconds
$win.Add_ContentRendered({ $this.Tag.T=$w.ElapsedMilliseconds; $this.Close() })
$null=$win.ShowDialog()
"load=$a window=$b rendered=$($win.Tag.T) since-process-start=$([int]((Get-Date)-(Get-Process -Id $PID).StartTime).TotalMilliseconds)"
