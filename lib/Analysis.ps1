#requires -Version 5.1
Add-Type -AssemblyName System.Web.Extensions
. (Join-Path $PSScriptRoot 'ErrorText.ps1')

function Write-ApiFinding {
    param($Level, $Fact, $Cause, $Next)
    [pscustomobject]@{ Level = $Level; Fact = $Fact; Cause = $Cause; Next = $Next }
}

function Get-HttpFinding {
    param([int]$Code)
    $rules = @{
        200 = @('OK','サーバーはリクエストを正常に処理したと応答しました。','本文の処理結果や件数が想定どおりか、API の仕様と照らし合わせてください。')
        201 = @('Created','データが作成されました。','Location ヘッダーや本文で、作成されたデータの ID を確認してください。')
        202 = @('Accepted','依頼は受け付けられましたが、処理が完了したかどうかはまだ分かりません。','API 仕様にある進捗確認用の URL やジョブ ID で、完了を確認してください。')
        204 = @('No Content','処理は成功しました。このステータスでは本文は返りません。','反映結果を確かめる場合は、参照用の API を実行してください。')
        206 = @('Partial Content','データの一部だけが返されています。','Range と Content-Range を見比べ、必要な範囲がそろっているか確認してください。')
        304 = @('Not Modified','前回の取得から更新がないと判定されています。','更新があるはずの場合は、送信した If-None-Match や If-Modified-Since の値を確認してください。')
        400 = @('Bad Request','必須パラメーターの不足、型の誤り、本文の構文エラーなどが考えられます。','本文のエラー内容と API 仕様を見比べてください。クエリを二重にエンコードしていないかも確認してください。')
        401 = @('Unauthorized','認証情報がない、誤っている、または期限が切れている可能性があります。','認証方式と WWW-Authenticate ヘッダーを確認してください。トークンの場合は、発行元・対象 API・有効期限と、この PC の時刻も確認してください。')
        403 = @('Forbidden','権限の不足、送信元の制限、ゲートウェイや WAF による拒否が考えられます。','この操作に必要なスコープやロールと、許可されている送信元を確認し、サーバー側の拒否ログと照合してください。')
        404 = @('Not Found','URL のパス、データの ID、API のバージョン、接続先の環境のいずれかが違う可能性があります。','ベース URL、ステージ名、末尾のスラッシュ、対象データの有無を確認してください。')
        405 = @('Method Not Allowed','この URL では、指定した HTTP メソッドを使えない可能性があります。','Allow ヘッダーと API 仕様で、使えるメソッドを確認してください。')
        406 = @('Not Acceptable','サーバーが、指定された形式で応答を返せない可能性があります。','Accept ヘッダーの値と、API が対応する形式を見比べてください。')
        407 = @('Proxy Authentication Required','途中のプロキシが認証を求めています。','この PC のプロキシ設定と、Proxy-Authenticate ヘッダーを確認してください。')
        408 = @('Request Timeout','サーバーが制限時間内にリクエスト全体を受信できなかった可能性があります。','送信した本文のサイズ、回線の状態、サーバー側の受信タイムアウトを確認してください。')
        409 = @('Conflict','重複した登録、またはほかの更新との競合が考えられます。','対象データの現在の状態を確認してください。同じ処理がすでに完了していないかも確認してください。')
        412 = @('Precondition Failed','If-Match などの更新条件が、現在のデータと合っていない可能性があります。','最新のデータを取得し直し、ETag や更新日時を比べてください。')
        413 = @('Payload Too Large','送信した本文が、受信できるサイズの上限を超えた可能性があります。','ゲートウェイとアプリの両方で、リクエストサイズの上限を確認してください。')
        415 = @('Unsupported Media Type','送信した本文の形式や文字コードに、サーバーが対応していない可能性があります。','Content-Type（charset を含む）と、実際に送った本文の形式が合っているか確認してください。')
        422 = @('Unprocessable Content','本文は読み取れたものの、値や項目の組み合わせが検証条件を満たしていない可能性があります。','本文の errors や detail で対象の項目を特定し、型・範囲・必須条件を確認してください。')
        429 = @('Too Many Requests','一定時間内の呼び出し回数や、同時実行数の上限に達した可能性があります。','Retry-After と利用枠を確認し、時間を空けてください。再送は、二重に実行しても問題のない操作だけにしてください。')
        500 = @('Internal Server Error','アプリの内部、または DB や外部 API などの依存先でエラーが起きた可能性があります。','実行日時とリクエスト ID を手がかりに、アプリの例外ログと依存先のログを確認してください。')
        502 = @('Bad Gateway','ゲートウェイやロードバランサーが、バックエンドから正しい応答を受け取れなかった可能性があります。','中継側のログと、バックエンドの稼働状況・接続設定・応答形式を確認してください。')
        503 = @('Service Unavailable','一時的な過負荷、メンテナンス、正常な接続先がない状態が考えられます。','稼働状況、ヘルスチェックの結果、リソースの使用量、Retry-After を確認してください。')
        504 = @('Gateway Timeout','ゲートウェイやロードバランサーが、制限時間内にバックエンドから応答を受け取れなかった可能性があります。','中継側のタイムアウト設定と、バックエンド・DB・外部 API の処理時間を見比べてください。')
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

# JavaScriptSerializer は引用符のないキー、単一引用符、NaN、先頭の余分な 0 なども受け付ける。
# 字句だけを確認し、括弧やカンマの対応と深さの検査は解析器に任せる。
$script:ApiJsonTokens = [regex]::new('(?x)
    \A (?> (?:
        [\x20\t\r\n,\[\]{}:]+
      | " (?<large> (?> [^"\\\x00-\x1f]{65536,} ) ) " (?= [\x20\t\r\n]* (?: [,\]}] | \z ) )
      | " (?> (?: [^"\\\x00-\x1f]+ | \\ (?: ["\\/bfnrt] | u [0-9a-fA-F]{4} ) )* ) "
      | (?: true | false | null | -? (?: 0 | [1-9][0-9]* ) (?: \.[0-9]+ )? (?: [eE][+-]?[0-9]+ )? )
        (?= [\x20\t\r\n,\]}] | \z ) (?! [\x20\t\r\n]* : )
    )+ ) \z', 'Compiled')

