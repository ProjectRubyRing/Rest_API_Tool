#requires -Version 5.1
Add-Type -AssemblyName System.Web.Extensions

function Write-ApiFinding {
    param($Level, $Fact, $Cause, $Next)
    [pscustomobject]@{ Level = $Level; Fact = $Fact; Cause = $Cause; Next = $Next }
}

function Get-HttpFinding {
    param([int]$Code)
    $rules = @{
        202 = @('非同期処理を受け付けました。完了は未確認です。','仕様で指定された進捗照会先やジョブ ID を確認します。')
        206 = @('リソースの一部が返されています。','Range と Content-Range を照合し、必要な範囲が揃っているか確認します。')
        304 = @('条件付き取得で更新なしと判定されています。','If-None-Match / If-Modified-Since と保存済みの内容を照合します。')
        400 = @('必須パラメーター不足、型の不一致、本文の構文エラーが考えられます。','本文のエラー位置と API 定義を照合し、クエリの二重エンコードも確認します。')
        401 = @('認証情報が未指定、無効、または期限切れの可能性があります。','WWW-Authenticate、認証方式、トークンの発行元・対象・有効期限と端末時刻を照合します。')
        403 = @('権限、送信元制限、ゲートウェイのポリシーによる拒否が考えられます。','対象操作のスコープとロール、許可された送信元、拒否ログを確認します。')
        404 = @('経路、リソース ID、バージョンや環境の相違が考えられます。','ベース URL、ステージ、末尾のスラッシュ、対象データの有無を照合します。')
        405 = @('対象の経路が指定メソッドに対応していない可能性があります。','Allow ヘッダーを API 定義の許可メソッドと照合します。')
        406 = @('サーバーが指定された応答形式を提供できない可能性があります。','Accept と対応メディアタイプを照合します。')
        407 = @('プロキシで認証が必要です。','ネットワーク設定と Proxy-Authenticate を確認します。')
        408 = @('サーバー側でリクエストの受信期限を超えた可能性があります。','送信サイズ、回線遅延、サーバーの受信期限を調べます。')
        409 = @('重複登録や競合する更新の可能性があります。','現在の状態と一意制約、すでに処理が完了していないかを確認します。')
        412 = @('更新条件が現在のリソースと一致していない可能性があります。','ETag と If-Match、更新日時を比較します。')
        413 = @('送信サイズが受信上限を超えた可能性があります。','ゲートウェイとアプリの両方でリクエストサイズ上限を確認します。')
        415 = @('送信形式や文字コードがサポート外の可能性があります。','Content-Type、charset と実際の本文形式を照合します。')
        422 = @('本文の値や項目の組み合わせが検証条件を満たしていない可能性があります。','errors や detail の対象項目を特定し、型・範囲・必須条件を照合します。')
        429 = @('一定時間の呼び出し回数や同時実行数が上限に達した可能性があります。','Retry-After、利用枠と並列数を確認し、再送が安全な操作だけ待機後に実行します。')
        500 = @('アプリ内部や依存先で例外が発生した可能性があります。','時刻とリクエスト ID でアプリの例外ログ、DB や依存先の記録を確認します。')
        502 = @('中継サーバーが上流から正常な応答を得られなかった可能性があります。','中継ログと上流の接続、TLS、応答形式、稼働状況を照合します。')
        503 = @('一時的な過負荷、保守、正常な接続先の不足が考えられます。','稼働状況、ヘルスチェック、リソース使用量と Retry-After を確認します。')
        504 = @('中継側で上流の応答待ちが期限を超えた可能性があります。','中継側の期限、上流の所要時間、DB や外部 API の待ち時間を照合します。')
    }
    $level = '情報'
    if ($Code -ge 400) { $level = '重要' }
    elseif ($Code -ge 300 -and $Code -ne 304) { $level = '注意' }
    $rule = $rules[$Code]
    if (!$rule) {
        if ($Code -ge 500) { $rule = @('サーバー側の処理に失敗しています。','時刻と相関 ID を使い、中継とアプリのログを調べます。') }
        elseif ($Code -ge 400) { $rule = @('リクエストが拒否されました。','本文の理由を確認し、仕様と入力値を比較します。') }
        elseif ($Code -ge 300) { $rule = @('転送や別の取得先が案内された可能性があります。自動追従はしていません。','Location の宛先、認証の要否、メソッドの扱いを確認します。') }
        else { $rule = @('HTTP の成功応答を受信しました。','業務処理の成否や返却件数を本文・API 仕様と照合します。') }
    }
    Write-ApiFinding -Level $level -Fact "HTTP $Code" -Cause $rule[0] -Next $rule[1]
}

