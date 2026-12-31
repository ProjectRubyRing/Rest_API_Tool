#requires -Version 5.1
# JSON の解析に使う System.Web.Extensions は、起動を遅らせないよう Api.ps1 で読み込む。

function Write-ApiFinding {
    param($Level, $Fact, $Cause, $Next)
    [pscustomobject]@{ Level = $Level; Fact = $Fact; Cause = $Cause; Next = $Next }
}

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
        'TryAgain' { 'DNS サーバーが応答しない'; break }
        'Refused' { '接続の拒否'; break }
        'ConnectFailure|Unreachable' { '接続できない'; break }
        'Reset|Aborted|Closed|KeepAlive|ReceiveFailure|SendFailure|IOException' { '通信の切断'; break }
        default { '通信エラー' }
    }
    "${label}: $Code"
}

function Get-HttpFinding {
    param([int]$Code)
    $rules = @{
        200 = @('OK','HTTP としては成功しています。','業務処理も成功しているか、件数が想定どおりかを、本文と API 仕様で確認してください。')
        201 = @('Created','データが作成されました。','Location ヘッダーや本文で、作成されたデータの ID を確認してください。')
        202 = @('Accepted','依頼は受け付けられましたが、処理が完了したかどうかはまだ分かりません。','API 仕様にある進捗確認用の URL やジョブ ID で、完了を確認してください。')
        204 = @('No Content','成功です。本文がないのは正常な動作です。','反映結果を確かめる場合は、参照用の API を実行してください。')
        206 = @('Partial Content','データの一部だけが返されています。','Range と Content-Range を見比べ、必要な範囲がそろっているか確認してください。')
        304 = @('Not Modified','前回の取得から更新がないと判定されています。','更新があるはずの場合は、送信した If-None-Match や If-Modified-Since の値を確認してください。')
        400 = @('Bad Request','必須パラメーターの不足、型の誤り、本文の構文エラーなどが考えられます。','本文のエラー内容と API 仕様を見比べてください。クエリを二重にエンコードしていないかも確認してください。')
        401 = @('Unauthorized','認証情報がない、誤っている、または期限が切れている可能性があります。','認証方式と WWW-Authenticate ヘッダーを確認してください。トークンの場合は、発行元・対象 API・有効期限と、この PC の時刻も確認してください。')
        403 = @('Forbidden','権限の不足、送信元の制限、ゲートウェイや WAF による拒否が考えられます。','この操作に必要なスコープやロールと、許可されている送信元を確認し、サーバー側の拒否ログと照合してください。')
        404 = @('Not Found','URL のパス、データの ID、API のバージョン、接続先の環境のいずれかが違う可能性があります。','ベース URL、ステージ名、末尾のスラッシュ、対象データの有無を確認してください。')
        405 = @('Method Not Allowed','この URL では、指定した HTTP メソッドを使えない可能性があります。','Allow ヘッダーと API 仕様で、使えるメソッドを確認してください。')
        406 = @('Not Acceptable','サーバーが、指定された形式で応答を返せない可能性があります。','Accept ヘッダーの値と、API が対応する形式を見比べてください。')
        407 = @('Proxy Authentication Required','途中のプロキシが認証を求めています。','この PC のプロキシ設定と、Proxy-Authenticate ヘッダーを確認してください。')
        408 = @('Request Timeout','サーバーが、リクエストの受信を待ちきれずに打ち切った可能性があります。','送信した本文のサイズ、回線の状態、サーバー側の受信タイムアウトを確認してください。')
        409 = @('Conflict','重複した登録、またはほかの更新との競合が考えられます。','対象データの現在の状態を確認してください。同じ処理がすでに完了していないかも確認してください。')
        412 = @('Precondition Failed','If-Match などの更新条件が、現在のデータと合っていない可能性があります。','最新のデータを取得し直し、ETag や更新日時を比べてください。')
        413 = @('Payload Too Large','送信した本文が、受信できるサイズの上限を超えた可能性があります。','ゲートウェイとアプリの両方で、リクエストサイズの上限を確認してください。')
        415 = @('Unsupported Media Type','送信した本文の形式や文字コードに、サーバーが対応していない可能性があります。','Content-Type（charset を含む）と、実際に送った本文の形式が合っているか確認してください。')
        422 = @('Unprocessable Content','本文は読み取れたものの、値や項目の組み合わせが検証条件を満たしていない可能性があります。','本文の errors や detail で対象の項目を特定し、型・範囲・必須条件を確認してください。')
        429 = @('Too Many Requests','一定時間内の呼び出し回数や、同時実行数の上限に達した可能性があります。','Retry-After と利用枠を確認し、時間を空けてください。再送は、二重に実行しても問題のない操作だけにしてください。')
        500 = @('Internal Server Error','アプリの内部、または DB や外部 API などの依存先でエラーが起きた可能性があります。','実行日時とリクエスト ID を手がかりに、アプリの例外ログと依存先のログを確認してください。')
        502 = @('Bad Gateway','ゲートウェイやロードバランサーが、バックエンドから正しい応答を受け取れなかった可能性があります。','中継側のログと、バックエンドの稼働状況・接続設定・応答形式を確認してください。')
        503 = @('Service Unavailable','一時的な過負荷、メンテナンス、正常な接続先がない状態が考えられます。','稼働状況、ヘルスチェックの結果、リソースの使用量、Retry-After を確認してください。')
        504 = @('Gateway Timeout','ゲートウェイやロードバランサーが、バックエンドの応答を待ちきれずに打ち切った可能性があります。','中継側のタイムアウト設定と、バックエンド・DB・外部 API の処理時間を見比べてください。')
    }
    $level = '情報'
    if ($Code -ge 400) { $level = '重要' }
    elseif ($Code -ge 300 -and $Code -ne 304) { $level = '注意' }
    $rule = $rules[$Code]
    if (!$rule) {
        if ($Code -ge 500) { $rule = @('','サーバー側で処理に失敗しています。','実行日時とリクエスト ID を手がかりに、中継側とアプリのログを確認してください。') }
        elseif ($Code -ge 400) { $rule = @('','サーバーがリクエストを受け付けませんでした。','本文にある理由を確認し、送信した内容と API 仕様を見比べてください。') }
        elseif ($Code -ge 300) { $rule = @('','別の URL が案内された可能性があります。このツールは自動では移動しません。','Location ヘッダーの URL を確認してください。その URL へ送り直す場合は、認証情報を送ってよい相手かどうかも確認してください。') }
        else { $rule = @('') + $rules[200][1..2] }
    }
    Write-ApiFinding -Level $level -Fact "HTTP $Code $($rule[0])".TrimEnd() -Cause $rule[1] -Next $rule[2]
}

