#requires -Version 5.1
Add-Type -AssemblyName System.Security

function Write-ApiFile {
    param([string]$Path, [byte[]]$Bytes)
    # 完成後に同一ディレクトリ内で入れ替え、途中の書き込み失敗で元のファイルを失わない。
    $path = [IO.Path]::GetFullPath($Path)
    $temp = Join-Path ([IO.Path]::GetDirectoryName($path)) ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllBytes($temp, $Bytes)
        if ([IO.File]::Exists($path)) {
            [IO.File]::Replace($temp, $path, [NullString]::Value, $true)
        } else {
            [IO.File]::Move($temp, $path)
        }
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Read-ApiHistory {
    param([string]$Path)
    if (![IO.File]::Exists($Path)) { return }
    $data = [Security.Cryptography.ProtectedData]::Unprotect(
        [IO.File]::ReadAllBytes($Path), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    $record = ConvertFrom-Json -InputObject ([Text.Encoding]::UTF8.GetString($data)) -ErrorAction Stop
    if ($record.Version -ne 1) { throw '対応していない履歴形式です。' }
    $record.Requests
}

function Update-ApiHistory {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path, $Request, [switch]$Clear)
    $action = '履歴に保存'
    if ($Clear) { $action = '履歴を消去' }
    if (!$PSCmdlet.ShouldProcess($Path, $action)) { return }
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    $lock = [IO.File]::Open($Path + '.lock', 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        if ($Clear) {
            [IO.File]::Delete($Path)
            return
        }
        $previous = @(Read-ApiHistory $Path)
        $lines = $Request.Headers -split '\r\n?|\n' | Where-Object {
            $_ -notmatch '(?i)^[^:]*(authorization|cookie|token|key|secret|password|signature)[^:]*:'
        }
        $item = [pscustomobject][ordered]@{
            Method = $Request.Method; Url = $Request.Url; Query = $Request.Query
            Headers = $lines -join "`r`n"; ContentType = $Request.ContentType
            Body = $Request.Body; Auth = $Request.Auth; Timeout = $Request.Timeout
            CheckDns = $Request.CheckDns
        }
        $saved = @($item)
        $key = ConvertTo-Json $item -Compress
        foreach ($entry in $previous) {
            if ($saved.Count -ge 30) { break }
            if ((ConvertTo-Json $entry -Compress) -cne $key) { $saved += $entry }
        }
        $json = ConvertTo-Json -InputObject @{ Version = 1; Requests = $saved } -Depth 4 -Compress
        $encrypted = [Security.Cryptography.ProtectedData]::Protect(
            [Text.Encoding]::UTF8.GetBytes($json), $null, [Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        Write-ApiFile $Path $encrypted
        $saved
    } finally {
        $lock.Dispose()
    }
}
