#requires -Version 5.1
# 分析・レポート・画面で同じ表現を使う。画面の起動時にも読み込むため、軽いまま保つ。
function Format-ApiError {
    param([string]$Code)
    # 画面・レポートでは日本語で示し、調査に使えるよう元のコードも残す。
    if ($Code -eq 'Canceled') { return '中止' }
    if ($Code -eq 'Timeout') { return 'タイムアウト' }
    if ($Code -eq 'TLS') { return 'TLS 接続の失敗' }
    if ($Code -in 'タイムアウト','アドレスなし') { return $Code }
    $label = switch -Regex ($Code) {
        'TimedOut' { '接続のタイムアウト'; break }
        'TLS|TrustFailure|SecureChannel' { 'TLS 接続の失敗'; break }
        'HostNotFound|NoData|NameResolution' { 'ホスト名が見つからない'; break }
        'TryAgain' { '一時的な名前解決エラー'; break }
        'Refused' { '接続先による拒否'; break }
        'ConnectFailure|Unreachable' { '接続の失敗'; break }
        'Reset|Aborted|Closed|KeepAlive|ReceiveFailure|SendFailure|IOException' { '通信の切断'; break }
        default { '通信エラー' }
    }
    "$label [$Code]"
}