function Get-JsonDiagnostic {
    param([string]$Body, [int]$Code, [switch]$ProblemDetails)
    $parser = [Web.Script.Serialization.JavaScriptSerializer]::new()
    $parser.RecursionLimit = 64
    try { $root = $parser.DeserializeObject($Body) }
    catch [ArgumentException], [InvalidOperationException], [FormatException], [OverflowException] {
        Write-ApiFinding -Level '注意' -Fact '本文を JSON として解析できません。' -Cause '構文エラー、末尾の欠落、文字コードや解析器の制限が考えられます。' -Next '先頭と末尾、引用符、括弧、エスケープを確認します。深さの上限は 64 です。'
        return
    }

    if ($null -eq $root -or ($root -is [array] -and !$root.Length) -or
        ($root -is [Collections.IDictionary] -and !$root.psbase.Count)) {
        Write-ApiFinding -Level '情報' -Fact 'JSON の最上位は null または空の配列・オブジェクトです。' -Cause '該当データが存在しない可能性があります。' -Next '取得条件、ページ番号、参照範囲と期待件数を照合します。'
        return
    }
    if ($ProblemDetails -and $root -is [Collections.IDictionary]) {
        $status = $root['status']
        if (($status -is [int] -or $status -is [string]) -and "$status" -match '^[1-5][0-9]{2}$' -and [int]$status -ne $Code) {
            Write-ApiFinding -Level '注意' -Fact "HTTP $Code と Problem Details の status ($status) が異なります。" -Cause '中継・キャッシュでの応答変換、またはアプリ側のステータス設定に相違がある可能性があります。' -Next '同じリクエストのアプリログとゲートウェイの送信ステータスを比較します。'
        }
    }
    # 配列の各要素に含まれる部分失敗も調べる。巨大な応答で画面やレポートを埋めない。
    $queue = [Collections.Queue]::new()
    $queue.Enqueue(@{ Value = $root; Path = '$' })
    $visited = 0
    $signals = 0
    $limited = $false
    while ($queue.Count -and !$limited) {
        $entry = $queue.Dequeue()
        $node = $entry.Value
        $isArray = $node -is [array]
        if (!$isArray -and $node -isnot [Collections.IDictionary]) { continue }
        if ($isArray) { $keys = 0..([Math]::Min(1000, $node.Length - 1)) }
        else { $keys = $node.psbase.Keys }
        foreach ($key in $keys) {
            if (++$visited -gt 1000 -or $signals -ge 10) { $limited = $true; break }
            $value = $node[$key]
            if ($null -eq $value) { continue }
            $path = $entry.Path
            if ($isArray) { $path += "[$key]" }
            elseif ($key -match '^[a-zA-Z_][a-zA-Z0-9_-]{0,40}$') { $path += ".$key" }
            else { $path += '[…]' }
            $complex = $value -is [array] -or $value -is [Collections.IDictionary]
            if ($complex -and $value.psbase.Count -gt 0) { $queue.Enqueue(@{ Value = $value; Path = $path }) }
            if ($isArray) { continue }
            $signal = ''
            # 本文の自由記述には機密データが含まれ得るため、根拠はパスと検出した分類に限定する。
            if ($value -is [string] -and $key -in 'error','errorCode','code','message','detail','error_description','faultstring') {
                if ($value -eq 'invalid_token') {
                    Write-ApiFinding -Level '注意' -Fact "$path = invalid_token" -Cause 'アクセストークンの期限切れ、失効、または形式の不一致が考えられます。' -Next '有効期間、発行元、対象 API と利用環境を照合します。トークン本体は共有しないでください。'
                    $signals++
                    continue
                }
                if ($value -eq 'insufficient_scope') {
                    Write-ApiFinding -Level '注意' -Fact "$path = insufficient_scope" -Cause '操作に必要な権限が不足している可能性があります。' -Next '対象操作の必須スコープと付与済みスコープを比較します。'
                    $signals++
                    continue
                }
                if ($value -match '(?i)timed out|deadline exceeded|gateway timeout|ETIMEDOUT|タイムアウトしました') {
                    Write-ApiFinding -Level '注意' -Fact "$path に時間切れを示す記述があります。" -Cause '応答を返したサーバーや上流サービスで待ち時間を超過した可能性があります。' -Next 'クライアント側の所要時間とサーバー側の処理期限、依存先の応答時間を比較します。'
                    $signals++
                    continue
                }
            }
            if ($key -in 'success','ok','succeeded' -and !$complex -and "$value" -in 'false','0') {
                $signal = "$path = $value"
            } elseif ($key -in 'error','errors','errorCode','error_code','fault','faultcode' -and
                (($complex -and $value.psbase.Count -gt 0) -or (!$complex -and "$value".Trim() -notin '','false','0','none','null'))) {
                $signal = "$path にエラー情報の候補があります。"
            } elseif ($key -in 'status','statusCode','status_code' -and !$complex -and "$value" -match '^(failed|failure|error|[45]\d\d)$' -and
                !($ProblemDetails -and $path -eq '$.status')) {
                $signal = "$path = $value"
            }
            if ($signal) {
                $signals++
                $cause = 'アプリケーションが処理失敗の詳細を返している可能性があります。'
                if ($Code -lt 300) { $cause = 'HTTP が成功でも、業務エラーや一部の項目だけ失敗した可能性があります。' }
                Write-ApiFinding -Level '注意' -Fact $signal -Cause $cause -Next '該当パスの値、同じ要素のメッセージ・原因コードと API の成功条件を照合します。'
            }
        }
    }
    if ($limited) {
        Write-ApiFinding -Level '情報' -Fact 'JSON 項目の走査を制限しました。' -Cause '未確認の項目があります。' -Next '本文全体を確認してください。走査は 1,000 項目、指摘は 10 件までです。'
    }
}