function Get-JsonDiagnostic {
    param([string]$Body, [int]$Code, [switch]$ProblemDetails, [switch]$Guess)
    $parser = [Web.Script.Serialization.JavaScriptSerializer]::new()
    $parser.RecursionLimit = 64
    $root = $null
    $valid = $true
    try { $root = $parser.DeserializeObject($Body) }
    catch [ArgumentException], [InvalidOperationException], [FormatException], [OverflowException] { $valid = $false }
    # 解析器は {'a':1} や {a:1} も受け付けるが、JSON の仕様では誤り。
    if ($Body -match '^\s*\{\s*[^\s"}]') { $valid = $false }
    if (!$valid) {
        # Content-Type が JSON でなければ、[INFO] で始まるログなどを JSON の誤りとして扱わない。
        if ($Guess) { return }
        Write-ApiFinding -Level '注意' -Fact '本文を JSON として解析できません。' -Cause '構文の誤り、途中で切れたデータ、文字コードの違いなどが考えられます。' -Next '本文の先頭と末尾、引用符、括弧、カンマを確認してください。入れ子が 64 段を超える JSON は、このツールでは解析できません。'
        return
    }
    if ($Guess) {
        Write-ApiFinding -Level '注意' -Fact '本文は JSON ですが、Content-Type は JSON ではありません。' -Cause 'サーバーの Content-Type の設定誤り、または中継での変換が考えられます。' -Next 'Accept と、応答の Content-Type を見比べてください。'
    }

    $empty = ''
    if ($null -eq $root) { $empty = 'null' }
    elseif ($root -is [array] -and !$root.Length) { $empty = '空の配列' }
    elseif ($root -is [Collections.IDictionary] -and !$root.psbase.Count) { $empty = '空のオブジェクト' }
    if ($empty) {
        Write-ApiFinding -Level '情報' -Fact "JSON の中身がありません（$empty）。" -Cause '条件に合うデータがない可能性があります。' -Next '検索条件、ページ番号、参照できる範囲を確認し、期待した件数と見比べてください。'
        return
    }
    if ($ProblemDetails -and $root -is [Collections.IDictionary]) {
        $status = $root['status']
        if (($status -is [int] -or $status -is [string]) -and "$status" -match '^[1-5][0-9]{2}$' -and [int]$status -ne $Code) {
            Write-ApiFinding -Level '注意' -Fact "HTTP のステータスは $Code ですが、本文（Problem Details）の status は $status です。" -Cause '中継やキャッシュで応答が書き換えられたか、アプリのステータス設定が誤っている可能性があります。' -Next '同じリクエストについて、アプリとゲートウェイのログに残ったステータスを見比べてください。'
        }
    }
    # 配列の各要素に含まれる部分失敗も調べる。巨大な応答で画面やレポートを埋めない。
    # 数えるのは名前の付いた項目だけ。配列の要素数で上限を使い切ると、要素の中を調べられない。
    $queue = [Collections.Queue]::new()
    $queue.Enqueue(@{ Value = $root; Path = '$' })
    $visited = 0
    $signals = 0
    $limited = $partial = $false
    while ($queue.Count -and !$limited) {
        $entry = $queue.Dequeue()
        $node = $entry.Value
        if ($node -is [array]) {
            for ($i = 0; $i -lt $node.Length; $i++) {
                # 1,000 個を超える要素を待たせても、項目の上限に達して調べられない。
                if ($i -ge 10000 -or $queue.Count -gt 1000) { $partial = $true; break }
                $value = $node[$i]
                if (($value -is [array] -or $value -is [Collections.IDictionary]) -and $value.psbase.Count -gt 0) {
                    $queue.Enqueue(@{ Value = $value; Path = "$($entry.Path)[$i]" })
                }
            }
            continue
        }
        if ($node -isnot [Collections.IDictionary]) { continue }
        foreach ($key in $node.psbase.Keys) {
            if (++$visited -gt 1000 -or $signals -ge 10) { $limited = $true; break }
            $value = $node[$key]
            if ($null -eq $value) { continue }
            $path = $entry.Path
            if ($key -match '^[a-zA-Z_][a-zA-Z0-9_-]{0,40}$') { $path += ".$key" }
            else { $path += '[…]' }
            $complex = $value -is [array] -or $value -is [Collections.IDictionary]
            if ($complex -and $value.psbase.Count -gt 0) { $queue.Enqueue(@{ Value = $value; Path = $path }) }
            $signal = ''
            # 本文の自由記述には機密データが含まれ得るため、根拠はパスと検出した分類に限定する。
            if ($value -is [string] -and $key -in 'error','errorCode','code','message','detail','error_description','faultstring') {
                if ($value -eq 'invalid_token') {
                    Write-ApiFinding -Level '注意' -Fact "$path が invalid_token です。" -Cause 'アクセストークンの期限切れ、失効、形式の誤りが考えられます。' -Next 'トークンの有効期限、発行元、対象 API、利用環境を確認してください。トークンそのものは共有しないでください。'
                    $signals++
                    continue
                }
                if ($value -eq 'insufficient_scope') {
                    Write-ApiFinding -Level '注意' -Fact "$path が insufficient_scope です。" -Cause 'この操作に必要な権限（スコープ）が不足している可能性があります。' -Next '操作に必要なスコープと、トークンに付与されたスコープを見比べてください。'
                    $signals++
                    continue
                }
                if ($value -match '(?i)timed out|deadline exceeded|gateway timeout|ETIMEDOUT|タイムアウトしました') {
                    Write-ApiFinding -Level '注意' -Fact "$path に、タイムアウトを示す記述があります。" -Cause '応答を返したサーバー、またはその先のバックエンドで、待ち時間の上限を超えた可能性があります。' -Next 'このツールで計測した所要時間と、サーバー側のタイムアウト設定、依存先の応答時間を見比べてください。'
                    $signals++
                    continue
                }
            }
            $text = ''
            if (!$complex) { $text = "$value".Trim().ToLowerInvariant() }
            if ($key -in 'success','ok','succeeded' -and $text -in 'false','0') {
                $signal = "$path が $text です。"
            } elseif ($key -in 'error','errors','errorCode','error_code','fault','faultcode' -and
                (($complex -and $value.psbase.Count -gt 0) -or (!$complex -and $text -notmatch '^(0*|false|none|null|ok|success)$'))) {
                $signal = "$path にエラー情報らしい値があります。"
            } elseif ($key -in 'status','statusCode','status_code' -and $text -match '^(fail|failed|failure|error|ng|[45]\d\d)$' -and
                !($ProblemDetails -and $path -eq '$.status')) {
                $signal = "$path が $("$value".Trim()) です。"
            }
            if ($signal) {
                $signals++
                $cause = 'アプリが、処理に失敗した詳細を返している可能性があります。'
                if ($Code -lt 300) { $cause = 'HTTP は成功でも、業務エラーや一部の項目だけの失敗が起きている可能性があります。' }
                Write-ApiFinding -Level '注意' -Fact $signal -Cause $cause -Next '本文のこの位置にある値と、前後のメッセージやエラーコードを確認し、API 仕様の成功条件と見比べてください。'
            }
        }
    }
    if ($limited -or $partial) {
        Write-ApiFinding -Level '情報' -Fact 'JSON の項目が多いため、途中までしか調べていません。' -Cause '調べていない項目に、エラー情報が残っている可能性があります。' -Next '本文全体を確認してください。調べるのは 1,000 項目まで、指摘は 10 件までです。'
    }
}

