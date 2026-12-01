# Network Device Monitor - システム完全技術仕様書

本書は、「Network Device Monitor」のシステムアーキテクチャ、内部処理ロジック、データ構造、全REST API仕様、フロントエンド描画仕様、障害検出アルゴリズム、信頼性・セキュリティ設計を完全に網羅したエンジニア向け技術仕様書です。

---

## 目次

1. [システム概要と全体アーキテクチャ](#1-システム概要と全体アーキテクチャ)
   - [1.1 システム目的と特徴](#11-システム目的と特徴)
   - [1.2 技術スタック](#12-技術スタック)
   - [1.3 全体アーキテクチャ図](#13-全体アーキテクチャ図)
   - [1.4 プロセス・Runspace（スレッド）構成](#14-プロセスrunspaceスレッド構成)
   - [1.5 共有メモリモデルと排他制御](#15-共有メモリモデルと排他制御)
2. [データモデルと設定ファイル仕様](#2-データモデルと設定ファイル仕様)
   - [2.1 devices.json スキーマ定義](#21-devicesjson-スキーマ定義)
   - [2.2 config.json スキーマ定義](#22-configjson-スキーマ定義)
   - [2.2.1 設定ファイルの見本と初回起動](#221-設定ファイルの見本と初回起動)
   - [2.3 $syncHash インメモリデータ構造](#23-synchash-インメモリデータ構造)
   - [2.4 出力ログ・CSV仕様](#24-出力ログcsv仕様)
3. [コア監視・計測エンジン仕様](#3-コア監視計測エンジン仕様)
   - [3.1 Ping監視エンジン & 超高頻度モード（100ms）](#31-ping監視エンジン--超高頻度モード100ms)
   - [3.2 瞬断・パケットロス・ジッター判定アルゴリズム](#32-瞬断パケットロスジッター判定アルゴリズム)
   - [3.3 SNMP トラフィック & エラー監視エンジン](#33-snmp-トラフィック--エラー監視エンジン)
   - [3.4 IPerf3 リアルタイム計測エンジン](#34-iperf3-リアルタイム計測エンジン)
   - [3.5 MTR (Visual Traceroute) エンジン](#35-mtr-visual-traceroute-エンジン)
   - [3.6 Syslog 受信・解析エンジン](#36-syslog-受信解析エンジン)
   - [3.7 自動トポロジー解決（CDP / LLDP / ARP / Route）](#37-自動トポロジー解決cdp--lldp--arp--route)
4. [全 REST API 完全仕様書](#4-全-rest-api-完全仕様書)
   - [4.1 API共通仕様](#41-api共通仕様)
   - [4.2 監視・ステータス系 API](#42-監視ステータス系-api)
   - [4.3 デバイス管理系 API](#43-デバイス管理系-api)
   - [4.4 システム設定・バックアップ系 API](#44-システム設定バックアップ系-api)
   - [4.5 診断・計測ツール系 API](#45-診断計測ツール系-api)
   - [4.6 ログ・監査・ライフサイクル系 API](#46-ログ監査ライフサイクル系-api)
5. [フロントエンド仕様 (UI / UX / 描画エンジン)](#5-フロントエンド仕様-ui--ux--描画エンジン)
   - [5.1 SPA 構造と画面遷移](#51-spa-構造と画面遷移)
   - [5.2 Vis-network トポロジー描画エンジン](#52-vis-network-トポロジー描画エンジン)
   - [5.3 超高頻度モード（0.1s）状態退避・復元仕様](#53-超高頻度モード01s状態退避復元仕様)
   - [5.4 Chart.js リアルタイムグラフとメモリ管理](#54-chartjs-リアルタイムグラフとメモリ管理)
   - [5.5 クライアント・ライフサイクル管理](#55-クライアントライフサイクル管理)
   - [5.6 IP アドレスのない機器（スイッチングハブ・PoE ハブ）と止まった場所の推定](#56-ip-アドレスのない機器スイッチングハブpoe-ハブと止まった場所の推定)
6. [アラート・通知・監査ログ仕様](#6-アラート通知監査ログ仕様)
   - [6.1 アラート判定フロー](#61-アラート判定フロー)
   - [6.2 Webhook 通知ペイロード仕様](#62-webhook-通知ペイロード仕様)
   - [6.3 SMTP メール通知仕様](#63-smtp-メール通知仕様)
   - [6.4 音声アラート仕様](#64-音声アラート仕様)
   - [6.5 監査ログ（audit.log）仕様](#65-監査ログauditlog仕様)
7. [高信頼性・例外回復・セキュリティ設計](#7-高信頼性例外回復セキュリティ設計)
   - [7.1 スレッドセーフティとデッドロック防止](#71-スレッドセーフティとデッドロック防止)
   - [7.2 Runspace 自己回復（Watchdog）機構](#72-runspace-自己回復watchdog機構)
   - [7.3 HTTP メインスレッド非ブロッキング設計](#73-http-メインスレッド非ブロッキング設計)
   - [7.4 外部プロセス（iperf3/tracert）のゾンビ化防止](#74-外部プロセスiperf3tracertのゾンビ化防止)
   - [7.5 セキュリティ・堅牢化設計](#75-セキュリティ堅牢化設計)
8. [ファイル構成と起動・運用シーケンス](#8-ファイル構成と起動運用シーケンス)

---

## 1. システム概要と全体アーキテクチャ

### 1.1 システム目的と特徴
本システムは、Windows環境において専用エージェントを導入することなく、Windows PowerShell 5.1 または PowerShell 7 および標準Web技術を用いて以下の機能を提供するエンタープライズ向けネットワーク機器監視・可視化ソリューションです。

1. **超低遅延・高精度監視**: 最短 100ms（0.1秒）周期のPingによるミリ秒単位の瞬断・遅延・ジッター検知。
2. **SNMP v1/v2c/v3 トラフィック・エラー監視**: 64bitカウンタ対応のリアルタイム帯域（Mbps）およびIFエラー（CRC/Discard）の自動収集。
3. **Cisco Packet Tracer 風 動的トポロジー可視化**: グループ背景円、接続線、機器状態のSVG動的生成、差分キャッシュ描画。
4. **統合ネットワーク診断ツール群**: IPerf3 リアルタイムスループット計測（双方向/グラフ連動）、MTR（Visual Traceroute）、Syslog受信（RFC 3164/5424）、IPレンジスキャン。
5. **自己完結型・ポータブル稼働**: 外部Webサーバー不要。PowerShellの `HttpListener` をベースとしたマルチスレッドHTTPサーバーにより単一フォルダで完全稼働。

### 1.2 技術スタック
* **バックエンド**:
  * Windows PowerShell 5.1（.NET Framework）/ PowerShell 7（.NET。7.7 で動作を確認）。どちらで起動しても同じように動く（下の「PowerShell 5.1 と 7 の違いへの対応」）
  * .NET (`System.Net.HttpListener`, `System.Net.Sockets.UdpClient`, `System.Threading`, `System.Management.Automation.Runspaces`)
  * C# インラインP/Invoke（高精度タイマー `QueryPerformanceCounter`, `Iphlpapi.dll` ICMP API）
* **フロントエンド**:
  * HTML5 / CSS3 (CSS Variables, Flexbox/Grid, Glassmorphism UI)
  * Vanilla JavaScript (ES6+, 非同期 Fetch API, Web Audio API)
  * Vis-network.js (物理トポロジーネットワークグラフ描画)
  * Chart.js (リアルタイム時系列グラフ描画)
* **外部バイナリ**:
  * `iperf3.exe` (v3.18 64bit)
  * `tracert.exe` (Windows 標準)

#### PowerShell 5.1 と 7 の違いへの対応
5.1 と 7 は中で使う .NET の版が違い、同じ書き方でも結果が変わるところがある。次のように、どちらで起動しても同じ結果になるようにしている。
* **起動する PowerShell**: `Start-Monitor.bat` は Windows に最初から入っている 5.1（`powershell`）で `Watchdog.ps1` を起動し、5.1 が見つからない PC では 7（`pwsh`）で起動する（どちらも無ければ案内を出して終わる）。`Watchdog.ps1` は自分と同じ PowerShell でサーバーを起動する（`Get-ServerShellPath`。7 のときは `$PSHOME\pwsh.exe`）。以前は `powershell.exe` を名前で指定していて、7 で起動してもサーバーだけは 5.1 で動いていた。
* **SNMP モジュールの置き場所**: `Install-Module -Scope CurrentUser` で入る場所は、5.1 が `ドキュメント\WindowsPowerShell\Modules`、7 が `ドキュメント\PowerShell\Modules` で、どちらももう一方を探さない。`Add-UserModulePaths`（`Prerequisites.psm1`）が、両方をこのプロセスの `$env:PSModulePath` の末尾に加える（PC の設定は変えない）。呼ぶ場所は `Server.ps1` の先頭、`tools\Check-Prerequisites.ps1`、`Test-SystemPrerequisites`。
* **SSL 証明書の期限**: 7 では接続のあとに `$req.ServicePoint.Certificate` を読んでも常に空になる。`Test-WebAndSslEndpoint`（`Server.ps1` と `SnmpService.psm1` の 2 か所）は、接続のときの確認の呼び出し（`ServerCertificateValidationCallback`）で証明書を受け取る C# のクラス `NdmCertCapture` を使う。受け取れなかったとき（5.1 で前の接続を使い回したとき）だけ `ServicePoint` の証明書を使う。2 か所の C# の文は同じにする（同じプロセスで中身の違う同じ名前のクラスは作れない）。
* **ファイルの文字コード**: `Out-File -Encoding UTF8` は 5.1 では目印（BOM）を付け、7 では付けない。`config.json` は `devices.json` と同じく `[System.IO.File]::WriteAllText` と `[System.Text.Encoding]::UTF8`（BOM 付き）で書く。ファイルを読むときは `Get-Content` に文字コードを指定するか、`[System.IO.File]::ReadAllText(..., UTF8)` を使う（5.1 の `Get-Content` は指定しないと Shift_JIS で読む）。監視の記録の CSV は、どちらでも `[System.Text.Encoding]::GetEncoding(932)`（Shift_JIS）で書く。
* **JSON の日付**: 7 の `ConvertFrom-Json` は、`2026-11-24T20:42:53Z` のような日時の形の文字を、自動で日時の値に変える（5.1 は文字のまま）。サーバーが読み返すファイルや画面から届く本文に、文字として扱いたい日時を `T` を含む形で入れないこと（今は応答の `timestamp` だけで、読み返していない）。
* **テスト**: テストそのものは 5.1 と Pester 3.4.0 で動かす。サーバーを 7 で動かして確かめるときは `Run-Tests.ps1` / `Run-InCopy.ps1` に `-ServerShell pwsh` を付ける（サーバーを起動するテストは環境変数 `NDM_TEST_SERVER_SHELL` を見る）。`tests\PowerShell7.Tests.ps1` は、7 が入っている PC では毎回、見張りとサーバーを 7 で起動して主な機能を確かめる。

---

### 1.3 全体アーキテクチャ図

```mermaid
flowchart TB
    subgraph Browser ["Webブラウザ (SPA Frontend)"]
        UI_Dash["ダッシュボード (Heatmap/List/Chart)"]
        UI_Topo["システムトポロジー (vis-network)"]
        UI_Iperf["IPerf3 リアルタイム計測画面"]
        UI_Syslog["Syslog / 監査ログ ビューア"]
        UI_Manage["機器管理 / システム設定"]
    end

    subgraph Backend ["PowerShell バックエンド (Server.ps1)"]
        subgraph MainThread ["メインスレッド"]
            HTTP_Listener["HttpListener (Port 8081 / 起動時指定)"]
            Router["REST API ルーター & 静的ファイル配信"]
        end

        subgraph ThreadPoolWorkers [".NET ThreadPool (非同期ワーカー)"]
            Worker_Scan["IP Range Scan"]
            Worker_Trace["Traceroute"]
            Worker_SnmpDetail["SNMP Detail Query"]
            Worker_Notify["Webhook / Email Sender"]
        end

        subgraph SharedMemory ["スレッド間共有メモリ ($syncHash)"]
            Sync_Devices["Devices / Config"]
            Sync_Status["Status / Stats / Traffic"]
            Sync_History["History (15-slot Ring Buffer)"]
            Sync_Iperf["IperfState / ServerState"]
            Sync_Syslog["SyslogQueue (Concurrent Queue)"]
            Sync_Locks["DevicesLock (Monitor Lock)"]
        end

        subgraph BackgroundRunspaces ["バックグラウンド Runspaces (常駐監視スレッド)"]
            RS_Ping["Runspace 1: Ping監視エンジン\n(通常 1s~60s / 超高頻度 0.1s)"]
            RS_SNMP["Runspace 3: SNMP基本トラフィック\n(Octets / Errors / Backoff)"]
            RS_SNMP_Det["Runspace 4: SNMPトポロジー収集\n(CDP / LLDP / Speed / Band)"]
            RS_Syslog["Runspace 5: Syslog UDP Listener\n(Port 514 / 1514)"]
            RS_Watchdog["Runspace 6: ハートビート監視 & キー監視\n(自動シャットダウン判定)"]
        end
    end

    subgraph External ["監視対象ネットワーク & 外部連携"]
        Devices["ネットワーク機器 (Switch/Router/Server/AP/Camera/UPS)"]
        SyslogSources["Syslog 送信元機器"]
        WebhookDest["Slack / Teams / Discord Webhook"]
        SMTPServer["SMTP メールサーバー"]
    end

    %% Communications
    UI_Dash <-->|REST API / Polling (2.5s or 100ms)| HTTP_Listener
    UI_Topo <-->|REST API / Topology Update| HTTP_Listener
    UI_Iperf <-->|Stream API / Status| HTTP_Listener
    UI_Syslog <-->|Log Query / Clear| HTTP_Listener
    UI_Manage <-->|CRUD API| HTTP_Listener

    HTTP_Listener --> Router
    Router -->|即時応答| SharedMemory
    Router -->|重い処理をオフロード| ThreadPoolWorkers

    RS_Ping <-->|ICMP Echo / Async Ping| Devices
    RS_SNMP <-->|SNMP v1/v2c/v3 Get/Walk| Devices
    RS_SNMP_Det <-->|SNMP Topology Walk| Devices
    Devices -->|UDP 514/1514| RS_Syslog

    RS_Ping --> SharedMemory
    RS_SNMP --> SharedMemory
    RS_SNMP_Det --> SharedMemory
    RS_Syslog --> SharedMemory
    RS_Watchdog --> SharedMemory

    Worker_Notify -->|HTTPS POST| WebhookDest
    Worker_Notify -->|SMTP / TLS| SMTPServer
```

---

### 1.4 プロセス・Runspace（スレッド）構成

| スレッド/Runspace名 | 担当処理 | 実行周期 / トリガー | スレッドモデル |
| :--- | :--- | :--- | :--- |
| **Main Thread** | `HttpListener` による HTTP リクエスト受付、静的ファイル配信、APIルーティング | 常時リッスン (同期ループ) | メインプロセス |
| **Runspace 1: Ping** | 監視対象機器へのPing送信、RTT計測、瞬断検知、パケットロス/ジッター計算（記録はメモリ上のキューへ） | 設定間隔（100ms 〜 60,000ms） | バックグラウンド Runspace |
| **Runspace 3: SNMP Basic** | SNMPトラフィック（In/Out Octets）およびエラー（Errors/Discards）収集、バックオフ制御 | 設定間隔（5秒 〜 30秒） | バックグラウンド Runspace |
| **Runspace 4: SNMP Detail** | インターフェースリンク速度、Wi-Fi周波数帯、CDP/LLDP隣接機器収集、トポロジー自動親子付け | 30秒固定周期 | バックグラウンド Runspace |
| **Runspace 5: Syslog** | UDP 514 / 1514 ポートでの Syslog パケット受信、パース、キュー格納 | UDPパケット受信時（即時） | バックグラウンド Runspace |
| **Recording Monitor** | 記録の見守り（`RecordingHealth.psm1`）。CSV の書き込み失敗・更新の停止・ドライブの空き容量と、データが消えるまでの時間（CSV の世代の上限は 12 時間前、保存日数は 72 時間前から）を調べ、`/api/status` の `_recording` で画面へ渡す。新しい異常と回復は Webhook / メールで通知する（待ち行列に入れる）。通知の送信のスレッドが 2 分以上動いていないことも、画面に出す | 15 秒 | バックグラウンド Runspace |
| **Runspace 1a: Alert Sender** | 通知（Webhook・メール）の待ち行列を、送れるまで送り直す（`AlertDelivery.psm1` / `$alertSendScript`。§6.1.1）。送れていないことは `$syncHash.AlertIssues` に入れ、`/api/status` の `_recording` で画面へ渡す。監視を待たせないよう、Ping とは別のスレッドで送る | 0.5 秒 | バックグラウンド Runspace |
| **OBR Status** | OBR の無線接続状況の取得（`ObrStatus.psm1`）。状態ページを読めないときだけ `POST /index.htm`（`LOGIN_PASSWORD`）でログインし、`GET /public/stat/wlstast_main.htm?lang=en` の `stainfo` を読む。プロキシは使わない。パスワード誤り時は 5 分間隔に落とす | 機器ごとに 10 秒 | バックグラウンド Runspace |
| **Runspace 1b: Disk Writer** | メモリ上のキューから CSV ログへの追記（10MB で世代交代）、統計チェックポイント `_checkpoint.json` と通知の状態 `Reports/_alert_state.json` の保存。ドライブの書き込みが止まっても Ping 監視を止めないよう分離 | CSV: 10秒 / チェックポイント: 60秒 | バックグラウンド Runspace |
| **Runspace 6: Watchdog** | 終わりの合図の見張り（`$keyScript`）。Enter キー、`/api/shutdown`、黒い画面の ×（`ConsoleGuard.psm1`）、「画面を閉じたら終わる」設定のときの無通信（600 秒）。終わる理由を黒い画面と `debug.log`（`[SHUTDOWN]`）に残す。このスレッドの `Write-Host` は黒い画面に出ないので、`[Console]::WriteLine` で書く | 200ms 周期 | バックグラウンド Runspace |
| **ThreadPool Workers** | IPレンジスキャン、Traceroute、SNMP詳細クエリ、Webhook・メールのテスト送信 | APIリクエスト時に動的生成 | .NET ThreadPool |

---

### 1.5 共有メモリモデルと排他制御

すべてのスレッド間通信は、PowerShellの `[hashtable]::Synchronized(@{})` で作成された `$syncHash` を介して行われます。

```mermaid
flowchart LR
    subgraph Writers ["書き込みスレッド"]
        API["REST API (Main / Worker)"]
        PingRS["Ping Runspace"]
        SnmpRS["SNMP Runspace"]
    end

    subgraph Memory ["$syncHash (Synchronized Hashtable)"]
        DevList["Devices (@(IPs))"]
        DevMeta["DeviceName, Community, Group, ..."]
        LockObj["DevicesLock (Object)"]
        StatusMap["Status, Stats, Traffic, SnmpDetail"]
    end

    subgraph Readers ["読み込みスレッド"]
        Polling["/api/status (Main)"]
        Topo["Topology Resolver (RS4)"]
    end

    API -->|Monitor::Enter(DevicesLock)| LockObj
    API -->|Update| DevList
    API -->|Update| DevMeta
    LockObj -->|Monitor::Exit(DevicesLock)| API

    PingRS -->|Snapshot: $devs = $syncHash.Devices| DevList
    SnmpRS -->|Snapshot: $devs = $syncHash.Devices| DevList

    PingRS -->|Write| StatusMap
    SnmpRS -->|Write| StatusMap

    StatusMap -->|Read| Polling
    DevList -->|Read| Topo
```

#### 排他制御ルール
1. **`DevicesLock` による CRUD 排他制御**:
   デバイスリスト（`$syncHash.Devices`）およびメタデータハッシュテーブル（`Community`, `DeviceName`, `Group`, `IsMonitored` 等）を変更するAPI（`delete`, `add`, `bulk`, `edit`, `reorder`, `positions`, `bulk-action`, `import`）は、必ず以下のように `[System.Threading.Monitor]` で保護されます。
   ```powershell
   [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
   try {
       # デバイス配列の再構築とハッシュテーブル更新
       Save-DevicesJson
   } finally {
       [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
   }
   ```
   保存の処理は `ConfigStore.psm1` の `Save-DevicesJson` の 1 か所にある。`Server.ps1` の `Save-DevicesJson` は `$syncHash` を渡すだけの入口で、MAC 取得と SNMP 詳細の別スレッドでは入口の先頭で `ConfigStore.psm1` を読み込む（パスワードの暗号化に使う `Secrets.psm1` は `ConfigStore.psm1` が読み込む）。画面の操作の保存に失敗すると例外になり、API は `500` を返す。`-Routine`（機器のドラッグや自動検出）の失敗はログに残すだけで、スナップショットは 1 分に 1 回に間引く。
2. **イミュータブル・スナップショット列挙**:
   各監視Runspaceは、ループ開始時に `$devices = $syncHash.Devices` で配列の参照スナップショットを取得してから `foreach` 処理を行います。これにより、反復処理中にAPIからデバイスが追加・削除されても `Collection was modified` 例外が発生しません。
3. **Syslog キューの排他制御**:
   `$syncHash.SyslogQueue`（`Queue`）へのアクセスは、`[System.Threading.Monitor]::Enter($syncHash.SyslogQueue.SyncRoot)` で排他制御されます。

---

## 2. データモデルと設定ファイル仕様

### 2.1 devices.json スキーマ定義
機器一覧を保存するJSONファイル（`system/devices.json`）のスキーマ定義です。

```json
[
  {
    "ip": "192.168.1.1",
    "name": "Core-RT01",
    "obrEnabled": false,
    "obrPassword": "enc:...",
    "community": "public",
    "group": "Core Network",
    "enabled": true,
    "image": "router",
    "connectedTo": "",
    "x": 100.5,
    "y": -50.2,
    "mac": "00:11:22:33:44:55",
    "vendorContact": "Cisco Support: 0120-xxx-xxx",
    "deviceType": "network",
    "webUrl": "https://192.168.1.1",
    "snmpVersion": "v2c",
    "snmpUser": "",
    "snmpAuthProto": "none",
    "snmpAuthPass": "",
    "snmpPrivProto": "none",
    "snmpPrivPass": ""
  }
]
```

#### フィールド定義表

| フィールド名 | 型 | デフォルト値 | 必須 | 説明 |
| :--- | :--- | :--- | :---: | :--- |
| `ip` | `string` | - | **Yes** | 機器のIPv4アドレス（一意の主キー） |
| `name` | `string` | `ip` と同一 | No | 表示名（ホスト名・機器名称） |
| `community` | `string` | `"public"` | No | SNMP v1/v2c コミュニティ名 |
| `group` | `string` | `""` | No | 所属グループ名（トポロジー図で同一グループの背景円を描画） |
| `enabled` | `boolean` | `true` | No | 監視有効フラグ（`false` の場合は監視一時停止） |
| `image` | `string` | `""` | No | アイコン種別（`router`, `switch`, `server`, `pc`, `printer`, `ap`, `camera`, `power`, `bridge`, またはアップロード画像URL） |
| `connectedTo` | `string` | `""` | No | 親ノードのIPアドレス（カンマ区切りで複数指定可能）。トポロジー図でエッジを結ぶ（通信は両方向のため、エッジに矢印は付けない） |
| `uplinkPort` | `string` | `""` | No | 最初の親ノードの、この機器がつながっているポートの番号（ifIndex）。画面で手動で選んだときだけ入る。空は自動（親の MAC アドレス表から探す）。最初の親が変わると空に戻す（§3.7.1） |
| `x`, `y` | `number` | `null` | No | トポロジー図上の固定座標（ドラッグ配置保存時） |
| `mac` | `string` | `""` | No | 機器のMACアドレス |
| `vendorContact` | `string` | `""` | No | ベンダー連絡先・保守契約番号 |
| `deviceType` | `string` | `"network"` | No | 機器カテゴリ（`network`, `server`, `client`, `iot`, `power`） |
| `webUrl` | `string` | `""` | No | 機器の管理GUI Web URL |
| `snmpVersion` | `string` | `"v2c"` | No | SNMPバージョン（`"v1"`, `"v2c"`, `"v3"`） |
| `snmpUser` | `string` | `""` | No | SNMPv3 ユーザー名（USM） |
| `snmpAuthProto`| `string` | `"none"` | No | SNMPv3 認証プロトコル（`"none"`, `"MD5"`, `"SHA"`） |
| `snmpAuthPass` | `string` | `""` | No | SNMPv3 認証パスワード |
| `snmpPrivProto`| `string` | `"none"` | No | SNMPv3 暗号化プロトコル（`"none"`, `"DES"`, `"AES"`, `"AES128"`。`AES` と `AES128` は同じ 128 ビットの方式。暗号化には `MD5` か `SHA` の認証が必要） |
| `snmpPrivPass` | `string` | `""` | No | SNMPv3 暗号化パスワード |
| `checkType`    | `string` | `"icmp"` | No | 死活監視方式（`"icmp"`: 通常Ping監視, `"tcp"`: TCPポート死活監視） |
| `port`         | `number` | `0` | No | TCP監視対象ポート番号（`0`〜`65535`。`checkType` が `"tcp"` の場合に使用） |

---

### 2.2 config.json スキーマ定義
監視エンジンの動作パラメータ（`system/config.json`）のスキーマ定義です。項目名は `Server.ps1` の `Import-ConfigToSyncHash`（読み込み）と `New-ConfigSaveObject`（保存）にそろえています。書いていない項目は既定値（`Server.ps1` の `$syncHash` の初期化）で動きます。

```json
{
  "pollInterval": 1000,
  "pingDataSize": 1,
  "loggingEnabled": true,
  "highFreqTargetIps": "",
  "outageThresh1Ms": 600,
  "outageThresh2Ms": 5000,
  "latencyThreshMs": 100,
  "latencyWarningMs": 80,
  "consecutiveFailThresh": 2,
  "lossWarningThreshPercent": 5.0,
  "jitterWarningThreshMs": 20.0,
  "logRetentionDays": 30,
  "webhookUrl": "https://hooks.slack.com/services/...",
  "webhookEnabled": false,
  "webhookOfflineOnly": true,
  "soundEnabled": true,
  "soundVolume": 0.5,
  "emailEnabled": false,
  "smtpHost": "smtp.example.com",
  "smtpPort": 587,
  "smtpSsl": true,
  "smtpUser": "alerts@example.com",
  "smtpPass": "enc:...",
  "smtpFrom": "alerts@example.com",
  "smtpTo": "admin@example.com",
  "syslogEnabled": true,
  "syslogPort": 514,
  "trapPort": 162,
  "sslWarnDays": 30,
  "uiMode": "detail",
  "bwThreshMbps": 10.0,
  "enableParentSuppression": true,
  "autoShutdownOnDisconnect": false,
  "groupFrames": [ { "name": "ホーム", "x": 0.0, "y": 0.0, "w": 400.0, "h": 300.0 } ],
  "hubs": [
    { "id": "hub_3f2a9c1b7d4e5f60", "name": "1 番線 PoE ハブ", "kind": "poe", "ports": 8, "group": "ホーム",
      "connectedTo": "192.168.1.2", "memo": "ホーム端の盤内", "x": -190.0, "y": 0.0 }
  ]
}
```

* **`smtpPass`**: 保存するときに DPAPI で暗号化し、`enc:...` の形で書く（§7.5）。平文で書いておいても読めるが、次に保存したときに暗号化される。
* **`autoShutdownOnDisconnect`**: 画面か config.json で決めたときだけ書く。環境変数（`NETWORK_MONITOR_AUTOSHUTDOWN` など）で決めた値は書かない。
* **`groupFrames`**: 構成図のグループの枠の位置と大きさ。画面で枠を動かすと書かれる。
* **`hubs`**: 構成図に「通り道の機器」として載せる、IP アドレスのない機器（スイッチングハブ・PoE ハブ）の一覧（§5.6）。機器の一覧（`devices.json`）とは分けて、ここに保存する。
  * `id`: `hub_` + 16 けたの英数字（小文字）。形は `Test-HubId`（`PingEngine.psm1`）と画面の `isHubId` で確かめる。機器の `connectedTo` には、IP アドレスの代わりにこの `id` を書く（「`-`」を使わないのは、画面が線の名前 `edge-子-親` を「`-`」で分けて読むため）。
  * `name`（1〜100 文字。改行などの見えない文字は不可）、`kind`（`switch` = スイッチングハブ / `poe` = PoE ハブ / `poeplus` = PoE+ ハブ。`Test-HubKind` と画面の `HUB_KIND_LABELS`）、`ports`（ポート数 1〜256。`null` なら決めていない＝つなげる数に上限なし）、`group`、`connectedTo`（親の IP かハブの `id` を「,」区切りで 2 つまで）、`memo`（500 文字まで）、`x` / `y`（構成図の位置。未配置は `null`）。
  * 読み込むときは `ConvertTo-HubList`（`Server.ps1`）が確かめ、正しくない項目は黙って捨てる（id の形が違う・名前が空・同じ id の 2 件目・201 件目以降）。種類が分からなければ `switch`、ポート数が 1〜256 の整数でなければ `null`、使えないグループ名は「グループなし」、親は IP かハブの id の形のものだけ残す。つながっている数がポート数を超えていても直さない（画面で知らせる）。親が登録済みかどうかは確かめない（起動時は機器の一覧より先に設定を読むため。画面と見張りの処理は、見つからない親を無視する）。
  * なぜ機器の一覧と分けたか: Ping・SNMP・記録・レポートなど、ほぼすべての処理が IP アドレスで機器を見分けているため。分ければ見張りの処理はそのままで、構成図と親子のつながりだけがハブを知ればよい。CSV の取り込み（機器の一覧の入れ替え）でハブが消えないのも、この分け方による。設定のバックアップと設定の控えには一緒に入る。

### 2.2.1 設定ファイルの見本と初回起動
`config.json` と `devices.json` には社内のアドレス・機器名・通知の送り先・暗号化したパスワードが入るので、`.gitignore` で git の管理対象外にしている。代わりに、形式の見本を git に入れている。

| 見本 | 本物 | 見本の中身 |
|---|---|---|
| `system/config.example.json` | `system/config.json` | 既定値と同じ値。通知の送り先・アカウントは空、`smtpPass` は項目ごと置かない |
| `system/devices.example.json` | `system/devices.json` | 説明用のアドレス（`192.0.2.1`。RFC 5737 の実在しない範囲）の機器 1 台 |

* **ファイルが無いとき**: サーバーはどちらのファイルも無くても起動する。`config.json` が無ければ既定値で動き、`devices.json` が無ければ機器 0 台で始まる。画面で設定を保存したり機器を登録したりすると、そのときに作られる。見本を自動でコピーすることはしない（見本の機器を本物の機器と取り違えて見張ったり、通知したりしないため）。
* **手で用意するとき**: 見本をコピーして名前を変え、中身を書き換える。
  ```powershell
  Copy-Item system\config.example.json system\config.json
  Copy-Item system\devices.example.json system\devices.json
  ```
  パスワードは見本に書かず、起動してから画面で入れる（保存のときに暗号化される）。`devices.json` を手で書くときは、ほかの PC で暗号化した `enc:...` の値は使えない（DPAPI は暗号化した Windows ユーザーでしか戻せない）。
* **テストのとき**: `Run-Tests.ps1` は `devices.json` が無ければ、テストの間だけ `devices.example.json` を置いて、終わったら消す。`Run-InCopy.ps1` は本物の設定ファイルをコピーせずに動く。
* **見本を守るテスト**: `tests/Monitor.Tests.ps1` の 10 で、見本の項目名がサーバーの読み書きする名前とずれていないこと、送り先やパスワードが入っていないこと、機器のアドレスが説明用の範囲だけであること、本物の 2 つのファイルが `.gitignore` に入っていることを確かめる。config.json に項目を増やしたときは、見本に足すかを決め、足すなら既定値と同じ値にする。

---

### 2.3 $syncHash インメモリデータ構造

```mermaid
classDiagram
    class SyncHash {
        +bool Running
        +int PollInterval
        +int PingDataSize
        +bool LoggingEnabled
        +string[] HighFreqTargetIps
        +object DevicesLock
        +string[] Devices
        +Hashtable Status
        +Hashtable Stats
        +Hashtable Traffic
        +Hashtable SnmpDetail
        +Hashtable History
        +Hashtable InterfaceErrors
        +Hashtable IperfState
        +Hashtable IperfServerState
        +Hashtable MtrState
        +Queue SyslogQueue
    }

    class DeviceStatus {
        +string status ("Success"|"Failed"|"Timeout")
        +double latency (ms)
        +string ip
        +string timestamp
        +string timeFormatted
        +string tx (Mbps)
        +string rx (Mbps)
        +bool isSuppressed
        +string connectedTo
    }

    class DeviceStats {
        +int Total
        +int Success
        +double MinLat
        +double MaxLat
        +double SumLat
        +int LatCount
        +int Outage600msCount
        +int Outage5sCount
        +double MaxOutageSec
        +double CurrentOutageSec
        +DateTime OutageStartTime
        +double PacketLossRate
        +double Jitter
        +double JitterSum
        +int JitterCount
        +double PrevLatency
    }

    SyncHash --> DeviceStatus : Status[IP]
    SyncHash --> DeviceStats : Stats[IP]
```

---

### 2.4 出力ログ・CSV仕様

#### 1. 監視ログCSV (`Reports/sessions/<起動日時>/<IP>.csv`)
起動ごとのセッションフォルダに機器別CSVとして出力されます。Excel等での直接閲覧の利便性からデフォルトは Shift_JIS (CP932) で日本語ヘッダーにて保存されます。フロントエンドおよび `/api/history` では日本語・英語の両ヘッダーを自動識別する二重互換設計が実装されています。
```csv
タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms
2026-08-30 06:00:01,192.168.1.1,Success,1.24,-,45.2,12.8,,0.12
2026-08-30 06:00:02,192.168.1.1,Success,1.31,-,46.1,13.2,,0.07
2026-08-30 06:00:03,192.168.1.1,Failed,,-,45.9,13.0,1.0,
```
※`帯域_Mbps` 列は過去の CSV と列の並びをそろえるために残しており、常に `-` です。以前は Ping の応答時間からの推定値が入っていましたが、実際の通信量とは無関係なため廃止しました。通信量は SNMP で取得できる機器の `送信_Mbps` / `受信_Mbps` を参照してください（取得できない機器は `-`）。

※REST API（`/api/history`）返却時およびフロントエンドグラフ描画時は、英語キー（`Timestamp, Latency_ms, Tx_Mbps, Rx_Mbps`）と日本語キーの双方が自動で正規化・マッピングされます。

#### 2. 監査ログ (`reports/audit.log`)
管理操作（機器の追加/編集/削除、一括変更、設定更新、ログクリア等）を記録します。
```text
[2026-08-30 06:01:23] ACTION: DEVICE_ADD | TARGET: 192.168.1.50 | DETAILS: Device Switch-02 (192.168.1.50) registered | CLIENT: 127.0.0.1
[2026-08-30 06:02:10] ACTION: CONFIG_UPDATE | TARGET: SystemConfig | DETAILS: PollInterval changed to 1000ms | CLIENT: 127.0.0.1
```

---

## 3. コア監視・計測エンジン仕様

### 3.1 Ping監視エンジン & 超高頻度モード（100ms）

Ping監視Runspace（`$pingScript`）は、登録された機器に対してICMP Echoリクエストを送信し、高精度なRTT計測と状態判定を行います。

```mermaid
flowchart TD
    Start["監視ループ開始"] --> CheckFreq{"PollInterval <= 100ms ?\n(超高頻度モード)"}
    
    CheckFreq -- Yes --> UltraMode["対象機器: HighFreqTargetIps のみ\n未対象機器: 直前のStatus/Trafficを維持\nスレッドスリープ: 100ms"]
    CheckFreq -- No --> NormalMode["対象機器: 全有効機器 (enabled == true)\nスレッドスリープ: PollInterval (ms)"]

    UltraMode --> RunPing["ICMP Echo 送信 (Iphlpapi P/Invoke or Test-Connection)"]
    NormalMode --> RunPing

    RunPing --> CalcStat["遅延(ms), 瞬断(600ms/5s), パクロス, ジッター計算"]
    CalcStat --> AppendHist["15スロットリングバッファ (History) に追加"]
    AppendHist --> WriteCSV{"LoggingEnabled == true ?"}
    WriteCSV -- Yes --> DoCSV["CSVファイル出力 (日次ローテーション判定)"]
    WriteCSV -- No --> NextLoop["次回周期待機"]
    DoCSV --> NextLoop
```

* **通常モード（1s 〜 60s）**:
  全監視対象機器（`enabled !== false`）に対して並列/高速Pingを実行。
* **超高頻度モード（100ms / 0.1秒）**:
  特定の重要機器（`highFreqTargetIps`）のみを対象に100ms周期で極限計測。それ以外の機器は「直前の正常生存色・遅延・トラフィック」をキャッシュから維持し、無駄なICMPストームとCPU負荷を防止。
  ダッシュボードの遅延推移グラフ（`dashboard-unified-canvas`）には、対象外の有効な機器（5.0s間隔）も点線（`borderDash: [6,4]`）で描画し、凡例に `(5.0s)` を付ける。カードを表示しない機器も、グラフ用の履歴は `pushLatencyHistory()` で記録する。
* **統計の入れ物とエラーの受け止め**:
  機器ごとの統計（`$syncHash.Stats[IP]`。直近 30 回の結果 `RecentResults`・遅延 `RecentLatencies`・瞬断の明細 `OutageEvents` など）を作るのは `Initialize-DeviceLog` だけ。Ping の処理は、そこで作る項目がそろっている前提で書き込む。一時停止中の機器には作らず、監視を始めるとき（追加・再開・IP の変更で監視を続けるとき）に作る。
  1 台の統計の更新でエラーになっても、その回のその機器の統計を飛ばして次の機器へ進み、Ping の処理は止めない。エラーは機器ごとに最初の 1 回だけ `debug.log` に `Ping stats update error for <IP> (monitoring continues)` と書く。以前は受け止めておらず、1 台のエラーで全機器の状態の更新と通知が止まり、Watchdog の再起動まで戻らなかった。

---

### 3.2 瞬断・パケットロス・ジッター判定アルゴリズム

ミリ秒単位の回線品質低下およびマイクロ秒単位の瞬断を正確に捕捉します。

```mermaid
flowchart TD
    PingResult{"Ping結果"}
    
    PingResult -- Success --> S1["連続失敗フラグをクリア\nSuccessCount++"]
    S1 --> S2{"OutageStartTime != null ?\n(障害からの復旧)"}
    S2 -- Yes --> S3["OutageSec = Now - OutageStartTime\nMaxOutageSec = Max(MaxOutageSec, OutageSec)\nOutageStartTime = null"]
    S2 -- No --> S4["ジッター計算: |CurrentLat - PrevLat|\nJitterSum += Jitter, JitterCount++"]
    S3 --> S4

    PingResult -- Failed / Timeout --> F1["FailCount++"]
    F1 --> F2{"OutageStartTime == null ?"}
    F2 -- Yes --> F3["OutageStartTime = Now"]
    F2 -- No --> F4["CurrentOutageSec = Now - OutageStartTime"]
    F3 --> F4

    F4 --> F5{"CurrentOutageSec 判定"}
    F5 -- ">= 600ms かつ < 5s" --> F6["Outage600msCount++ (短時間瞬断)"]
    F5 -- ">= 5000ms" --> F7["Outage5sCount++ (重度障害・回線断)"]

    S4 --> LossCalc["パケットロス率 = (Total - Success) / Total * 100 (%)"]
    F6 --> LossCalc
    F7 --> LossCalc
```

1. **瞬断カウンタ（600ms / 5s 判定）**:
   * **600ms瞬断**: Wi-FiローミングやSTP再計算、Spanning Treeトポロジー変更に伴うサブ秒単位の切断を捕捉。
   * **5秒瞬断**: 機器リブートや回線切断、ルーティング収束遅延などの重大障害を捕捉。
2. **ジッター計算**:
   直近 30 回の成功パケットの遅延について、隣り合う値の差の絶対値を平均して算出する（`RecentLatencies` から毎回計算）。RFC 3550 の平滑化の式は使っていない。

---

### 3.3 SNMP トラフィック & エラー監視エンジン

SNMP Runspace（`$snmpScriptBlock`）は、標準 MIB-II（RFC 1213 / RFC 2863 IF-MIB）から機器の通信量とインターフェース品質を取得します。

#### 1. 取得OID一覧

| 項目 | 32bit OID | 64bit 高速OID (HC) | 用途 |
| :--- | :--- | :--- | :--- |
| **In Octets** | `.1.3.6.1.2.1.2.2.1.10` | `.1.3.6.1.2.1.31.1.1.1.6` | 受信バイト数（Rx） |
| **Out Octets** | `.1.3.6.1.2.1.2.2.1.16` | `.1.3.6.1.2.1.31.1.1.1.10` | 送信バイト数（Tx） |
| **In Errors** | `.1.3.6.1.2.1.2.2.1.14` | - | 受信エラーパケット数（CRC/Frame等） |
| **Out Errors** | `.1.3.6.1.2.1.2.2.1.20` | - | 送信エラーパケット数（Collision等） |
| **In Discards** | `.1.3.6.1.2.1.2.2.1.13` | - | 受信廃棄パケット数（バッファ枯渇等） |
| **Out Discards**| `.1.3.6.1.2.1.2.2.1.19` | - | 送信廃棄パケット数（キュー溢れ等） |

#### 2. ロールオーバー対応 帯域算出式
32bitカウンタ（$2^{32} = 4,294,967,296$）のオーバーフローを自動補正して正確なMbpsを算出します。
$$\Delta \text{Bytes} = \begin{cases} \text{Current} - \text{Prev} & (\text{Current} \ge \text{Prev}) \\ (\text{Current} + 2^{32}) - \text{Prev} & (\text{Current} < \text{Prev}) \end{cases}$$
$$\text{Traffic (Mbps)} = \frac{\Delta \text{Bytes} \times 8}{\Delta \text{Time (sec)} \times 10^6}$$

#### 3. 早期スキップ & 指数バックオフ制御
SNMP未対応機器や無応答機器に対するタイムアウト遅延を解消する設計です。
* **早期スキップ**: 最初のOID（InOctets）への問い合わせがタイムアウトした場合、残りの5つのOID問い合わせを即座にスキップ。
* **指数バックオフ**: 連続失敗回数に応じて次回ポーリングまでのスキップ時間（30秒 $\to$ 60秒 $\to$ 120秒）を設定し、無駄なUDPパケット送信を停止。

---

### 3.4 IPerf3 リアルタイム計測エンジン

ネットワーク間の最大TCP/UDPスループットを計測・可視化します。

```mermaid
sequenceDiagram
    participant Browser as フロントエンド (app.js)
    participant Server as バックエンド (Server.ps1)
    participant Process as iperf3.exe (CLI)

    Browser->>Server: GET /api/iperf?ip=192.168.1.10&t=10
    Server->>Server: 既存 iperf3 プロセス強制クリーンアップ
    Server->>Process: 起動 (iperf3.exe -c target -t 10 -i 1 -f m)
    Server-->>Browser: { status: "started" }

    loop リアルタイム計測中 (1秒ごと)
        Process-->>Server: stdout 出力 (" [ 4] 0.00-1.00 sec 112 MBytes 941 Mbits/sec ...")
        Server->>Server: 同期 ReadLine() でストリーム取得 & 正規表現パース
        Server->>Server: $syncHash.IperfState.Output にリアルタイム追記
        Browser->>Server: GET /api/iperf?action=status (200ms ポーリング)
        Server-->>Browser: { running: true, output: "...", currentMbits: 941.2 }
        Browser->>Browser: Chart.js グラフに即時プロット (リアルタイム描画)
    end

    Process-->>Server: プロセス正常終了
    Browser->>Server: GET /api/iperf?action=status
    Server-->>Browser: { running: false, output: "... [SUM] ... Done." }
    Browser->>Browser: 計測完了表示
```

* **リアルタイム性**: 非同期バッファリング遅延を回避するため、PowerShell側で同期 `ReadLine()` をループ実行し、出力行を即座に共有メモリへ反映。
* **サーバー側のログ（UDP のみ）**: 追加オプションが UDP を指定しているとき（`Test-IperfUdpOptions`）は `--get-server-output` を自動で付ける。出力の `Server output:` から `iperf Done.` の手前までを、セッションフォルダの `remote_iperf_<IP>.log` に分けて保存する（`Get-IperfOutputRoute`）。画面の出力と計測ログ、統計サマリーには含めない。計測が正常に終わらなかったときは、サーバー側のログは届かないことがある。
* **計測中にブラウザを閉じた場合**: 標準では監視も計測も続く。「画面を閉じたら終わる」設定（§5.5）のときは、サーバー側のログは計測の終わりに届くので、ブラウザを閉じたことによる終了（`reason=unload` とハートビート切れ）は、計測の完了まで待つ。待つのは計測時間 + 120 秒まで。
* **計測中に明示の操作で終了した場合**: UDP の計測中だけ完了を待つ（TCP は待たない）。「監視終了」ボタンでは `POST /api/shutdown` の応答に `waitingForIperf: true` を返し、画面は完了後にサーバー側のログをダウンロードする。そのためサーバーは完了後 15 秒動き続ける。Enter キーでは完了を待ってファイルに保存して終了し、2 回目の Enter キーですぐに終了する。
* **強制停止**: `GET /api/iperf?action=stop` 受信時、`taskkill /F /T /PID` を実行して `iperf3.exe` プロセスツリーをミリ秒単位で完全強制終了。

---

### 3.5 MTR (Visual Traceroute) エンジン
対象ホップごとのRTTとパケットロスを可視化する診断エンジンです。
* `tracert -d -h 15 -w 300 {IP}` をバックグラウンド実行。
* 発見された各ホップ（ゲートウェイIP）に対して継続的なPingを実行し、ホップごとの遅延・ロス率をUI上にリアルタイム表示。

---

### 3.6 Syslog 受信・解析エンジン
ネットワーク機器からの障害通知ログ（RFC 3164 / RFC 5424）をリアルタイムに受信・蓄積します。
* **送信元の制限**: 登録済みの機器のアドレスから届いたものだけを受け付ける（`Test-LogSourceAllowed`。SNMP Trap も同じで、未登録の相手には Inform の返事も送らない）。無視した件数と最後の送信元は `/api/syslog` の `rejectedCount` / `rejectedLastIp` で返し、画面の「受信状態」に出す。UDP の送信元は偽装できるので、悪意のある相手を完全に防ぐものではない。
* **ポート**: `syslogPort`（既定 UDP 514）を開き、開けない場合は UDP 1514 で代わりに受信する。実際の受信ポートと失敗理由は `/api/syslog` の `listenPort` / `listenError` で返し、画面の「受信状態」に表示する。`syslogPort` を変更すると再起動なしで開き直す。
* **リングバッファ**: メモリ内に最新 500 件のログを保持（古いログから自動破棄）。
* **ファシリティ / セベリティ解析**: PRIヘッダ（`<134>`等）から Facility（`local0`, `auth` 等）および Severity（`Emergency`, `Alert`, `Critical`, `Error`, `Warning`, `Notice`, `Info`, `Debug`）を自動抽出。

### 3.6.2 OBR 無線接続状況の確認
機器ごとの設定 `obrEnabled` / `obrPassword`（DPAPI で暗号化して `devices.json` に保存）が有効な機器について、無線の接続状況を確認します。
* **結果**: `/api/status` の各機器の `obr` に `state`（`Connected` / `Disconnected` / `LoginFailed` / `Unreachable` / `NoPassword` / `DecryptFailed`）、`ssid`、`bssid`、`channel`、`signalDbm`、`txBitrate`、`checkedAt` を返す。
* **表示**: 機器カードと構成図のノード。接続中は 1 行目に SSID、2 行目に電波の強さ（カードでは「/ 接続 <txBitrate>」も）を出す。カードでは欄の幅で折り返し、ノードでは半角 17 文字分（全角は 2 文字分）で切り詰める。`txBitrate` はリンク速度（電波で出せる上限）なので「接続速度」と表記し、通信量（Tx/Rx）とは区別する。構成図のノードでは通信量の表示位置に無線状況を出し、通信量はツールチップと線の数字に残す。`Disconnected` は画面のアラートと音で通知する（Webhook・メールは送らない）。
* **履歴**: 確認結果を記録専用スレッドがセッションフォルダの `obr_wireless_<IP>.csv`（UTF-8 BOM 付き、10MB で `_1` へ切り替え）に追記する。2 回目以降の切り替えでは `_1` の古い記録が消えるので、目印の `obr_wireless_<IP>.discarded` を作る。機器の IP アドレスを変更すると、これらのファイル名も変更して履歴を引き継ぐ（変更先に同名のファイルがあるときは上書きしない）。確認は機器ごとに最大 8 台まで同時に行うので、応答の遅い機器があっても他の機器の 10 秒間隔は保たれる（同じ機器の確認が 10 秒で終わらないときは、終わってから次を始める）。`loggingEnabled` が false のときは記録しない。パスワード未設定・復号不可の状態は確認していないので記録しない。
* **履歴画面**: 機器カードの無線の表示を押すと、今回の起動分の履歴をモーダルで表示する。`GET /api/obr/history?ip=<IP>` が `obr_wireless_<IP>_1.csv` と `obr_wireless_<IP>.csv` を古い順に別スレッドで読み、`points`（`t`、`signal`、`rate`）と `events`（`disconnected` / `recovered` / `roamed` / `unreachable` / `loginFailed`）を返す。`points` は最大 2,000 点に間引き、区間の最小値をその時刻で残す。区間内に切断などがあるときは、グラフが途切れるよう値なしの点にする。`events` は間引く前の全行で判定し、最新 500 件を返す。最後の出来事は、最後の記録が 10 分以内なら `ongoing: true` で現在までの長さを返し、それより古ければ確認が止まったとみなして `ongoing: false` で最後の記録までの長さを返す。古い記録が消えているときは `olderDiscarded: true` を返し、画面に表示する。自動更新はせず、「更新」ボタンで読み直す。
* **周波数帯**: チャンネルの文字（例: `36 (5GHz) 40MHz`）から `Get-ObrFrequencyBand` で「〜GHz」を取り出す。書かれていないときは空（画面では「不明」）にし、チャンネルの番号からは推測しない（1〜13 などの番号は 2.4GHz 帯と 6GHz 帯の両方にあるため）。
  * CSV: `obr_wireless_<IP>.csv` のいちばん右の `周波数帯` の列に書く（前からある 9 列の位置は変えない）。接続していない行は空。
  * API: `/api/obr/history` は、`points[].band`（間引いたときは、残した時刻の周波数帯。値なしの点では空）、`recovered` の `band`、`roamed` の `fromBand`（前のアクセスポイントに最後につながっていたときのもの）/ `toBand`、`bands`（接続中の記録の件数。`{ band, count }` を多い順。間引く前の全行で数える）、`lastBand` / `lastChannel`（最後に接続していたときのもの）を返す。読むのは `周波数帯` ではなくチャンネルの列なので、列を足す前の 9 列の CSV でも値が出る。
  * 画面: 無線履歴の上の行（`describeObrBands`）、出来事の一覧（`describeObrEvent`）、グラフのツールチップ。
* **注意**: OBR との通信は平文の HTTP。ログイン回数を減らすため、状態ページを読めるあいだは再ログインしない。

### 3.6.1 SNMP Trap 受信エンジン
機器から自発的に届く通知（SNMP Trap）を受信し、Syslog と同じ一覧（`SyslogQueue`、種類は `Kind = "Trap"`）に入れます。
* **ポート**: `trapPort`（既定 UDP 162）を開き、開けない場合は UDP 1162 で代わりに受信する。状態は `/api/syslog` の `trapListenPort` / `trapListenError` で返す。受信の ON/OFF は `syslogEnabled` と共通。
* **対応範囲**: SNMP v1 Trap、v2c Trap、v2c Inform（Inform には Response を返す）。解析は `SnmpService.psm1` の `ConvertFrom-SnmpTrapPacket` で行い、外部ライブラリに依存しない。SNMPv3 は暗号化されていて読めないため、案内を同じ送信元につき 1 分に 1 回まで表示する。
* **表示**: 標準の Trap（linkDown / linkUp / coldStart 等）は日本語の説明と重要度を付ける（`Get-SnmpTrapDisplay`）。コミュニティ名は表示しない。SNMP として読めないデータは無視する。

---

### 3.7 自動トポロジー解決（CDP / LLDP / ARP / Route）
SNMP 詳細収集 Runspace（`$snmpDetailScriptBlock`）が、以下のプロトコルMIBを走査してネットワーク結線（`connectedTo`）を自動解決します。
1. **CDP (Cisco Discovery Protocol)**: `.1.3.6.1.4.1.9.9.23.1.2.1.1`
2. **LLDP (Link Layer Discovery Protocol)**: `.1.0.8802.1.1.2.1.4.1.1`
3. **IP Route Table**: `.1.3.6.1.2.1.4.21.1.7` (NextHop IP)
4. **IP-to-Physical ARP Table**: `.1.3.6.1.2.1.4.22.1.2` (MAC-to-IP)

隣接機器のIPが監視対象一覧（`$syncHash.Devices`）に含まれている場合、自動的に `connectedTo` フィールドを更新してトポロジー図に結線を描画します。
ただし、親に IP のないハブ（`hub_...`。§5.6）を選んだ機器は付け替えない（ハブが LLDP をそのまま通し、ハブの上のスイッチが隣に見えるため）。

#### 3.7.1 線の通信量（親のポートの値）
構成図の線（子 → 最初の親）には、親の機器の「子がつながっているポート」の SNMP の値を出す。計算の部品は `SnmpService.psm1`（`Get-PortRateMap` / `ConvertTo-MacKey` / `Get-FdbPortMap` / `Get-UplinkTraffic`）にあり、テストは `tests/Monitor.Tests.ps1` の 8d。
* **ポートごとの通信量**: SNMP の取得ループ（5 秒）が ifInOctets / ifOutOctets のポートごとの差から計算し、`$syncHash.PortTraffic[機器] = { ifIndex: { tx, rx } }` に入れる。機器全体の `tx` / `rx` は、このポートごとの差の合計。通信量が取れなくなったとき（一時停止・応答なし・SNMP の失敗）は `Set-TrafficUnavailable` が `Traffic` を「-」などにし、`PortTraffic` も消す（古いポートの値を残さないため）。
* **ポート名**: SNMP 詳細のループ（30 秒以上ごと）が、通信量の取れている機器だけ ifName（なければ ifDescr）を読み、`$syncHash.PortNames` に入れる。まだ名前のない機器は毎回、名前のある機器は 10 回に 1 回だけ読み直す。
* **自動のポート**: 同じループの最後に `Update-AutoUplinkPorts` が、子の MAC アドレス（`$syncHash.Mac`）を親の MAC アドレス表で引き、`$syncHash.AutoUplinkPort[子] = { parent, ifIndex }` に入れる。親の IP も持ち、使う側は今の最初の親と同じときだけ使う（親を付け替えた直後に、前の親のポート番号を当てはめないため）。表は dot1dTpFdbPort（`1.3.6.1.2.1.17.4.3.1.2`）と dot1qTpFdbPort（`1.3.6.1.2.1.17.7.1.2.2.1.2`）の両方を読んで合わせる（dot1d は既定の VLAN の分しか答えない機器が多いため）。ブリッジのポート番号は dot1dBasePortIfIndex（`1.3.6.1.2.1.17.1.4.1.2`）で ifIndex に読み替える（読み替え表がない機器だけ同じ番号とみなす）。MAC アドレス表は 1 行ずつ読むので問い合わせが多く、ポートがまだ見つかっていない子がいる親だけを読み、10 回に 1 回は見つかっている子も探し直す（配線の差し替えに追いつくため）。親 1 台につき 1 回だけ読み、手動で指定した子・親が応答していない子は読まない。
* **手動のポート**: 機器の `uplinkPort`。自動より優先する（間にハブなどがあると自動の判定が間違うため）。
* **`/api/status`**: 各機器の `uplink` に `{ parent, ifIndex, portName, source (manual / auto), tx, rx }` を返す。`tx` は子 → 親（親のポートの受信）、`rx` は親 → 子（親のポートの送信）。ポートが決まらないときは `null`。親の SNMP の値が今取れていない（`PortTraffic` がない）ときは `tx` / `rx` を `"-"` にする。
* **画面**: 線の数字は `uplink` の値を優先し、札の先頭にポート名を添える。`uplink` がない・値がないときは子の機器自身の値、それもなければ「↑- / ↓-」。2 本目の親への線は `uplink` を使わない。

---

### 3.8 ARPスキャン・IPアドレス競合自動検知エンジン
Ping監視Runspace（`$pingScript`）内で、約10秒周期でOSの近隣キャッシュ（`Get-NetNeighbor` / `arp -a`）を走査し、登録機器のIPアドレスに対するMACアドレスの整合性を常時検証します。
* **判定ロジック**:
  1. `devices.json` に手動登録されたMACアドレスが存在する場合: 観測されたMACアドレスが不一致であれば直ちに「IP競合」と判定。
  2. MACアドレス未登録の場合: 初回観測されたMACアドレスを `$syncHash.LearnedMac` として自動学習。学習済みMACから別のMACアドレスへと急変した際に「IP競合」と判定。
* **競合データの管理**:
  - `$syncHash.IpConflicts[IP]` に競合IP、機器名、期待MAC、検出MAC、検知日時を保持。
  - `/api/status` レスポンス（`_ipConflicts`）および専用API `/api/ip-conflicts` を介してリアルタイムにフロントエンドへ配信。
  - 競合が解消された（正常なMACアドレスに戻った）場合は自動で競合一覧から消去。

---

## 4. 全 REST API 完全仕様書

### 4.1 API共通仕様
* **処理の置き場所**: 各 API の処理は `system/api/` の機能ごとのファイルにある。`Server.ps1` が起動時に `api/*.ps1` をすべて読み込み、各ファイルが `Register-ApiRoute "GET" "/api/devices" { ... }` の形で「HTTP の種類と URL」と処理を登録する。受付のループは `Find-ApiRoute` で処理を探し、見つからなければ `404`（`{ error: "Not found" }`）を返す。HTTP の種類を問わない API（`/api/heartbeat`）は `*` で登録する。同じ組み合わせを 2 回登録すると起動時にエラーになる。

  | ファイル | 内容 |
  |---|---|
  | `Devices.ps1` | 機器の一覧・登録・編集・削除・並べ替え・一括操作、全機器の状態、画像のアップロード |
  | `Hubs.ps1` | IP のない機器（スイッチングハブ・PoE ハブ）の登録・編集・削除（§5.6） |
  | `DeviceRemote.ps1` | リモート操作とログの取得、機器の設定のバックアップ |
  | `DeviceSnmp.ps1` | SNMP で取得する機器の詳細 |
  | `Settings.ps1` | 設定の読み書き・書き出し・取り込み、通知のテスト、控えからの復元 |
  | `NetworkTools.ps1` | MTR・traceroute・機器の探索・Web の応答確認 |
  | `Iperf.ps1` | iperf3 による帯域の計測と iperf3 サーバー |
  | `History.ps1` | 監視の履歴・OBR の無線履歴・期間の比較・点検報告書・Syslog・操作履歴 |
  | `SystemControl.ps1` | 生存確認・終了・古い記録の削除・動作に必要なものの確認 |

  処理は受付のループと同じスコープで実行される（`. $handler`）。そのため `$request` / `$response` / `$syncHash` などをそのまま使え、`continue` で次の要求へ進む。`api` のファイルの中では `$PSScriptRoot` が `system/api` になるので、`system` フォルダは `$ServerRoot` で参照する。
* **点検報告書の入力**: `Generate-SessionReportHtml`（`ReportGenerator.psm1`）は `$syncHash` を受け取らず、使う値（記録のフォルダ・機器の一覧・状態・統計・機器名・グループ・監視の間隔など）を引数で受け取る。`Server.ps1` の `Get-SessionReportArguments` が `$syncHash` から選び出して渡す。記録の CSV は `Get-CsvBodyLines` で読む。PowerShell 7 は .NET の命令を呼ぶたびに約 14 マイクロ秒かかる（渡す文字が長いほど遅い）ため、全行（0.1 秒監視の 2 日分で約 150 万行）のくり返しの中で命令を呼ばない作りにしている（1 行ずつ調べていたときは 1 台あたり約 50 秒。5.1 は約 2 秒）。
* **監視終了と報告書の順番**: 「監視終了＆報告書」では、画面（`app.js`）が空のタブを開く → `/api/reports/export` を受け取る → タブに表示する → `/api/shutdown` を送る、の順で行う。受け取った報告書は Blob（ブラウザーの中）に持ち、終了後の「点検報告書を再確認」もそれを開く。以前は報告書を開くのと `/api/shutdown` を同時に行っていて、サーバーが 2 秒で止まるため、タブの準備が遅れると開けなかった。「再確認」は止まったサーバーを開こうとして必ず失敗していた（2026-11-30 修正）。報告書を受け取れなくても終了は頼む（`report.html` は、サーバーが終了するときに保存する）。
* **ベースURL**: `http://localhost:8081` (または起動時指定ポート)
* **データフォーマット**: `Content-Type: application/json; charset=utf-8`
* **エラーレスポンス形式**:
  ```json
  {
    "error": "エラーメッセージ詳細"
  }
  ```

---

### 4.2 監視・ステータス系 API

#### 1. `GET /api/status`
全監視機器の最新ステータス、遅延、通信量、瞬断回数、IPerf状態を一括取得します。

* **レスポンス (200 OK)**:
```json
{
  "192.168.1.1": {
    "status": "Success",
    "latency": 1.24,
    "ip": "192.168.1.1",
    "timestamp": "2026-08-30T06:00:00",
    "timeFormatted": "06:00:00",
    "tx": "45.2",
    "rx": "12.8",
    "errors": {
      "1": { "inErr": 0, "outErr": 0, "inDisc": 0, "outDisc": 0, "dInErr": 0, "dOutErr": 0, "dInDisc": 0, "dOutDisc": 0 }
    },
    "maxOutageSec": 0.0,
    "currentOutageSec": 0.0,
    "outage600msCount": 0,
    "outage5sCount": 0,
    "packetLossRate": 0.0,
    "jitter": 0.12,
    "avgJitter": 0.15,
    "isSuppressed": false,
    "connectedTo": ""
  },
  "_iperf": {
    "Running": false,
    "Output": "",
    "LastUpdate": 0
  }
}
```

---

### 4.3 デバイス管理系 API

| メソッド | URL | 説明 | スレッドセーフティ |
| :--- | :--- | :--- | :--- |
| `GET` | `/api/devices` | 登録機器一覧（`devices.json`）の取得。`hubs` に IP のない機器（ハブ）の一覧も返す（1 件でも配列。§5.6） | スナップショット読込 |
| `POST`| `/api/hub` | IP のない機器（ハブ）の登録。本文は `{ name, kind, ports, group, connectedTo, memo }`（`ports` は空なら決めない）。`id` はサーバーが作り、`{ status, hub }` を返す。名前が空・種類が `switch` / `poe` / `poeplus` 以外・ポート数が 1〜256 の整数でない・使えないグループ名・登録されていない親・親が 3 つ以上・親にしたハブのポートに空きが無い・200 台を超えるときは `400`。`config.json` に保存できなければ `500`（動作中は登録済み） | `config.json` に保存（`Set-HubList`） |
| `POST`| `/api/hub/edit` | ハブの編集。本文は `{ id, name, kind, ports, group, connectedTo, memo }`（送った内容で置き換える。`ports` を送らないと「決めていない」になる）。位置は引き継ぎ、グループを変えたときだけ消す（機器の編集と同じ）。自分自身や、親子が輪になる親（`Test-TopologyParentLoop`）、ポート数を今つながっている線の数より少なくする変更、空きの無いハブを親にする変更は `400`。`id` の形が違うと `400`、見つからないと `404` | `config.json` に保存 |
| `POST`| `/api/hub/delete` | ハブの削除。本文は `{ id }`。消したハブを親にしていた機器（`devices.json`）とハブ（`config.json`）から、その親を外す（自動ではつなぎ直さない）。見つからないと `404` | `DevicesLock` 排他制御 + `config.json` に保存 |
| `POST`| `/api/device` | 単一機器の新規追加。親にポート数を決めたハブを選び、ハブに空きが無いときは何も変えずに `400`（`Get-HubPortProblem`。§5.6） | `DevicesLock` 排他制御 |
| `POST`| `/api/devices/bulk` | 複数機器の一括追加・更新（送られた項目だけ更新し、省略した項目は登録済みの値を保つ。中身に問題がある行（数でない `port`、暗号化できないパスワード、使えないグループ名など）は何も変えずに飛ばし、その数を `skipped`、IP の一覧を `skippedIps`、IP と理由の組を `skippedDetails`（`[{ ip, reason }]`）で返す。全部の行を飛ばしても `200` なので、画面は `skipped` を確かめて「登録できなかった機器」を理由つきで知らせる（`describeBulkSkipped`）。CSV インポートも使用） | `DevicesLock` 排他制御 |
| `POST`| `/api/device/edit` | 機器設定の編集（IP変更、アイコン、接続先等）。構成図のリンク追加・削除もこれを使う。親にポート数を決めたハブを選び、ハブに空きが無いときは何も変えずに `400`（前からそのハブにつながっている機器の線は数えない） | `DevicesLock` 排他制御 |
| `POST`| `/api/device/toggle` | 単一機器の監視有効/無効の切り替え | `DevicesLock` 排他制御 |
| `POST`| `/api/device/upload-image` | 機器アイコン用画像のアップロード（png/jpg/gif/webp/bmp/ico のみ・10MB まで。ファイル名は `X-File-Name` に URL エンコードして渡す） | ファイル保存 (`public/uploads`) |
| `POST`| `/api/devices/delete` | 機器の削除および関連履歴CSVのクリーンアップ。消した機器は、ほかの機器とハブの親（`connectedTo`）からも外す（ハブは `Update-HubParentReferences` で `config.json` も保存） | `DevicesLock` 排他制御 |
| `POST`| `/api/devices/reorder` | 機器の並び順（表示順序）の保存。管理画面の行のドラッグと「グループ内を並べ替え」（名前順・種類順・IP アドレス順。`app.js` の `sortDevicesWithinGroups`）の両方がこれで保存する。グループの並び順と所属グループは変えずに送る | `DevicesLock` 排他制御 |
| `POST`| `/api/devices/positions`| トポロジー図上の座標（x, y）の一括保存。`ip` にハブの `id` が来たときは、ハブの位置として `config.json` に保存する（画面が機器とハブを 1 回で送れるように）。登録されていない IP・ハブの id は捨てる。ハブの位置を保存できなかったときは `500` | `DevicesLock` 排他制御 |
| `POST`| `/api/devices/bulk-action`| 選択機器の一括操作（`action`: `pause`・`disable` / `resume`・`enable` / `delete` / `change-group`。知らない名前は 400） | `DevicesLock` 排他制御 |
| `GET` | `/api/reports/compare` | 期間の比較。`fromA` / `toA` / `fromB` / `toB`（`yyyy-MM-dd`）の 2 つの期間について、各監視記録の `_checkpoint.json` を機器ごとに集計して返す。日付が不正なときは 400 | 別スレッドで集計（`PeriodCompare.psm1`） |
| `POST`| `/api/devices/import` | 機器設定のインポート（JSONによる一括復元。今の一覧をまるごと入れ替える）。登録できない行が 1 行でもあれば何も変えずに `400`（`error` に理由の文、`invalidRows` に `[{ row, ip, reason }]`）。入れ替えは `Import-DeviceListToSyncHash`（下の「機器一覧の取り込み」を参照） | `DevicesLock` 排他制御 |

#### `POST /api/device/edit` リクエスト例
```json
{
  "oldIp": "192.168.1.10",
  "newIp": "192.168.1.10",
  "name": "Core-SW01",
  "group": "Distribution",
  "community": "public",
  "enabled": true,
  "image": "switch",
  "connectedTo": "192.168.1.1",
  "vendorContact": "03-xxxx-xxxx",
  "deviceType": "network",
  "webUrl": "https://192.168.1.10"
}
```

IP を変えるとき、ほかの機器とハブの親（`connectedTo`）に書かれた古い IP は、新しい IP に付け替える（ハブは `Update-HubParentReferences`）。親に IP のないハブ（`hub_...`）を選ぶこともできる。

IP を変えるとき、メモリ上の履歴（`History`）と統計（`Stats`）は、あれば新しい IP へ移す。無いとき（一時停止のまま登録した機器など）はここでは作らず、監視するときに `Initialize-DeviceLog` が作る（統計の入れ物を作るのは `Initialize-DeviceLog` だけ。3.1 を参照）。以前はここで項目の足りない統計を作っていて、そのあと監視を再開すると Ping の処理が止まっていた。

---

### 4.4 システム設定・バックアップ系 API

| メソッド | URL | 説明 | 処理モデル |
| :--- | :--- | :--- | :--- |
| `GET` | `/api/config` | 現在のシステム設定取得 | 即時応答 |
| `POST`| `/api/config` | システム設定の更新（周期、閾値、通知先等） | 即時反映 & JSON保存 |
| `POST`| `/api/topology/group-frames` | 構成図のグループの枠を手で決めた大きさの保存。本文は `{ frames: [{ name: "グループ名", x, y, w, h }, ...] }` の配列で、届いた一覧で丸ごと置き換える（空の `[]` ですべて自動の大きさに戻る）。配列にしているのは、大文字と小文字だけが違うグループ名（`Office` と `office`）を別々に保存するため（グループ名をキーにした JSON は PowerShell 5.1 で読めない）。前の版の形（`{ "グループ名": {...} }`）も読める。値は `ConvertTo-GroupFrameList` で確かめ、正しくない項目は捨てる。`frames` が無いと `400`、保存の失敗は `500` | 即時反映 & config.json の `groupFrames` に保存 |
| `GET` | `/api/config/export` | 設定＋機器情報のフルバックアップJSON生成・ダウンロード | 即時ダウンロード |
| `POST`| `/api/config/import` | バックアップJSONからの完全リストア。機器の一覧を先に確かめ、登録できない行があれば設定も機器も変えずに `400`（`invalidRows` 付き）。設定は反映したあと、届いた内容ではなく動作中の設定（`New-ConfigSaveObject`）で `config.json` を書く（古いバックアップに無い `groupFrames` なども今の値のまま保存し、画面とファイルをそろえる） | `DevicesLock` 排他制御 |
| `GET` | `/api/snapshots/list` | `{ snapshots: [...] }`（0 件・1 件でも配列）。自動/手動作成された機器構成スナップショット一覧（`system\backups` の中で、名前が `devices_*.json` / `config_*.json` の形のファイルだけ。同じフォルダの NTP の控え `ntp_server_backup.json` は出さない） | 即時応答 |
| `POST`| `/api/snapshots/restore` | 指定スナップショットからの機器構成ロールバック。機器一覧の控えは、書き戻す前に中身を確かめ（`Read-ConfigSnapshot`）、登録できない行があればファイルも変えずに `400`（`invalidRows` 付き）。問題が無ければ書き戻して `Import-DeviceListToSyncHash` で入れ替える。設定の控えは、書き戻して読み込み直したあと、動作中の設定で `config.json` を書き直す | `DevicesLock` 排他制御 |
| `POST`| `/api/config-backup/run` | 機器コンフィグSSH/TFTP自動取得（将来拡張用） | 非同期実行 |
| `GET` | `/api/config-backup/list` | 取得済みの機器コンフィグの一覧 | 即時応答 |
| `GET` | `/api/config-backup/diff` | `?f1=...&f2=...` で指定した 2 つの機器コンフィグの差分 | 即時応答 |

---

### 4.5 診断・計測ツール系 API

| メソッド | URL | パラメータ / ボディ | 説明 | 処理モデル |
| :--- | :--- | :--- | :--- | :--- |
| `GET` | `/api/iperf` | `?ip=...&t=秒&opts=...&bw=...` | IPerf3 クライアント計測開始 | プロセス起動 & ストリーム |
| `GET` | `/api/iperf` | `?action=stop` | 実行中 IPerf3 の強制終了 | `taskkill` 強制Kill |
| `GET` | `/api/iperf` | `?action=status` | IPerf3 のリアルタイム出力・実行状態の取得 | 即時応答 (ポーリング用) |
| `GET` | `/api/iperf/log` | `?ip=...` | 最新の IPerf3 計測ログのダウンロード | ファイル読込 |
| `GET` | `/api/iperf/remote-log` | `?ip=...`（省略すると最新） | UDP 計測で受け取ったサーバー側のログのダウンロード | ファイル読込 |
| `GET` | `/api/mtr` | `action`（start / status / stop） | MTR 経路診断の開始・結果取得・停止 | 非同期実行 |
| `POST`| `/api/iperf/server/start`| `{ port: 5201 }` | IPerf3 サーバーモード起動 | プロセス管理 |
| `POST`| `/api/iperf/server/stop`| - | IPerf3 サーバーモード停止 | プロセス管理 |
| `GET` | `/api/iperf/server/log`| - | IPerf3 サーバーログのダウンロード | ファイル読込 |
| `POST`| `/api/iperf/server/clear-log`| - | IPerf3 サーバーの画面出力のクリア | 即時応答 |
| `GET` | `/api/iperf/server/status` | - | IPerf3 サーバー稼働状態取得 | 即時応答 |
| `GET` | `/api/scan` | `?start=192.168.1.1&end=192.168.1.254` | IPレンジ並列Pingスキャン (最大20並列)。応答: `activeIps`（IP の配列）と `hosts`（`ip` / `name`: SNMP sysName か逆引き DNS / `mac`: ARP / `kind`: SNMP sysDescr か TTL からの推測）。SNMP は v2c の `public` で全台へ 1 回だけ問い合わせ、応答待ちは最大 1.2 秒、DNS は最大 1.5 秒 | **`ThreadPool` 非同期実行** |
| `GET` | `/api/traceroute` | `?target=192.168.1.1` | 経路トレース（最大 20 区間）。`hops`（`ip` は応答なしなら null、`latency`）と `reached` を返す。構成図の右クリックメニューから使用 | 完了時に応答（最大 30 秒ほど） |
| `GET` | `/api/web-check` | `?url=https://...` | 指定URLのHTTP応答ステータスおよびSSL証明書有効期限チェック | 即時応答 |

---

### 4.6 ログ・監査・ライフサイクル系 API

| メソッド | URL | 説明 |
| :--- | :--- | :--- |
| `GET` | `/api/health` | サーバー死活・メモリ使用量・スレッド健全性取得 |
| `GET` | `/api/system/prerequisites` | サーバー実行環境の前提モジュール・ツール診断結果返却 |
| `POST`| `/api/system/install-module` | 不足モジュール（`SNMP` のみ）の自動インストール実行 |
| `POST`| `/api/system/cleanup-reports` | 指定日数を超えた古いレポート・ログの一括パージ |
| `GET` | `/api/syslog` | 受信済み Syslog イベント一覧取得（リングバッファ最大500件） |
| `GET` | `/api/ntp/status` | この PC の NTP サーバー（Windows Time サービス）の状態。`NtpServer.psm1` の `Get-NtpServerStatus` を別スレッドで実行し、`active`（サービスが動作中・`NtpServer` の `Enabled` = 1・ファイアウォールの許可ありの 3 つがそろう）、`ntpServerEnabled`、`announceFlags`、`serviceStatus`、`serviceStartType`、`firewallRule`、`source`・`lastSync`（`w32tm /query /status` の 7・8 行目。言語に左右されないよう順番で読む）、`addresses`（127.x と 169.254.x を除く IPv4）を返す。読むだけで、設定は変えない（変更は管理者として実行する `tools\Set-NtpServer.ps1` だけ） |
| `POST`| `/api/syslog/clear` | 受信済み Syslog の一覧のクリア |
| `GET` | `/api/ip-conflicts` | 検出中のIPアドレス競合（MACアドレス不一致・急変）情報一覧取得 |
| `GET` | `/api/audit-logs` | 操作監査ログ（`audit.log`）の取得 |
| `GET` | `/api/history` | 指定機器の過去ログ取得（日本語・英語ヘッダー自動正規化返却） |
| `GET` | `/api/obr/history` | 指定した OBR の無線履歴（グラフの点・出来事の一覧・周波数帯の内訳）を取得 |
| `GET` | `/api/device/ports` | `?ip=親&child=子` 親の機器のポートの一覧（`index` / `name` / `tx` / `rx`）と、子の自動のポート（`autoPort`）。監視が集めた値を返すだけで、機器へは問い合わせない |
| `GET` | `/api/device/logs` | 取得済みの機器ログの一覧 |
| `GET` | `/api/device/log-download` | `?file=...` で指定した機器ログのダウンロード |
| `GET` | `/api/device/log-presets` | 機器ログ取得のコマンドの候補 |
| `GET` | `/api/reports/export` | 点検報告書（HTML）の取得（`?period=today` など） |
| `POST`| `/api/email/test` | SMTP テストメール送信。送れないときは `500` と、理由を含む文 (**`ThreadPool` 非同期実行**) |
| `POST`| `/api/webhook/test`| Webhook テスト通知送信 (**`ThreadPool` 非同期実行**) |
| `GET` | `/api/heartbeat` | クライアント生存通知（タイムアウトタイマー延長） |
| `POST`| `/api/shutdown` | 監視の終了。`?reason=unload` は「画面を閉じた」合図で、標準では終了せず `{ status: "ignored" }` を返す（§5.5） |
| `POST`| `/api/test-results` | フロントエンド自動テスト結果（`test_results.json`）の保存 |

---

## 5. フロントエンド仕様 (UI / UX / 描画エンジン)

### 5.1 SPA 構造と画面遷移
フロントエンドはフレームワークを使用しない Pure Vanilla JavaScript による SPA (Single Page Application) です。
* **ダッシュボード画面 (`view-dashboard`)**:
  * グループ別タブ切り替え、機器ステータスカード一覧、ヒートマップタイムライン、Chart.js 遅延推移グラフ、サマリー統計。
* **システムトポロジー画面 (`view-topology`)**:
  * Vis-network による Packet Tracer 風グラフィカル結線図、ドラッグ＆ドロップ接続、右クリックコンテキストメニュー、機器設定のパネル。
  * **機器設定のパネル (`#topology-edit-panel`)**: 機器（ノード）をクリックすると（vis-network の `selectNode`）、構成図の右に開く（`openTopologyEditPanel`）。直せるのは機器名・グループ・親機器 2 つ（`topo-parent-ip` / `topo-connected-to-2`）・アイコン。保存は `/api/device/edit`（IP は変えない。送らない項目は今の値が残る）。
    * 親の欄は `fillParentOptions` で作り（監視中の機器とハブだけ）、今の親が一時停止中の機器のときは `keepParentOption` で「— 一時停止中」の選択肢を足す。足さないと、名前だけ直して保存したときに親とのつながりが消えるため。消した機器やハブは足さない（サーバーが親から外しているので、足すと書き戻してしまう）。2 つ目の欄が無いと、リンク追加で作った 2 本目の親が保存で消えるため、2 つ目の欄も置く。
    * 閉じるのは、×、何もない所や線のクリック（`deselectNode` で、選ばれている機器が無いとき）、ハブのクリック、保存の成功。別の機器のクリックでは、閉じずにその機器へ切り替える（`deselectNode` は新しい機器の `selectNode` のあとにも来るため、選ばれている機器があるときは閉じない）。ドラッグだけでは開かない。リンク追加・削除の操作中は開かない。
  * **最初から隠してある部品の出し方**: `index.html` で最初から `class="hidden"`（`display: none !important`）の部品は、`style.display` では出せない（`!important` が勝つ）。出し入れは `setElementShown(el, shown)`（`hidden` の付け外しと `style.display` を空に戻す）で行う。以前はこれが原因で、機器設定のパネル・画像のアップロード欄・MTR の実行中の表示が出なかった（2026-11-28 修正）。`tests/app-functions.check.js` が、`style.display` だけで出そうとしている所を探して知らせる。
  * **グループの枠**: ふだんは中の機器がちょうど収まる大きさ（自動の枠）。枠の端（上下左右・四隅、画面上で 8px の幅）をドラッグすると大きさを変えられ、`config.json` の `groupFrames`（`[{ name, x, y, w, h }]` の配列。`/api/topology/group-frames`）に保存する。描く枠は「手で決めた枠」と「自動の枠」の両方を囲む最小の長方形なので、自動の枠より小さくはならず、機器を枠の外へ動かすとその分だけ広がる。[Alt] でのグループの移動では枠も一緒に動く。「階層ツリー整列」ですべての枠を自動の大きさに戻す。計算は `app.js` の `computeGroupRects`。
* **IPerf3 計測画面 (`view-iperf`)**:
  * サーバー/クライアント切り替え、リアルタイム折れ線グラフ、コンソールリアルタイムストリーミング出力、設定プリセット。
* **Syslog / 監査ログ画面 (`view-syslog`)**:
  * ファシリティ/セベリティ色分けテーブル、リアルタイム受信、フィルタリング検索。
* **機器・システム管理画面 (`view-manage`)**:
  * 機器一覧テーブル、CSV/JSON一括インポート・エクスポート。
  * **機器の編集フォーム (`#device-form`)**: 中身を入れるのは `openDeviceModal(device)` だけ（一覧の ✎、構成図の右クリックの「機器の編集」、詳細画面からの「機器の編集へ」のどれも、これを呼ぶ）。親の欄は 2 つ（`dev-parent-ip` / `dev-connected-to-2`）で、構成図の機器設定のパネルと同じく `keepParentOption` で一時停止中の親を残す。保存は 2 つの欄の値を、空と重複を除いて「,」でつないで `connectedTo` に入れる。新しい機器の登録では、2 つの欄とも「なし」に戻す。以前は親の欄が 1 つだけで、保存すると 2 本目の親と一時停止中の親が消えていた。また右クリックの「機器の編集」が別の入れ方で一部の項目しか入れず、前に編集した機器の親・Web URL・SNMPv3・リモート管理などの値が残って、保存でその値になっていた（2026-11-28 修正）。
  * **グループ内の並べ替え**: 一覧の上のボタンで、グループの中の機器を名前順（`Intl.Collator('ja', { numeric: true })`。漢字は読みではなく文字コードの順になる）・種類順（`DEVICE_TYPE_SORT_ORDER`: cloud → router/switch → bridge → ap → server → camera → decoder → controller → pc → その他、同じ種類は名前順）・IP アドレス順（4 つの数を順に比較）に並べ替え、確認のあと登録順として保存する（表示だけの切り替えではない）。行のドラッグでの並べ替えも引き続き使える。
* **設定の画面 (`#system-config-modal`)**: サイドバーの「⚙️ 設定」（`#open-system-config-btn`）で開くポップアップ。監視・閾値 / 通知・音声 / バックアップ・復元 / ログ保守 / 前提モジュール診断の 5 つのタブ。通知の送り先・警告音・保持日数・2 段階アラート・回線品質・親子関係アラート抑制は、この画面でだけ変えられる。
  * **出し方**: `.modal-overlay` は標準で `display: none` なので、`active` を付けて出す（`openSystemConfigModal` / `closeSystemConfigModal`）。`class="modal-overlay hidden"` と書くと、`hidden` を外しても出ない。開くボタンは 2026-08-17 に外され、残っていた開く処理も `hidden` を外すだけだった（2026-12-01 修正）。
  * **読み込み**: 開くたびに `GET /api/config` を読み直し（`fetchConfig`。読めなければ開かない）、`SYSTEM_CONFIG_FIELDS`（項目の名前・入力欄の id・型・表示名の一覧）に沿って入力欄に入れる（`fillSystemConfigForm`）。スナップショットに戻したあとも入れ直す。以前は画面が持つ設定をそのまま出していて、保存の応答に無い項目（メールの設定など）が古い値で出て、次の保存で消えていた。
  * **保存**: 開いたときの値（`systemConfigFormBase`）と違う項目だけを確かめて送る（`buildSystemConfigChanges`）。保存のあとに読み直し、サイドバーの欄もそろえる。確かめるのは、数の範囲（入力欄の `min` / `max`。サーバーが受け取る範囲に収めること）、整数、空欄、Webhook URL の形、送り先の無い通知。問題は `#system-config-problems` に出し、その項目のタブと欄へ移る。`parseInt(...) || 30` の形は、0 を「値なし」とみなす（無期限が 30 日になる）ので使わない。
  * **保持日数を短くする保存**は、サーバーがすぐに古い記録を削除するので、先に確認する（`describeRetentionWarning`）。
  * **監視頻度**は、選択肢に無い値（`config.json` を直接直したときなど）でも、選択肢を足して表示する（`selectPollInterval`）。
  * テストは `tests/SettingsScreen.Tests.ps1`（画面の項目・範囲とサーバーのつながり）、`tests/app-functions.check.js`、`tests/ui_verification.py`（実際の操作。保存の要求はサーバーへ渡さずに中身を確かめる）。
* **文字の大きさ (読みやすさ)**: 基準の文字は 17px（`html { font-size: 106.25% }`）。文字と余白は主に `rem` で書くので、基準を変えると全体のつり合いを保ったまま大きさが変わる。補足の文字も 0.72rem（約 12px）未満にはしない（`style.css` の末尾「読みやすさの調整」）。グラフの目盛りと凡例は 11〜12px。機器の詳細の画面は最大幅 1120px で、タブは折り返して全部を表示する。

---

### 5.2 Vis-network トポロジー描画エンジン

```mermaid
flowchart TD
    DataUpdate["ポーリングデータ受信 (statusData)"] --> CheckActive{"トポロジー画面がアクティブ ?"}
    CheckActive -- No --> Skip["描画スキップ (CPU負荷削減)"]
    CheckActive -- Yes --> LoopNodes["各デバイスのループ処理"]

    LoopNodes --> GenSVG["SVGアイコン動的生成 (createNodeSvg)\n[ステータス色, カード背景, TX/RX, 遅延]"]
    GenSVG --> CheckDiff{"前回のレンダリングキャッシュと差分比較\n(topoNodeRenderCache[ip])"}
    
    CheckDiff -- 変化なし --> SkipUpdate["DataSet.update スキップ"]
    CheckDiff -- 変化あり --> DoUpdate["nodesDataSet.update({ id, image: svgUrl, title })"]
    
    SkipUpdate --> LoopEdges["各エッジのループ処理"]
    DoUpdate --> LoopEdges

    LoopEdges --> EdgeDiff{"エッジスタイル差分比較\n(topoEdgeRenderCache[edgeId])"}
    EdgeDiff -- 変化なし --> End["完了"]
    EdgeDiff -- 変化あり --> UpdateEdge["edgesDataSet.update({ id, color, width, dashes })"]
    UpdateEdge --> End
```

1. **動的 SVG ノード生成 (`createNodeSvg`)**:
   各ノードは HTML5 インライン SVG として動的にレンダリングされます。機器種別アイコン、生存状態カラーリング（緑：正常 / 黄：高遅延・注意 / 赤：オフライン / 灰：停止中）、通信量バッジ（Tx/Rx Mbps）、遅延バッジが単一のSVG画像としてVis-networkに提供されます。
   通信量の文字は 10.5。線の真ん中の数字は、機器の名前・応答時間と同じ大きさに見えるよう 20px（SVG の font-size 11 × 描画の横幅 220 / SVG の横幅 120。`app.js` の `badgeFontPx`）で、札の高さと余白も文字に合わせて決める。線の数字は親のポートの値（`uplink`、§3.7.1）を優先し、なければ子の機器（`from`）の Tx / Rx を使う。親の機器全体の値では補わない（全ポートの合計で、線 1 本の量ではないため）。カード・ノード・線の数字は `formatTrafficRate` / `formatMbps` で同じ桁に丸める。
2. **Cisco Packet Tracer 風 グループ背景円**:
   Vis-network の `beforeDrawing` イベントフックを使用し、同一 `group` に属するノード群の重心座標 $(c_x, c_y)$ と最大半径 $R$ をリアルタイム計算して、半透明のカラーサークルとグループラベルを描画します。
3. **差分レンダリングキャッシュ**:
   `topoNodeRenderCache` および `topoEdgeRenderCache` により、前回のSVGデータURLおよびツールチップ文字列と完全一致する場合は `nodesDataSet.update()` をスキップ。高頻度ポーリング時でもCanvasの再描画を極小化します。

---

### 5.3 超高頻度モード（0.1s）切り替え仕様

0.1秒モード切り替え時の状態遷移です。対象外の機器は一時停止せず 5.0 秒間隔で監視を続けるため、各機器の監視 ON/OFF（enabled）は変更・退避・復元しません。

```mermaid
stateDiagram-v2
    [*] --> NormalMode: 通常監視モード (1s ~ 60s)
    
    NormalMode --> UltraMode: ユーザーが「超高頻度(0.1s)」を選択
    note right of UltraMode
        1. 選択した最大2台を 0.1 秒間隔で監視
        2. その他の有効な機器は 5.0 秒間隔で監視を継続
        3. ダッシュボードのカードは対象機器のみ表示（遅延推移グラフは 5.0 秒間隔の機器も点線で表示）
    end note

    UltraMode --> NormalMode: ユーザーが「1秒 / 5秒 等」に戻す
    note right of NormalMode
        1. 全機器を設定間隔で監視
        2. 機器一覧を読み直してカード表示を全機器に戻す
        3. 各機器の監視 ON/OFF は超高頻度モード中に変更した状態のまま
    end note
```

> 2026-10-30 変更: 以前は通常モードへ戻すときに、超高頻度モードに入る前の監視 ON/OFF 状態をブラウザに保存しておいて復元していたため、超高頻度モード中に ⏸/▶ で切り替えた状態が元に戻されていました。現在は復元しません。

---

### 5.4 Chart.js リアルタイムグラフとメモリ管理
* **リングバッファ構造**:
  * ダッシュボード遅延グラフ（`dashboardUnifiedChart`）: 最新 15 点固定。
  * IPerf3 帯域グラフ（`iperfChart`）: 最大 60 点でスライス（`slice(-60)`）。
* **メモリリーク対策**:
  タブ切り替え時やモーダル破棄時に Chart.js インスタンスの `destroy()` を確実に呼び出し、DOM参照を解放。
* **点検報告書のグラフの横軸**:
  CSV の時刻は秒までなので、`Get-ChartTimeAxis`（`ReportGenerator.psm1`）が 0 時からの秒数を作り、同じ秒の点をその 1 秒の中に均等に並べる（`timeX`）。横軸は数値（`type: 'linear'`）で描き、目盛りと案内だけ `HH:mm:ss` で表示する。全機器のグラフの案内は、機器ごとにマウスの位置に一番近い点を出す（`eachNearestX`）。

---

### 5.5 クライアント・ライフサイクル管理
* **ハートビート (`setInterval 2500ms`)**:
  ブラウザが生存している間、2.5秒ごとに `/api/heartbeat` をGET送信。
* **フォアグラウンド復帰時の即時同期**:
  `document.addEventListener('visibilitychange')` および `window.addEventListener('focus')` により、タブがバックグラウンドから復帰した瞬間に即座にハートビートを再送し、サーバー側のタイムアウト（600秒）を確実にリセット。
* **画面を閉じた合図 (`navigator.sendBeacon`)**:
  ブラウザのタブ/ウィンドウが閉じられた際、`beforeunload` / `pagehide` イベントで `/api/shutdown?reason=unload` を送信する。監視を続けるか終えるかは、サーバーが設定（下の表）で決める。
* **画面を閉じたときの動き**（`config.json` の `autoShutdownOnDisconnect`。2026-12-01 に標準を `true` から `false` へ変更）:

  | 値 | 画面を閉じたとき（`reason=unload`） | 画面からの通信が 600 秒ないとき |
  | :--- | :--- | :--- |
  | `false`（標準） | 監視を続ける。10 秒たっても画面が戻らなければ、黒い画面に「監視は続いています」と開き直し方・終え方を出す（`$syncHash.ScreenClosedUtc`） | 監視を続ける |
  | `true` | 10 秒後に終わる（その間に画面から通信があれば取り消す。再読み込みでも合図が届くため） | 終わる |

  * なぜ続けるのが標準か: 画面を閉じる・ブラウザが落ちる・PC が 10 分以上スリープする、のどれでも、誰も気づかないうちに監視が終わっていたため。終える操作は「監視終了＆報告書」と Enter キーにそろえた。
  * 値の決まり: 環境変数（`NETWORK_MONITOR_AUTOSHUTDOWN` / `AUTOSHUTDOWN_ON_DISCONNECT`）→ `config.json` → 標準、の順に優先する。設定の読み込み・復元・保存は、どれも `Set-AutoShutdownSetting`（`Server.ps1`）を通す。はっきり `true` と読める値だけを「終わる」とする（`[bool]"false"` は PowerShell では `true` になるため）。環境変数の値は `config.json` に書かない。
  * 切り替え: サイドバーの「🖥️ 画面を閉じても監視を続ける」（`app.js` の `describeScreenCloseSetting` / `updateKeepMonitoringUI`）。`POST /api/config` の `autoShutdownOnDisconnect` で送り、すぐに反映される。`GET /api/config` は `autoShutdownOnDisconnect`（今の動き）と `autoShutdownEnvName`（環境変数で決められているときの名前。このとき切り替えは押せない）を返す。
* **続きの監視のお知らせ**: 画面を新しく開いたとき、`/api/health` の `uptimeSec` が 60 秒以上なら、始めた時刻と経過をトーストで知らせる（`describeContinuedSession`）。画面を閉じても監視が続くので、新しく始めたつもりで前の日の記録に続けてしまうのに気づけるようにするため。知らせた監視はタブごとに `sessionStorage` に覚え、再読み込みでは出さない。
* テストは `tests/ScreenClose.Tests.ps1`（実際のサーバー）と `tests/app-functions.check.js`。

---

### 5.6 IP アドレスのない機器（スイッチングハブ・PoE ハブ）と止まった場所の推定
IP アドレスを持たないハブ（スイッチングハブ・PoE ハブ・PoE+ ハブ）を、構成図に「通り道の機器」として載せる。Ping では見張らない。保存先は `config.json` の `hubs`（§2.2）、API は §4.3（`/api/hub` など）、処理は `Server.ps1` の「IP アドレスのない機器」の関数群と `api/Hubs.ps1`。テストは `tests/Hubs.Tests.ps1` と `tests/app-functions.check.js`。

* **登録（管理画面の「IP のない機器 (ハブ)」の欄）**: 名前・種類（スイッチングハブ / PoE ハブ / PoE+ ハブ）・ポート数（任意）・グループ・親の機器（2 つまで）・メモを入れて 1 台ずつ登録・編集・削除する（`renderHubList` / `openHubForm`）。構成図の右クリックの「機器の編集」でも、この欄が開く。ダッシュボードのカード・遅延のグラフ・レポート・期間の比較には出さない（測っていないため）。CSV の取り込み・書き出しにも含めない。
* **親子のつながり**: 機器とハブのどちらも、親に機器とハブのどちらでも選べる（「親の機器」の選択肢の「IP のない機器 (ハブ)」のまとまり。`fillParentOptions`）。構成図の「リンク追加」「リンク削除」もハブに使える（`saveTopologyParents`）。親が輪になるハブの編集は断る。機器の親が輪になるかは確かめない（今までと同じ）が、たどる処理はどれも、一度たどったものを二度たどらないので止まらない。
* **リンク追加の上下の決まり（`planTopologyLink`）**: 線に矢印が無く、引く向きが大事だと利用者にはわからないため、ハブへの線は引く向きで上下を決めない。
  * 機器とハブ: 機器を下にする。ただし、ハブに上の機器がまだ無く、機器のアイコンが `TOPO_UPPER_IMAGES`（`cloud` / `router` / `switch`）のとき、または機器がすでにハブの上のほうにいるとき（下にすると輪になる）は、機器を上にする。種類のわからない機器を下にするのは、上にすると、その機器が止まったときにハブの下の機器の通知まで止めてしまうため。
  * ハブとハブ: 上のほうにいるハブを上にする。決まらなければ、上の機器があるほうを上にし、それも同じなら引き始めた側を下にする。
  * 機器と機器: 引き始めた側を下、引いた先を上にする（無線では、ルーターの絵の機器が AP の下に付くこともあり、種類からは決められない）。
  * 上の機器は 2 つまで。足せないときは理由を出して断り、今ある線は消さない。登録の無い親（線が描かれず、利用者が外せない）は数えず、保存するときにも残さない。一時停止中の親は数える。どちら向きでも、すでにつながっている 2 つには引かない。
  * 引けたときは、どちらが上になったかと、ハブのポートの使用数を知らせる（`showToast`）。
  * 以前は引く向きだけで上下を決め、上の機器が 2 つあると古い線を黙って消していた。ハブから機器へ引くと機器がハブの「上」になるため、5 ポートのハブでも 3 本ほどで頭打ちになり、次の線を引くたびに前の線が消えていた（2026-11-30 修正）。以前の版で逆に登録された線は、自動では直さない（どちらが正しいかは利用者にしかわからないため）。
* **リンク削除の決まり（`unlinkTopologySelection`）**: 線をクリックするとその線だけ、機器やハブをクリックするとそこから上への線をすべて外す。機器のクリックでは vis-network がつながる線も選んだものとして渡すので、必ず機器を先に見る（以前は線を先に見ていて、ハブをクリックすると下の機器の線が消えていた。2026-11-30 修正）。「リンク削除」を押したときに機器が選ばれていても、それだけでは外さない。右クリックの「接続を解除」も同じ処理。
* **ポート数**: ケーブル 1 本がポートを 1 つ使うとみなし、「上の機器への線（ハブの親の数）」と「下の機器やハブからの線（そのハブを親にしているものの数）」を足した数を使っているポートとする（サーバー `Get-HubPortsUsed` / 画面 `countHubPortsUsed`。一時停止中の機器も数える）。ポート数を決めたハブには、この数を超えて線をつなげない。
  * 確かめる場所: ハブの登録・編集（自分のポートと、親にしたハブのポート。`Get-HubRecordProblem`）、機器の登録・編集（`Get-HubPortProblem`）。構成図の「リンク追加」はこの API を通るので止まり、画面も先に確かめて「空きがありません」と知らせる（`planTopologyLink` の中の `getHubLinkPortError`）。編集中の機器が前からつながっているハブの線は数えない（つなぎ直さないだけの編集を断らないため）。
  * 「親の機器」の選択肢では、空きの無いハブを選べなくし「空きなし」と添える（`fillParentOptions`）。
  * ポート数を、今つながっている数より少なくはできない（どの線を外すかは利用者が決める）。
  * CSV・バックアップ・控えからの取り込みでは確かめない（取り込みを止めないため）。超えているときは、管理画面の一覧に赤で「ポート数を超えています」、構成図の絵に赤で「9/8」のように出す。
* **構成図の表示**: 構成図の処理は機器を「`ip` を名前にした点」として扱うので、ハブを同じ形（`ip` = ハブの `id`、`isHub: true`、`hubPorts`）に直して機器と並べる（`hubToTopologyItem` / `getTopologyItems`）。絵は機器と同じ大きさで、枠を点線・色を薄くし、「IP なし・見張りなし」と書く（`createHubNodeSvg`）。種類の横に、ポート数を決めたハブは「5/8」のように使っている数を出す。PoE ハブと PoE+ ハブは電気のしるし（稲妻）を付け、PoE+ ハブは稲妻の右に「+」を付ける。グループの枠に入り、位置は `/api/devices/positions` で保存する。「階層ツリー整列」では、ハブはスイッチと同じ段から始め、親の 1 段下に並ぶ。
* **線**: ハブには状態も通信量も無いので、線の色と数字は機器の側で決める。機器 → ハブの線は機器自身の通信量、ハブ → 上の機器の線は「↑- / ↓-」。親がハブの機器は「親のポート」を選べない（ハブに SNMP が無いため。保存済みの手動のポートは消さない）。
* **経路トレース**: 経路の調査（traceroute）はハブを見つけられないが、地点と地点の間を構成図の線でたどるとき（`computeFullTracePath`）にハブを通るので、通り道のハブも光る。ハブ自身には経路トレースのメニューを出さない（IP アドレスが無いため）。
* **親の障害による通知の抑止**: 親がハブのときは、ハブの上の IP のある機器を親として判定する（`Resolve-ParentDeviceIps`。画面の `isAlertSuppressed` も `resolveParentDeviceIps` で同じ判定）。例: スイッチ → ハブ → カメラ で、スイッチが止まったらカメラの通知を止める。上に IP のある機器がいないハブだけが親なら、通知は止めない。
* **自動の親の付け替え（§3.7）**: ハブを親にした機器は、LLDP などで見つけた隣の機器に付け替えない（安いハブは LLDP をそのまま通すので、ハブの上のスイッチが隣に見え、付け替えるとハブが通り道から外れるため）。
* **止まった場所の推定（`computeSuspectedHubs`）**: 次の 3 つがそろったハブを「原因の可能性」として、赤い点線と「⚠ 原因の可能性」の文字で示し、そのハブにつながる線も赤い点線にする。画面に出すだけで、通知は増やさない（止まった機器の通知はこれまでどおり届くため）。
  1. ハブの「すぐ下の IP のある機器」（間にハブだけをはさむ機器も含む）が 2 台以上ある。一時停止中の機器と、まだ状態がわからない機器は数えない。1 台だけのときは、その機器自身の故障と見分けられないので推定しない。
  2. それらがすべて止まっている（`Failed` / `Error` / `Offline`）。
  3. ハブの上の IP のある機器のうち 1 台でも動いている（`Success` / `Warning`）。上に機器が登録されていないハブは推定しない（上が動いているかを確かめられないため。監視している PC 自身のネットワークが切れたときに、すべてのハブが赤くならないようにする意味もある）。
  ハブの下にさらにハブがあり、どちらも条件に合うときは両方を示す。結果は状態が届くたびに作り直して `suspectedHubIds` に持ち、線の色を決める処理（1 秒に何十回も呼ばれる）はこの結果を使う。
  「原因の可能性」の文字はカードの上の端に書く。線の真ん中の札（OFFLINE など）は、親子の間隔の半分の所＝カードの下の端に重なるため、下に書くと隠れてしまう。

---

## 6. アラート・通知・監査ログ仕様

### 6.1 アラート判定フロー

```mermaid
flowchart TD
    PingDone["Ping / SNMP 計測完了"] --> CheckLoss{"パケットロス率 > 閾値\nまたは ステータス == Failed ?"}
    
    CheckLoss -- Yes --> TriggerOffline["障害検知: Device Offline / High Loss"]
    CheckLoss -- No --> CheckLat{"遅延 > latencyThreshMs ?"}
    
    CheckLat -- Yes --> TriggerHighLat["警告検知: High Latency Warning"]
    CheckLat -- No --> CheckJitter{"ジッター > jitterThreshMs ?"}
    
    CheckJitter -- Yes --> TriggerJitter["注意検知: Jitter Warning"]
    CheckJitter -- No --> Normal["正常状態 (Normal)"]

    TriggerOffline --> Notify["通知ハンドラ (Send-Notification)"]
    TriggerHighLat --> Notify
    TriggerJitter --> Notify

    Notify --> CheckSound{"soundEnabled == true ?"}
    CheckSound -- Yes --> PlaySound["Web Audio API / ビープ音再生"]
    CheckSound -- No --> CheckHook

    PlaySound --> CheckHook{"webhookEnabled == true ?"}
    CheckHook -- Yes --> SendHook["待ち行列に Webhook を追加 (Alert Sender が送る)"]
    CheckHook -- No --> CheckMail

    SendHook --> CheckMail{"emailEnabled == true ?"}
    CheckMail -- Yes --> SendMail["待ち行列にメールを追加 (Alert Sender が送る)"]
    CheckMail -- No --> EndAlert["完了"]
    SendMail --> EndAlert
```

#### 6.1.1 通知の送り直し（`AlertDelivery.psm1`）
監視のスレッドは通知を待ち行列（`$syncHash.AlertDelivery.Queue`）に入れるだけで、送るのは Alert Sender のスレッドです。
* **通知するかどうか（`Get-OfflineAlertAction`）**: 監視中に止まった機器（Success → 障害）はすぐに通知する。監視を始めた時点で止まっていた機器は、起動から 30 秒（`Get-StartupGraceSeconds`）は保留し、そのあとも止まったままなら通知する（PC の起動直後は、ネットワークがつながる前で全部の機器が止まって見えることがあるため）。同じ回に複数あるときは 1 通にまとめる（`New-StartupOfflineNotice`）。親の障害で抑止している間は保留する。通知済みの機器はくり返さない。
* **送り直し（`Invoke-AlertDeliveryPass`）**: 送り先（Webhook・メール）ごとに、古いものから順に送る。送れなければその送り先はそこで止め、10 秒 → 30 秒 → 1 分 → 2 分 → 5 分おきに送り直す（順番を入れ替えないのは、復旧が障害より先に届かないようにするため）。新しい通知が来たら、待ち時間を切り上げて送ってみる（前の試みから 3 秒以上あける）。片方の送り先が不通でも、もう片方は送る。
* **あきらめる条件**: 24 時間送れなかったもの、500 件を超えたときの古いもの、送り先が 400 / 413 / 415 / 422 を 3 回返したもの（内容を受け取れないため）。401 / 403 / 404 は設定の誤りで、直せば届くのであきらめない。設定で通知をオフにしたら、たまっていた分は片付ける。
* **送る内容**: 発生時刻は出来事の時刻（`occurredAt`）。60 秒以上遅れたときは、遅れて届けていることを書き添える。URL やパスワードは待ち行列に入れず、送るたびに今の設定を読む（設定を直せば、たまっていた通知もそのまま送れる）。
* **画面への知らせ（`Get-AlertDeliveryIssues`）**: `/api/status` の `_recording` に、`alert-undelivered`（送れていない件数と理由）・`alert-dropped`（あきらめた件数）・`alert-sender-stopped`（送信のスレッドが止まっている）を加える。これらは外部へは通知しない。送れなかった理由と、送れるようになったことは `debug.log` に `[ALERT]` の行で残す（URL は残さない）。
* **状態の引き継ぎ**: 通知済みの機器と未送信の通知を、記録のスレッドが `Reports/_alert_state.json` に残す（5 秒ごとに調べ、中身が変わったときと 2 分ごとに書く）。異常終了して再起動したとき、10 分以内のものを読み、通知済みの機器は通知し直さず、復旧は通知する。IP と機器名の両方が同じ機器にだけ引き継ぐ。正しく終了したときはファイルを消すので、次の起動では止まっている機器を改めて通知する。
* **終了するとき**: 残りの通知を 1 回だけ送ってみる（最大 10 秒待つ）。送れずに残ったものは `debug.log` に残す。
* **同じ通知が 2 通届くことがある**: 送り先が受け取ったのに返事が遅れたときと、送った直後（状態をファイルに残す前の最大約 5 秒）に落ちたとき。届かないより良いので、この作りにしている。
* 以前は、起動時に止まっていた機器と、落ちている間に止まった機器は通知されず、送信も 1 回だけで、失敗してもどこにも残らなかった（2026-11-30 修正）。テストは `tests/AlertDelivery.Tests.ps1`。

---

### 6.2 Webhook 通知ペイロード仕様
Slack、Microsoft Teams、Discord、汎用Webhookに自動対応するJSONペイロードです。

```json
{
  "text": "🚨 【障害検知】Core-SW01 (192.168.1.10) がオフラインになりました",
  "attachments": [
    {
      "color": "#ef4444",
      "title": "ネットワーク監視アラート - Device Offline",
      "fields": [
        { "title": "対象機器", "value": "Core-SW01", "short": true },
        { "title": "IPアドレス", "value": "192.168.1.10", "short": true },
        { "title": "所属グループ", "value": "Core Network", "short": true },
        { "title": "発生時刻", "value": "2026-08-30 06:15:30", "short": true },
        { "title": "詳細", "value": "ICMP Echo 応答なし (Ping Timeout)", "short": false }
      ]
    }
  ]
}
```

---

### 6.3 SMTP メール通知仕様
* **プロトコル**: SMTP / SMTPS (STARTTLS / SSL 対応)
* **認証**: プレーン認証 / STARTTLS / SSL/TLS (ポート 25, 465, 587 対応)
* **件名フォーマット**:
  * 障害時: `【障害検知】ネットワーク機器監視システム - {DeviceName} ({IP}) オフライン`
  * 復旧時: `【復旧完了】ネットワーク機器監視システム - {DeviceName} ({IP}) オンライン復帰`

---

### 6.4 音声アラート仕様
* **実装方式**: Web Audio API (`AudioContext` によるビープ音シンセサイズ) および `Audio` オブジェクトによる音声ファイル再生。
* **音量制御**: `soundVolume` (0.0 〜 1.0) に連動。設定の画面の「テスト再生」は、つまみの音量で 1 回鳴らすだけで、設定（音量・ON/OFF）を変えない。
* **サウンド種別**:
  * オフライン（障害）: 高音ビープ（警報音）
  * オンライン（復旧）: チャイム音
  * 瞬断検知: 短音クリック

---

### 6.5 監査ログ（audit.log）仕様
システムの全変更操作を `reports/audit.log` にタイムスタンプ付きで記録します。

| アクション名 | 記録契機 | 記録内容 |
| :--- | :--- | :--- |
| `DEVICE_ADD` | 機器新規登録時 | 機器名、IP、登録クライアントIP |
| `DEVICE_EDIT` | 機器設定変更時 | 変更前後のIP、変更項目名 |
| `DEVICE_DELETE` | 機器削除時 | 削除対象IP |
| `CONFIG_UPDATE` | システム設定変更時 | 変更されたパラメータ名と新しい値 |
| `BULK_ACTION` | 一括操作実行時 | 操作種別（pause/resume/delete等）、対象IPリスト |
| `SYSLOG_CLEAR` | Syslogバッファ消去時 | 実行クライアントIP |
| `EMAIL_TEST` | メール送信テスト時 | 送信先アドレス、成否 |

---

## 7. 高信頼性・例外回復・セキュリティ設計

### 7.1 スレッドセーフティとデッドロック防止
* **個別ロックの原則**: `$syncHash` 全体をロックするのではなく、書き込み競合が発生するリソースごとに専用のロックオブジェクト（`DevicesLock`, `SyslogQueue.SyncRoot`）を使用。
* **短いロック保持時間**: `Monitor::Enter` 内ではインメモリ更新とJSONファイル保存のみを行い、HTTP通信やスレッドスリープなどの重い処理はロック外で実行。
* **Monitor::Exit の finally 保証**: すべてのロック獲得箇所で `try ... finally` を徹底し、例外発生時でもロック解放漏れによるデッドロックを完全に防止。

### 7.2 Runspace 自己回復（Watchdog）機構
監視スレッド内で外部ネットワーク起因のソケット例外やメモリ不足が発生しても、プロセスがクラッシュしない多重保護構造を採用しています。

```powershell
# 各 Runspace の基本設計パターン
while ($syncHash.Running) {
    try {
        # 監視・計測処理
    } catch {
        # 例外を debug.log に記録し、数秒待機して自動再試行
        try { [System.IO.File]::AppendAllText($logPath, "Error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        Start-Sleep -Seconds 5
    }
}
```

#### 7.2.1 サーバーが止まったときの画面の案内
`Watchdog.ps1` は `Server.ps1` を同じコンソールで起動する（`UseShellExecute = false`）。そのため `Start-Monitor.bat` の黒い画面を閉じると、サーバーと見張り役が両方とも止まり、自動では再起動しない（サーバーは、記録を保存してから止まる。§8.3）。
* 画面（`app.js` の `fetchStatus`）は、状態の取得が 3 回続けて失敗すると切断のバナーを出し、3.5 秒ごとに再試行する。
* 最初に失敗した時刻（`offlineSinceMs`）から `OFFLINE_GUIDANCE_MS`（60 秒）続けてつながらないときは、`updateOfflineBannerText` がバナーの文言を「サーバーが停止している可能性があります。…Start-Monitor.bat をダブルクリックして、監視を起動し直してください」に変える。60 秒にしているのは、見張り役が固まったサーバーを再起動するまで（15 秒ごとの確認を 3 回 + 再起動）最大 1 分ほどかかり、自動で戻る途中に起動し直しを促さないため。
* 再接続すると、文言を最初のもの（`OFFLINE_TEXT_RETRYING`。`index.html` と同じ文言）に戻す。テストは `tests/app-functions.check.js`。

### 7.3 HTTP メインスレッド非ブロッキング設計
`HttpListener` を実行するメインスレッドは、数ミリ秒以内にレスポンスを返す処理のみを同期実行します。
* **非同期オフロード対象**:
  * `/api/scan`（最大254アドレスへの並列Ping）
  * `/api/traceroute`（最大20ホップの経路探索）
  * `/api/device/snmp-details`（複数MIBテーブルのWalk処理）
  * `/api/email/test`, `/api/webhook/test`（外部通信）
* **オフロード実装**: `[System.Threading.ThreadPool]::QueueUserWorkItem` を使用し、処理完了時に `HttpListenerResponse` へ直接JSONを出力して接続をクローズ。

### 7.4 外部プロセス（iperf3/tracert）のゾンビ化防止
* **起動前クリーンアップ**: サーバー起動時（`Server.ps1` 冒頭）に、以前のセッションで残存した `iperf3.exe` を自動検出して安全に終了。
* **プロセスツリー Kill**: 停止要求時は `taskkill /F /T /PID {PID}` を発行し、子プロセスを含めて確実に強制終了。

### 7.5 セキュリティ・堅牢化設計
* **Path Traversal 防御**: 静的ファイル配信時、リクエストパスの正規化（`GetFullPath`）を行い、`publicDir` 外へのディレクトリトラバーサルアクセスを `403 Forbidden` で遮断。
* **IPアドレス形式の厳格検証**: すべてのAPI入力において、正規表現 `^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$` によるIPv4形式検証を実施。
* **SNMPv3 暗号化通信**: 認証は MD5 / SHA、暗号化は DES / AES（128 ビット）に対応する。方式の選択は `SnmpService.psm1` の `New-SnmpV3PrivacyProvider` の 1 か所で行う。表をまとめて読む Walk は、ライブラリ (SharpSnmpLib 7.5) の Walk に暗号化の部品を渡せる形が無いため、`SnmpService.psm1` の `Get-SnmpV3SubtreeRows` で GetNext を 1 行ずつ繰り返して読む（`Server.ps1` の写しと時間のかかる処理のスレッド群の両方がこれを使う）。読む行数の上限は 20,000 行で、届いたときは `debug.log` に残す（以前は 200 行で黙って止めていて、MAC アドレスを多く覚えた v3 のスイッチで、親のポートの通信量が構成図に出なかった）。暗号化を指定されたのに暗号化できないとき（認証なし、または AES192 / AES256 など対応していない方式）は、暗号化なしで送らず例外にして、その機器の問い合わせをやめ、理由を `debug.log` に残す。
* **接続元の制限（このPC以外の拒否）**: `http://localhost:<port>/` で待ち受けていても、HTTP.sys は `Host: localhost` と書かれた要求をネットワーク側からも受け取るため、全リクエスト（画面と `/api/*`）をルーティング前に `Test-ClientAddressAllowed`（`AccessGuard.psm1`）で検査する。接続元アドレスがループバック（`127.0.0.0/8`, `::1`, `::ffff:127.0.0.1` など）以外の場合は `403`（`status: FORBIDDEN_CLIENT`）で遮断する。同じPCの LAN 側アドレス宛ての接続も遮断対象。同じPC上の他のユーザーからの接続は、次の認証で防ぐ。
* **認証（合言葉）**: 全リクエスト（`/api/health` を除く）に合言葉を求め、なければ API は `401`（`status: UNAUTHORIZED`）、画面は `401` の案内ページを返す。合言葉は `Get-AppAuthToken` が初回に作り（ランダムな 32 バイト）、`%LOCALAPPDATA%\NetworkDeviceMonitor\auth_token.txt` に保存する（Windows のユーザーごとのフォルダで、Git の管理対象にもならない）。`Watchdog.ps1` がブラウザを `/?auth=<合言葉>` で開くと、サーバーはクッキー `NDM_Auth`（`HttpOnly` / `SameSite=Strict` / 1 年）を設定して `/` へ移動させる。ブラウザ以外のプログラムは `X-NDM-Auth` ヘッダーで渡す。起動中に `Start-Monitor.bat` を実行すると、2 つ目のサーバーを起動せず、既定のブラウザで画面を開いて終わる。同じ Windows ユーザーで動くプログラムと管理者は合言葉を読めるので防げない。`/?auth=` の URL はブラウザの履歴に残る。
* **操作の制限**: `POST /api/system/install-module` は `SNMP` のみインストールする（それ以外は失敗を返す）。`/api/shutdown` は `POST` のみ受け付ける。`/api/iperf` の追加オプションは `ConvertTo-SafeIperfOptions`（`IperfRunner.psm1`）で検査し、PC 内のファイルを扱うオプション（`-F` / `--file` / `-I` / `--pidfile` / `--logfile`。まとめ書きや省略形を含む）を取り除く。
* **応答の保護ヘッダー**: 全応答に `X-Frame-Options: DENY` / `Content-Security-Policy: frame-ancestors 'none'`（別サイトへの埋め込み禁止）と `X-Content-Type-Options: nosniff`（ファイル種類の推測禁止）を付ける。
* **CSRF（外部サイトからの API 呼び出し）防御**: `/api/*` へのリクエストは、ルーティング前に `Test-ApiRequestAllowed`（`AccessGuard.psm1`）で検査。`Origin` ヘッダーが `http://localhost:<port>` / `http://127.0.0.1:<port>` / `http://[::1]:<port>` 以外、または `Sec-Fetch-Site` が `same-origin` / `none` 以外（`cross-site`, `same-site`）の場合は `403`（`status: FORBIDDEN_ORIGIN`）で遮断。`Access-Control-Allow-Origin: *` は返さない（UI は同一オリジンのため不要）。ヘッダーを付けないブラウザ以外のクライアント（PowerShell, テスト, Watchdog の `/api/health`）は従来どおり利用可能。
* **リモート実行のコマンド注入防御**（`RemoteExec.psm1`）:
  * SSH: 接続先・鍵パス・コマンドを `ConvertTo-ProcessArgument`（MSVC 引数解析規則に準拠したエスケープ）で 1 引数として渡し、`-` で始まる接続先/ユーザー名は `INVALID_TARGET` で拒否。パスワードは環境変数 `NDM_SSH_PASS` 経由で askpass（遅延展開 `!NDM_SSH_PASS!`）に渡し、ディスクへは書き込まない。パスワードに非 ASCII 文字を含む場合は、cmd の `echo` がコードページ変換で文字化けさせるため、askpass を `powershell.exe` で UTF-8 バイト列を直接出力する版に切り替える（`Get-SshAskPassScript`）。
  * WinRM: 実行スクリプトは固定文とし、接続先・認証情報・コマンドは環境変数（`NDM_REMOTE_HOST/USER/PASS/CMD`）で渡して `[ScriptBlock]::Create()` で生成。コマンド文字列が監視PC側の構文として解釈されることはない。
  * Custom: 仕様として監視PC上で `cmd.exe` によりコマンドを実行するため、上記の接続元の制限と CSRF 防御が前提となる。置換変数は `{ip}` / `{name}` / `{user}` / `{port}`（`{command}` は置換しない）。コマンドで使う置換変数の値に `& | > < ^ " % ! ( )` または改行があるときは、実行せず `UNSAFE_VALUE` を返す（無害化は、パイプで 2 回解釈されると外れるなど確実でないため）。置換は 1 回だけ行うので、値の中の置換変数は置き換えない。
* **パスワードの暗号化の失敗**: `Protect-SecretString` は暗号化に失敗すると例外にし、平文を返さない。API の処理では `500` のエラーになる。`Save-DevicesJson` は保存をやめて `$false` を返し、今の `devices.json` を残す。起動時の読み込みだけは、残りの機器を読めなくなるのを防ぐため `Protect-SecretOrKeep` で読んだ値を保持して起動を続ける（この場合も、保存のときに暗号化できなければ保存しない）。
* **機器一覧の取り込み（入れ替え）**: 機器一覧の取り込み（`/api/devices/import`）・バックアップからの復元（`/api/config/import`）・控えへの巻き戻し（`/api/snapshots/restore`）は、どれも `Server.ps1` の `Import-DeviceListToSyncHash` で一覧を入れ替える。
  * **先に全部の行を確かめる**: `Get-DeviceListProblems`（1 行ずつは `Get-DeviceRecordProblem`）で、IP アドレスが無い・形が正しくない、ポート番号が数でない、使えないグループ名、の行を探す。1 行でもあれば、表には触らずに理由を返す（API は `400`。文は `New-DeviceListProblemMessage` が作り、10 行まで並べる）。中身が空（`null`）の行は数えるが問題にしない。
  * **途中で失敗したら元に戻す**: 入れ替える前に、機器の一覧と機器ごとの表を写し（`Copy-DeviceTables`）、途中で例外になったら写しに戻して（`Restore-DeviceTables`）からエラーにする（API は `500`）。以前は 1 行のエラーで、表を空にしたまま止まり、機器が全部消えて監視が止まり、次の保存で空の `devices.json` が書かれていた。
  * **統計を引き継ぐかどうか**: 取り込みの前と後で「IP アドレス」と「機器の名前」が両方同じ（名前は大文字と小文字まで同じ）なら同じ機器とみなし、統計（障害の回数・明細、障害の通知を送ったか `OfflineNotified` など）を引き継ぐ。名前が違えば別の機器とみなして統計を消し、新しく作る（前の機器の障害の記録が出たり、新しい機器の最初の応答で復旧の通知が送られたりしないように）。名前を省いた機器は前も後も IP が名前になるので、同じ機器として扱う。取り込み後の一覧に無い IP の統計は消す。名前を使うのは、どのファイルにも必ず入っている項目だから（MAC アドレスは、まだ調べていない機器では空）。なお、記録の CSV ファイルは IP ごとのファイルなので、同じセッションの中では前の機器の行のあとに続けて書かれる。
* **使えないグループ名**: `__proto__`・`constructor`・`hasOwnProperty`・`isPrototypeOf`・`propertyIsEnumerable`・`toLocaleString`・`toString`・`valueOf`・`__defineGetter__`・`__defineSetter__`・`__lookupGetter__`・`__lookupSetter__` はグループ名に使えない（大文字と小文字は区別する。`Constructor` は使える）。画面はグループ名を JavaScript のオブジェクトの名前として使うので、これらの名前だとオブジェクトがもともと持っている名前とぶつかり、構成図が描けなくなるため。サーバーは `Get-GroupNameProblem` で、機器の登録（`/api/device`）・編集・一括登録（その行を飛ばす）・一括のグループ変更・並べ替え・取り込みの確かめのどれでも断る（`400`）。画面も `getGroupNameError`（一覧は `RESERVED_GROUP_NAMES`）で送る前に知らせる。2 つの一覧は同じにする（`tests\BulkAction.Tests.ps1` が比べる）。起動時に読む `devices.json` に、すでにこの名前が入っていても断らない。
* **設定の保存の失敗**: `Save-ConfigJsonSafely` は保存できないとき（暗号化の失敗、ファイルの置き換えの失敗、起動時に `config.json` を開けなかったとき）に例外にする。`POST /api/config` はファイルへ保存してから応答し、失敗すると `500` と `error` を返す（動いているサーバーには反映済みで、再起動すると元に戻る）。`POST /api/config/import` も `500` を返す。パスワード（`smtpPass`）の暗号化はこの関数で行うので、平文のバックアップを復元しても平文では保存しない。
* **リモート実行の非同期化**: `/api/device/remote-exec` と `/api/device/fetch-log` の実行本体は `Start-BackgroundScript`（`$asyncWorkerPool`, 最大10並列）で行い、HTTP 受付ループ・`/api/health` を最大300秒のコマンド実行中もブロックしない（Watchdog による誤った強制再起動を防止）。
* **入力値・異常系の堅牢化**: `timeoutSec` は `[int]::TryParse` で検証し、数値以外・範囲外（1〜300秒以外）は既定値（remote-exec: 15秒 / fetch-log: 20秒）に戻す。CSRF ガードは `Test-ApiRequestAllowed` が使えない（`AccessGuard.psm1` 読み込み失敗）場合も例外で落ちず、`Origin` / `Sec-Fetch-Site` 付きのブラウザ要求は遮断、ヘッダーなしのクライアント（Watchdog）は許可する。
* **タイムアウト時のプロセスツリー終了**: `Invoke-ProcessWithTimeout` はタイムアウト時に `taskkill /T /F /PID` で子プロセスごと終了し、失敗時は `Process.Kill()` で本体を終了する。
* **実行確認ダイアログ**: 安全確認チェックボックスは開くたびに未チェックで始まり、チェックするまで実行ボタンは無効。機器ログ検索のハイライトは生テキストを分割してから各部分をエスケープするため、`&amp;` などの実体参照内で一致して表示が崩れることはない。
* **WinRM 再起動**: `rebootCommand` 登録時はそれを `Invoke-Command` で実行。未登録かつパスワード認証設定時はその資格情報で `Restart-Computer -Force`。どちらもない場合のみ `shutdown.exe /m \\host` を監視PCのログインユーザー権限で実行。

---

## 8. ファイル構成と起動・運用シーケンス

### 8.1 ディレクトリ構成

```text
NetworkDeviceMonitor/
├── .github/                  # GitHub 用の README.md・LICENSE (隠しフォルダ)
├── .claude/                  # 開発ツール用の CLAUDE.md (隠しフォルダ)
├── 利用手順書.html             # エンドユーザー向け操作マニュアル
├── Start-Monitor.bat         # ワンクリック起動バッチ
├── Reports/                  # 永続ログ・レポート保存先
│   ├── audit.log             # 操作監査ログ
│   ├── Configs/              # 機器コンフィグバックアップ保存先（自動削除の対象外）
│   └── (起動日時)/           # 各セッションのPing履歴CSV・点検報告書
└── system/                   # システムコアディレクトリ
    ├── Server.ps1            # バックエンドサーバー & 監視コアエンジン
    ├── Watchdog.ps1          # サーバーの死活監視と自動再起動
    ├── api/                  # API の処理 (機能ごとのファイル。4.1 を参照)
    ├── tools/                # 起動前の点検と補助のスクリプト
    │   ├── Check-Prerequisites.ps1 # 前提モジュールの確認
    │   ├── Ensure-Utf8Bom.ps1      # BOM の検査と付与
    │   ├── Launcher.ps1            # 機器ごとの監視ウィンドウを開くランチャー
    │   ├── Monitor-SingleDevice.ps1 # 1 台分の監視ウィンドウ
    │   ├── Stop-All.bat            # 監視ウィンドウを一括終了 (同じフォルダに .stop_signal を置く)
    │   ├── Service-Setup.bat       # 自動起動の登録
    │   ├── Enable-NtpServer.bat / Disable-NtpServer.bat # この PC を NTP サーバーにする / やめる (Shift_JIS)
    │   ├── Set-NtpServer.ps1       # 上の 2 つの本体 (管理者として起動し直し、変える内容を表示して確認してから変える)
    │   │                           #   有効: W32Time の NtpServer の Enabled=1・AnnounceFlags=5 (閉じたネットワークでも自分の時計で配る)・
    │   │                           #         LocalClockDispersion=0 (自分の時計で配るとき誤差の見込みを 0 秒と伝え、ntpd / chrony 系の機器に断られないように。初期値 10 秒)・
    │   │                           #         サービスを自動起動・ファイアウォールで UDP 123 の受信を LocalSubnet だけ許可 (全プロファイル)
    │   │                           #   やめる: system\backups\ntp_server_backup.json に残した元の値に戻す (無ければ Windows の初期値)。
    │   │                           #         元のサービスが「無効」なら止める (止めないと、動いているサービスが時刻を配り続けるため)
    │   └── Start-BandwidthServer.ps1 # 帯域計測の受け側を起動
    ├── docs/                 # 資料
    │   ├── SPECIFICATION.md        # システム完全技術仕様書 (本書)
    │   ├── 管理者向け設計書.html     # 管理者向け資料
    │   ├── GEMINI.md               # 開発の運用ルール
    │   ├── CYCLE.md                # 自律サイクルの手順
    │   └── PLAN.md / PROGRESS.md   # タスクと進捗の記録
    ├── config.json           # システム設定ファイル (Git の管理対象外)
    ├── devices.json          # 監視対象機器リスト (Git の管理対象外)
    ├── config.example.json   # config.json の形式の見本 (既定値。§2.2.1)
    ├── devices.example.json  # devices.json の形式の見本 (§2.2.1)
    ├── modules/              # 機能ごとのモジュール (役割ごとに 4 つのフォルダに分ける。読み込むときはフォルダ名まで書く)
    │   ├── core/             # 土台の部品: Common (下の部品をまとめて読み込む入口)・Secrets・AccessGuard・AppLog・
    │   │                     #   HttpResponse・ConfigStore・Prerequisites・AppRunspace・ConsoleGuard (黒い画面を閉じたときの保存)
    │   ├── monitoring/       # 機器を見張る: PingEngine・SnmpService・ObrStatus・RecordingHealth・AlertManager・AlertDelivery
    │   ├── operations/       # 機器を操作する・測る: RemoteExec・IperfRunner・NtpServer
    │   └── reports/          # 記録をまとめる: ReportGenerator・PeriodCompare
    ├── tests/                # 自動テスト
    ├── iperf3.18_64/         # iperf3 実行バイナリ (64bit)
    │   ├── iperf3.exe
    │   └── cygwin1.dll
    └── public/               # フロントエンド静的ファイル群
        ├── index.html        # SPA メインHTML
        ├── app.js            # フロントエンド制御ロジック
        ├── style.css         # UIスタイルシート
        ├── vis-network.min.js# トポロジー描画ライブラリ
        ├── chart.js          # グラフ描画ライブラリ
        ├── third-party-notices.html # 同梱ソフトウェアのライセンス表記
        └── uploads/          # ユーザーアップロード機器画像
```

---

### 8.2 起動シーケンス

```mermaid
sequenceDiagram
    participant User as ユーザー / 管理者
    participant Bat as Start-Monitor.bat
    participant Watchdog as Watchdog.ps1
    participant Server as Server.ps1
    participant Browser as デフォルトブラウザ

    User->>Bat: ダブルクリック実行
    Bat->>Watchdog: Watchdog.ps1 -RunPreflight -LaunchBrowser
    Watchdog->>Server: 事前検査のあと Server.ps1 -Port <番号> を起動 (既定は 8081)
    Server->>Server: 1. 残存 iperf3.exe プロセスのクリーンアップ
    Server->>Server: 2. config.json & devices.json 読み込み
    Server->>Server: 3. 共有メモリ ($syncHash) の初期化
    Server->>Server: 4. 各バックグラウンド Runspace 起動 (Ping/SNMP/Syslog/Watchdog)
    Server->>Server: 5. HttpListener バインド (例: http://localhost:8081/)
    Watchdog->>Server: GET /api/health で起動完了を確認
    Watchdog->>Browser: Start-Process "http://localhost:8081"
    Browser->>Server: GET / (index.html, app.js, style.css)
    Server-->>Browser: 静的ファイル配信
    Browser->>Server: GET /api/status (ポーリング開始)
    Server-->>Browser: 初期ステータス返却
    Browser->>Browser: トポロジー・ダッシュボード描画完了
```

---

### 8.3 終了シーケンス
1. **ブラウザを閉じた場合**: 標準では終わらない（§5.5）。「画面を閉じたら終わる」設定のときだけ、次のように終わる。
   * ブラウザが `navigator.sendBeacon('/api/shutdown?reason=unload')` を送信。
   * サーバー側で `PendingShutdown` フラグが立ち、10 秒後に、ログファイルを安全に保存して `HttpListener` を停止、全Runspaceを解放してPowerShellプロセスが正常終了。
2. **コンソールで Enter キーを押した場合**:
   * `$keyScript` がキー入力を検知し、`$syncHash.Shutdown = $true` を設定。
   * 全スレッドを安全に停止し、CSVバッファをフラッシュして終了。
3. **ブラウザ切断（クラッシュ・電源断）**:
   * 標準では終わらない。「画面を閉じたら終わる」設定のときだけ、ハートビートが 600 秒間途絶えると、安全にログを保存してサーバーを自動停止。
4. **黒い画面を × で閉じた場合**（`modules/core/ConsoleGuard.psm1`）:
   * Windows の知らせ（`CTRL_CLOSE_EVENT` など）を C# の小さなクラス（`SetConsoleCtrlHandler`）で受け取り、保存が済むまで返事を待たせる。`$keyScript` が 200ms ごとに `Test-ConsoleClosing` を調べ、`$syncHash.ConsoleClosing` を立てて `HttpListener` を止める。
   * Windows は約 5 秒で強制的に止める。そのため、通知の送信の待ち・記録に関係のないスレッドを閉じる・古い記録の削除は飛ばし、CSV の残りとまとめ → 点検報告書の順に保存して、`Complete-ConsoleClose` で返事を返す。見本の機器での実測は約 1.3 秒。報告書が間に合わないときも、CSV の記録とまとめは残る。
   * 以前は一瞬（実測 0.3 秒）で止められ、最後の最大 10 秒ほどの記録と、まとめ・点検報告書が失われていた。画面を閉じても監視が続くようにしたことで、残った黒い画面を × で閉じて終える人が増えるため、あわせて直した。
   * Ctrl+C は扱わない（PowerShell に任せる）。