function Get-ApiAnalysis {
    param($Result)
    $dns = $Result.Dns
    if ($dns.State -eq '失敗') {
        Write-ApiFinding -Level '重要' -Fact "名前解決に失敗しました（$($dns.Error)）。HTTP 未送信です。" -Cause 'ホスト名の誤り、社内 DNS・VPN の未接続、名前解決の遅延が考えられます。' -Next 'ホスト名と利用ネットワークを確認し、同じ端末の Resolve-DnsName と比較します。プロキシ側だけで解決できる場合もあります。'
    } elseif ($dns.State -eq '中止' -or $Result.Error -eq 'Canceled') {
        Write-ApiFinding -Level '注意' -Fact '実行を中止しました。' -Cause '送信済みの場合はサーバー側で処理が進んでいることがあります。' -Next '更新系の再実行前に処理済みか確認します。'
    } elseif ($Result.DnsOnly) {
        Write-ApiFinding -Level '情報' -Fact "DNS 確認結果　$($dns.State)" -Cause '端末で確認したアドレスです。HTTP は送信していません。' -Next '想定した接続先とアドレスを照合します。到達性や TLS は別途確認が必要です。'
    }
    if ($dns.Ms -ge 1000) {
        Write-ApiFinding -Level '注意' -Fact "名前解決に $($dns.Ms) ms かかりました。" -Cause '目安の 1 秒を超えています。DNS 応答やネットワークに遅延がある可能性があります。' -Next '同じ端末の複数回の DNS 結果と利用中の DNS サーバーを確認します。'
    }
    if ($Result.Error -and $Result.Error -ne 'Canceled') {
        $detail = switch -Regex ($Result.Error) {
            'Timeout|TimedOut' { '処理や転送が期限内に完了しませんでした。回線、応答サイズ、上流の処理時間を調べます。'; break }
            'TLS|TrustFailure|SecureChannel' { 'TLS 交渉に失敗した可能性があります。証明書の有効期限、ホスト名、信頼チェーンと端末時刻を確認します。'; break }
            'NameResolution|HostNotFound|NoData|TryAgain' { 'ホストまたはプロキシの名前解決を確認します。'; break }
            'Refused|ConnectFailure|Unreachable' { '接続先ポート、サービスの待受状態、プロキシやネットワーク経路を確認します。'; break }
            default { '通信の中断や応答の欠落が考えられます。プロキシと接続先の記録を確認します。' }
        }
        Write-ApiFinding -Level '重要' -Fact "通信失敗（$($Result.Error)）" -Cause $detail -Next 'サーバー側の処理状況を時刻で照合します。更新処理の二重実行に注意してください。'
    }
    if (!$Result.Sent) { return }
    if ($Result.Uri.Scheme -eq 'http' -and !$Result.Uri.IsLoopback) {
        Write-ApiFinding -Level '注意' -Fact '接続先が HTTP です。' -Cause '通信内容が暗号化されません。' -Next '認証情報や機密データを扱う場合は接続先の HTTPS 対応を確認します。'
    }
    if (!$Result.Code) { return }
    Get-HttpFinding $Result.Code
    $headers = $Result.ResponseHeaders
    if ($Result.Code -ge 400) {
        foreach ($name in 'X-Request-Id','X-Correlation-Id','X-Amzn-RequestId','Traceparent') {
            if ($headers[$name]) {
                Write-ApiFinding -Level '情報' -Fact "応答に $name があります。" -Cause '対応する処理を追跡できる可能性があります。' -Next 'ヘッダーの値と実行日時を組み合わせ、ゲートウェイ、アプリ、依存先のログを照合します。'
                break
            }
        }
    }
    if ($headers['Retry-After']) {
        $wait = $headers['Retry-After']
        $fact = 'Retry-After が指定されています。'
        if ($wait -match '^\d{1,10}$') { $fact = "Retry-After は $wait 秒です。" }
        Write-ApiFinding -Level '注意' -Fact $fact -Cause '一時的な制限やメンテナンスの可能性があります。' -Next '指定秒数または HTTP 日付を確認します。自動再送は行いません。'
    }
    foreach ($name in 'RateLimit-Remaining','X-RateLimit-Remaining') {
        if ($headers[$name] -eq '0') {
            Write-ApiFinding -Level '注意' -Fact "$name が 0 です。" -Cause '呼び出し枠を使い切った可能性があります。' -Next 'リセット時刻、同じ利用枠の他のクライアントと実行間隔を確認します。'
        }
    }
    if ($Result.HttpMs -ge 3000) {
        $phase = 'ヘッダー受信までの待ち時間が長いため、接続やサーバー処理を確認します。'
        if ($Result.HeaderMs -lt $Result.HttpMs / 2) { $phase = '本文転送の比率が高いため、応答量や回線を確認します。' }
        Write-ApiFinding -Level '注意' -Fact "HTTP に $($Result.HttpMs) ms、ヘッダー受信までに $($Result.HeaderMs) ms かかりました。" -Cause $phase -Next '3 秒を目安に検出しています。平常時の実測値やサービスの目標値と比較します。'
    }
    if ($Result.CharsetWarning) {
        Write-ApiFinding -Level '注意' -Fact '未対応の文字コードまたは置換文字を検出しました。' -Cause '本文の一部を正しく復元できていない可能性があります。' -Next 'Content-Type の charset、実際のエンコーディング、末尾の欠落を確認します。'
    }
    # HEAD や圧縮された本文では、宣言された長さと保持したバイト数を直接比較できない。
    $declared = 0L
    if (!$Result.Truncated -and $Result.Method -ne 'HEAD' -and $Result.Code -notin 204,205,304 -and
        !$headers['Transfer-Encoding'] -and !$headers['Content-Encoding'] -and
        [long]::TryParse($headers['Content-Length'], [ref]$declared) -and $Result.Bytes -ne $declared) {
        Write-ApiFinding -Level '重要' -Fact "Content-Length は $declared バイト、保持した本文は $($Result.Bytes) バイトです。" -Cause '転送の途中終了、または長さの設定誤りが考えられます。' -Next '送信元と中継の転送量を照合し、接続の切断やタイムアウトを確認します。JSON 判定を省略しました。'
        return
    }
    if ($Result.Truncated -or $Result.Error) {
        Write-ApiFinding -Level '注意' -Fact '本文は途中までの可能性があります。' -Cause '受信上限（2 MiB）または通信の中断により、JSON 判定を省略しました。' -Next 'ページングや取得条件の絞り込みを検討し、転送状態を確認します。'
        return
    }
    if ($Result.Method -eq 'HEAD' -or $Result.Code -in 204,205,304) { return }
    $body = $Result.Body.Trim()
    $type = [string]$headers['Content-Type']
    if (!$body) {
        Write-ApiFinding -Level '情報' -Fact 'レスポンス本文が空です。' -Cause '本文が不要な操作、またはデータが返らなかった可能性があります。' -Next '成功時・失敗時のレスポンス仕様と期待するデータの有無を照合します。'
        return
    }
    if ($Result.Encoding -eq 'Base64') {
        Write-ApiFinding -Level '情報' -Fact 'バイナリまたは未展開の圧縮データを Base64 表示しました。' -Cause 'テキスト解析を省略しました。' -Next 'Content-Type と Content-Encoding を確認します。'
        return
    }
    $json = $type -match '[/+]json(?:\s*;|$)'
    if (!$type) {
        Write-ApiFinding -Level '注意' -Fact 'Content-Type がありません。' -Cause 'クライアントが内容を誤判定する可能性があります。' -Next 'API と中継側のヘッダー設定を確認します。'
    }
    if ($body -match '^(?:<!DOCTYPE\s+html|<html\b)' -or $type -match '^text/html') {
        Write-ApiFinding -Level '注意' -Fact 'HTML 形式の応答を検出しました。' -Cause 'ログイン画面、プロキシや中継側のエラーページの可能性があります。' -Next 'URL、認証の要否、HTML のタイトルと中継側のアクセスログを確認します。'
    }
    if ($json -or $body -match '^[\[{]') {
        if (!$json -and $type) {
            Write-ApiFinding -Level '注意' -Fact 'JSON に似た本文と Content-Type が一致しません。' -Cause '応答形式の指定や中継での変換が影響している可能性があります。' -Next 'Accept とレスポンスの Content-Type を比較します。'
        }
        Get-JsonDiagnostic -Body $body -Code $Result.Code -ProblemDetails:($type -match '^application/problem\+json(?:\s*;|$)')
    }
    if ($body -match '(?im)(?:\bstack trace:|\btraceback \(most recent call last\)|^\s*at [\w.$]+\([^)]{0,200}:\d+\)|\bSQLSTATE\[)') {
        Write-ApiFinding -Level '注意' -Fact '本文に例外のスタック情報または SQLSTATE の形式があります。' -Cause '内部の実装情報が応答に含まれている可能性があります。' -Next '共有前に内容を確認し、詳細な例外情報の出力先とエラー処理を点検します。'
    }
}
