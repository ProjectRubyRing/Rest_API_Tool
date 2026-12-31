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
    # 復号できても形式が異なるファイルは、次回の保存で上書きしない。
    if ($record.Version -isnot [int] -or $record.Version -ne 1 -or $record.Requests -isnot [array]) {
        throw [IO.InvalidDataException]::new('対応していない履歴形式です。')
    }
    foreach ($item in $record.Requests) {
        $uri = $null
        if ($item.Url -isnot [string] -or ![uri]::TryCreate($item.Url, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -notin 'http','https' -or $uri.UserInfo -or $uri.Fragment -or
            $item.Method -cnotin 'GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS' -or
            $item.Auth -cnotin 'なし','Basic','Bearer' -or $item.CheckDns -isnot [bool] -or
            $item.Timeout -notmatch '^[0-9]{1,3}\z' -or [int]$item.Timeout -lt 1 -or [int]$item.Timeout -gt 300 -or
            $item.Query -isnot [string] -or $item.Headers -isnot [string] -or
            $item.ContentType -isnot [string] -or $item.Body -isnot [string]) {
            throw [IO.InvalidDataException]::new('履歴に復元できないリクエストが含まれています。')
        }
    }
    $record.Requests
}

function Test-ApiSameRequest {
    param($Left, $Right)
    foreach ($name in 'Method','Url','Query','Headers','ContentType','Body','Auth','Timeout','CheckDns') {
        if (![string]::Equals([string]$Left.$name, [string]$Right.$name, [StringComparison]::Ordinal)) { return $false }
    }
    return $true
}

function Open-ApiHistoryLock {
    param([string]$Path)
    # 別の画面が保存している間だけ待つ。使用中のまま変わらなければ、呼び出し元で知らせる。
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return [IO.File]::Open($Path, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] {
            if ($wait.ElapsedMilliseconds -ge 1000) { throw }
            Start-Sleep -Milliseconds 50
        }
    }
}

function Update-ApiHistory {
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path, $Request, [switch]$Clear)
    $action = '履歴に保存'
    if ($Clear) { $action = '履歴を消去' }
    if (!$PSCmdlet.ShouldProcess($Path, $action)) { return }
    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path))
    $lock = Open-ApiHistoryLock ($Path + '.lock')
    try {
        if ($Clear) {
            [IO.File]::Delete($Path)
            return
        }
        $previous = @(Read-ApiHistory $Path)
        $lines = $Request.Headers -split '\r\n?|\n' | Where-Object {
            $_ -notmatch '(?i)^[^:]*(authoriz|auth(?!or)|cookie|token|key|secret|pass(?:w|phrase|code)|pwd|signature|credential|session|jwt)[^:]*:'
        }
        $item = [pscustomobject][ordered]@{
            Method = $Request.Method; Url = $Request.Url; Query = $Request.Query
            Headers = $lines -join "`r`n"; ContentType = $Request.ContentType
            Body = $Request.Body; Auth = $Request.Auth; Timeout = $Request.Timeout
            CheckDns = $Request.CheckDns
        }
        if ($previous.Count -and (Test-ApiSameRequest $previous[0] $item)) { return $previous }
        $saved = @($item)
        foreach ($entry in $previous) {
            if ($saved.Count -ge 30) { break }
            if (!(Test-ApiSameRequest $entry $item)) { $saved += $entry }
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
