param($Root, $Tmp)
$w=[Diagnostics.Stopwatch]::StartNew()
. "$Root\RestApiTool.ps1"
$a=$w.ElapsedMilliseconds
$win=Get-ApiWindow (Join-Path $Tmp 'none.dat')
$b=$w.ElapsedMilliseconds
$win.Add_Loaded({ $this.Tag.T0=$w.ElapsedMilliseconds })
$win.Add_ContentRendered({ $this.Tag.T=$w.ElapsedMilliseconds; $this.Close() })
$null=$win.ShowDialog()
"$a $b $($win.Tag.T0) $($win.Tag.T)"
