# 新しいテストを修正前のコードで動かし、どれが失敗するかを一覧にする
$root = Split-Path $PSScriptRoot -Parent
[Console]::OutputEncoding = [Text.Encoding]::UTF8
Copy-Item "$root\tests\*.ps1" "$root\_old\tests" -Force
$f="$root\_old\tests\Test-RestApiTool.ps1"; $t=[IO.File]::ReadAllText($f)
$t=$t.Replace('if (!$Condition) { throw "失敗　$Description" }','if (!$Condition) { Write-Output "NG  $Description"; return }').Replace('$passed = & $Run','$passed = $false; try { $passed = & $Run } catch { Write-Output "    ($($_.Exception.GetBaseException().GetType().Name))" }')
[IO.File]::WriteAllText($f,$t,[Text.UTF8Encoding]::new($true))
& $f