function Test-ApiStackTrace {
    param([string]$Body)
    # 大きな本文を正規表現で何度も走査しないよう、目印の語がある場合だけ詳しく調べる。
    foreach ($mark in 'stack trace:','traceback (most recent call last)','SQLSTATE[') {
        if ($Body.IndexOf($mark, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    if ($Body.IndexOf('at ', [StringComparison]::Ordinal) -lt 0) { return $false }
    # JSON の文字列に入ったスタックトレースでは、改行とタブが \n と \t の 2 文字になっている。
    return $Body -cmatch '(?:^|[\r\n]|\\n)(?:[ \t]|\\t)*at [\w.$/<>@-]+\([^()\r\n]{0,200}:\d+\)'
}

function Get-ApiAnalysis {
    param($Result)
    $dns = $Result.Dns
    if ($dns.State -eq '失敗') {
        $next = 'ホスト名と、接続中のネットワークを確認してください。同じ PC で Resolve-DnsName を実行した結果とも比べてください。'
        if (!$Result.DnsOnly) { $next += 'プロキシ側でだけ名前解決できる環境では、「送信前に DNS 確認」をオフにすると送信できます。' }
        Write-ApiFinding -Level '重要' -Fact "名前解決に失敗しました（$(Format-ApiError $dns.Error)）。HTTP は送信していません。" -Cause 'ホスト名の誤り、社内 DNS や VPN への未接続、DNS サーバーの応答の遅れが考えられます。' -Next $next
    } elseif ($dns.State -eq '中止' -or $Result.Error -eq 'Canceled') {
        if ($Result.Sent) {
            Write-ApiFinding -Level '注意' -Fact '通信中に実行を中止しました。' -Cause 'リクエストがサーバーに届き、処理が進んでいる可能性があります。' -Next '更新系の操作は、再実行の前に、すでに処理されていないか確認してください。'
        } else {
            Write-ApiFinding -Level '注意' -Fact '送信する前に実行を中止しました。' -Cause 'HTTP は送信していません。' -Next '必要であれば、もう一度実行してください。'
        }
    } elseif ($Result.DnsOnly) {
        Write-ApiFinding -Level '情報' -Fact "DNS 確認の結果は「$($dns.State)」です。" -Cause 'この PC で名前解決だけを行いました。HTTP は送信していません。' -Next 'アドレスが、想定した接続先のものか確認してください。実際に接続できるか、TLS に問題がないかは、送信して確かめてください。'
    }
    if ($dns.Ms -ge 1000) {
        Write-ApiFinding -Level '注意' -Fact "名前解決に $($dns.Ms.ToString('N0')) ms かかりました。" -Cause '目安の 1 秒を超えています。DNS サーバーの応答やネットワークが遅い可能性があります。' -Next 'DNS 確認を何回か実行し、毎回遅いか確かめてください。続く場合は、利用中の DNS サーバーを確認してください。'
    }
    if ($Result.Error -and $Result.Error -ne 'Canceled') {
        $next = 'リクエストがサーバーに届き、処理されている可能性があります。更新系の操作は、再送の前に、実行日時を手がかりに反映状況を確認してください。'
        $unreached = '接続が確立する前の失敗なので、リクエストは処理されていないと考えられます。原因を取り除いてから送信し直してください。'
        $detail = switch -Regex ($Result.Error) {
            '^Timeout$' { "制限時間の $($Result.Timeout) 秒以内に完了しませんでした。サーバーの処理時間、応答のサイズ、回線の状態を確認してください。"; break }
            'TimedOut' { '接続先から応答がありません。URL のホスト名とポート、ファイアウォール、ネットワークの経路を確認してください。'; break }
            'TLS|TrustFailure|SecureChannel' { '安全な接続（TLS）を確立できませんでした。証明書の有効期限・ホスト名・発行元、対応する TLS のバージョン、この PC の時刻を確認してください。'; $next = $unreached; break }
            'NameResolution|HostNotFound|NoData|TryAgain' { '接続先またはプロキシのホスト名を解決できませんでした。'; $next = $unreached; break }
            'Refused|ConnectFailure|Unreachable' { '接続先に接続できませんでした。ポート番号、サービスの起動状態、プロキシやネットワークの経路を確認してください。'; $next = $unreached; break }
            default {
                '応答を受け取り終える前に、通信が切れました。接続先とプロキシのログを確認してください。'
                if (!$Result.Code -and $Result.Uri.Scheme -eq 'https') { 'URL のポートが HTTPS に対応していない場合にも起こります。' }
                if (!$Result.Code -and $Result.Method -in 'GET','HEAD') {
                    $next = 'リクエストがサーバーに届いている可能性があります。GET と HEAD では、応答がないまま接続が切れると .NET が 1 回だけ送り直すため、サーバーのログに同じリクエストが 2 件残る場合があります。'
                }
            }
        }
        Write-ApiFinding -Level '重要' -Fact "通信が完了しませんでした（$(Format-ApiError $Result.Error)）。" -Cause (-join $detail) -Next $next
    }
    if (!$Result.Sent) { return }
    if ($Result.Uri.Scheme -eq 'http' -and !$Result.Uri.IsLoopback) {
        Write-ApiFinding -Level '注意' -Fact '暗号化されない HTTP で通信しました。' -Cause '通信の内容を、途中で読み取られる可能性があります。' -Next '認証情報や機密データを扱う場合は、HTTPS の URL を使えるか確認してください。'
    }
    if (!$Result.Code) { return }
    Get-HttpFinding $Result.Code
    $headers = $Result.ResponseHeaders
    if ($Result.Code -ge 400) {
        foreach ($name in 'X-Request-Id','X-Correlation-Id','X-Amzn-RequestId','Traceparent') {
            if ($headers[$name]) {
                Write-ApiFinding -Level '情報' -Fact "応答に $name ヘッダーがあります。" -Cause 'この ID で、サーバー側の処理を追跡できる可能性があります。' -Next 'サーバーの担当者に ID の値と実行日時を伝えると、ゲートウェイ・アプリ・依存先のログを照合しやすくなります。'
                break
            }
        }
    }
    if ($headers['Retry-After']) {
        $wait = $headers['Retry-After']
        $fact = 'Retry-After ヘッダーで、再実行できる日時が指定されています。'
        if ($wait -match '^\d{1,10}$') { $fact = "Retry-After ヘッダーで、$wait 秒待つよう指定されています。" }
        Write-ApiFinding -Level '注意' -Fact $fact -Cause '一時的な利用制限やメンテナンスの可能性があります。' -Next '指定された時間が過ぎてから再実行してください。このツールは自動では再送しません。'
    }
    foreach ($name in 'RateLimit-Remaining','X-RateLimit-Remaining') {
        if ($headers[$name] -eq '0') {
            Write-ApiFinding -Level '注意' -Fact "$name が 0 です。" -Cause '呼び出し回数の枠を使い切った可能性があります。' -Next '枠がリセットされる時刻と、同じ枠を使うほかの利用者の呼び出し状況を確認してください。'
        }
    }
    if ($Result.HttpMs -ge 3000) {
        $phase = '応答が返り始めるまでに時間がかかっています。接続またはサーバー側の処理が遅い可能性があります。'
        if ($Result.HeaderMs -lt $Result.HttpMs / 2) { $phase = '本文の受信に時間がかかっています。応答のサイズが大きいか、回線が遅い可能性があります。' }
        Write-ApiFinding -Level '注意' -Fact "通信に $($Result.HttpMs.ToString('N0')) ms かかりました（応答ヘッダーを受け取るまで $($Result.HeaderMs.ToString('N0')) ms）。" -Cause $phase -Next '3 秒以上を遅延の目安にしています。ふだんの所要時間や、サービスの目標値と比べてください。'
    }
    if ($Result.CharsetUnsupported) {
        Write-ApiFinding -Level '注意' -Fact "本文の文字コードの指定（$($Result.CharsetUnsupported)）に対応していないため、UTF-8 として表示しました。" -Cause '本文が正しく表示されていない可能性があります。' -Next 'サーバーが指定した charset の値と、実際の文字コードを確認してください。'
    } elseif ($Result.CharsetWarning) {
        Write-ApiFinding -Level '注意' -Fact "本文に、文字コード $($Result.Encoding) では読み取れない文字がありました。" -Cause '実際の文字コードが指定と違うか、データが壊れている可能性があります。' -Next 'Content-Type の charset と、サーバーが実際に出力している文字コードを確認してください。'
    }
    if ($Result.ExpandFailed) {
        Write-ApiFinding -Level '注意' -Fact "Content-Encoding は $($Result.ExpandFailed) ですが、本文をその形式で展開できませんでした。" -Cause '圧縮されていない本文に誤ってヘッダーが付いたか、圧縮データが壊れている可能性があります。' -Next 'サーバーと中継側の圧縮設定を確認してください。Accept-Encoding: identity を指定すると、圧縮しない応答を求められます。'
    }
    # HEAD では本文がないため比較しない。圧縮された本文は、展開する前のバイト数で比べる。
    $declared = 0L
    if (!$Result.Truncated -and $Result.Method -ne 'HEAD' -and $Result.Code -notin 204,205,304 -and
        !$headers['Transfer-Encoding'] -and
        [long]::TryParse($headers['Content-Length'], [ref]$declared) -and $Result.ReceivedBytes -ne $declared) {
        Write-ApiFinding -Level '重要' -Fact "Content-Length は $($declared.ToString('N0')) バイトですが、読み取れた本文は $($Result.ReceivedBytes.ToString('N0')) バイトでした。" -Cause '転送が途中で切れたか、サーバーが誤った長さを設定している可能性があります。本文が欠けているおそれがあるため、JSON の解析は省略しました。' -Next 'もう一度取得しても同じか確かめ、サーバーと中継側の転送ログを確認してください。'
        return
    }
    if ($Result.Truncated) {
        Write-ApiFinding -Level '注意' -Fact '本文が大きいため、先頭の 2 MiB だけを保持しています。' -Cause '残りの本文は取得していません。JSON の解析は省略しました。' -Next 'ページの指定や検索条件の絞り込みで、応答を小さくできるか確認してください。'
        return
    }
    if ($Result.Error) {
        $fact = '本文を受信する前に、通信が終わりました。'
        if ($Result.Bytes) { $fact = "本文は、途中の $($Result.Bytes.ToString('N0')) バイトまでしか受信できていません。" }
        Write-ApiFinding -Level '注意' -Fact $fact -Cause '応答ヘッダーを受け取った後に、通信が中断されました。JSON の解析は省略しました。' -Next '本文が必要な場合は、上の指摘を確認してから取得し直してください。'
        return
    }
    if ($Result.Method -eq 'HEAD' -or $Result.Code -in 204,205,304) { return }
    $body = $Result.Body.Trim()
    $type = [string]$headers['Content-Type']
    if (!$body) {
        Write-ApiFinding -Level '情報' -Fact 'レスポンス本文が空です。' -Cause '本文を返さない仕様か、条件に合うデータがなかった可能性があります。' -Next 'この操作で本文が返る仕様かどうかを、API 仕様で確認してください。'
        return
    }
    if ($Result.Encoding -eq 'Base64') {
        Write-ApiFinding -Level '情報' -Fact '本文はテキストではないため、Base64 で表示しています。' -Cause '画像や PDF などのバイナリ、またはこのツールで展開できない圧縮形式です。JSON の解析は省略しました。' -Next 'Content-Type と Content-Encoding を確認してください。元のデータは、Base64 をデコードすると取り出せます。'
        return
    }
    $json = $type -match '[/+]json(?:\s*;|$)'
    if (!$type) {
        Write-ApiFinding -Level '注意' -Fact '応答に Content-Type ヘッダーがありません。' -Cause '受け取る側が、本文の形式を誤って判断する可能性があります。' -Next 'API と中継側のヘッダー設定を確認してください。'
    }
    if ($body -match '^(?:<!DOCTYPE\s+html|<html\b)' -or $type -match '^text/html') {
        Write-ApiFinding -Level '注意' -Fact 'HTML の応答が返されました。' -Cause 'API ではなく、ログイン画面や、プロキシ・ゲートウェイのエラーページが返った可能性があります。' -Next 'URL と認証の要否を確認してください。本文のタイトルや中継側のアクセスログで、どこが返した応答かを調べられます。'
    }
    if ($json -or $body -match '^[\[{]') {
        Get-JsonDiagnostic -Body $body -Code $Result.Code -Guess:(!$json -and $type) -ProblemDetails:($type -match '^application/problem\+json(?:\s*;|$)')
    }
    if (Test-ApiStackTrace $body) {
        Write-ApiFinding -Level '注意' -Fact '本文に、例外のスタックトレースまたは SQLSTATE らしい記述があります。' -Cause 'サーバー内部の実装情報が、API の利用者に見えている可能性があります。' -Next '共有する前に本文を確認してください。サーバー側では、エラーの詳細を応答に含めない設定を検討してください。'
    }
}
