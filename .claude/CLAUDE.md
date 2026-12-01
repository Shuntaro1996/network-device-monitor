# CLAUDE.md

運用ルール・行動規範は GEMINI.md を正とし、そのまま従うこと。

@../system/docs/GEMINI.md

## 概要

Windows 専用のネットワーク機器監視ツール。PowerShell 製の HTTP サーバーと、ビルド工程のない素の HTML/JS による SPA で構成される。

- `Start-Monitor.bat` → `system/Watchdog.ps1 -RunPreflight -LaunchBrowser` → `system/Server.ps1` の順に起動する。サーバーは `HttpListener` で `http://localhost:8081` を待ち受ける。
- `system/Server.ps1`（約 3,900 行）
  - 1 本のループで `/api/*` のルーティングと静的ファイル配信を行う。
  - API の処理は `system/api/*.ps1` に機能ごとに分かれ、起動時に読み込んで `Register-ApiRoute` で登録する。処理はループと同じスコープで動く。中では `$PSScriptRoot` ではなく `$ServerRoot`（system フォルダ）を使う。
  - Ping・SNMP・Syslog などは Runspace で並行に動かし、データは `$syncHash` で共有する。
  - 時間のかかる処理は `Start-BackgroundScript`（RunspacePool `$asyncWorkerPool`）で実行し、メインループを止めない。
- `system/modules/`：役割ごとに 4 つのフォルダに分けている。読み込むときは `Join-Path $modulesDir "monitoring\SnmpService.psm1"` のように、フォルダ名まで書く。
  - `core/`：土台の部品。Common（下の部品をまとめて読み込む入口）、Secrets（DPAPI）、AccessGuard（接続元・CSRF・合言葉の判定）、AppLog（監査ログ）、HttpResponse、ConfigStore（設定ファイルの保存と控え）、Prerequisites、AppRunspace、ConsoleGuard（黒い画面を × で閉じられたときに、記録を保存してから終わる。Common には入れず、Server.ps1 だけが読み込む）
  - `monitoring/`：機器の見張り。PingEngine、SnmpService、ObrStatus、RecordingHealth、AlertManager（通知を 1 通送る）、AlertDelivery（通知の待ち行列。届くまで送り直す）
  - `operations/`：機器の操作と計測。RemoteExec、IperfRunner、NtpServer（NTP サーバーの状態の読み取りと設定。設定の変更は管理者として実行する `tools\Set-NtpServer.ps1` からだけ呼ぶ）
  - `reports/`：記録のまとめ。ReportGenerator、PeriodCompare
  - モジュールを別のフォルダへ移すときは、読み込み先（Server.ps1・api・tools・テスト）に加えて、自分の場所を基準にほかのフォルダを探している部分も直す。該当するのは ConfigStore・Prerequisites・SnmpService・AlertManager・AppRunspace と `tools/Ensure-Utf8Bom.ps1`。同じ名前のモジュールを別のフォルダに置かないこと（AppRunspace は名前で探す）。
  - Runspace 内では関数が見えないため、各スクリプトブロックで明示的に `Import-Module` するか、`$iss` に登録する。
- `system/public/`：`index.html` / `app.js`（約 8,800 行）/ `style.css`。vis-network と Chart.js は同梱のファイルを使い、npm は使わない。
- 設定ファイルは `system/config.json` と `system/devices.json`。社内の機器情報が入るので git の管理対象外で、形式の見本は `system/config.example.json` と `system/devices.example.json`（初回はファイルが無くても既定値で起動する。SPECIFICATION.md §2.2.1）。パスワードは DPAPI で暗号化して保存する。実行時の生成物は `Reports/` に出力され、git の管理対象外。

## テスト

- テストは Pester 3.4.0 で、Windows PowerShell 5.1（`powershell.exe`）を使って実行する。
  - pwsh 7 では一部が動かない（例：`Add-Type -OutputType ConsoleApplication`）。
  - PowerShell ツールは pwsh 7 で動くため、`powershell.exe` を明示的に呼ぶ。