function Get-JsonDiagnostic {
    param([string]$Body, [int]$Code, [switch]$ProblemDetails, [switch]$Guess, [switch]$MissingType)
    $parser = [Web.Script.Serialization.JavaScriptSerializer]::new()
    $parser.RecursionLimit = 64
    $root = $null
    $tokens = $script:ApiJsonTokens.Match($Body)
    $valid = $tokens.Success
    $originals = $null
    $typeAlias = $null
    if ($valid) {
        # エスケープのない長い文字列値は検査済み。解析用のコピーでは代わりに短い ID を使う。
        # 診断に必要な値だけ後で取り出す。項目名は置き換えない。
        $large = $tokens.Groups['large'].Captures
        if ($large.Count) {
            $originals = @{}
            $short = [Text.StringBuilder]::new()
            $offset = 0
            foreach ($part in $large) {
                $id = [guid]::NewGuid().ToString('N')
                $originals[$id] = $part
                $null = $short.Append($Body, $offset, $part.Index - $offset).Append($id)
                $offset = $part.Index + $part.Length
            }
            $Body = $short.Append($Body, $offset, $Body.Length - $offset).ToString()
        }
        # __type は解析器が型指定として扱う。解析用のコピーだけで退避し、表示時は元の名前を使う。
        if ($Body.Contains('"__type"')) {
            $typeAlias = '__type_' + [guid]::NewGuid().ToString('N')
            $Body = $Body -creplace '(?<!\\)"__type"(?=\s*:)', ('"' + $typeAlias + '"')
            $parser.MaxJsonLength = $Body.Length
        }
        try { $root = $parser.DeserializeObject($Body) }
        catch [ArgumentException], [InvalidOperationException], [FormatException], [OverflowException] { $valid = $false }
    }
    if (!$valid) {
        # Content-Type が JSON でなければ、[INFO] で始まるログなどを JSON の誤りとして扱わない。
        if ($Guess) { return }
        Write-ApiFinding -Level '注意' -Fact '本文を JSON として解析できません。' -Cause '構文の誤り、途中で切れたデータ、文字コードの違いなどが考えられます。' -Next '本文の先頭と末尾、引用符、括弧、カンマを確認してください。入れ子が 64 段を超える JSON は、このツールでは解析できません。'
        return
    }
    if ($Guess -and !$MissingType) {
        Write-ApiFinding -Level '注意' -Fact '本文は JSON ですが、Content-Type は JSON ではありません。' -Cause 'サーバーの Content-Type の設定誤り、または中継での変換が考えられます。' -Next 'Accept と、応答の Content-Type を見比べてください。'
    }

    $empty = ''
    if ($null -eq $root) { $empty = 'null' }
    elseif ($root -is [array] -and !$root.Length) { $empty = '空の配列' }
    elseif ($root -is [Collections.IDictionary] -and !$root.get_Count()) { $empty = '空のオブジェクト' }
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
    $successKeys = 'success','ok','succeeded'
    $errorKeys = 'error','errors','errorCode','error_code','fault','faultcode'
    $statusKeys = 'status','statusCode','status_code'
    $messageKeys = 'error','errorCode','error_code','code','message','detail','error_description','faultstring'
    $valueKeys = $successKeys + $errorKeys + $statusKeys
    while ($queue.Count -and !$limited) {
        $entry = $queue.Dequeue()
        $node = $entry.Value
        if ($node -is [array]) {
            for ($i = 0; $i -lt $node.Length; $i++) {
                # 1,000 個を超える要素を待たせても、項目の上限に達して調べられない。
                if ($i -ge 10000 -or $queue.Count -ge 1000) { $partial = $true; break }
                $value = $node[$i]
                if (($value -is [array] -and $value.Length) -or ($value -is [Collections.IDictionary] -and $value.get_Count())) {
                    $queue.Enqueue(@{ Value = $value; Path = "$($entry.Path)[$i]" })
                }
            }
            continue
        }
        if ($node -isnot [Collections.IDictionary]) { continue }
        # get_Keys / get_Count は同名の JSON 項目と衝突せず、項目ごとの PSBase の生成も避けられる。
        foreach ($key in $node.get_Keys()) {
            if (++$visited -gt 1000 -or $signals -ge 10) { $limited = $true; break }
            $value = $node[$key]
            if ($null -eq $value) { continue }
            $complex = $value -is [array] -or $value -is [Collections.IDictionary]
            if ($complex) {
                if (($value -is [array] -and !$value.Length) -or ($value -is [Collections.IDictionary] -and !$value.get_Count())) { continue }
            } elseif ($key -notin $valueKeys -and $key -notin $messageKeys) { continue }
            if ($originals -and $value -is [string] -and $originals.ContainsKey($value)) { $value = $originals[$value].Value }
            $path = $entry.Path
            if ($key -ceq $typeAlias) { $path += '.__type' }
            elseif ($key -cmatch '^[a-zA-Z_][a-zA-Z0-9_-]{0,40}\z') { $path += ".$key" }
            else { $path += '[…]' }
            if ($complex) { $queue.Enqueue(@{ Value = $value; Path = $path }) }
            $signal = ''
            # 本文の自由記述には機密データが含まれ得るため、根拠はパスと検出した分類に限定する。
            if ($value -is [string] -and $key -in $messageKeys) {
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
            if (!$complex) {
                if ($key -notin $valueKeys) { continue }
                $text = "$value".Trim().ToLowerInvariant()
            }
            if ($key -in $successKeys -and $text -in 'false','0') {
                $signal = "$path が $text です。"
            } elseif ($key -in $errorKeys -and ($complex -or $text -notmatch '^(0*|false|none|null|ok|success)$')) {
                $signal = "$path にエラーを示す可能性のある値があります。"
            } elseif ($key -in $statusKeys -and $text -match '^(fail|failed|failure|error|ng|[45]\d\d)$' -and
                !($ProblemDetails -and $path -eq '$.status' -and $text -match '^[45][0-9]{2}$')) {
                $signal = "$path が $("$value".Trim()) です。"
            }
            if ($signal) {
                $signals++
                $cause = 'アプリが処理に失敗した理由を返している可能性があります。'
                if ($Code -lt 300) { $cause = 'HTTP ステータスは成功を示していますが、業務処理の一部または全部が失敗した可能性があります。' }
                Write-ApiFinding -Level '注意' -Fact $signal -Cause $cause -Next '本文の該当箇所と前後のメッセージを確認し、API の仕様にある成功条件と照らし合わせてください。'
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

function Get-ApiCertificateFinding {
    param($Tls)
    if ($Tls.RevocationUnknownOnly) {
        $check = '証明書の失効情報の配布先（CRL・OCSP）と、プロキシやファイアウォールを経由して接続できるかを確認してください。'
        if ($Tls.Accepted) {
            Write-ApiFinding -Level '注意' -Fact "証明書の失効状況を確認できませんでしたが、ベストエフォートで続行しました（$($Tls.ChainStatus)）。" -Cause '失効情報を取得できず、失効した証明書を見逃す可能性があります。' -Next $check
        } else {
            Write-ApiFinding -Level '重要' -Fact "証明書の失効状況を確認できず、接続を拒否しました（$($Tls.ChainStatus)）。" -Cause '証明書に失効情報の配布先がないか、配布先に接続できない可能性があります。' -Next ($check + '失効を見逃すリスクを許容できる場合に限り、「HTTPS 失効確認」で「ベストエフォート」を選べます。')
        }
    } elseif (!$Tls.Accepted) {
        $cause = '証明書の検証に失敗しました。'
        $next = '接続先の証明書と中間証明書、PC の信頼済み発行元を確認してください。'
        if ($Tls.ChainStatus -band [Security.Cryptography.X509Certificates.X509ChainStatusFlags]::Revoked) {
            $cause = '証明書チェーンに失効済みの証明書があります。'
            $next = '接続を中止し、サーバー管理者に証明書の更新を依頼してください。'
        } elseif ($Tls.Errors -band [Net.Security.SslPolicyErrors]::RemoteCertificateNotAvailable) {
            $cause = 'サーバー証明書を取得できませんでした。'
            $next = '接続先の HTTPS ポートとサーバーの証明書の設定を確認してください。'
        } elseif ($Tls.Errors -band [Net.Security.SslPolicyErrors]::RemoteCertificateNameMismatch) {
            $cause = 'URL のホスト名が証明書の対象と一致しません。'
            $next = 'URL とサーバーが提示する証明書の対象ホスト名を確認してください。'
        } elseif ($Tls.ChainStatus -band [Security.Cryptography.X509Certificates.X509ChainStatusFlags]::NotTimeValid) {
            $cause = '証明書の有効期間外です。'
            $next = '証明書の有効期間と PC の時刻を確認してください。'
        }
        $codes = [string]$Tls.Errors
        if ($Tls.ChainStatus) { $codes += " / $($Tls.ChainStatus)" }
        Write-ApiFinding -Level '重要' -Fact "サーバー証明書を拒否しました（$codes）。" -Cause $cause -Next $next
    }
}

function Get-ApiAnalysis {
    param($Result)
    $dns = $Result.Dns
    if ($dns.State -eq '失敗') {
        $next = 'ホスト名と、接続中のネットワークを確認してください。同じ PC で Resolve-DnsName を実行した結果とも比べてください。'
        if (!$Result.DnsOnly) { $next += 'プロキシ側で名前解決する環境では、「送信前に DNS 確認」をオフにしてから送信してください。' }
        Write-ApiFinding -Level '重要' -Fact "名前解決に失敗しました（$(Format-ApiError $dns.Error)）。HTTP は送信していません。" -Cause 'ホスト名の誤り、社内 DNS や VPN への未接続、DNS サーバーの応答の遅れが考えられます。' -Next $next
    } elseif ($dns.State -eq '中止' -or $Result.Error -eq 'Canceled') {
        if ($Result.Sent) {
            Write-ApiFinding -Level '注意' -Fact '通信中に実行を中止しました。' -Cause 'リクエストがサーバーに届き、処理が進んでいる可能性があります。' -Next '更新系の操作は、再実行の前に、すでに処理されていないか確認してください。'
        } else {
            Write-ApiFinding -Level '注意' -Fact '送信する前に実行を中止しました。' -Cause 'HTTP は送信していません。' -Next '必要であれば、もう一度実行してください。'
        }
    } elseif ($Result.DnsOnly -and $dns.State -eq 'IP 直接指定') {
        Write-ApiFinding -Level '情報' -Fact 'URL に IP アドレスが指定されています。' -Cause '名前解決は不要なため、DNS への問い合わせを省略しました。HTTP は送信していません。' -Next '指定したアドレスとポート番号が正しいか確認してください。'
    } elseif ($Result.DnsOnly) {
        Write-ApiFinding -Level '情報' -Fact 'ホスト名から IP アドレスを取得しました。' -Cause 'この PC で名前解決だけを行いました。HTTP は送信していません。' -Next '取得した IP アドレスが想定どおりか確認してください。接続の可否や TLS の状態は、実際に送信すると確認できます。'
    }
    if ($dns.Ms -ge 1000) {
        Write-ApiFinding -Level '注意' -Fact "名前解決に $($dns.Ms.ToString('N0')) ms かかりました。" -Cause '所要時間が 1 秒以上です。DNS サーバーの応答やネットワークが遅い可能性があります。' -Next 'DNS 確認を何回か実行し、毎回遅いか確かめてください。続く場合は、利用中の DNS サーバーを確認してください。'
    }
    if ($Result.Tls) {
        Get-ApiCertificateFinding $Result.Tls
        if (!$Result.Tls.Accepted -and $Result.Error -notin 'Canceled','Timeout') { return }
    }
    if ($Result.Error -and $Result.Error -ne 'Canceled') {
        $next = 'リクエストがサーバーに届き、処理されている可能性があります。更新系の操作は、再送の前に、実行日時を手がかりに反映状況を確認してください。'
        $unreached = '接続が確立する前の失敗なので、リクエストは処理されていないと考えられます。原因を取り除いてから送信し直してください。'
        $detail = switch -Regex ($Result.Error) {
            '^Timeout$' { "制限時間の $($Result.Timeout) 秒以内に完了しませんでした。サーバーの処理時間、応答のサイズ、回線の状態を確認してください。"; break }
            { $Result.WindowsError -eq '0x8009030E' } { 'Windows のセキュリティパッケージで資格情報を利用できません（SEC_E_NO_CREDENTIALS）。実行アカウントやクライアント証明書の要否を確認してください。'; break }
            { $Result.WindowsError -in '0x80092012','0x80092013','0x800B010E' } { 'Windows が証明書の失効状況を確認できませんでした。失効情報の配布先（CRL・OCSP）への接続を確認してください。'; break }
            'TimedOut' { '接続先から応答がありません。URL のホスト名とポート、ファイアウォール、ネットワークの経路を確認してください。'; break }
            'TLS|TrustFailure|SecureChannel' { '安全な接続（TLS）を確立できませんでした。証明書の有効期限・ホスト名・発行元、対応する TLS のバージョン、この PC の時刻を確認してください。'; $next = $unreached; break }
            'NameResolution|HostNotFound|NoData|TryAgain' { '接続先またはプロキシのホスト名を解決できませんでした。'; $next = $unreached; break }
            'Refused|ConnectFailure|Unreachable' { '接続先に接続できませんでした。ポート番号、サービスの起動状態、プロキシやネットワークの経路を確認してください。'; $next = $unreached; break }
            default {
                if (!$Result.Code -and $Result.Uri.Scheme -eq 'https') {
                    'HTTP 応答ヘッダーの受信が完了する前に接続が切れました。'
                    if ($Result.Tls.Accepted) { 'サーバー証明書は受け入れられています。' }
                    else { '証明書の検証結果は得られておらず、失効確認が原因かは分かりません。HTTPS のポートと TLS の設定を確認してください。' }
                    '接続先とプロキシのログを確認し、curl で成功する場合はプロキシ設定や User-Agent などの送信ヘッダーを比較してください。'
                } else {
                    '応答を受け取り終える前に、通信が切れました。接続先とプロキシのログを確認してください。'
                }
                if (!$Result.Code -and $Result.Method -in 'GET','HEAD') {
                    $next = 'リクエストがサーバーに届いている可能性があります。GET と HEAD では、応答がないまま接続が切れると .NET が 1 回だけ送り直すため、サーバーのログに同じリクエストが 2 件残る場合があります。'
                }
            }
        }
        $failure = Format-ApiError $Result.Error
        if ($Result.WindowsError) { $failure += " / Windows $($Result.WindowsError)" }
        Write-ApiFinding -Level '重要' -Fact "通信が完了しませんでした（$failure）。" -Cause (-join $detail) -Next $next
    }
    if (!$Result.Sent) { return }
    if ($Result.Uri.Scheme -eq 'http' -and !$Result.Uri.IsLoopback) {
        Write-ApiFinding -Level '注意' -Fact '暗号化されない HTTP で通信しました。' -Cause '通信の内容を、途中で読み取られる可能性があります。' -Next '認証情報や機密データを扱う場合は、HTTPS の URL を使えるか確認してください。'
    }
    if (!$Result.Code) { return }
    if (!$Result.Error -or $Result.Code -ge 300) { Get-HttpFinding $Result.Code }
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
        $wait = $headers['Retry-After'].Trim()
        $retry = $null
        $cause = '一時的な利用制限やメンテナンスの可能性があります。'
        $next = '再送しても処理が重複しないことを確認し、指定の時間が過ぎてから再実行してください。'
        if ($wait -match '^[0-9]{1,10}$') { $fact = "Retry-After は応答の受信後に $wait 秒待つよう指定しています。" }
        elseif ([Net.Http.Headers.RetryConditionHeaderValue]::TryParse($wait, [ref]$retry) -and $retry.Date) {
            $fact = "Retry-After が指定する再実行の目安は $($retry.Date.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz'))（この PC の時刻）です。"
        } else {
            $fact = 'Retry-After から待ち時間を読み取れませんでした。'
            $cause = 'ヘッダーの値を秒数または日時として解釈できません。'
            $next = '受信ヘッダーと API の仕様で、再実行できる時刻を確認してください。'
        }
        Write-ApiFinding -Level '注意' -Fact $fact -Cause $cause -Next $next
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
        Write-ApiFinding -Level '注意' -Fact "指定された文字コードに対応していないため、$($Result.Encoding) で本文を表示しました。" -Cause '本文が正しく表示されていない可能性があります。' -Next 'Content-Type の charset や本文中の文字コード指定を、実際の文字コードと照らし合わせてください。'
    }
    if ($Result.CharsetWarning) {
        Write-ApiFinding -Level '注意' -Fact "本文に、文字コード $($Result.Encoding) では読み取れない文字がありました。" -Cause '実際の文字コードが指定と違うか、データが壊れている可能性があります。' -Next 'Content-Type の charset と、サーバーが実際に出力している文字コードを確認してください。'
    }
    if ($Result.ExpandFailed) {
        Write-ApiFinding -Level '注意' -Fact "Content-Encoding は $($Result.ExpandFailed) ですが、本文を正常に展開できませんでした。" -Cause '圧縮形式の指定が誤っているか、データが壊れている可能性があります。JSON の解析は省略しました。' -Next 'サーバーと中継側の圧縮設定を確認してください。Accept-Encoding: identity を指定すると、圧縮しない応答を求められます。'
    }
    # HEAD では本文がないため比較しない。圧縮された本文は、展開する前のバイト数で比べる。
    $declared = 0L
    if (!$Result.Truncated -and $Result.Error -notin 'Timeout','Canceled' -and $Result.Method -ne 'HEAD' -and $Result.Code -notin 204,205,304 -and
        !$headers['Transfer-Encoding'] -and
        [long]::TryParse($headers['Content-Length'], [ref]$declared) -and $Result.ReceivedBytes -ne $declared) {
        Write-ApiFinding -Level '重要' -Fact "Content-Length は $($declared.ToString('N0')) バイトですが、読み取れた本文は $($Result.ReceivedBytes.ToString('N0')) バイトでした。" -Cause '通信が途中で切れたか、サーバーが誤った長さを設定した可能性があります。本文が不完全な可能性があるため、JSON の解析を省略しました。' -Next 'サーバーと中継側の転送ログを確認してください。更新を伴う場合は、再送前に処理の結果を確認してください。'
        return
    }
    if ($Result.Truncated) {
        Write-ApiFinding -Level '注意' -Fact 'サイズの上限に達したため、本文の先頭部分だけを保持しています（最大 2 MiB）。' -Cause '本文全体を確認できないため、JSON の解析を省略しました。' -Next 'ページを分けて取得するか、検索条件を絞って応答を小さくできるか確認してください。'
        return
    }
    if ($Result.Error) {
        $fact = "HTTP $($Result.Code) の応答ヘッダーを受信しましたが、本文は受信できませんでした。"
        if ($Result.ReceivedBytes) { $fact = "HTTP $($Result.Code) の本文を $($Result.ReceivedBytes.ToString('N0')) バイト受信した時点で通信が中断されました。" }
        Write-ApiFinding -Level '注意' -Fact $fact -Cause '本文が不完全なため、JSON の解析を省略しました。' -Next '応答ヘッダーの受信までの時間と HTTP 所要時間を比べ、本文の受信にかかった時間を確認してください。'
        return
    }
    if ($Result.Method -eq 'HEAD' -or $Result.Code -in 204,205,304 -or $Result.ExpandFailed) { return }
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
        Get-JsonDiagnostic -Body $body -Code $Result.Code -Guess:(!$json) -MissingType:(!$type) -ProblemDetails:($type -match '^application/problem\+json(?:\s*;|$)')
    }
    if (Test-ApiStackTrace $body) {
        Write-ApiFinding -Level '注意' -Fact '本文に、例外のスタックトレースまたは SQLSTATE らしい記述があります。' -Cause 'サーバー内部の実装情報が、API の利用者に見えている可能性があります。' -Next '共有する前に本文を確認してください。サーバー側では、エラーの詳細を応答に含めない設定を検討してください。'
    }
}
