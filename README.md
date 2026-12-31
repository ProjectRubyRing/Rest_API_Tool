# REST API Client

Windows 11 の Windows PowerShell 5.1 で動く、日本語の REST API 実行ツールです。WPF の画面からリクエストを組み立て、DNS 確認、送信、応答の分析、Excel とテキストへの保存ができます。追加モジュールや Excel 本体は出力時に必要ありません。

## 起動

`RestApiTool.bat` をダブルクリックします。`RestApiTool.ps1`、`RestApiTool.xaml`、`lib` フォルダーは同じ階層に置いてください。`lib\ReportTemplate.xlsx` は出力用のひな型です。移動・編集せずに使用してください。

PowerShell から起動する場合は、このフォルダーで次を実行します。

```powershell
powershell.exe -NoLogo -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\RestApiTool.ps1
```

BAT も同じオプションで起動します。実行ポリシーの指定はそのプロセス内に限ります。ダウンロードしたファイルや組織のポリシーにより起動できない場合は、発行元と内容を確認し、組織の手順に従ってください。[Microsoft の実行ポリシーの説明](https://learn.microsoft.com/ja-jp/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-5.1)

## 使い方

1. HTTP メソッドと、`https://` または `http://` から始まる URL を入力します。メソッドは GET、POST、PUT、PATCH、DELETE、HEAD、OPTIONS に対応します。
2. 左側のタブでクエリ、ヘッダー、ボディ、認証を設定します。薄い灰色の入力例は送信されません。
3. 必要なら **DNS 確認** で名前解決だけを実行します。**送信前に DNS 確認** は既定でオンです。オンのまま **送信** すると、その時点で再度確認し、名前解決に失敗した場合は HTTP 送信を中止します。
4. HTTPS では必要に応じて **HTTPS 失効確認** を選び、**送信** を押します。右側で本文、受信ヘッダー、分析、DNS を切り替えられます。重要・注意の指摘があれば分析を先に表示します。画面中央の境界をドラッグすると左右の幅を調整できます。
5. **Excel 出力** または **分析を保存** で直近の結果を保存します。DNS 単独の結果や通信失敗も保存できます。次の実行や入力のクリア、履歴の読み込みで前の結果は消えるので、必要な結果は先に保存してください。

### 入力例

たとえば `https://api.example.com/v1/items` を自分の利用可能な API の URL に置き換え、次のように入力します。

**クエリ**には 1 行に 1 組ずつ入力します。同じキーの繰り返し、空の値、値に含まれる `=` を扱えます。

```text
keyword=東京 本社
tag=red
tag=blue
empty=
```

クエリ欄の名前と値は URL エンコードして既存のクエリの後ろに追加します。すでにエンコード済みのクエリは URL 欄に入れてください。URL 内の認証情報や `#` フラグメントは使用できません。

**ヘッダー**も 1 行ごとに指定します。

```text
Accept: application/json
X-Request-Id: sample-001
```

`Host`、`Content-Length`、`Transfer-Encoding`、`Connection`、`Proxy-Authorization`、`Upgrade`、`Expect` は手動指定できません。日本語などそのままでは送れない文字を含む値は、文字化けを防ぐため送信前に止めます。`Accept-Encoding` は指定がなければ `gzip, deflate` を送り、指定した場合は書き換えません。

**ボディ**には POST、PUT、PATCH などで送るテキストを入力します。例は `application/json` です。

```json
{"name":"東京","active":true}
```

- Content-Type は一覧から選択または直接入力できます。ヘッダー欄に記載した場合はそちらを優先します。どちらの欄でも、ヘッダーで送れない文字や `charset` の重複は送信前に知らせます。文字コードは既定で UTF-8 です。別の文字コードは `charset` で指定します。`Windows-31J`、`cp932`、`MS932` は `Shift_JIS` と同じ文字コードとして扱います。
- フォーム形式では `name=value&count=1` など、送信する形式に整えた本文を入力します。ファイル添付用の multipart 組み立て機能はありません。
- GET と HEAD ではボディと Content-Type ヘッダーを設定できません。受け取りたい形式は Accept で指定します。
- **認証**では Bearer または Basic を選べます。Bearer ではトークン部分だけを入力します。手動で Authorization を指定する場合や API キーを独自ヘッダーで送る場合は「なし」を選択します。機密情報を送る場合は HTTPS を使用してください。

## DNS、通信、分析の見方

- DNS は端末の名前解決機能で確認し、IPv4・IPv6 と所要時間を記録します。キャッシュや hosts も利用されます。IP アドレスの直接指定では DNS 問い合わせを省略します。プロキシなどの影響により、表示したアドレスと実際の接続先が異なる場合があります。
- HTTP タイムアウトは 1～300 秒で既定は 30 秒です。事前 DNS の待ち時間は別枠で設定時間と 10 秒の短い方です。HTTP 所要時間は送信開始から本文の受信終了または中断までです。ヘッダー受信時間も記録します。
- TLS 証明書の検証は有効です。自動リダイレクト、アプリによる自動再送、前回の Cookie の自動引き継ぎは行いません。**中止** やタイムアウトの後も、サーバーで処理済みの場合があります。更新系は再送前に反映状況を確認してください。
- GET と HEAD に限り、応答が 1 バイトもないまま接続が切れると、.NET Framework が同じリクエストを 1 回だけ送り直します。この動作はアプリから止められないため、サーバーのログに 2 件残る場合があります。POST、PUT、PATCH、DELETE、OPTIONS では送り直しません。
- 4xx・5xx でも応答を取得し、確認した事実、考えられる原因・影響、次に確認することを表示します。認証や権限、レート制限、Retry-After、中継側の失敗、HTML 混入、文字コード、例外情報、JSON 内の部分失敗などを端末内で調べます。Content-Length と、受信した本文のサイズ（圧縮された応答では展開前）の不一致も検出します。診断用の外部サービスにデータを転送しません。
- HTTP 200 でも `success` が false の項目などを調べます。たとえば `$.results[2].success` は results 配列の 3 件目を指します。JSON の解析は深さ 64 まで、調べる項目（名前の付いた値）は 1,000 個まで、項目からの指摘は 10 件までです。大きな配列では、各配列の先頭 10,000 要素と、解析待ちの配列・オブジェクト 1,000 件を目安に探索を打ち切り、その旨を表示します。独自仕様により誤検出や見落としがあり得ます。DNS 1 秒、HTTP 3 秒は遅延を調べるための目安です。
- 保持する本文は gzip・deflate の展開後で最大 2 MiB です。圧縮によってサイズが増える場合に備え、展開前は 2 MiB に 64 KiB を加えたところまで読み取ります。上限を超えたかを確かめるため、さらに 1 バイトだけ読み取ります。超過時は先頭部分だけを残し、画面・レポートに明記して JSON 判定を省略します。
- バイナリ形式や、展開に対応していない圧縮データは Base64 で表示します。`Content-Encoding` のとおりに展開できない場合も、ステータスとヘッダーを残します。展開に失敗した場合、通信が途中で止まった場合、受信サイズと Content-Length が一致しない場合は、本文が不完全な可能性があるため JSON の解析を省略します。
- 本文の文字コードは、BOM、`Content-Type` の `charset`、XML 宣言または HTML の `meta` の順に判定し、どれもなければ UTF-8 とします。指定の文字コードに対応していないときは、実際に表示に使った文字コードを分析に記載します。

診断の参考仕様は [HTTP Semantics](https://www.rfc-editor.org/rfc/rfc9110.html)、[HTTP 429](https://www.rfc-editor.org/rfc/rfc6585.html#section-4)、[Retry-After](https://www.rfc-editor.org/rfc/rfc9110.html#section-10.2.3)、[Bearer のエラー](https://www.rfc-editor.org/rfc/rfc6750.html#section-3.1)、[Problem Details](https://www.rfc-editor.org/rfc/rfc9457.html#section-3.1.2)、[JSON](https://www.rfc-editor.org/rfc/rfc8259.html)、[gzip](https://www.rfc-editor.org/rfc/rfc1952.html#section-2.3.1) です。

### HTTPS で接続できないとき

Windows の Schannel 版 curl で [`--ssl-revoke-best-effort`](https://curl.se/docs/manpage.html#--ssl-revoke-best-effort) を付けたときだけ成功する場合、証明書に失効情報の配布先がない、または配布先に接続できない可能性があります。まず、証明書の失効リスト（CRL）や失効状態を問い合わせる OCSP の接続先に、この PC からアクセスできるかを確認してください。プロキシやファイアウォールで制限されている場合は管理者に相談してください。

URL 欄に `https://` から始まる接続先を入力すると、下の **HTTPS 失効確認** を選べます。ツールは .NET Framework の `HttpClient` を使います。curl のインストールは不要です。

| 設定 | 動作 |
| --- | --- |
| 既定（.NET） | 従来の設定を引き継ぎます。[.NET Framework の失効確認](https://learn.microsoft.com/en-us/dotnet/api/system.net.servicepointmanager.checkcertificaterevocationlist?view=netframework-4.8.1) は既定でオフのため、curl と結果が異なることがあります。 |
| 必須 | 失効確認を有効にし、失効状況が分からなければ接続を拒否します。 |
| ベストエフォート | `--ssl-revoke-best-effort` 相当です。失効確認を有効にし、[証明書チェーンのエラー](https://learn.microsoft.com/en-us/dotnet/api/system.security.cryptography.x509certificates.x509chainstatusflags?view=netframework-4.8.1) が `RevocationStatusUnknown`、`OfflineRevocation` またはその両方だけの場合に続行します。 |

**ベストエフォートでは失効した証明書を見逃すリスクがあります。** 失効が判明した証明書や、期限切れ、ホスト名不一致、信頼されない発行元などは拒否します。確認不能のまま続行した場合は、HTTP が成功しても「分析」とレポートに注意を表示します。Windows の検証が終わる前にタイムアウトした場合は続行できません。設定は履歴に保存せず、入力クリアや履歴読み込みで既定に戻します。HTTP や DNS 単独確認には適用しません。

**「通信の切断 [ConnectionClosed]」が出る場合** は、[応答が完了する前に接続が閉じた](https://learn.microsoft.com/en-us/dotnet/api/system.net.webexceptionstatus?view=netframework-4.8.1) ことを示します。この表示だけでは失効確認が原因かは分かりません。「分析」に「サーバー証明書は受け入れられています」とあれば、接続先やプロキシのログを実行時刻で照合し、curl とプロキシ設定、HTTP メソッド、送信ヘッダーを比較してください。検証結果が得られていない場合は、HTTPS のポート、TLS の設定、表示された Windows エラーコードも確認してください。更新系のリクエストを再送する前には、処理済みかを確認してください。

## 履歴と再利用

**履歴に保存** を有効にすると、HTTP 呼び出しを試みた直近 30 件を `%LOCALAPPDATA%\RestApiTool\history.dat` に保存します。保存内容が同じリクエストは先頭にまとめます。上部の **実行履歴** から選び **読み込む** を押すと、入力を復元します。自動送信はしません。**履歴を消去** は確認後に全件を削除します。

- URL、クエリ、ボディ、メソッド、通常のヘッダー、Content-Type、認証方式、タイムアウト、事前 DNS 設定を保存します。履歴ファイルは Windows の [DPAPI](https://learn.microsoft.com/ja-jp/dotnet/api/system.security.cryptography.protecteddata?view=netframework-4.8.1) で現在のユーザー用に暗号化します。
- 認証タブのユーザー名・パスワード・トークンは保存しません。ヘッダー名に `Auth`（`Author` を除く）、`Cookie`、`Token`、`Key`、`Secret`、`Password`、`Passphrase`、`Passcode`、`Pwd`、`Signature`、`Credential`、`Session`、`JWT` を含む行も除きます。復元時に必要な値を再入力してください。
- **URL、クエリ、ボディは復元できる形で保存されます。** 保存したくない内容があるときは、送信前に **履歴に保存** をオフにします。送信結果は履歴に保存されません。
- 履歴ファイルを読み取れない場合は、上書きせずに警告し、送信結果はそのまま表示します。**履歴を消去** を押すと、次回から保存できます。

## レポート

Excel はモノトーン、Meiryo UI の `.xlsx` 形式です。**分析を保存** は本文を含まない UTF-8 BOM 付きの `.txt` です。

| シート | 記録内容 |
| --- | --- |
| 実行概要 | 実行日時、URL、ステータス、重要・注意の件数、所要時間、本文サイズ、DNS 結果とアドレス |
| 分析 | 重要度、確認した事実、考えられる原因・影響、次に確認すること |
| ヘッダー | 送信設定と受信ヘッダー。通信ライブラリが追加した送信項目は含みません |
| レスポンス | 受信本文を順番に分割した文字列。Excel で使用できない制御文字は置き換えます |

まず「結果」と「分析結果」を確認してください。HTTP 200 でも、本文の受信が中断したり、一部の処理が失敗したりすることがあります。圧縮された本文を展開した場合は、展開前の受信サイズと、展開後に保持したサイズを分けて記録します。`Retry-After` が日時の場合は、この PC の現地時刻と UTC からの時差を表示します。

レポートではクエリ値を伏せ、Excel のヘッダー値はメディアタイプ、レート制限、追跡用 ID などの許可項目だけを表示し、ほかは「（非表示）」とします。レート制限のヘッダーは `RateLimit-Limit`、`RateLimit-Remaining`、`RateLimit-Reset` と、それぞれの先頭に `X-` を付けたものに限ります。リクエスト本文は出力しません。

**Excel のレスポンス本文は既定でマスクされません。** 認証情報や個人情報を含む場合は **Excel に本文を含める** をオフにしてください。レポート自体は暗号化されません。共有前に URL のパス、ホスト名、IP アドレス、追跡用 ID も確認してください。

## ファイル構成と処理の流れ

| ファイル | 役割 |
| --- | --- |
| `RestApiTool.bat` | Windows PowerShell 5.1 を STA モードで起動します。 |
| `RestApiTool.xaml`、`RestApiTool.ps1` | WPF 画面を構築します。送信・DNS 確認・保存は別の PowerShell 実行環境で処理し、完了後に画面を更新します。 |
| `lib/Api.ps1` | 入力検証、リクエストの組み立て、名前解決、HTTP 送受信、展開、文字コードの判定を行い、分析結果をまとめます。 |
| `lib/TlsPolicy.cs` | HTTPS の初回送信時に PowerShell の `Add-Type` で読み込み、送信ごとにサーバー証明書を検証します。 |
| `lib/Analysis.ps1`、`lib/ErrorText.ps1` | DNS・通信結果、HTTP ステータス、ヘッダー、本文を調べ、確認した事実と次に確認することを日本語で示します。 |
| `lib/Storage.ps1` | 履歴の復号・形式確認・重複排除・暗号化を行います。履歴やレポートは保存先と同じフォルダーで一時ファイルを完成させてから置き換えます。 |
| `lib/Report.ps1`、`lib/ReportTemplate.xlsx` | 画面とテキストの分析文を整え、Excel ではひな型の 4 シートに結果を書き込みます。 |
| `lib/restore_ReportTemplate.ps1`、`lib/ReportTemplate.xlsx.base64` | ひな型の復元に使います。通常の起動・出力では使いません。 |
| `tests/Test-RestApiTool.ps1`、`tests/Loopback.ps1` | テスト本体と、さまざまな応答を返すローカル HTTP サーバーです。 |

ひな型を紛失した場合は、このフォルダーで次のコマンドを実行すると、同梱の Base64 から `lib\ReportTemplate.xlsx` を復元できます。ブックの主要な XML と各シートのひな型行を確認してから、既存のファイルを置き換えます。

```powershell
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\lib\restore_ReportTemplate.ps1
```

## テスト

このフォルダーで次を実行します。

```powershell
powershell.exe -NoProfile -STA -ExecutionPolicy RemoteSigned -File .\tests\Test-RestApiTool.ps1
```

一時的なループバック HTTP サーバーと専用の一時履歴で、入力検証、DNS、送受信、文字コード、圧縮、分析、Excel、履歴、画面操作を確認します。HTTPS の検証は、証明書のエラーの組み合わせと、メモリ上に生成した自己署名証明書で行います。証明書ストアは変更しません。外部 API や通常の履歴は使用しません。