- 全体のテスト：`system\tests\Run-Tests.bat`。E2E のテストは標準で実行される。UI のテストは `-All` か `-IncludeUI` を付けたときだけ実行される。
- コピーでの全テスト：`system\tests\Run-InCopy.ps1`。一時フォルダのコピーで実行し、`devices.json` と `config.json` は使わない。合否は終了コードで返す。
- アプリ（サーバー）は 5.1 と PowerShell 7 の両方で動く。テストが起動するサーバーを 7 で動かすときは `Run-InCopy.ps1 -ServerShell pwsh`（テスト自体は 5.1）。サーバーを起動するテストを足すときは、起動する PowerShell を環境変数 `NDM_TEST_SERVER_SHELL` で切り替えられるようにする。5.1 と 7 の違いへの対応は `system/docs/SPECIFICATION.md` の 1.2 にまとめている。
- 個別のテスト：
  ```
  powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'Import-Module Pester -RequiredVersion 3.4.0; Invoke-Pester -Script system\tests\RemoteExec.Tests.ps1 -PassThru -Quiet'
  ```
- この PC ではアプリ制御（Smart App Control）が、生成した exe の実行をブロックする。テストでは exe をコンパイルして起動せず、`Add-Type` による P/Invoke などメモリ内で完結する方法を使う。

## 文字コード・改行（壊すと PS 5.1 で文字化け・構文エラーになる）

- `.ps1` / `.psm1` は **UTF-8 BOM 付き** にする。`system/tools/Ensure-Utf8Bom.ps1` と `Run-Tests.ps1` が BOM の有無を検査・付与する。新しいファイルにも BOM を付けること。
- `.bat` は **Shift_JIS（CP932）** で、先頭で `chcp 932` を実行している。UTF-8 で保存し直さないこと。
- 改行コードはファイルごとに異なる。例：`Server.ps1` と `利用手順書.html` は CRLF、`RemoteExec.psm1` は LF。編集するときは既存の改行コードに合わせる。

## セキュリティ上の前提（変更時に崩さないこと）

- 全リクエストはルーティングの前に `Test-ClientAddressAllowed`（接続元がこのPC自身かの検査）を通す。`Host` ヘッダーは偽れるので判定に使わない。
- `/api/health` を除く全リクエストは `Test-AuthTokenValid`（合言葉の確認）を通す。プログラムから API を呼ぶときは、`Get-AppAuthToken` の値を `X-NDM-Auth` ヘッダーで渡す。
- `/api/*` はルーティングの前に `Test-ApiRequestAllowed`（`Origin` / `Sec-Fetch-Site` の検査）を通す。`Access-Control-Allow-Origin: *` は返さない。
- リモート実行の引数は `ConvertTo-ProcessArgument` でエスケープする。パスワードやコマンドは環境変数経由で渡し、コマンドライン文字列に直接埋め込まない。
- UI で動的な値を `innerHTML` に入れるときは、必ず `escapeHTML()` を通す。

## 自律サイクル

`system/docs/PLAN.md` のタスクを進めるよう指示されたとき（「タスクの実行」など）は、`system/docs/CYCLE.md` の手順とルールに従って 1 サイクルだけ実行する。

## 作業上の注意

- 仕様・機能を変更したら、`.github/README.md` / `system/docs/SPECIFICATION.md` / `利用手順書.html` を同時に更新する（GEMINI.md の §2）。
- `利用手順書.html` はビルド工程のない 1 枚の HTML なので、直接編集する（CSS と JS もファイル内に含まれ、外部ファイルは読み込まない）。`system/docs/管理者向け設計書.html` と `system/public/third-party-notices.html` も同じ作りで、直接編集する。
- プロジェクト直下に見えるものは、利用者が使う `Start-Monitor.bat` / `利用手順書.html` / `Reports/` と `system/` だけにする。他は `system/` に入れる。
- `system/` の直下は `Server.ps1` / `Watchdog.ps1` と設定ファイルだけにする。補助のスクリプトは `system/tools/`、資料は `system/docs/` に入れる。
- 直下に置く必要があるものは、ドットで始まる隠しフォルダに入れる（GitHub 用の `README.md` と `LICENSE` は `.github/`、この `CLAUDE.md` は `.claude/`）。`.gitignore` だけは直下に置く。`Start-Monitor.bat` がこれらを隠し属性にする。
- コード内のコメントは日本語で、「初心者向けの簡単な解説」という既存のスタイルに合わせる。
- コードを追加・修正するときは、あとから修正しやすいよう、事細かく説明を書く。関数や処理のまとまりごとに、目的・入力と結果・なぜその方法にしたのか・変更するときの注意点を書く。コードをそのまま言い換えるだけの説明にはしない。
