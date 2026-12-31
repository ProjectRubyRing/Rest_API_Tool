# base64 から xlsx を復元する
# 使い方: .\restore_ReportTemplate.ps1 [-Base64Path ReportTemplate.xlsx.base64] [-OutPath ReportTemplate.xlsx]
param(
  [string]$Base64Path = (Join-Path $PSScriptRoot "ReportTemplate.xlsx.base64"),
  [string]$OutPath = (Join-Path $PSScriptRoot "ReportTemplate.xlsx")
)
$b = [Convert]::FromBase64String(([IO.File]::ReadAllText($Base64Path)).Trim())
[IO.File]::WriteAllBytes($OutPath, $b)
Write-Host "Restored: $OutPath"
