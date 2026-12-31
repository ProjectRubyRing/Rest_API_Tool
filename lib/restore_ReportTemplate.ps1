#requires -Version 5.1
# 使い方: .\restore_ReportTemplate.ps1 [-Base64Path ReportTemplate.xlsx.base64] [-OutPath ReportTemplate.xlsx]
param(
    [string]$Base64Path = (Join-Path $PSScriptRoot 'ReportTemplate.xlsx.base64'),
    [string]$OutPath = (Join-Path $PSScriptRoot 'ReportTemplate.xlsx')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Storage.ps1')
Add-Type -AssemblyName System.IO.Compression

$source = (Resolve-Path -LiteralPath $Base64Path).ProviderPath
$target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutPath)
if ($source -eq $target) { throw '復元元とは別のファイルを保存先に指定してください。' }
$bytes = [Convert]::FromBase64String([IO.File]::ReadAllText($source))

# 復元元が壊れているときは、既存のひな型を置き換えない。
$stream = [IO.MemoryStream]::new($bytes, $false)
try {
    $archive = [IO.Compression.ZipArchive]::new($stream, 'Read')
    try {
        foreach ($part in '[Content_Types].xml','_rels/.rels','xl/workbook.xml','xl/_rels/workbook.xml.rels','xl/styles.xml',
            'xl/worksheets/sheet1.xml','xl/worksheets/sheet2.xml','xl/worksheets/sheet3.xml','xl/worksheets/sheet4.xml') {
            $entry = $archive.GetEntry($part)
            if (!$entry) { throw [IO.InvalidDataException]::new("ひな型に $part がありません。") }
            $xml = [xml]::new()
            $xml.XmlResolver = $null
            $inputStream = $entry.Open()
            try { $xml.Load($inputStream) } finally { $inputStream.Dispose() }
            if ($part -like 'xl/worksheets/*') {
                $required = 6
                if ($part -eq 'xl/worksheets/sheet1.xml') { $required = 10 }
                if ($xml.worksheet.sheetData.row.Count -lt $required) {
                    throw [IO.InvalidDataException]::new("ひな型の $part に必要な行がありません。")
                }
            }
        }
    } finally { $archive.Dispose() }
} finally { $stream.Dispose() }

Write-ApiFile $target $bytes
Write-Host "ひな型を復元しました　$target"
