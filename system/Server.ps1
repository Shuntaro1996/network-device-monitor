#Requires -Version 5.1

# =========================================================================
# 【初心者向けの簡単な解説】
# このファイルは、監視システムの「裏側（バックエンド）」で動くメインプログラムです。
# Windowsの機能（PowerShell）を利用して、コンピュータの裏で静かに稼働します。
# 
# 主な仕事（役割）：
# 1. 【PING監視】: 各ネットワーク機器（ルーターやカメラなど）にミリ秒単位の信号を送り、
#    応答があるか（オンラインか）、応答に何ミリ秒かかっているか（遅延時間）をチェックします。
# 2. 【SNMP監視】: 機器に直接問い合わせて、現在のCPU使用率、メモリ使用状況、
#    データ通信量（Tx:送信 / Rx:受信）などの詳細なシステムステータスを吸い上げます。
# 3. 【データ提供】: 取得したこれらの情報を整理し、ブラウザ画面が読み込めるように
#    Webサーバーとして通信ポート8081番 (-Port で変更可) で応答します。
# 4. 【設定の保存】: 登録した機器のIPアドレスやグループ設定を「devices.json」という
#    ファイルに安全に記録・保存・管理します。
#
# 【このファイルの地図】上から順に次の並びです。行番号はすぐ変わるので、名前で検索してください。
#   起動の準備    : モジュールの読み込み、$syncHash (スレッド間で共有するデータ) の用意、設定と機器一覧の読み込み
#   共通の処理    : Save-DevicesJson の入口 ($saveDevicesJsonScript)、SNMP の問い合わせ ($snmpHelpersScript)
#   別スレッド    : 止まると困る処理、時間のかかる処理は、それぞれ別のスレッド (Runspace) で動かす
#     Ping 監視 ($runspace) / 記録ファイルの書き込み ($diskWriterRunspace) / SNMP ($snmpScriptBlock)
#     MAC アドレス ($macScriptBlock) / SNMP 詳細 ($snmpDetailScriptBlock) / Syslog ($syslogScriptBlock)
#     SNMP Trap ($trapScriptBlock) / OBR ($obrScriptBlock)
#   時間のかかる API : Start-BackgroundScript で共通のスレッド群 ($asyncWorkerPool) に任せる
#   HTTP サーバー : while ($listener.IsListening) の 1 本のループで、すべての要求を順に処理する
#     接続元の検査 → 合言葉の検査 → API の検査 → /api/* の振り分け (Find-ApiRoute) → それ以外は public の配信
#   API の処理 : system\api の機能ごとのファイルにある。起動時に読み込み、Register-ApiRoute で登録する
#     (探すときは system\api の中で「"/api/config"」のように検索する)
#     Devices.ps1       : 機器の一覧・登録・編集・削除・並べ替え・一括操作、全機器の状態 (/api/devices, /api/device, /api/status など)
#     Hubs.ps1          : IP のない機器 (スイッチングハブ・PoE ハブ) の登録・編集・削除 (/api/hub, /api/hub/edit, /api/hub/delete)
#     DeviceRemote.ps1  : リモート操作とログの取得、機器の設定のバックアップ (/api/device/remote-exec, /api/config-backup/* など)
#     DeviceSnmp.ps1    : SNMP で取得する機器の詳細 (/api/device/snmp-details)
#     Settings.ps1      : 設定の読み書き・書き出し・取り込み、通知のテスト、控えからの復元 (/api/config*, /api/snapshots/* など)
#     NetworkTools.ps1  : 経路の調査・機器の探索・Web の応答確認 (/api/mtr, /api/traceroute, /api/scan, /api/web-check)
#     Iperf.ps1         : 帯域の計測と iperf3 サーバー (/api/iperf*)
#     History.ps1       : 履歴・OBR の無線履歴・期間の比較・点検報告書・Syslog・操作履歴
#     Ntp.ps1           : この PC の NTP サーバーの状態の読み取り (/api/ntp/status。設定の変更は tools\Set-NtpServer.ps1 だけ)
#     SystemControl.ps1 : 生存確認・終了・古い記録の削除・動作に必要なものの確認 (/api/heartbeat, /api/shutdown, /api/health, /api/system/*)
#
# 【変更するときの注意】
# - メインのループで時間のかかる処理をすると、画面のすべての操作が止まります。Start-BackgroundScript を使ってください。
# - 別スレッドからは、このファイルの関数やモジュールが見えません。スレッドの先頭で読み込む必要があります。
# - セキュリティ上の前提は .claude/CLAUDE.md にまとめています。振り分けの前の検査を外さないでください。
# =========================================================================

$ErrorActionPreference = "Continue"

# SNMP モジュールは、入れたときの PowerShell (5.1 か 7) によって置き場所が違う。
# どちらで入れても見つかるよう、両方の置き場所をこのプロセスの探し場所に加えてから読み込む (Prerequisites.psm1 の Add-UserModulePaths)。
# 探し場所はこのプロセスの値なので、このあと作るスレッド (SNMP の問い合わせ) からも同じように見つかる
Import-Module (Join-Path $PSScriptRoot "modules\core\Prerequisites.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
if (Get-Command Add-UserModulePaths -ErrorAction SilentlyContinue) { Add-UserModulePaths }

Import-Module SNMP -DisableNameChecking -ErrorAction SilentlyContinue
if (-not (Get-Module -Name SNMP)) {
    if (-not (Get-Module -ListAvailable -Name SNMP)) {
        Write-Host "Checking SNMP module..." -ForegroundColor Yellow
        try {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction SilentlyContinue | Out-Null
            Install-Module -Name SNMP -Scope CurrentUser -Force -ErrorAction SilentlyContinue | Out-Null
        }
        catch {
            Write-Warning "Failed to install SNMP module: $($_.Exception.Message)"
        }
    }
    Import-Module SNMP -DisableNameChecking -ErrorAction SilentlyContinue
}

# ── Import System Modules (Modular Architecture) ──────────────────────────────
# モジュールは、役割ごとに system\modules の下の 4 つのフォルダに分けている。
#   core\        土台。どの機能からも使う共通の部品 (Common.psm1 がまとめて読み込む入口)
#   monitoring\  機器を見張る (Ping・SNMP・OBR・記録の見守り・異常の通知)
#   operations\  機器を操作する・測る (リモート操作・iperf3 の帯域計測・NTP サーバー)
#   reports\     記録をまとめる (報告書・期間の比較)
# 読み込むときは「Join-Path $modulesDir "フォルダ\名前.psm1"」のように、フォルダ名まで書く。
# 変更するときの注意: モジュールを別のフォルダへ移したら、Server.ps1・api・tools・テストの読み込み先も合わせて直すこと。
#   別スレッド ($syncHash.PSScriptRoot から組み立てる場所) と、時間のかかる処理のスレッド群 ($iss) の読み込みも忘れないこと。
$modulesDir = Join-Path $PSScriptRoot "modules"
if (Test-Path $modulesDir) {
    Import-Module (Join-Path $modulesDir "core\Common.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
Import-Module (Join-Path $modulesDir "core\ConsoleGuard.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "monitoring\AlertManager.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "monitoring\AlertDelivery.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "reports\ReportGenerator.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "monitoring\SnmpService.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "monitoring\PingEngine.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "operations\IperfRunner.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "operations\RemoteExec.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $modulesDir "monitoring\ObrStatus.psm1") -Force -DisableNameChecking -ErrorAction SilentlyContinue
}

# ─────────────────────────────────────────
# API の処理の登録 (system\api\*.ps1)
# ─────────────────────────────────────────
# 【初心者向けの簡単な解説】
# 以前は 56 個の API の処理が、下の受付のループの中に if / elseif で 4,000 行ほど並んでいました。
# 今は機能ごとのファイル (機器・リモート操作・設定・iperf3・履歴 など) に分け、起動時にここで読み込みます。
# 各ファイルは Register-ApiRoute で「HTTP の種類と URL」と処理を結び付け、受付のループは Find-ApiRoute で処理を探します。
#
# 【なぜ関数ではなくスクリプトブロック ({ ... }) で登録するのか】
# 処理を受付のループと同じ場所 (スコープ) で動かすためです。こうすると、元のループの中にあったときと同じように
# $request や $syncHash などを使え、continue で次の要求へ進めます。関数にすると、変数の見え方と continue の
# 動きが変わり、4,000 行の処理を 1 つずつ書き換えて確かめ直す必要が出ます。
#
# 【変更するときの注意】
# - API を追加するときは、合う機能のファイルに Register-ApiRoute を追加してください。新しいファイルを作っても読み込まれます。
# - api のファイルの中では $PSScriptRoot が system\api になるので、system フォルダは $ServerRoot を使ってください。
# - 読み込みに失敗したら、API が欠けたまま動かないよう、起動を止めます。
#   監視のスレッドや待ち受けを始める前のここで読み込むので、失敗しても後片付けが要らず、記録も壊れません
#   (以前は受付のループの直前で読み込んでいて、失敗するとスレッドが動いたまま終了処理を通らずに止まっていた)。

# system フォルダ。api のファイルの中で使う ($PSScriptRoot はファイルごとに変わるため)
$ServerRoot = $PSScriptRoot

# 「HTTP の種類 URL」(例: "GET /api/devices") をキーにした、API の処理の一覧
$script:ApiRoutes = @{}

# API の処理を 1 つ登録する
# 入力: Method (GET / POST。どちらでもよいときは *)、Path (/api/ から始まる URL)、Handler (処理)
# 同じものを 2 回登録したときは例外にする (後から登録したほうで、先の処理が黙って消えるのを防ぐため)
function Register-ApiRoute {
    param(
        [Parameter(Mandatory = $true, Position = 0)][string]$Method,
        [Parameter(Mandatory = $true, Position = 1)][string]$Path,
        [Parameter(Mandatory = $true, Position = 2)][scriptblock]$Handler
    )
    $routeKey = "$($Method.ToUpperInvariant()) $Path"
    if ($script:ApiRoutes.ContainsKey($routeKey)) { throw "API '$routeKey' is registered twice." }
    $script:ApiRoutes[$routeKey] = $Handler
}

# 要求に合う API の処理を返す。見つからなければ $null (呼び出し側で 404 を返す)
# HTTP の種類が一致するものを先に探し、なければ種類を問わないもの (*) を探す
function Find-ApiRoute {
    param([string]$Method, [string]$Path)
    $exactKey = "$($Method.ToUpperInvariant()) $Path"
    if ($script:ApiRoutes.ContainsKey($exactKey)) { return $script:ApiRoutes[$exactKey] }
    $anyKey = "* $Path"
    if ($script:ApiRoutes.ContainsKey($anyKey)) { return $script:ApiRoutes[$anyKey] }
    return $null
}

$apiDir = Join-Path $PSScriptRoot "api"
foreach ($apiFile in @(Get-ChildItem -LiteralPath $apiDir -Filter "*.ps1" -File -ErrorAction Stop | Sort-Object Name)) {
    try {
        . $apiFile.FullName
    }
    catch {
        Write-Host "Failed to load API file $($apiFile.Name): $($_.Exception.Message)" -ForegroundColor Red
        throw
    }
}
Write-Host "Loaded $($script:ApiRoutes.Count) API routes from $apiDir" -ForegroundColor Gray

# TCPポート監視用: 接続が終わった瞬間の所要時間を測る小さな補助クラス (メモリ内でコンパイルし、exe は作らない)
# (以前は全機器の確認が終わるまで待ってから時間を読んでいたため、応答しない機器が1台あるだけで
#  TCP 監視の機器の遅延が実際の 1ms ではなく 500ms 以上と表示され、「高遅延」と誤判定されていた)
if (-not ("NdmTcpProbe" -as [type])) {
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Diagnostics;
using System.Net.Sockets;
using System.Threading.Tasks;
public static class NdmTcpProbe {
    // 接続できたらかかったミリ秒、失敗したら -1 を返す
    public static Task<long> ConnectTimed(string host, int port) {
        var sw = Stopwatch.StartNew();
        var client = new TcpClient();
        Task connectTask;
        try { connectTask = client.ConnectAsync(host, port); }
        catch { try { client.Close(); } catch { } return Task.FromResult(-1L); }
        return connectTask.ContinueWith(t => {
            sw.Stop();
            try { client.Close(); } catch { }
            return (t.IsFaulted || t.IsCanceled) ? -1L : sw.ElapsedMilliseconds;
        });
    }
}
"@ -ErrorAction Stop
    }
    catch { Write-Host "NdmTcpProbe compile failed: $($_.Exception.Message)" -ForegroundColor Red }
}

# Clean up any leftover iperf3.exe processes from previous unclean exits
try {
    Get-Process -Name "iperf3" -ErrorAction SilentlyContinue | ForEach-Object {
        try { $_.Kill(); Write-Host "Cleaned up leftover iperf3 process (PID: $($_.Id))" -ForegroundColor DarkGray } catch {}
    }
}
catch {}

$port = 8081
if ($args) {
    for ($i = 0; $i -lt $args.Count; $i++) {
        if ($args[$i] -eq "-Port" -and ($i + 1) -lt $args.Count) {
            $parsedPort = 0
            if ([int]::TryParse($args[$i + 1], [ref]$parsedPort) -and $parsedPort -gt 0) {
                $port = $parsedPort
            }
        }
    }
}
# 画面と API の利用に必要な合言葉。用意できないときは空のままにして、すべての要求を拒否する (誰でも使える状態にしないため)
$appAuthToken = ""
try { $appAuthToken = Get-AppAuthToken }
catch { Write-Host "[ERROR] Could not prepare the access token: $($_.Exception.Message)" -ForegroundColor Red }

$rootDir = Split-Path -Parent $PSScriptRoot
$publicDir = Join-Path $PSScriptRoot "public"
$publicRootFull = [System.IO.Path]::GetFullPath($publicDir).TrimEnd('\') + '\'
# 画面のファイル (index.html・app.js・style.css など) を、読み込んだ中身ごと覚えておく入れ物。
# 目的: 画面を開くたび・数秒ごとの再読み込みのたびに、同じファイルをディスクから読み直さないため。
# 入れ物の中身: キー = ファイルの完全なパス、値 = { Buffer (中身), ContentType (種類), LastWriteTimeUtc (更新日時) }
# ファイルが更新されたら、配信のときに更新日時の違いで気づいて読み直す (下の「Static files」の処理)。
# 覚えておくもの・覚えないもの (メモリを使いすぎないため):
#   - uploads フォルダ (利用者がアップロードした機器の画像) は覚えない。画像は増え続け、差し替えると古い分が残るため
#   - 1 つが $staticAssetCacheMaxBytes より大きいファイルも覚えない (毎回ディスクから読んで返す)
# 変更するときの注意: 覚えないファイルも配信はする。条件は Test-StaticAssetCacheable の 1 か所で決めること。
$staticAssetCache = [System.Collections.Concurrent.ConcurrentDictionary[string, psobject]]::new([System.StringComparer]::OrdinalIgnoreCase)
$staticAssetCacheMaxBytes = 4MB
$uploadsRootFull = [System.IO.Path]::Combine($publicRootFull, "uploads").TrimEnd('\') + '\'
$notFoundBytes = [System.Text.Encoding]::UTF8.GetBytes("404 Not Found")

# 画面のファイルを入れ物に覚えてよいかを返す。入力: 完全なパスと大きさ (バイト)  結果: $true / $false
function Test-StaticAssetCacheable {
    param([string]$FullPath, [long]$Length)
    if ($FullPath.StartsWith($uploadsRootFull, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
    return ($Length -le $staticAssetCacheMaxBytes)
}

# 起動のときに、public フォルダの直下のファイルを先に読み込んでおく (最初の画面表示を速くするため)。
# サブフォルダ (uploads・vendor など) は、最初に要求されたときに読む。失敗しても起動は止めない
if (Test-Path -LiteralPath $publicDir -PathType Container) {
    try {
        Get-ChildItem -LiteralPath $publicDir -File | Where-Object { Test-StaticAssetCacheable -FullPath $_.FullName -Length $_.Length } | ForEach-Object {
            try {
                $fPath = $_.FullName
                $ext = [System.IO.Path]::GetExtension($fPath)
                $staticAssetCache[$fPath] = [pscustomobject]@{
                    Buffer           = [System.IO.File]::ReadAllBytes($fPath)
                    ContentType      = Get-MimeType $ext
                    LastWriteTimeUtc = $_.LastWriteTimeUtc
                }
            } catch {}
        }
    } catch {}
}
# devices.txt is now inside the system folder
$devicesFileJson = Join-Path $PSScriptRoot "devices.json"
$devicesFileTxt = Join-Path $PSScriptRoot "devices.txt"

# Shared memory for background runspaces
$syncHash = [hashtable]::Synchronized(@{})
$syncHash.Status = [hashtable]::Synchronized(@{})
$syncHash.Traffic = [hashtable]::Synchronized(@{})
$syncHash.Community = [hashtable]::Synchronized(@{})
$syncHash.DeviceName = [hashtable]::Synchronized(@{})
$syncHash.IsMonitored = [hashtable]::Synchronized(@{})
$syncHash.Group = [hashtable]::Synchronized(@{})
$syncHash.Image = [hashtable]::Synchronized(@{})
$syncHash.ConnectedTo = [hashtable]::Synchronized(@{})
$syncHash.X = [hashtable]::Synchronized(@{})
$syncHash.Y = [hashtable]::Synchronized(@{})
$syncHash.Stats = [hashtable]::Synchronized(@{})
$syncHash.Mac = [hashtable]::Synchronized(@{})  # MAC addresses
$syncHash.SnmpDetail = [hashtable]::Synchronized(@{})  # link speed, neighbors, wifi band
$syncHash.RecordingState = [hashtable]::Synchronized(@{})  # 機器ごとの CSV の書き込み状況 (最後に書けた時刻・失敗の理由)。記録の見守りが読む
$syncHash.RecordingIssues = @()  # 記録の見守りが作る、画面に出す知らせの一覧
$syncHash.AlertDelivery = New-AlertDeliveryState  # 通知 (Webhook・メール) の待ち行列と、送信の状態 (AlertDelivery.psm1)
$syncHash.AlertIssues = @()      # 通知を送れていないときに、画面に出す知らせの一覧 (通知の送信のスレッドが作る)
    
# Contact & Web extensions
$syncHash.VendorContact = [hashtable]::Synchronized(@{})
$syncHash.DeviceType = [hashtable]::Synchronized(@{}) # network, web, server, etc.
$syncHash.WebUrl = [hashtable]::Synchronized(@{})
$syncHash.SslExpiryDays = [hashtable]::Synchronized(@{})
$syncHash.HttpStatus = [hashtable]::Synchronized(@{})

$syncHash.InterfaceErrors = [hashtable]::Synchronized(@{}) # Stores current error counts and deltas
# 構成図の線に「親の機器の、子がつながっているポートの通信量」を出すための表
#   PortTraffic    : 機器 → { ifIndex → @{ tx; rx } (Mbps) }。SNMP の取得ループ (5 秒ごと) が書く
#   PortNames      : 機器 → { ifIndex → ポート名 }。SNMP 詳細のループ (30 秒以上ごと) が書く
#   AutoUplinkPort : 子の機器 → 親のポート番号 (ifIndex)。親の MAC アドレス表から自動で見つけた値。SNMP 詳細のループが書く
#   UplinkPort     : 子の機器 → 親のポート番号 (ifIndex)。画面で手動で選んだ値。devices.json に保存する (空 = 自動)
$syncHash.PortTraffic = [hashtable]::Synchronized(@{})
$syncHash.PortNames = [hashtable]::Synchronized(@{})
$syncHash.AutoUplinkPort = [hashtable]::Synchronized(@{})
$syncHash.UplinkPort = [hashtable]::Synchronized(@{})
$syncHash.CheckType = [hashtable]::Synchronized(@{}) # icmp or tcp
$syncHash.Port = [hashtable]::Synchronized(@{}) # TCP port for port monitoring
$syncHash.IpConflicts = [hashtable]::Synchronized(@{}) # Stores detected IP/MAC address conflicts
$syncHash.LearnedMac = [hashtable]::Synchronized(@{}) # Tracks first observed MAC address per IP
    
# SNMPv3 security parameters
$syncHash.SnmpVersion = [hashtable]::Synchronized(@{})
$syncHash.SnmpUser = [hashtable]::Synchronized(@{})
$syncHash.SnmpAuthProto = [hashtable]::Synchronized(@{})
$syncHash.SnmpAuthPass = [hashtable]::Synchronized(@{})
$syncHash.SnmpPrivProto = [hashtable]::Synchronized(@{})
$syncHash.SnmpPrivPass = [hashtable]::Synchronized(@{})
$syncHash.ObrEnabled = [hashtable]::Synchronized(@{})    # OBR の無線接続状況を確認するか (機器ごと)
$syncHash.ObrPassword = [hashtable]::Synchronized(@{})   # OBR の管理者パスワード (暗号化した形で持つ)
$syncHash.ObrStatus = [hashtable]::Synchronized(@{})     # OBR の最新の無線接続状況
$syncHash.ObrHistoryQueue = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())   # CSV へ書き込む前の無線状態の履歴

# Remote execution settings (SSH/WinRM/Custom)
$syncHash.Remote = [hashtable]::Synchronized(@{})

# 機器ごとの表 (機器の IP をキーにした表) の名前の一覧。History だけは、この下 (履歴の準備のところ) で作っている。
# 使う場所 (どれも下の $deviceTableHelpersScript の関数を通す):
#   - 機器の削除・IP アドレスの変更 (api\Devices.ps1): 古い IP の行をこの一覧の表から消す (Remove-DeviceTableEntries)
#   - 一覧の取り込み・設定の取り込み (api\Devices.ps1 / api\Settings.ps1): 入れ替える前に全部の表を空にする (Clear-DeviceTables)
#   - 記録の見守りのループ: 登録されていない IP の行を約 15 秒ごとに消す (Remove-UnregisteredDeviceRows)。
#     監視の処理が、削除の直前に読んだ機器の一覧で書き戻した行を片付けるため
# なぜ 1 か所にまとめたか: 以前は削除や取り込みの処理ごとに消す表の一覧を持っていて食い違い、
#   SNMP の詳細や IP の重なりの記録などが、削除のあとも残っていた
#   (同じ IP に別の機器を登録すると、前の機器の値が出たり、IP の重なりと誤って知らせたりする)。
# 変更するときの注意:
#   - 機器ごとの表を新しく増やしたら、ここに名前を足すこと。tests\BulkAction.Tests.ps1 が、
#     Server.ps1 で作っている表とこの一覧を比べて、足し忘れを見つける。
#   - 機器と関係のない表 (iperf の状態など) は入れないこと。登録されていない IP の行として消されてしまう。
$syncHash.DeviceTableNames = @(
    'Status', 'Traffic', 'Stats', 'History', 'RecordingState',
    'Community', 'DeviceName', 'IsMonitored', 'Group', 'Image', 'ConnectedTo', 'X', 'Y', 'Mac',
    'VendorContact', 'DeviceType', 'WebUrl', 'CheckType', 'Port', 'SslExpiryDays', 'HttpStatus',
    'SnmpVersion', 'SnmpUser', 'SnmpAuthProto', 'SnmpAuthPass', 'SnmpPrivProto', 'SnmpPrivPass',
    'SnmpDetail', 'InterfaceErrors', 'IpConflicts', 'LearnedMac',
    'ObrEnabled', 'ObrPassword', 'ObrStatus', 'Remote',
    'UplinkPort', 'AutoUplinkPort', 'PortTraffic', 'PortNames'
)

# 機器ごとの表をまとめて扱う関数。メインの処理 (API) と、記録の見守りのループの両方で使う。
# なぜ { } で包んで変数に入れているのか: 別スレッド (Runspace) からは、ここで定義した関数が見えない。
#   同じ文字列を記録の見守りのスクリプトの先頭にも付けて、どちらでも同じ関数を使えるようにするため
#   ($snmpHelpersScript と同じやり方)。
# 変更するときの注意: 中では $syncHash だけを使うこと (メインの処理の変数や、ほかの関数は別スレッドから見えない)。
$deviceTableHelpersScript = {
    # 表のキーの一覧を、安全に写し取って返す。
    # なぜ必要か: [hashtable]::Synchronized の表でも、キーを順に見ている最中に別のスレッドが書き込むと
    #   (同じキーの上書きでも)「コレクションが変更されました」という例外になる。
    #   表の鍵 (SyncRoot) を取っている間は書き込みが待たされるので、その間に写してしまう。
    # 入力: $Table = 表 (無いときは $null でもよい)  結果: キーの配列 (表が無ければ空)
    function Get-SyncTableKeys {
        param($Table)
        if ($null -eq $Table) { return @() }
        [System.Threading.Monitor]::Enter($Table.SyncRoot)
        try { return @($Table.Keys) }
        finally { [System.Threading.Monitor]::Exit($Table.SyncRoot) }
    }

    # 機器ごとの表 ($syncHash.DeviceTableNames) から、指定した IP の行を消す。$syncHash.Devices と接続先 (connectedTo) の参照は変えない
    # 使う場所: 機器の削除と IP アドレスの変更 (api\Devices.ps1)、下の Remove-UnregisteredDeviceRows
    # 変更するときの注意: 呼び出す側で $syncHash.DevicesLock を取ってから呼ぶこと (この関数は鍵を取らない)
    function Remove-DeviceTableEntries {
        param([string[]]$Ips)
        foreach ($name in @($syncHash.DeviceTableNames)) {
            $table = $syncHash[$name]
            if ($null -eq $table) { continue }   # 古い版の設定から起動したなど、表がまだ作られていないとき
            foreach ($ip in $Ips) {
                if ($table.ContainsKey($ip)) { $table.Remove($ip) }
            }
        }
    }

    # 機器ごとの表をすべて空にする。一覧をまるごと入れ替える処理 (取り込み・設定の取り込み) が、入れ替える前に呼ぶ
    # なぜ全部の表を空にするのか: 同じ IP が入れ替えの前後で残っても、中身は別の機器かもしれない。
    #   前の機器の MAC アドレスの記録や統計が残ると、IP の重なりと誤って知らせたり、前の機器の値が出たりする。
    # 例外: 統計 (Stats) だけは空にしない。統計には「障害の通知を送ったか」(OfflineNotified) が入っていて、
    #   消すと、取り込みの前に止まっていた機器が戻っても復旧の通知が送られなくなるため。
    #   残した統計を引き継ぐかどうかは、取り込みの処理 (Server.ps1 の Import-DeviceListToSyncHash) が決める:
    #   IP と機器の名前が前と同じなら引き継ぎ、名前が違う機器や、取り込み後の一覧に無い IP の統計は消す。
    # 変更するときの注意: 呼び出す側で $syncHash.DevicesLock を取り、このあと必ず機器を登録し直すこと
    #   (履歴の器は Initialize-DeviceLog が作り直す)。残す表を増やすときは $keepTables に足すこと。
    function Clear-DeviceTables {
        $keepTables = @('Stats')
        foreach ($name in @($syncHash.DeviceTableNames)) {
            if ($keepTables -contains $name) { continue }
            $table = $syncHash[$name]
            if ($null -ne $table) { $table.Clear() }
        }
    }

    # 機器の一覧と、機器ごとの表 ($syncHash.DeviceTableNames) の今の中身を写して返す。
    # 目的: 一覧をまるごと入れ替える取り込みの途中で思わぬエラーが起きたとき、Restore-DeviceTables で元に戻すため
    #   (取り込みは先に表を空にするので、戻さないと機器が全部消えたままになる)。
    # 結果: @{ devices = 機器の IP の配列; tables = @{ 表の名前 = @{ IP = 値 } } }
    # 写すのは表の行 (IP と値の組) だけで、値の中身 (統計の入れ物など) は同じものを指す。戻すと、取り込み前と同じ入れ物に戻る。
    # 変更するときの注意: 呼び出す側で $syncHash.DevicesLock を取ってから呼ぶこと。キーは Get-SyncTableKeys で写すこと
    #   (監視の処理が同時に書き込むため)
    function Copy-DeviceTables {
        $copy = @{ devices = @($syncHash.Devices); tables = @{} }
        foreach ($name in @($syncHash.DeviceTableNames)) {
            $table = $syncHash[$name]
            if ($null -eq $table) { continue }
            $rows = @{}
            foreach ($key in @(Get-SyncTableKeys $table)) { $rows[$key] = $table[$key] }
            $copy.tables[$name] = $rows
        }
        return $copy
    }

    # Copy-DeviceTables で写した中身に、機器の一覧と機器ごとの表を戻す。入力: Copy-DeviceTables の結果
    # 取り込みの途中で増えた行 (新しい機器の行など) は消え、写したときの行だけになる
    # 変更するときの注意: 呼び出す側で $syncHash.DevicesLock を取ってから呼ぶこと
    function Restore-DeviceTables {
        param($Copy)
        foreach ($name in @($Copy.tables.Keys)) {
            $table = $syncHash[$name]
            if ($null -eq $table) { continue }
            $table.Clear()
            $rows = $Copy.tables[$name]
            foreach ($key in @($rows.Keys)) { $table[$key] = $rows[$key] }
        }
        $syncHash.Devices = @($Copy.devices)
    }

    # 登録されていない IP の行を、機器ごとの表からすべて消す。結果: 消した IP の数
    # 目的: 削除の処理が表を片付けたあとでも、監視の処理 (Ping・SNMP・MAC アドレスの確認) が、
    #   削除の直前に読んだ機器の一覧のまま 1 回分の結果を書き戻すことがある。その行を後から片付ける。
    # なぜ監視の処理の側で鍵を取らないのか: 監視の 1 回分は数秒かかるので、その間ずっと機器の操作を待たせないため。
    #   代わりに、ここで鍵を取ってから「今の機器の一覧」と比べるので、登録の途中の機器の行を消すことはない。
    # なぜ大文字と小文字を区別しないのか: 機器ごとの表 (ハッシュテーブル) はキーの大文字と小文字を区別しない。
    #   ここだけ区別すると、IPv6 のように英字を含むアドレスで、登録されている機器の行を誤って消してしまう。
    # 変更するときの注意:
    #   - 呼ぶ間隔を短くしすぎないこと (鍵を取るので、画面からの機器の操作が少し待たされる)。
    #   - 表のキーは必ず Get-SyncTableKeys で写すこと (ほかのスレッドが同時に書き込むため)。
    function Remove-UnregisteredDeviceRows {
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            $registered = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($d in @($syncHash.Devices)) { if ($d) { $null = $registered.Add([string]$d) } }
            $stale = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($name in @($syncHash.DeviceTableNames)) {
                foreach ($key in @(Get-SyncTableKeys $syncHash[$name])) {
                    if (-not $registered.Contains([string]$key)) { $null = $stale.Add([string]$key) }
                }
            }
            if ($stale.Count -gt 0) { Remove-DeviceTableEntries -Ips @($stale) }
            return $stale.Count
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
    }
}
# メインの処理 (API) でも使えるよう、ここで読み込む
. ([scriptblock]::Create($deviceTableHelpersScript.ToString()))

# Syslog memory buffer (max 500 lines)
$syncHash.SyslogQueue = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())

# Config files paths
$configFileJson = Join-Path $PSScriptRoot "config.json"
$syncHash.StartTime = [DateTime]::UtcNow # サーバー起動日時 (ヘルスチェック用)
$syncHash.LastPingLoopUtc = $null              # 最終Pingループ時刻 (外形監視用, 初回ループ完了時に設定)

$syncHash.PollInterval = 1000  # Default frontend/backend polling interval (ms)
$syncHash.PingDataSize = 1     # Default ping data size (bytes)
$syncHash.LoggingEnabled = $true # Default logging configuration
$syncHash.HighFreqTargetIps = ""   # When PollInterval<=100ms, up to 2 IPs (comma-separated) are polled at high frequency
$syncHash.OutageThresh1Ms = 600  # Threshold 1 for outage count (ms)
$syncHash.OutageThresh2Ms = 5000 # Threshold 2 for outage count (ms)
$syncHash.LatencyThreshMs = 100  # Threshold for latency alert (ms)
$syncHash.LatencyWarningMs = 80   # 2段階アラート用: Warning遅延閾値 (ms)
$syncHash.ConsecutiveFailThresh = 2 # 2段階アラート用: 障害判定に必要な連続失敗回数
$syncHash.LossWarningThreshPercent = 5.0 # 回線品質劣化アラート: パケット損失率警告閾値 (%)
$syncHash.JitterWarningThreshMs = 20.0   # 回線品質劣化アラート: ジッター警告閾値 (ms)
$syncHash.LogRetentionDays = 30   # Auto-purge old reports older than N days (0=disabled)
$syncHash.BackupDir = Join-Path $PSScriptRoot "backups" # 設定・機器定義の自動スナップショット退避先
$syncHash.WebhookUrl = ""   # Webhook URL for external notifications (Slack/Teams/Discord)
$syncHash.WebhookEnabled = $false
$syncHash.WebhookOfflineOnly = $true
$syncHash.SoundEnabled = $true
$syncHash.SoundVolume = 0.5

# Email (SMTP) settings
$syncHash.EmailEnabled = $false
$syncHash.SmtpHost = ""
$syncHash.SmtpPort = 587
$syncHash.SmtpSsl = $true
$syncHash.SmtpUser = ""
$syncHash.SmtpPass = ""
$syncHash.SmtpFrom = ""
$syncHash.SmtpTo = ""

# Syslog settings
$syncHash.SyslogEnabled = $true
$syncHash.LogRejectedCount = 0     # 未登録の機器から届いて無視した Syslog / Trap の数 (画面の受信状態に表示する)
$syncHash.LogRejectedLastIp = ""   # 最後に無視した送信元 (登録し忘れに気づけるように表示する)
$syncHash.SyslogPort = 514
$syncHash.TrapPort = 162   # SNMP Trap の受信ポート (使えないときは 1162 で代わりに受信)
$syncHash.SslWarnDays = 30
$syncHash.UiMode = "detail"
$syncHash.BwThreshMbps = 10.0
$syncHash.EnableParentSuppression = $true
# 構成図のグループの枠を、利用者が手で決めた大きさ。@{ name; x; y; w; h } の配列 (グループ名ごとに 1 つ)。
# 空なら、すべての枠が「中の機器がちょうど収まる大きさ」に自動で決まる。中身の確かめ方は ConvertTo-GroupFrameList を参照
# なぜグループ名をキーにした表ではなく配列か: PowerShell の表 (@{}) は大文字と小文字を区別しないため、
#   "Office" と "office" の枠が 1 つにまとまってしまう。配列なら、名前の大文字と小文字をそのまま保てる
$syncHash.GroupFrames = @()
# 構成図に載せる「IP アドレスのない機器」(スイッチングハブ・PoE ハブ) の一覧。
#   形: @{ id; name; kind; group; connectedTo; memo; x; y } の配列。中身の確かめ方は ConvertTo-HubList を参照
#   id は "hub_" + 16 けたの英数字 (形の確かめは PingEngine.psm1 の Test-HubId)。機器の親 (connectedTo) には IP の代わりにこの id を書く
# なぜ機器の一覧 ($syncHash.Devices と機器ごとの表) と分けるのか:
#   機器の一覧は、Ping・SNMP・記録・レポートなど、ほぼすべての処理が「IP アドレス」で機器を見分けている。
#   IP のないハブを混ぜると、それらの処理をすべて「IP でない値」に備えて直す必要があり、見張りの処理を壊すおそれがある。
#   別の一覧にすれば見張りの処理はそのままで、構成図と親子のつながり (親の障害による通知の抑止) だけがハブを知ればよい。
# 保存先: config.json の hubs (New-ConfigSaveObject)。設定のバックアップと控えには一緒に入り、CSV の取り込みでは消えない。
# 変更するときの注意: 書き換えるときは一覧を丸ごと作り直して入れ替えること (Set-HubList)。
#   別スレッド (Ping のループ) が読んでいる最中に、項目を直接書き換えないため。
$syncHash.Hubs = @()

# 暗号化パスワードを復号する。別の Windows ユーザー (SYSTEM など) で起動して復号できないときは、暗号化された形のまま残す
# (空にすると、次の保存でパスワードが消えてしまい、正しいユーザーで起動し直しても戻せなくなるため)
function Unprotect-SecretOrKeep([string]$cipherText) {
    $plain = Unprotect-SecretString $cipherText
    if ($cipherText.StartsWith("enc:") -and [string]::IsNullOrEmpty($plain)) {
        Write-Host "[WARNING] 保存済みのパスワードを復号できません。パスワードを保存した Windows ユーザーで起動してください (現在: $([Environment]::UserName))" -ForegroundColor Red
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Could not decrypt a saved password as user '$([Environment]::UserName)'. Start the monitor as the Windows user who saved it. The encrypted value is kept unchanged.`r`n", [System.Text.Encoding]::UTF8) } catch {}
        return $cipherText
    }
    return $plain
}

# ファイルから読んだパスワードを暗号化する。暗号化できないときは、読んだ値のまま残して起動を続ける
# (ここで例外にすると、残りの機器を読み込めないまま起動し、次の保存で機器が消えてしまうため)
# 平文のまま残っても、保存するときの Save-DevicesJson がもう一度暗号化を試し、失敗すれば保存しないので、
# この関数が原因で平文が新しくファイルへ書かれることはない
function Protect-SecretOrKeep([string]$value) {
    try { return Protect-SecretString $value }
    catch {
        Write-Host "[WARNING] $($_.Exception.Message)" -ForegroundColor Red
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Could not encrypt a password read from devices.json: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        return $value
    }
}

# ─────────────────────────────────────────
# 構成図のグループの枠の大きさ (画面や config.json から来た値) を確かめて、保存してよい形の一覧にする
# 目的: 壊れた値や極端な値で、構成図が描けなくなったり、config.json が大きくなりすぎたりするのを防ぐ。
# 入力: 次のどちらかの形 (JSON から読んだもの、またはハッシュテーブル)
#       - 今の形 (配列): [{ name: "グループ名", x, y, w, h }, ...]   画面はこの形で送り、config.json にもこの形で書く
#       - 前の形 (グループ名をキーにしたもの): { "グループ名": { x, y, w, h }, ... }   前の版で保存した config.json を読むため
#       x, y は枠の左上の位置、w, h は幅と高さ。どれも構成図の座標 (画面の拡大縮小に関係しない値)
# 結果: 正しい項目だけを入れた @{ name; x; y; w; h } の配列。正しくない項目は黙って捨てる (1 つの誤りで全部を失わないため)
#       同じ名前 (大文字と小文字まで同じ) が 2 つあるときは、最初の 1 つを使う
# なぜ配列か: グループ名をキーにした JSON では、大文字と小文字だけが違う名前 ("Office" と "office") を
#   PowerShell 5.1 の ConvertFrom-Json が「同じ名前が 2 つある」として読めず、要求も config.json も読めなくなる。
#   また PowerShell の表 (@{}) は大文字と小文字を区別しないので、2 つの枠が 1 つにまとまってしまう。
# なぜこの範囲か: 構成図の機器の位置は、ふつう数千の範囲に収まる。100 万を超える値は操作の誤りか壊れた値とみなす。
#   グループ名は画面で入力できる長さより十分長い 100 文字まで、グループの数は 500 個までとする。
# 【変更するときの注意】
# - 画面 (app.js の groupFramesToList / groupFramesFromServer) の形と合わせること。項目名を変えるときは両方を直す。
# - 結果は「return ,配列」(先頭にカンマ) で返している。カンマを外すと、PowerShell が配列をばらして返し、
#   1 つだけのときは配列でなくなり、空のときは $null になる (config.json に配列として書けなくなる)。
# ─────────────────────────────────────────
function ConvertTo-GroupFrameList($rawFrames) {
    $result = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $rawFrames) { return , $result.ToArray() }
    # 名前と値の組に直す。今の形 (配列) は各項目の name、前の形は表のキーやオブジェクトの項目名が名前になる
    $entries = if ($rawFrames -is [System.Collections.IDictionary]) {
        @($rawFrames.Keys | ForEach-Object { @{ Name = [string]$_; Value = $rawFrames[$_] } })
    }
    elseif ($rawFrames -is [System.Collections.IEnumerable] -and $rawFrames -isnot [string]) {
        @($rawFrames | ForEach-Object { if ($null -ne $_) { @{ Name = [string]$_.name; Value = $_ } } })
    }
    else {
        @($rawFrames.PSObject.Properties | ForEach-Object { @{ Name = [string]$_.Name; Value = $_.Value } })
    }
    # 名前が同じかどうかは、大文字と小文字を区別して比べる (Ordinal)。"Office" と "office" は別のグループ
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($entry in $entries) {
        if ($result.Count -ge 500) { break }
        $name = $entry.Name
        $frame = $entry.Value
        if ([string]::IsNullOrEmpty($name) -or $name.Length -gt 100 -or $null -eq $frame) { continue }
        if ($seen.Contains($name)) { continue }
        try {
            $x = [double]$frame.x; $y = [double]$frame.y; $w = [double]$frame.w; $h = [double]$frame.h
        }
        catch { continue }
        # 数でない値 (NaN・無限大) や、範囲外の値は使わない。幅と高さは 0 より大きいこと
        $ok = $true
        foreach ($v in @($x, $y, $w, $h)) {
            if ([double]::IsNaN($v) -or [double]::IsInfinity($v) -or [math]::Abs($v) -gt 1000000) { $ok = $false }
        }
        if (-not $ok -or $w -le 0 -or $h -le 0) { continue }
        [void]$seen.Add($name)
        # 小数点以下は 1 けたで十分 (見た目に差が出ない)。config.json を読みやすく保つため丸める
        $result.Add(@{ name = $name; x = [math]::Round($x, 1); y = [math]::Round($y, 1); w = [math]::Round($w, 1); h = [math]::Round($h, 1) })
    }
    return , $result.ToArray()
}

# ─────────────────────────────────────────
# グループ名に使えない名前かどうかを確かめる
# 入力: グループ名  結果: 使えない名前なら画面に出す理由の文、使える名前なら $null
# なぜ使えない名前があるのか: 画面 (app.js) は、グループ名を JavaScript の「名前と値の表 (オブジェクト)」の名前として使う。
#   "constructor" や "toString" などは、その表がもともと持っている名前と同じなので、グループの一覧を作るところで
#   取り違えが起き、構成図が描けなくなる (エラーで枠が出ない)。登録の入口で断って、その名前が入らないようにする。
# 大文字と小文字は区別する (-ccontains)。JavaScript の名前は区別されるので、"Constructor" は問題なく使える。
# なぜここ (設定の読み込みより前) にあるのか: 起動時に config.json を読むとき、IP のない機器 (ハブ) のグループ名も
#   この関数で確かめる (ConvertTo-HubList)。PowerShell は実行がたどり着いた所で関数を作るので、読み込みより前に置く必要がある。
# 変更するときの注意:
#   - 一覧は app.js の RESERVED_GROUP_NAMES と同じにすること (tests\BulkAction.Tests.ps1 が両方を比べる)。
#   - 使う場所: 機器の登録・編集・一括登録・一括のグループ変更・並べ替え、取り込みの確認 (Get-DeviceRecordProblem)、
#     IP のない機器 (ハブ) の読み込みと登録・編集 (ConvertTo-HubList / Get-HubRecordProblem)
# ─────────────────────────────────────────
function Get-GroupNameProblem([string]$name) {
    $reserved = @('__proto__', 'constructor', 'hasOwnProperty', 'isPrototypeOf', 'propertyIsEnumerable',
        'toLocaleString', 'toString', 'valueOf', '__defineGetter__', '__defineSetter__', '__lookupGetter__', '__lookupSetter__')
    $trimmed = if ($null -eq $name) { "" } else { $name.Trim() }
    if ($reserved -ccontains $trimmed) {
        return "グループ名「$trimmed」は使えません (画面の内部で使う名前と同じため、構成図が描けなくなります)。別の名前にしてください。"
    }
    return $null
}

# ═════════════════════════════════════════
# IP アドレスのない機器 (スイッチングハブ・PoE ハブ) の一覧を扱う関数
# ═════════════════════════════════════════
# 【初心者向けの簡単な解説】
# 構成図に「通り道の機器」として載せる、IP アドレスを持たないハブの登録・確かめ・保存をまとめています。
# ハブは Ping で見張らず、構成図に表示するのと、機器の親 (上流) として使うだけです。
# 一覧は $syncHash.Hubs (上の説明を参照) にあり、config.json の hubs に保存します。
# 使う場所: 起動時と設定の復元 (Import-ConfigToSyncHash)、ハブの API (api\Hubs.ps1)、
#   機器の削除と IP の変更 (api\Devices.ps1。親として書かれた値を直す)、構成図の位置の保存 (api\Devices.ps1)
# 項目:
#   id          見分ける名前 ("hub_" + 16 けたの英数字。PingEngine.psm1 の Test-HubId)
#   name        表示名 (1〜100 文字)
#   kind        種類。"switch" (スイッチングハブ)・"poe" (PoE ハブ)・"poeplus" (PoE+ ハブ)。Test-HubKind で確かめる
#   ports       ポート数 (1〜256)。$null なら数を決めていない (つなげる数に上限なし)
#   group       構成図のグループ (機器と同じ決まり。使えない名前は Get-GroupNameProblem)
#   connectedTo 親 (上流) の機器。IP アドレスかハブの id を「,」区切りで 2 つまで (機器の connectedTo と同じ形)
#   memo        メモ (500 文字まで。置き場所や型番など)
#   x, y        構成図の位置 (まだ置いていなければ $null)
# 【ポートの数え方】ケーブル 1 本がポートを 1 つ使うとみなし、「上の機器への線 (このハブの親の数)」と
#   「下の機器やハブからの線 (このハブを親にしているものの数)」を足す (Get-HubPortsUsed)。一時停止中の機器も、
#   ケーブルはつながっているので数える。ポート数を決めたハブには、この数を超えて線をつなげない
#   (ハブの登録・編集、機器の登録・編集、構成図のリンク追加。CSV やバックアップの取り込みは止めずに受け入れ、画面で知らせる)。
# 【変更するときの注意】項目を増やすときは、ConvertTo-HubList・New-HubRecord・Get-HubRecordProblem と、
#   画面 (app.js の hubToTopologyItem・ハブの登録フォーム) を合わせて直すこと。
#   種類を増やすときは Test-HubKind と、画面の HUB_KIND_LABELS・index.html の選択肢を合わせて直すこと。

# ハブの種類の名前が正しいかを返す。大文字と小文字は区別する (画面が送るのは小文字だけ)
function Test-HubKind([string]$kind) {
    return (@('switch', 'poe', 'poeplus') -ccontains $kind)
}

# ポート数の値を確かめる。1〜256 の整数なら [int] で、空や正しくない値なら $null (「数を決めていない」扱い) を返す
# なぜ 256 までか: ふつうのハブは 4〜48 ポート。桁の打ち間違い (8 → 800 など) を受け付けないため
# 小数 (8.5 など) や文字は正しくない値とする
function ConvertTo-HubPortCount($value) {
    if ($null -eq $value) { return $null }
    $text = ([string]$value).Trim()
    if ($text -eq '') { return $null }
    $n = 0
    if (-not [int]::TryParse($text, [System.Globalization.NumberStyles]::None, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$n)) { return $null }
    if ($n -lt 1 -or $n -gt 256) { return $null }
    return $n
}

# 親の一覧の文字 ("10.0.0.1, hub_...") を、空の値と重なりを除いた配列にする。順番はそのまま。
# 結果は「return ,配列」で返す (呼ぶ側で @() に包まないこと。包むと配列の中に配列が入る)
function Split-HubParentList([string]$text) {
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($p in ([string]$text).Split(',')) {
        $t = $p.Trim()
        if ($t -and -not $list.Contains($t)) { $list.Add($t) }
    }
    return , $list.ToArray()
}

# 構成図の位置の値を確かめる。数で、極端でなければ小数 1 けたに丸めて返す。そうでなければ $null (「まだ置いていない」扱い)
# なぜ必要か: 壊れた値 (文字や無限大) が入ると、構成図の描画がその機器で止まるため。範囲は ConvertTo-GroupFrameList と同じ。
function ConvertTo-HubCoordinate($value) {
    if ($null -eq $value) { return $null }
    $d = 0.0
    if (-not [double]::TryParse([string]$value, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $null }
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d) -or [math]::Abs($d) -gt 1000000) { return $null }
    return [math]::Round($d, 1)
}

# ─────────────────────────────────────────
# ハブの一覧 (config.json やバックアップから読んだもの) を確かめて、保存してよい形にする
# 目的: 手で書き換えた config.json や古いバックアップの壊れた値で、構成図が描けなくなったり起動が止まったりするのを防ぐ。
# 入力: JSON から読んだ配列 (1 件だけのオブジェクトでもよい)
# 結果: 正しい項目だけを @{ ... } にした配列。正しくない項目は黙って捨てる (1 件の誤りで全部を失わないため)
#   - id の形が違うもの・名前が空のもの・同じ id の 2 件目は捨てる。201 件目からは捨てる (構成図が重くなりすぎないため)
#   - 名前の改行などの目に見えない文字は空白にする。名前は 100 文字、メモは 500 文字で切る。種類が分からなければ "switch" にする
#   - ポート数が 1〜256 の整数でなければ「数を決めていない ($null)」にする。つながっている数より少なくても直さない
#     (どの線を外すかは利用者にしか決められないため。画面が「ポート数を超えています」と知らせる)
#   - 使えないグループ名や長すぎるグループ名は「グループなし」にする
#   - 親は IP アドレスかハブの id の形のものだけを、2 つまで残す。自分自身は外す。
#     登録されているかどうかは確かめない (起動時は機器の一覧より先に設定を読むため)。
#     画面と見張りの処理は、見つからない親を無視する
# 【変更するときの注意】結果は「return ,配列」で返す (ConvertTo-GroupFrameList と同じ理由)
# ─────────────────────────────────────────
function ConvertTo-HubList($rawHubs) {
    $ipv4Regex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
    $result = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $rawHubs) { return , $result.ToArray() }
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($h in @($rawHubs)) {
        if ($result.Count -ge 200) { break }
        if ($null -eq $h) { continue }
        $id = ([string]$h.id).Trim()
        if (-not (Test-HubId $id) -or $seen.Contains($id)) { continue }
        # 改行などの目に見えない文字は空白に置き換える (登録の API は断るが、手で書き換えたファイルには入りうるため)
        $name = (([string]$h.name) -replace '[\x00-\x1f\x7f]', ' ').Trim()
        if ($name.Length -eq 0) { continue }
        if ($name.Length -gt 100) { $name = $name.Substring(0, 100) }
        $kind = [string]$h.kind
        if (-not (Test-HubKind $kind)) { $kind = 'switch' }
        $group = ([string]$h.group).Trim()
        if ($group.Length -gt 100 -or (Get-GroupNameProblem $group)) { $group = '' }
        $memo = [string]$h.memo
        if ($memo.Length -gt 500) { $memo = $memo.Substring(0, 500) }
        $parents = [System.Collections.Generic.List[string]]::new()
        foreach ($p in (Split-HubParentList ([string]$h.connectedTo))) {
            if ($parents.Count -ge 2) { break }
            if ($p -ne $id -and ($p -match $ipv4Regex -or (Test-HubId $p))) { $parents.Add($p) }
        }
        [void]$seen.Add($id)
        $result.Add(@{
                id          = $id
                name        = $name
                kind        = $kind
                ports       = ConvertTo-HubPortCount $h.ports
                group       = $group
                connectedTo = ($parents -join ',')
                memo        = $memo
                x           = ConvertTo-HubCoordinate $h.x
                y           = ConvertTo-HubCoordinate $h.y
            })
    }
    return , $result.ToArray()
}

# ─────────────────────────────────────────
# 親をたどって自分に戻ってくるか (親子のつながりが輪になるか) を調べる
# 入力: SelfId = 自分 (ハブの id)、ParentIds = これから設定する親の一覧
# 結果: 輪になるなら $true
# たどり方: ハブなら $syncHash.Hubs の connectedTo、機器なら $syncHash.ConnectedTo を、その親としてたどる。
#   一度たどったものは覚えておき、二度たどらない (すでに輪になっている古いつながりがあっても止まらないように)。
# なぜ断るのか: 輪になると「どれがいちばん上か」が決まらず、止まった場所の推定や階層ツリー整列の結果がおかしくなるため。
# ─────────────────────────────────────────
function Test-TopologyParentLoop {
    param([string]$SelfId, [string[]]$ParentIds)
    $hubMap = @{}
    foreach ($h in @($syncHash.Hubs)) { if ($null -ne $h) { $hubMap[[string]$h.id] = $h } }
    $visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $queue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($p in @($ParentIds)) { if ($p) { $queue.Enqueue([string]$p) } }
    while ($queue.Count -gt 0) {
        $id = $queue.Dequeue()
        if ($id -ceq $SelfId) { return $true }
        if (-not $visited.Add($id)) { continue }
        $parentText = if ($hubMap.ContainsKey($id)) { [string]$hubMap[$id].connectedTo }
        elseif ($syncHash.ConnectedTo.ContainsKey($id)) { [string]$syncHash.ConnectedTo[$id] }
        else { '' }
        foreach ($p in (Split-HubParentList $parentText)) { $queue.Enqueue($p) }
    }
    return $false
}

# ─────────────────────────────────────────
# ハブのポートを、いくつ使っているかを数える
# 入力: HubId = ハブの id、ExcludeId = 数えない機器かハブ (いまつなぎ直そうとしているもの。無ければ "")、
#       ParentCount = このハブの親 (上の機器への線) の数。省略すると今の登録の数を使う (編集で親を変えるときは新しい数を渡す)
# 結果: 使っているポートの数 = 上の機器への線の数 + このハブを親にしている機器とハブの数
# なぜ ExcludeId があるのか: 機器の編集では、その機器が前からこのハブにつながっていることがある。
#   そのまま数えると、つなぎ直さないだけの編集でも「1 本増える」と数えてしまい、満杯のハブの下の機器を編集できなくなる
# ─────────────────────────────────────────
function Get-HubPortsUsed {
    param([string]$HubId, [string]$ExcludeId = '', $ParentCount = $null)
    $count = 0
    foreach ($ip in @($syncHash.Devices)) {
        if ($ExcludeId -and $ip -ceq $ExcludeId) { continue }
        if ((Split-HubParentList ([string]$syncHash.ConnectedTo[$ip])) -ccontains $HubId) { $count++ }
    }
    $self = $null
    foreach ($h in @($syncHash.Hubs)) {
        if ($null -eq $h) { continue }
        if ([string]$h.id -ceq $HubId) { $self = $h }
        if ($ExcludeId -and [string]$h.id -ceq $ExcludeId) { continue }
        if ((Split-HubParentList ([string]$h.connectedTo)) -ccontains $HubId) { $count++ }
    }
    if ($null -ne $ParentCount) { $count += [int]$ParentCount }
    elseif ($null -ne $self) { $count += (Split-HubParentList ([string]$self.connectedTo)).Count }
    return $count
}

# ─────────────────────────────────────────
# 機器かハブ (ChildId) の親を NewParentIds にしたとき、親のハブのポートに空きがあるかを確かめる
# 入力: ChildId = つなぐ機器の IP かハブの id (新しく登録するときは "")、NewParentIds = 新しい親の一覧
# 結果: 空きの無いハブがあれば画面に出す理由の文、無ければ $null
# ポート数を決めていないハブ (ports が $null) と、ハブでない親 (IP のある機器) は確かめない
# 使う場所: 機器の登録・編集 (api\Devices.ps1)、ハブの登録・編集 (Get-HubRecordProblem)
#   構成図のリンク追加も、この 2 つの API を通るので、ここで止まる
# ─────────────────────────────────────────
function Get-HubPortProblem {
    param([string]$ChildId, [string[]]$NewParentIds)
    foreach ($p in @($NewParentIds)) {
        if (-not (Test-HubId $p)) { continue }
        $hub = @($syncHash.Hubs | Where-Object { $null -ne $_ -and [string]$_.id -ceq $p })[0]
        if ($null -eq $hub -or $null -eq $hub.ports) { continue }
        $used = Get-HubPortsUsed -HubId $p -ExcludeId $ChildId
        if ($used + 1 -gt [int]$hub.ports) {
            return "「$($hub.name)」のポートに空きがありません ($($hub.ports) ポートのうち $used ポートを使っています)。ほかの線を外すか、ハブのポート数を見直してください"
        }
    }
    return $null
}

# ─────────────────────────────────────────
# 画面から届いたハブ 1 台分 (登録・編集) に、登録できない値が入っていないかを確かめる
# 入力: Payload = { name, kind, ports, group, connectedTo, memo }、SelfId = 編集のときは自分の id (新しく登録するときは "")
# 結果: 問題があれば画面に出す理由の文、無ければ $null
# ConvertTo-HubList (読み込み) と違って、値を黙って直さずに理由を返す。利用者が入力を直せるようにするため。
# 親は、登録済みの機器の IP か、登録済みのハブの id でなければ断る (消された機器を親にしないため)。
# ポート数: 空なら「決めていない」。決めるときは、このハブにつながっている数 (上と下の線の合計) 以上にすること。
#   親にしたハブのポートに空きがなければ断る (Get-HubPortProblem)。
# ─────────────────────────────────────────
function Get-HubRecordProblem {
    param($Payload, [string]$SelfId = '')
    if ($null -eq $Payload) { return "送られた内容が読めません" }
    $name = ([string]$Payload.name).Trim()
    if (-not $name) { return "名前を入れてください" }
    if ($name.Length -gt 100) { return "名前は 100 文字までにしてください" }
    # 改行などの目に見えない文字は断る (操作履歴 audit.log の 1 行が途中で切れて、読み取れなくなるため)
    if ($name -match '[\x00-\x1f\x7f]') { return "名前に改行などの文字は使えません" }
    if (-not (Test-HubKind ([string]$Payload.kind))) { return "種類は「スイッチングハブ」「PoE ハブ」「PoE+ ハブ」から選んでください" }
    # ポート数は、空 (決めない) か 1〜256 の整数。送られた値が数として読めないときは、黙って「決めない」にせず断る
    $portsGiven = ($null -ne $Payload.ports -and ([string]$Payload.ports).Trim() -ne '')
    $ports = ConvertTo-HubPortCount $Payload.ports
    if ($portsGiven -and $null -eq $ports) { return "ポート数は 1〜256 の数で入れてください (決めないときは空にします)" }
    $group = ([string]$Payload.group).Trim()
    if ($group.Length -gt 100) { return "グループ名は 100 文字までにしてください" }
    $groupProblem = Get-GroupNameProblem $group
    if ($groupProblem) { return $groupProblem }
    if (([string]$Payload.memo).Length -gt 500) { return "メモは 500 文字までにしてください" }

    $parents = Split-HubParentList ([string]$Payload.connectedTo)
    if ($parents.Count -gt 2) { return "親の機器は 2 つまでにしてください" }
    $hubIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    foreach ($h in @($syncHash.Hubs)) { if ($null -ne $h) { [void]$hubIds.Add([string]$h.id) } }
    foreach ($p in $parents) {
        if ($SelfId -and $p -ceq $SelfId) { return "自分自身を親にはできません" }
        if (-not (@($syncHash.Devices) -contains $p) -and -not $hubIds.Contains($p)) {
            $shown = if ($p.Length -gt 40) { $p.Substring(0, 40) + "…" } else { $p }
            return "親の機器「$shown」が見つかりません (消された可能性があります)。画面を開き直してから選び直してください"
        }
    }
    if ($SelfId -and (Test-TopologyParentLoop -SelfId $SelfId -ParentIds $parents)) {
        return "親子のつながりが輪になるため、この親は選べません (この機器の下にある機器を親にしようとしています)"
    }
    # このハブ自身のポート: 上の機器への線 (新しい親の数) と、下につながっている数の合計が、ポート数を超えないこと
    # (新しく登録するハブには、まだ下につながっているものは無い)
    if ($null -ne $ports) {
        $used = if ($SelfId) { Get-HubPortsUsed -HubId $SelfId -ParentCount $parents.Count } else { $parents.Count }
        if ($used -gt $ports) {
            return "ポート数 ($ports) が、このハブにつながっている線の数 ($used) より少なくなっています。先に構成図で線を外すか、ポート数を増やしてください"
        }
    }
    # 親にしたハブのポートに空きがあること
    $parentPortProblem = Get-HubPortProblem -ChildId $SelfId -NewParentIds $parents
    if ($parentPortProblem) { return $parentPortProblem }
    return $null
}

# 画面から届いた内容で、保存する形のハブ 1 台分を作る。値の確かめは先に Get-HubRecordProblem で済ませておくこと
# 入力: Payload、Id (新しく登録するときは New-HubId で作った値)、X / Y (編集のときは今の位置を引き継ぐ)
function New-HubRecord {
    param($Payload, [string]$Id, $X = $null, $Y = $null)
    return @{
        id          = $Id
        name        = ([string]$Payload.name).Trim()
        kind        = [string]$Payload.kind
        ports       = ConvertTo-HubPortCount $Payload.ports   # 空なら $null (ポート数を決めていない)
        group       = ([string]$Payload.group).Trim()
        connectedTo = ((Split-HubParentList ([string]$Payload.connectedTo)) -join ',')
        memo        = [string]$Payload.memo
        x           = ConvertTo-HubCoordinate $X
        y           = ConvertTo-HubCoordinate $Y
    }
}

# 新しいハブの id を作る。"hub_" + 16 けたの英数字 (Guid の一部)。今の一覧と重ならないものを返す
function New-HubId {
    $existing = @($syncHash.Hubs | ForEach-Object { [string]$_.id })
    do { $id = "hub_" + [Guid]::NewGuid().ToString('N').Substring(0, 16) } while ($existing -contains $id)
    return $id
}

# ─────────────────────────────────────────
# ハブの一覧を入れ替えて、config.json に保存する
# 入力: Hubs = 新しい一覧 (配列)  結果: 保存できたら $true、できなければ $false
#   保存できなくても、動作中の一覧は新しいままにする (画面の表示と合わせるため)。再起動すると元に戻るので、呼ぶ側で利用者に知らせること
# なぜ一覧を丸ごと入れ替えるのか: Ping のループ (別スレッド) が同じ一覧を読んでいるため。
#   項目を直接書き換えると、読んでいる途中の値が半分だけ変わることがある。入れ替えなら、読む側は古いか新しいかのどちらかを見る
# ─────────────────────────────────────────
function Set-HubList {
    param($Hubs)
    $syncHash.Hubs = @($Hubs | Where-Object { $null -ne $_ })
    try {
        Save-ConfigJsonSafely (New-ConfigSaveObject)
        return $true
    }
    catch {
        Write-Host "Failed to save hubs to config.json: $_" -ForegroundColor Red
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Failed to save hubs to config.json: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        return $false
    }
}

# ─────────────────────────────────────────
# ハブの親 (connectedTo) に書かれた値を、まとめて消す・付け替える
# 使う場所: 機器の削除 (消した機器を親にしていたハブから外す)、機器の IP の変更 (新しい IP に付け替える)、
#   ハブの削除 (消したハブを親にしていたハブから外す)
# 入力: Map = 古い値 → 新しい値 の表。新しい値が "" なら消す
# 結果: どれかのハブを直したら、一覧を入れ替えて保存し $true を返す。直すものが無ければ何もせず $false
# 機器の親 ($syncHash.ConnectedTo) は直さない。機器の側は、それぞれの処理 (api\Devices.ps1 / api\Hubs.ps1) が直す
# ─────────────────────────────────────────
function Update-HubParentReferences {
    param([hashtable]$Map)
    $changed = $false
    $newList = foreach ($h in @($syncHash.Hubs)) {
        if ($null -eq $h) { continue }
        $parents = Split-HubParentList ([string]$h.connectedTo)
        $updated = [System.Collections.Generic.List[string]]::new()
        foreach ($p in $parents) {
            $v = if ($Map.ContainsKey($p)) { [string]$Map[$p] } else { $p }
            if ($v -and $v -ne $h.id -and -not $updated.Contains($v)) { $updated.Add($v) }
        }
        $newText = $updated -join ','
        if ($newText -ne [string]$h.connectedTo) {
            $changed = $true
            $copy = @{}
            foreach ($k in $h.Keys) { $copy[$k] = $h[$k] }
            $copy.connectedTo = $newText
            $copy
        }
        else { $h }
    }
    if (-not $changed) { return $false }
    $null = Set-HubList -Hubs @($newList)
    return $true
}

# ─────────────────────────────────────────
# 「画面 (ブラウザー) を閉じたら、監視も終わるか」の設定を反映する
# 目的: 起動時の読み込み・バックアップや控えからの復元・画面の設定の保存のどれでも、同じ決まりで値を決める。
# 入力: $Value = 終わるなら true、監視を続けるなら false (config.json を手で直したときの "false" のような文字も受け取る)
# 結果: なし。$syncHash の 2 つの値を書き換える
#   AutoShutdownInConfig     = config.json に書く値
#   AutoShutdownOnDisconnect = 今の動き。環境変数で決められているときは、環境変数の値のままにする
# なぜ 2 つに分けるか: 環境変数は、その回だけ動きを変えるためのもの。環境変数の値を config.json に保存すると、
#   環境変数を消したあとも残ってしまう。逆に、設定の保存や復元で、環境変数の指定が途中で無効になるのも防ぐ。
# 変更するときの注意: [bool]"false" は true になる (PowerShell では、空でない文字はすべて true)。
#   「監視を続ける」つもりで書いた "false" が「終わる」にならないよう、はっきり true と読めるときだけ true にする
# ─────────────────────────────────────────
function Set-AutoShutdownSetting($Value) {
    $endsWithScreen = ("$Value" -match '^\s*(true|1|yes)\s*$')
    $syncHash.AutoShutdownInConfig = $endsWithScreen
    if (-not $syncHash.AutoShutdownEnvName) { $syncHash.AutoShutdownOnDisconnect = $endsWithScreen }
}

# config.json の内容を $syncHash へ反映する (起動時とスナップショット復元時の共通処理)
# ※ 以前は復元時に config.json を書き戻すだけで実行中の設定へ反映されず、次の設定保存で復元前の値に戻っていた
function Import-ConfigToSyncHash($savedConfig) {
    if ($null -eq $savedConfig) { return }
    if ($null -ne $savedConfig.pollInterval) { $syncHash.PollInterval = [int]$savedConfig.pollInterval }
    if ($null -ne $savedConfig.pingDataSize) { $syncHash.PingDataSize = [math]::Min(65500, [math]::Max(0, [int]$savedConfig.pingDataSize)) }
    if ($null -ne $savedConfig.loggingEnabled) { $syncHash.LoggingEnabled = [bool]$savedConfig.loggingEnabled }
    if ($null -ne $savedConfig.highFreqTargetIps) { $syncHash.HighFreqTargetIps = [string]$savedConfig.highFreqTargetIps }
    elseif ($null -ne $savedConfig.highFreqTargetIp) { $syncHash.HighFreqTargetIps = [string]$savedConfig.highFreqTargetIp }
    if ($null -ne $savedConfig.outageThresh1Ms) { $syncHash.OutageThresh1Ms = [int]$savedConfig.outageThresh1Ms }
    if ($null -ne $savedConfig.outageThresh2Ms) { $syncHash.OutageThresh2Ms = [int]$savedConfig.outageThresh2Ms }
    if ($null -ne $savedConfig.latencyThreshMs) { $syncHash.LatencyThreshMs = [int]$savedConfig.latencyThreshMs }
    if ($null -ne $savedConfig.latencyWarningMs) { $syncHash.LatencyWarningMs = [int]$savedConfig.latencyWarningMs }
    if ($null -ne $savedConfig.consecutiveFailThresh) { $syncHash.ConsecutiveFailThresh = [int]$savedConfig.consecutiveFailThresh }
    if ($null -ne $savedConfig.lossWarningThreshPercent) { $syncHash.LossWarningThreshPercent = [double]$savedConfig.lossWarningThreshPercent }
    if ($null -ne $savedConfig.jitterWarningThreshMs) { $syncHash.JitterWarningThreshMs = [double]$savedConfig.jitterWarningThreshMs }
    if ($null -ne $savedConfig.logRetentionDays) { $syncHash.LogRetentionDays = [int]$savedConfig.logRetentionDays }
    if ($null -ne $savedConfig.webhookUrl) { $syncHash.WebhookUrl = [string]$savedConfig.webhookUrl }
    if ($null -ne $savedConfig.webhookEnabled) { $syncHash.WebhookEnabled = [bool]$savedConfig.webhookEnabled }
    if ($null -ne $savedConfig.webhookOfflineOnly) { $syncHash.WebhookOfflineOnly = [bool]$savedConfig.webhookOfflineOnly }
    if ($null -ne $savedConfig.soundEnabled) { $syncHash.SoundEnabled = [bool]$savedConfig.soundEnabled }
    if ($null -ne $savedConfig.soundVolume) { $syncHash.SoundVolume = [double]$savedConfig.soundVolume }

    if ($null -ne $savedConfig.emailEnabled) { $syncHash.EmailEnabled = [bool]$savedConfig.emailEnabled }
    if ($null -ne $savedConfig.smtpHost) { $syncHash.SmtpHost = [string]$savedConfig.smtpHost }
    if ($null -ne $savedConfig.smtpPort) { $syncHash.SmtpPort = [int]$savedConfig.smtpPort }
    if ($null -ne $savedConfig.smtpSsl) { $syncHash.SmtpSsl = [bool]$savedConfig.smtpSsl }
    if ($null -ne $savedConfig.smtpUser) { $syncHash.SmtpUser = [string]$savedConfig.smtpUser }
    if ($null -ne $savedConfig.smtpPass) {
        # DPAPI復号（平文であればそのまま読み込まれ、保存時に暗号化）
        $syncHash.SmtpPass = Unprotect-SecretOrKeep ([string]$savedConfig.smtpPass)
}
    if ($null -ne $savedConfig.smtpFrom) { $syncHash.SmtpFrom = [string]$savedConfig.smtpFrom }
    if ($null -ne $savedConfig.smtpTo) { $syncHash.SmtpTo = [string]$savedConfig.smtpTo }            if ($null -ne $savedConfig.syslogEnabled) { $syncHash.SyslogEnabled = [bool]$savedConfig.syslogEnabled }
    if ($null -ne $savedConfig.syslogPort) { $syncHash.SyslogPort = [int]$savedConfig.syslogPort }
    if ($null -ne $savedConfig.trapPort) { $syncHash.TrapPort = [int]$savedConfig.trapPort }
if ($null -ne $savedConfig.sslWarnDays) { $syncHash.SslWarnDays = [int]$savedConfig.sslWarnDays }
    if ($null -ne $savedConfig.uiMode) { $syncHash.UiMode = [string]$savedConfig.uiMode }
    if ($null -ne $savedConfig.bwThreshMbps) { $syncHash.BwThreshMbps = [double]$savedConfig.bwThreshMbps }
    if ($null -ne $savedConfig.enableParentSuppression) { $syncHash.EnableParentSuppression = [bool]$savedConfig.enableParentSuppression }
    if ($null -ne $savedConfig.groupFrames) { $syncHash.GroupFrames = ConvertTo-GroupFrameList $savedConfig.groupFrames }
    # IP のない機器 (ハブ)。項目が無い古い設定やバックアップを読んだときは、今の一覧をそのまま残す (ほかの項目と同じ決まり)
    if ($null -ne $savedConfig.hubs) { $syncHash.Hubs = ConvertTo-HubList $savedConfig.hubs }
    if ($null -ne $savedConfig.autoShutdownOnDisconnect) { Set-AutoShutdownSetting $savedConfig.autoShutdownOnDisconnect }
}

# ─────────────────────────────────────────
# 設定ファイル (config.json / devices.json) を読み込む。壊れていて読めないときは、
#  ① 壊れたファイルを「～.broken_日時」として残し、② 自動スナップショット (backups) の新しい順に読めるものを探して使う。
# (以前は読めないと空の状態で起動し、次に何かを保存した時点で空の内容で上書きされ、登録済みの機器や設定がすべて消えていた)
# ─────────────────────────────────────────
function Read-JsonWithSnapshotFallback([string]$path, [string]$snapshotPrefix) {
    # 同期ソフトなどが一時的に開いているだけのことがあるので、少し待って読み直す
    $raw = $null
    for ($attempt = 0; $attempt -lt 5 -and $null -eq $raw; $attempt++) {
        try { $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) }
        catch { Start-Sleep -Milliseconds 500 }
    }
    # 読めないだけならファイルは正しいかもしれない。その場合は監視を続けるが、上書きしないよう readFailed を返して保存を止める
    $readFailed = ($null -eq $raw)
    if (-not $readFailed -and -not [string]::IsNullOrWhiteSpace($raw)) {
        try { return @{ ok = $true; data = ($raw | ConvertFrom-Json -ErrorAction Stop) } } catch { }
    }
    if ($readFailed) {
        Write-Host "[WARNING] $([System.IO.Path]::GetFileName($path)) cannot be opened. Saving is disabled to protect the file." -ForegroundColor Red
    }
    else {
        # 中身が壊れている、または空 (書き込み途中で止まったときなど)
        $brokenCopy = "$path.broken_$((Get-Date).ToString('yyyyMMdd_HHmmss'))"
        try { Copy-Item -LiteralPath $path -Destination $brokenCopy -Force -ErrorAction Stop } catch { $brokenCopy = "" }
        Write-Host "[WARNING] $([System.IO.Path]::GetFileName($path)) is broken and cannot be read. Saved a copy: $brokenCopy" -ForegroundColor Red
    }
if (Test-Path -LiteralPath $syncHash.BackupDir) {
        # 新しい順 = ファイル名 (日時) の降順 (更新日時はコピー元のものが引き継がれるため使わない)
        $snaps = Get-ChildItem -LiteralPath $syncHash.BackupDir -Filter "${snapshotPrefix}_*.json" -File -ErrorAction SilentlyContinue | Sort-Object Name -Descending
        foreach ($s in $snaps) {
            try {
                $snapData = [System.IO.File]::ReadAllText($s.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json -ErrorAction Stop
                if ($null -ne $snapData) {
                    Write-Host "[RECOVERED] Loaded the latest readable snapshot instead: $($s.Name)" -ForegroundColor Yellow
                    return @{ ok = $true; data = $snapData; recoveredFrom = $s.Name; readFailed = $readFailed }
}
            }
            catch { }
        }
    }
    return @{ ok = $false; data = $null; readFailed = $readFailed }
}

# config.json を安全に保存する: 変更前の内容をスナップショットに退避し、一時ファイルに書いてから置き換える
# (直接上書きすると、書き込み途中で止まったとき (ドライブの同期遅延・PCの電源断など) にファイルが壊れ、
#  一括復元時はスナップショットも取っていなかったため、元の設定に戻せなかった)
# 目的: 設定をファイルへ確実に残す。入力は保存する内容 (ハッシュテーブルまたは JSON から読んだオブジェクト)。
# 結果: 保存できなければ例外になる。呼ぶ側は例外を受けて、画面に「保存できなかった」と返すこと
#       (以前は失敗しても画面に成功と表示され、再起動すると変更が消えて初めて気づく形だった)。
# 【変更するときの注意】
# - パスワードの暗号化はここで行う。設定の保存と一括復元のどちらから来ても、平文でファイルに書かないため。
#   暗号化できないときは例外になり、ファイルには触らない。
# - Move-Item の -ErrorAction Stop は消さないこと。消すと失敗しても例外にならず、成功に見える。
# - 書き出しは [System.IO.File]::WriteAllText と [System.Text.Encoding]::UTF8 (先頭に目印 BOM の付く UTF-8) で行う。
#   以前の Out-File -Encoding UTF8 は、5.1 では目印が付き、PowerShell 7 では付かないため、
#   起動した PowerShell によってファイルの形が変わっていた (機器の一覧の保存 Save-DevicesJson と同じ書き方にそろえた)。
#   WriteAllText は失敗すると例外になるので、失敗が成功に見えることはない。
function Save-ConfigJsonSafely($configData, [switch]$AlwaysSnapshot) {
    # 起動時に config.json を読めなかったときは、読めなかっただけの正しいファイルを上書きしないよう保存しない
    if ($syncHash.ConfigLoadFailed) {
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] config.json save skipped: the file could not be read at startup`r`n", [System.Text.Encoding]::UTF8) } catch {}
        throw "起動時に config.json を読めなかったため、ファイルを守るために保存しませんでした。"
    }
    if ($configData -is [hashtable]) {
        if ($configData['smtpPass']) { $configData['smtpPass'] = Protect-SecretString ([string]$configData['smtpPass']) }
    }
    elseif ($null -ne $configData.PSObject.Properties['smtpPass'] -and $configData.smtpPass) {
        $configData.smtpPass = Protect-SecretString ([string]$configData.smtpPass)
    }
    if (Test-Path -LiteralPath $configFileJson) {
        # 画面の操作ごとの保存は 1 分に 1 回に間引く。一括復元の前は必ず取る
        $null = Backup-ConfigSnapshot -targetFilePath $configFileJson -backupDir $syncHash.BackupDir -minIntervalSec $(if ($AlwaysSnapshot) { 0 } else { 60 })
    }
$tmpFile = "$configFileJson.$([Guid]::NewGuid().ToString('N')).tmp"
    try {
        [System.IO.File]::WriteAllText($tmpFile, ($configData | ConvertTo-Json -Depth 5), [System.Text.Encoding]::UTF8)
        Move-Item -LiteralPath $tmpFile -Destination $configFileJson -Force -ErrorAction Stop
    }
    finally {
        if (Test-Path -LiteralPath $tmpFile) { Remove-Item -LiteralPath $tmpFile -Force -ErrorAction SilentlyContinue }
    }
}

# ─────────────────────────────────────────
# config.json に書く内容を、動作中の設定 ($syncHash) から作る
# 目的: 設定の保存 (POST /api/config) と、構成図の枠の大きさの保存 (POST /api/topology/group-frames) の
#       どちらも、同じ内容で config.json を書くようにする。
# 入力: なし ($syncHash を読む)  結果: Save-ConfigJsonSafely に渡すハッシュテーブル
# なぜ 1 か所にまとめるか: config.json は保存のたびに丸ごと書き直す。保存する場所ごとに項目を並べると、
#   片方に項目を足し忘れたとき、もう片方で保存するたびにその項目がファイルから消えてしまうため。
# 【変更するときの注意】
# - 設定の項目を増やすときは、ここ・GET /api/config の応答・起動時の読み込み (Import-ConfigToSyncHash) を合わせて直す。
# - ここに無い項目は、保存のたびに config.json から消える。
# ─────────────────────────────────────────
function New-ConfigSaveObject {
    $configObj = @{
        pollInterval             = $syncHash.PollInterval
        pingDataSize             = $syncHash.PingDataSize
        loggingEnabled           = $syncHash.LoggingEnabled
        highFreqTargetIps        = $syncHash.HighFreqTargetIps
        outageThresh1Ms          = $syncHash.OutageThresh1Ms
        outageThresh2Ms          = $syncHash.OutageThresh2Ms
        latencyThreshMs          = $syncHash.LatencyThreshMs
        latencyWarningMs         = $syncHash.LatencyWarningMs
        consecutiveFailThresh    = $syncHash.ConsecutiveFailThresh
        lossWarningThreshPercent = $syncHash.LossWarningThreshPercent
        jitterWarningThreshMs    = $syncHash.JitterWarningThreshMs
        logRetentionDays         = $syncHash.LogRetentionDays
        webhookUrl               = $syncHash.WebhookUrl
        webhookEnabled           = $syncHash.WebhookEnabled
        webhookOfflineOnly       = $syncHash.WebhookOfflineOnly
        soundEnabled             = $syncHash.SoundEnabled
        soundVolume              = $syncHash.SoundVolume
        emailEnabled             = $syncHash.EmailEnabled
        smtpHost                 = $syncHash.SmtpHost
        smtpPort                 = $syncHash.SmtpPort
        smtpSsl                  = $syncHash.SmtpSsl
        smtpUser                 = $syncHash.SmtpUser
        smtpPass                 = $syncHash.SmtpPass   # 暗号化は Save-ConfigJsonSafely の中で行う
        smtpFrom                 = $syncHash.SmtpFrom
        smtpTo                   = $syncHash.SmtpTo
        syslogEnabled            = $syncHash.SyslogEnabled
        syslogPort               = $syncHash.SyslogPort
        trapPort                 = $syncHash.TrapPort
        sslWarnDays              = $syncHash.SslWarnDays
        uiMode                   = $syncHash.UiMode
        bwThreshMbps             = $syncHash.BwThreshMbps
        enableParentSuppression  = $syncHash.EnableParentSuppression
        groupFrames              = $syncHash.GroupFrames
        hubs                     = @($syncHash.Hubs)   # IP のない機器 (ハブ)。@() は 0 件・1 件でも配列として書くため
    }
    # 「画面を閉じたとき」の設定は、config.json か画面の設定で決められたときだけ書く (環境変数で決めた値は書かない)
    if ($null -ne $syncHash.AutoShutdownInConfig) { $configObj.autoShutdownOnDisconnect = $syncHash.AutoShutdownInConfig }
    return $configObj
}

# Load Config from file if exists
if (Test-Path $configFileJson) {
    $cfgRead = Read-JsonWithSnapshotFallback $configFileJson "config"
    if ($cfgRead.readFailed) { $syncHash.ConfigLoadFailed = $true }
if ($cfgRead.ok -and $null -ne $cfgRead.data) {
        Import-ConfigToSyncHash $cfgRead.data
        Write-Host "Config loaded from $configFileJson" -ForegroundColor Green
    }
    else {
        Write-Host "Failed to load config.json, using defaults." -ForegroundColor Yellow
    }
}

# 環境変数で「画面を閉じたとき」の動きが決められていれば、設定よりも優先する
# 使われた環境変数の名前を覚えておく (画面の設定で「環境変数で決められている」と出し、設定の保存では変えないようにするため)
foreach ($envKey in @("NETWORK_MONITOR_AUTOSHUTDOWN", "AUTOSHUTDOWN_ON_DISCONNECT")) {
    $envVal = [Environment]::GetEnvironmentVariable($envKey)
    if (-not [string]::IsNullOrWhiteSpace($envVal)) {
        if ($envVal -match '^(false|0|no)$') { $syncHash.AutoShutdownOnDisconnect = $false; $syncHash.AutoShutdownEnvName = $envKey }
        elseif ($envVal -match '^(true|1|yes)$') { $syncHash.AutoShutdownOnDisconnect = $true; $syncHash.AutoShutdownEnvName = $envKey }
    }
}

# Webhook / メール送信は modules\monitoring\AlertManager.psm1 の Send-WebhookNotification / Send-EmailNotification を使う
# (以前はここに古い同名の関数があり、そちらが優先されていた。メールのテスト送信は必ず失敗し、
#  Webhook のテスト送信は失敗しても「送信しました」と表示されていた)

# Helper: Log Audit record (Delegates to AppLog.psm1's mutex-locked Log-Audit)
# 同じ名前の関数を呼ぶので、モジュール名を付けて AppLog.psm1 のほうを呼ぶ (付けないと自分自身を呼び続ける)
function Log-Audit {
    param(
        [string]$action,
        [string]$target,
        [string]$details = "",
        [string]$clientIp = "127.0.0.1",
        [string]$reportsDirectory
    )
    if (-not $reportsDirectory) {
        $reportsDirectory = if ($ReportsDir) { $ReportsDir } else { Join-Path (Split-Path -Parent $PSScriptRoot) "Reports" }
    }
    AppLog\Log-Audit -action $action -target $target -details $details -clientIp $clientIp -reportsDirectory $reportsDirectory
}

# Helper: Auto-purge old Reports/ directories exceeding retention days
function Invoke-PurgeOldReports {
    param(
        [string]$reportsDirectory,
        [int]$retentionDays = 30,
        [string]$activeSessionDir = ""
    )
    $result = @{
        Success      = $true
        DeletedCount = 0
        FreedBytes   = [long]0
        FreedMb      = 0.0
        Details      = @()
    }
    if ($retentionDays -le 0) {
        return $result # 0 means disabled (unlimited retention)
    }
    try {
        if (-not $reportsDirectory) {
            $reportsDirectory = Join-Path (Split-Path -Parent $PSScriptRoot) "Reports"
        }
        if (-not (Test-Path $reportsDirectory)) { return $result }

        $cutoffDate = (Get-Date).AddDays(-$retentionDays)
        # device_logs (機器ログ) と Configs (機器コンフィグの控え) は、古くなっても必要な資料なので削除しない
        # 残すフォルダを増やすときは、ReportGenerator.psm1 の 2 つの関数も同じように直すこと
        $subDirs = Get-ChildItem -Path $reportsDirectory -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notin @("device_logs", "Configs") }

        foreach ($dir in $subDirs) {
            # 保護: 現在アクティブなセッションディレクトリは絶対に削除しない
            if ($activeSessionDir) {
                $activeItem = Get-Item $activeSessionDir -ErrorAction SilentlyContinue
                if ($activeItem -and ($dir.FullName -eq $activeItem.FullName)) {
                    continue
                }
            }

            $isTarget = $false
            $folderDate = $null

            # フォルダ名（yyyyMMdd_HHmmss 形式）からの日時判定
            if ($dir.Name -match '^(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})$') {
                try {
                    $folderDate = [DateTime]::ParseExact($dir.Name, "yyyyMMdd_HHmmss", [System.Globalization.CultureInfo]::InvariantCulture)
                    if ($folderDate -lt $cutoffDate) {
                        $isTarget = $true
                    }
                }
                catch {}
            }

            # 日時パースできない場合は LastWriteTime で判定
            if (-not $folderDate -and $dir.LastWriteTime -lt $cutoffDate) {
                $isTarget = $true
            }

            if ($isTarget) {
                try {
                    # 容量計算
                    $files = Get-ChildItem -Path $dir.FullName -Recurse -File -ErrorAction SilentlyContinue
                    $dirBytes = [long]0
                    if ($files) {
                        $measured = $files | Measure-Object -Property Length -Sum
                        if ($measured -and $measured.Sum) { $dirBytes = [long]$measured.Sum }
                    }

                    Remove-Item -Path $dir.FullName -Recurse -Force -ErrorAction Stop
                    $result.DeletedCount++
                    $result.FreedBytes += $dirBytes
                    $result.Details += "Deleted old session: $($dir.Name) ($([math]::Round($dirBytes / 1MB, 2)) MB)"
                    Write-Host "[Retention Policy] Purged old report session: $($dir.Name) ($([math]::Round($dirBytes / 1MB, 2)) MB)" -ForegroundColor Gray
                }
                catch {
                    Write-Warning "Failed to purge old report session $($dir.FullName): $($_.Exception.Message)"
                }
            }
        }
        $result.FreedMb = [math]::Round($result.FreedBytes / 1MB, 2)
        if ($result.DeletedCount -gt 0) {
            try {
                $logMsg = "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [Retention Policy] Purged $($result.DeletedCount) old session(s), freed $($result.FreedMb) MB.`r`n"
                [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot "debug.log"), $logMsg, [System.Text.Encoding]::UTF8)
            }
            catch {}
        }
    }
    catch {
        $result.Success = $false
        $result.Error = $_.Exception.Message
        Write-Warning "Error during Invoke-PurgeOldReports: $($_.Exception.Message)"
    }
    return $result
}

# Helper: Clean iperf3 log lines by removing connection-error-only failed execution blocks
function Clean-IperfLogLines([string[]]$lines) {
    if (-not $lines -or $lines.Count -eq 0) { return @() }
        
    $cleanBlocks = @()
    $currentBlock = @()
    $inBlock = $false
    $hasBw = $false

    foreach ($line in $lines) {
        if ($line -match '^=== iperf3 Execution at ') {
            if ($currentBlock.Count -gt 0 -and $hasBw) {
                $cleanBlocks += $currentBlock
            }
            $currentBlock = @($line)
            $inBlock = $true
            $hasBw = $false
        }
        else {
            if ($inBlock) {
                $currentBlock += $line
                if ($line -match '\[\s*\d+\]\s+[0-9.]+\s*-\s*[0-9.]+\s+sec\s+[0-9.]+\s+[KMG]?Bytes\s+[0-9.]+\s+[KMG]?bits/sec' -and $line -notmatch 'sender|receiver|SUM') {
                    $hasBw = $true
                }
            }
            else {
                $cleanBlocks += $line
            }
        }
    }
    if ($currentBlock.Count -gt 0 -and $hasBw) {
        $cleanBlocks += $currentBlock
    }
    return $cleanBlocks
}
# Generate-SessionReportHtml is imported from ReportGenerator.psm1

# 点検報告書 (Generate-SessionReportHtml) に渡す値を、共有データ ($syncHash) から選び出す
# 目的: 報告書が使う項目を 1 か所に書き出し、$syncHash を丸ごと渡さないようにする
#       (丸ごと渡すと、報告書がどの項目に頼っているかが分からず、項目を変えたときに報告書だけが黙って壊れる)
# 結果: Generate-SessionReportHtml の引数の名前をキーにした表。@ を付けて渡す (例: $reportArgs = Get-SessionReportArguments; Generate-SessionReportHtml @reportArgs)
# 変更するときの注意: 報告書に新しい値が必要になったら、ReportGenerator.psm1 の引数と、ここの両方に追加する
# History は記録の書き出しで中身を空にするので、写しではなく $syncHash の表そのものを渡している
function Get-SessionReportArguments {
    $reportArguments = @{
        SessionDir        = $syncHash.SessionDir
        Devices           = $syncHash.Devices
        HistoryByIp       = $syncHash.History
        StatusByIp        = $syncHash.Status
        StatsByIp         = $syncHash.Stats
        NameByIp          = $syncHash.DeviceName
        GroupByIp         = $syncHash.Group
        PollInterval      = [int]$syncHash.PollInterval
        HighFreqTargetIps = [string]$syncHash.HighFreqTargetIps
        BaseDir           = $PSScriptRoot
    }
    # 瞬断の長さは、設定にあるときだけ渡す。ないときに [int] で 0 にして渡すと、報告書の標準値 (600ms) が使われず
    # 「0ms 以上」と表示されてしまうため
    if ($null -ne $syncHash.OutageThresh1Ms) { $reportArguments.OutageThresh1Ms = [int]$syncHash.OutageThresh1Ms }
    return $reportArguments
}

# Helper: Check HTTP/HTTPS response & SSL Certificate Expiry
function Test-WebAndSslEndpoint {
    param([string]$url, [int]$timeoutMs = 4000)
    $res = @{
        Success          = $false
        StatusCode       = 0
        ResponseTimeMs   = 0
        SslDaysRemaining = $null
        SslSubject       = ""
        SslIssuer        = ""
        Error            = ""
    }
    if ([string]::IsNullOrWhiteSpace($url)) { return $res }
    if ($url -notmatch '^https?://') { $url = "http://$url" }
        
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        # 【証明書の受け取り役 (NdmCertCapture)】
        # 目的: 接続のときに相手から届いた証明書を覚えておき、あとで期限を読む。自己署名証明書も受け入れる (検証はしない)。
        # なぜ必要か: PowerShell 7 (.NET の新しい版) では、接続のあとに $req.ServicePoint.Certificate を読んでも
        #   常に空になり、証明書の期限が出なかった。接続のときの確認の呼び出し (ServerCertificateValidationCallback) には
        #   7 でも 5.1 でも証明書が渡されるので、そこで受け取る。
        # なぜ C# で書くのか: PowerShell のスクリプトブロックを確認の呼び出しに使うと、別スレッドで呼ばれたときに止まることがある。
        #   C# のクラスなら、どのスレッドから呼ばれても動く。
        # 変更するときの注意: 同じクラスを SnmpService.psm1 の Test-WebAndSslEndpoint でも定義している。
        #   同じプロセスで中身の違う同じ名前のクラスは作れないので、2 か所の C# の文は同じにすること
        #   (tests\SslCertificate.Tests.ps1 が同じであることを確かめる)
        if (-not ("NdmCertCapture" -as [type])) {
            Add-Type -TypeDefinition @"
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public class NdmCertCapture {
    public X509Certificate2 Certificate;
    public bool Accept(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
        if (certificate != null) { Certificate = new X509Certificate2(certificate); }
        return true;
    }
    public RemoteCertificateValidationCallback GetCallback() { return Accept; }
}
"@ -ErrorAction SilentlyContinue
        }
        $certCapture = New-Object NdmCertCapture
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Timeout = $timeoutMs
        $req.AllowAutoRedirect = $true
        $req.ServerCertificateValidationCallback = $certCapture.GetCallback() # 自己署名証明書も許可し、届いた証明書を覚える
        $resp = $req.GetResponse()
        $sw.Stop()
        $res.Success = $true
        $res.StatusCode = [int]$resp.StatusCode
        $res.ResponseTimeMs = [int]$sw.ElapsedMilliseconds

        # 期限を読む証明書: 受け取り役が覚えたもの。無いときは ServicePoint のもの (5.1 で前の接続を使い回したときは、
        #   確認の呼び出しが起きず受け取り役が空になるが、ServicePoint には証明書が残っている)
        $sslCert = $null
        if ($url.StartsWith("https://", [System.StringComparison]::OrdinalIgnoreCase)) {
            if ($null -ne $certCapture.Certificate) { $sslCert = $certCapture.Certificate }
            elseif ($req.ServicePoint.Certificate) { $sslCert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($req.ServicePoint.Certificate) }
        }
        if ($null -ne $sslCert) {
            $cert = $sslCert
            $exp = $cert.NotAfter
            $remaining = [math]::Floor(($exp - (Get-Date)).TotalDays)
            $res.SslDaysRemaining = [int]$remaining
            $res.SslSubject = $cert.Subject
            $res.SslIssuer = $cert.Issuer
        }
        $resp.Close()
    }
    catch [System.Net.WebException] {
        $sw.Stop()
        $res.ResponseTimeMs = [int]$sw.ElapsedMilliseconds
        # $_ はエラー記録なので、応答は $_.Exception.Response にある (以前は常に空で、404 等でも状態コードが 0 になり、
        #  応答も閉じられずに接続が残り、同じサイトへの次の確認がタイムアウトしていた)
        $errResp = $_.Exception.Response
        if ($errResp) {
            $res.StatusCode = [int]$errResp.StatusCode
            try { $errResp.Close() } catch {}
        }
        $res.Error = $_.Exception.Message
    }
    catch {
        $sw.Stop()
        $res.Error = $_.Exception.Message
    }
    return $res
}

# Iperf Session State
$syncHash.IperfState = [hashtable]::Synchronized(@{
        Running       = $false
        Output        = ""
        Command       = ""
        Target        = ""
        LastUpdate    = 0
        StopRequested = $false
        Process       = $null
    })

# Iperf Server Session State
$syncHash.IperfServerState = [hashtable]::Synchronized(@{
        Running   = $false
        Port      = 5201
        Output    = ""
        Process   = $null
        StartTime = ""
        LogFile   = ""
    })

# MTR (Visual Tracert) Session State
$syncHash.MtrState = [hashtable]::Synchronized(@{
        Running       = $false
        Output        = ""
        Command       = ""
        Target        = ""
        Process       = $null
        StopRequested = $false
    })
    
# History: per-IP synchronized ArrayList of plain CSV strings (no runspace affinity issue)
$syncHash.History = [hashtable]::Synchronized(@{})
$syncHash.Running = $true
$syncHash.Devices = @()
$syncHash.Shutdown = $false  # flag for Enter-key exit
$syncHash.PendingShutdown = $false
$syncHash.PendingShutdownTime = [DateTime]::MinValue
$syncHash.PendingShutdownForced = $false   # 「監視終了」ボタンによる終了 (画面の通信が来ても取り消さない)
$syncHash.HasClientConnected = $false
$syncHash.LastClientActivity = [DateTime]::UtcNow
# 「画面を閉じたとき」の動きは、上の config.json・環境変数の読み込みで決まっている。ここで決め直すと設定が効かなくなるため、
# どちらにも指定がないときだけ標準値 (画面を閉じても監視を続ける) にする。
# なぜ続けるのが標準か: 以前の標準は「閉じたら終了」で、実証実験の監視中に画面を閉じたり、ブラウザーが落ちたり、
#   PC がスリープして 10 分以上たったりすると、誰も気づかないうちに監視が終わっていた。
#   終える操作は「監視終了＆報告書」と Enter キーにそろえ、画面を閉じるのは「見るのをやめる」だけにした (2026-12-01)
if ($null -eq $syncHash.AutoShutdownOnDisconnect) { $syncHash.AutoShutdownOnDisconnect = $false }
$syncHash.HeartbeatTimeoutSec = 600  # 「閉じたら終了」のときに、画面からの通信が途絶えてから終わるまでの秒数。タブの休止や再読み込みでの誤終了を防ぐため長くしている
$syncHash.ScreenClosedUtc = $null   # 監視を続ける設定で、画面が閉じられた時刻 (黒い画面に知らせたあとや、画面が開き直されたら $null に戻す)
$syncHash.ConsoleClosing = $false   # 黒い画面が × で閉じられ、急いで記録を保存しているところか (ConsoleGuard.psm1)
$syncHash.DevicesLock = [object]::new()  # Issue 5: デバイス設定保存専用ロックオブジェクト（$syncHash全体ロックを回避）
$syncHash.Listener = $null   # will be set after listener creation
$syncHash.PSScriptRoot = $PSScriptRoot

# ─────────────────────────────────────────
# devices.json の 1 機器分を $syncHash の全項目へ読み込む
# 入力: $d = devices.json の 1 機器分 (ConvertFrom-Json の結果、またはハッシュテーブル)
# 結果: 読み込んだ機器の IP。IP が空なら何もせず $null
# 使う場所: 起動時の読み込み (この下)、設定の復元 (api\Settings.ps1)、機器の取り込み (api\Devices.ps1)
# なぜ 1 か所にまとめたか:
#   - 以前の復元・取り込みは名前・グループ等の一部しか読み込まず、次の保存でトラブルメモ・TCP 監視・リモート設定等が消えていた。
#   - 以前は起動時の読み込みにも同じ 35 行の写しがあり、空文字の扱い (空の SNMP の版を "v2c" に戻すか) などが食い違っていた。
# 変更するときの注意:
#   - 機器の項目を増やしたら、ここと ConfigStore.psm1 の Save-DevicesJson (保存) の両方に足すこと。
#   - 起動時の読み込みより前に定義する必要がある (PowerShell は実行がたどり着くまで関数を作らないため)。
#     中で使う Unprotect-SecretOrKeep / Protect-SecretOrKeep は、さらに上で定義している。
# ─────────────────────────────────────────
function Set-DeviceRecordInSyncHash($d) {
    $ip = ([string]$d.ip).Trim()
    if ([string]::IsNullOrWhiteSpace($ip)) { return $null }
    $syncHash.Community[$ip] = if ($d.community) { ([string]$d.community).Trim() } else { "public" }
    $syncHash.DeviceName[$ip] = if ($d.name) { ([string]$d.name).Trim() } else { $ip }
    $syncHash.IsMonitored[$ip] = if ($null -ne $d.enabled) { [bool]$d.enabled } else { $true }
    $syncHash.Group[$ip] = if ($null -ne $d.group) { ([string]$d.group).Trim() } else { "" }
    $syncHash.Image[$ip] = if ($null -ne $d.image) { [string]$d.image } else { "" }
    $syncHash.ConnectedTo[$ip] = if ($null -ne $d.connectedTo) { ([string]$d.connectedTo).Trim() } else { "" }
    $syncHash.UplinkPort[$ip] = if ($null -ne $d.uplinkPort) { ([string]$d.uplinkPort).Trim() } else { "" }
    $syncHash.X[$ip] = if ($null -ne $d.x) { $d.x } else { $null }
    $syncHash.Y[$ip] = if ($null -ne $d.y) { $d.y } else { $null }
    $syncHash.Mac[$ip] = if ($null -ne $d.mac) { [string]$d.mac } else { "" }
    $syncHash.VendorContact[$ip] = if ($null -ne $d.vendorContact) { [string]$d.vendorContact } else { "" }
    $syncHash.DeviceType[$ip] = if ($null -ne $d.deviceType) { [string]$d.deviceType } else { "network" }
    $syncHash.WebUrl[$ip] = if ($null -ne $d.webUrl) { [string]$d.webUrl } else { "" }
    $syncHash.CheckType[$ip] = if ($d.checkType) { [string]$d.checkType } else { "icmp" }
    $syncHash.Port[$ip] = if ($null -ne $d.port) { [int]$d.port } else { 0 }
    # SNMP の設定。パスワードは暗号化した形 (enc:...) で保存されているので、使える形に戻して持つ
    $syncHash.SnmpVersion[$ip] = if ($d.snmpVersion) { [string]$d.snmpVersion } else { "v2c" }
    $syncHash.SnmpUser[$ip] = if ($null -ne $d.snmpUser) { [string]$d.snmpUser } else { "" }
    $syncHash.SnmpAuthProto[$ip] = if ($d.snmpAuthProto) { [string]$d.snmpAuthProto } else { "none" }
    $syncHash.SnmpAuthPass[$ip] = if ($null -ne $d.snmpAuthPass) { Unprotect-SecretOrKeep ([string]$d.snmpAuthPass) } else { "" }
    $syncHash.SnmpPrivProto[$ip] = if ($d.snmpPrivProto) { [string]$d.snmpPrivProto } else { "none" }
    $syncHash.SnmpPrivPass[$ip] = if ($null -ne $d.snmpPrivPass) { Unprotect-SecretOrKeep ([string]$d.snmpPrivPass) } else { "" }
    # OBR のパスワードは、メモリ上でも暗号化した形で持つ (平文で書かれた古いファイルも、ここで暗号化する)
    $syncHash.ObrEnabled[$ip] = if ($null -ne $d.obrEnabled) { [bool]$d.obrEnabled } else { $false }
    $syncHash.ObrPassword[$ip] = if ($d.obrPassword) { Protect-SecretOrKeep ([string]$d.obrPassword) } else { "" }
    # リモート管理の設定は、項目を選ばずそのまま持つ (新しい項目を増やしても読み落とさないように)
    if (-not $syncHash.Remote) { $syncHash.Remote = [hashtable]::Synchronized(@{}) }
    if ($null -ne $d.remote) {
        $rHash = @{}
        if ($d.remote -is [System.Collections.IDictionary]) {
            foreach ($k in $d.remote.Keys) { $rHash[$k] = $d.remote[$k] }
        }
        elseif ($null -ne $d.remote.PSObject) {
            foreach ($p in $d.remote.PSObject.Properties) { $rHash[$p.Name] = $p.Value }
        }
        $syncHash.Remote[$ip] = $rHash
    }
    elseif ($syncHash.Remote.ContainsKey($ip)) {
        $syncHash.Remote.Remove($ip)
    }
    return $ip
}

# ─────────────────────────────────────────
# 取り込むファイルの機器 1 台分に、登録できない値が入っていないかを確かめる
# 入力: 機器 1 台分 (JSON から読んだもの)  結果: 問題があれば理由の文、無ければ $null
# 確かめること: IP アドレスがあり形が正しいこと、ポート番号が数であること、グループ名が使える名前であること。
#   どれも Set-DeviceRecordInSyncHash で読み込むときに例外になったり (ポート番号)、画面が壊れたり (グループ名) するもの。
# なぜ先に確かめるのか: 一覧の取り込みは、今の機器の一覧を空にしてから入れ直す。途中の行で例外になると、
#   以前はそこで止まり、機器が 1 台も無い状態になって監視が止まり、次の保存で空の devices.json が書かれていた。
# 変更するときの注意: Set-DeviceRecordInSyncHash で例外になりうる変換 ([int] など) を足したら、ここにも確かめを足すこと
# ─────────────────────────────────────────
function Get-DeviceRecordProblem($d) {
    $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
    $ip = ([string]$d.ip).Trim()
    if ([string]::IsNullOrWhiteSpace($ip)) { return "IP アドレスがありません" }
    if ($ip -notmatch $ipRegex) { return "IP アドレスの形が正しくありません" }
    if ($null -ne $d.port) {
        try { $null = [int]$d.port }
        catch {
            # 理由の文に入れる値は 40 文字までにする (長い値で、画面の知らせが読めなくなるのを防ぐ)
            $shown = [string]$d.port
            if ($shown.Length -gt 40) { $shown = $shown.Substring(0, 40) + "…" }
            return "ポート番号「$shown」が数ではありません"
        }
    }
    if ($null -ne $d.group) {
        $groupProblem = Get-GroupNameProblem ([string]$d.group)
        if ($groupProblem) { return $groupProblem }
    }
    return $null
}

# 取り込む機器の一覧から、問題のある行をすべて探す
# 入力: 機器の一覧 (配列)  結果: 問題のある行の配列。1 件ずつ @{ row = 何番目か (1 から); ip = その行の IP; reason = 理由 }
# 中身が空 ($null) の行は数えるが、問題にはしない (書き出しの形によって紛れ込むことがあり、取り込みでも読み飛ばすため)
function Get-DeviceListProblems($items) {
    $problems = [System.Collections.Generic.List[object]]::new()
    $rowNo = 0
    foreach ($item in @($items)) {
        $rowNo++
        if ($null -eq $item) { continue }
        $reason = Get-DeviceRecordProblem $item
        if ($reason) { $problems.Add(@{ row = $rowNo; ip = ([string]$item.ip).Trim(); reason = $reason }) }
    }
    return , $problems.ToArray()
}

# 問題のある行の一覧から、画面に出す文を作る。入力: Get-DeviceListProblems の結果  結果: 文 (改行入り)
# 行は 10 件まで並べ、残りは件数だけ書く (alert やお知らせが画面に収まるように)
# 画面は、この文を alert か showToast (中で escapeHTML を通す) で出す。HTML として入れないこと
function New-DeviceListProblemMessage($problems) {
    $list = @($problems)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("取り込みをやめました。登録できない行が $($list.Count) 行あるため、機器の一覧は何も変えていません。")
    $lines.Add("ファイルを直してから、もう一度取り込んでください。")
    foreach ($p in @($list | Select-Object -First 10)) {
        $ipText = [string]$p.ip
        if ($ipText.Length -gt 40) { $ipText = $ipText.Substring(0, 40) + "…" }
        $ipPart = if ($ipText) { " (IP: $ipText)" } else { "" }
        $lines.Add("・$($p.row) 番目の機器$($ipPart): $($p.reason)")
    }
    if ($list.Count -gt 10) { $lines.Add("…ほか $($list.Count - 10) 行") }
    return ($lines -join "`n")
}

# ─────────────────────────────────────────
# 機器の一覧を、取り込んだ内容にまるごと入れ替える (一覧の取り込み・バックアップからの復元・控えへの巻き戻しの共通の処理)
# 入力: -Items 機器の一覧 (JSON から読んだ配列)。-ProtectRemotePassword を付けると、平文のリモート接続パスワードを暗号化する
# 結果:
#   - 問題のある行があったとき: @{ ok = $false; problems = 問題の一覧; message = 画面に出す文 }。何も変えない
#   - 入れ替えたとき: @{ ok = $true; count = 取り込んだ台数 }
#   - 入れ替えの途中で思わぬエラーが起きたとき: 元の一覧と表に戻してから、例外を投げる (API の共通の受け皿が 500 で返す)
# 【機器が消えないようにするしくみ (2 段構え)】
#   1. 先に全部の行を確かめる (Get-DeviceListProblems)。1 行でも問題があれば、表には触らずに理由を返す。
#   2. 入れ替える前に今の中身を写し (Copy-DeviceTables)、途中で例外になったら写しに戻す (Restore-DeviceTables)。
#   以前は 1 行のエラーで、表を空にしたまま止まり、機器が全部消えて監視が止まっていた。
# 【統計を引き継ぐかどうか】
#   取り込みの前と後で「IP アドレス」と「機器の名前」が両方同じなら同じ機器とみなし、統計 (障害の回数・通知を送ったか など) を引き継ぐ。
#   名前が違えば別の機器とみなし、統計を消して新しく作る (前の機器の障害の記録や、復旧の通知が新しい機器に付かないように)。
#   名前は大文字と小文字まで同じときだけ「同じ」とする。取り込み後の一覧に無い IP の統計は、ここで消す。
#   なぜ名前なのか: どのファイルにも必ず入っている項目だから (MAC アドレスは、まだ調べていない機器では空のため使えない)。
# 変更するときの注意:
#   - $syncHash.DevicesLock はこの中で取るので、呼ぶ側で取らなくてよい (取っていても、同じスレッドなので止まらない)。
#   - 保存 (Save-DevicesJson) は呼ぶ側で行う。
# ─────────────────────────────────────────
function Import-DeviceListToSyncHash {
    param($Items, [switch]$ProtectRemotePassword)
    $list = @($Items)
    $problems = Get-DeviceListProblems $list
    if ($problems.Count -gt 0) {
        return @{ ok = $false; problems = $problems; message = (New-DeviceListProblemMessage $problems) }
    }

    [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
    try {
        $before = Copy-DeviceTables
        # 取り込み前の、登録されている機器の名前 (統計を引き継ぐかどうかの判断に使う)
        $oldNames = @{}
        foreach ($oldIp in @($syncHash.Devices)) {
            if ($oldIp -and $syncHash.DeviceName.ContainsKey($oldIp)) { $oldNames[[string]$oldIp] = [string]$syncHash.DeviceName[$oldIp] }
        }
        try {
            # 機器の一覧と、機器ごとの表 ($syncHash.DeviceTableNames) をすべて空にしてから入れ直す (統計だけは残す。Clear-DeviceTables を参照)
            $syncHash.Devices = @()
            Clear-DeviceTables

            $newArr = [System.Collections.Generic.List[string]]::new()
            $newSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($item in $list) {
                if ($null -eq $item) { continue }
                # 同じ IP が複数行あると、同じ機器が二重に監視・表示されるため最初の 1 件だけ使う
                if ($newSet.Contains(([string]$item.ip).Trim())) { continue }
                # 起動時と同じ全項目を読み込む (以前は監視方式・ポート・保守連絡先等が読み込まれず消えていた)
                $ip = Set-DeviceRecordInSyncHash $item
                if (-not $ip) { continue }
                $newArr.Add($ip)
                [void]$newSet.Add($ip)
                # 平文で渡されたリモート接続パスワードは、メモリに持つ前に暗号化する (機器一覧の取り込み)
                if ($ProtectRemotePassword -and $syncHash.Remote.ContainsKey($ip)) {
                    $rHash = $syncHash.Remote[$ip]
                    if ($rHash.ContainsKey('password') -and -not [string]::IsNullOrWhiteSpace($rHash['password'])) {
                        $rHash['password'] = Protect-SecretString ([string]$rHash['password'])
                    }
                }
                # IP と名前が前と同じ機器だけ、統計を引き継ぐ。違えば消して、下の Initialize-DeviceLog に新しく作らせる
                $sameDevice = $oldNames.ContainsKey($ip) -and ([string]$syncHash.DeviceName[$ip] -ceq $oldNames[$ip])
                if (-not $sameDevice -and $syncHash.Stats.ContainsKey($ip)) { $syncHash.Stats.Remove($ip) }
                if ($syncHash.IsMonitored[$ip]) { Initialize-DeviceLog -ip $ip }
            }
            # 取り込み後の一覧に無い IP の統計は、もう使わないので消す
            foreach ($statsIp in @(Get-SyncTableKeys $syncHash.Stats)) {
                if (-not $newSet.Contains([string]$statsIp)) { $syncHash.Stats.Remove($statsIp) }
            }
            $syncHash.Devices = $newArr.ToArray()
        }
        catch {
            $reason = $_.Exception.Message
            Restore-DeviceTables $before
            throw "取り込みの途中でエラーになったため、取り込む前の機器の一覧に戻しました (何も変わっていません)。理由: $reason"
        }
    }
    finally {
        [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
    }
    return @{ ok = $true; count = @($syncHash.Devices).Count }
}

$cleanLines = [System.Collections.Generic.List[string]]::new()
if (Test-Path $devicesFileJson) {
    try {
        $devRead = Read-JsonWithSnapshotFallback $devicesFileJson "devices"
        if ($devRead.readFailed) { $syncHash.DevicesLoadFailed = $true }
        if (-not $devRead.ok) {
            # 復元もできないときは、空の一覧で上書きして全機器が消えないよう、保存を止めて起動する
            $syncHash.DevicesLoadFailed = $true
Write-Host "[ERROR] devices.json and all snapshots are unreadable. Device saving is disabled to protect the file." -ForegroundColor Red
        }
        $jsonContent = $devRead.data
        if ($null -ne $jsonContent) {
            foreach ($d in $jsonContent) {
                $ip = ([string]$d.ip).Trim()
                # 同じIPが複数行あると二重に監視・表示されるため最初の1件だけ使う
                if (-not [string]::IsNullOrWhiteSpace($ip) -and -not $cleanLines.Contains($ip)) {
                    $cleanLines.Add($ip)
                    $null = Set-DeviceRecordInSyncHash $d
                }
            }
        }
    }
    catch {
        Write-Host "Error reading devices.json: $_" -ForegroundColor Red
    }
}
elseif (Test-Path $devicesFileTxt) {
    $migratedArray = @()
    foreach ($line in [System.IO.File]::ReadAllLines($devicesFileTxt)) {
        $line = $line.Trim()
        if ($line -ne "") {
            $ip = ""
            $comm = "public"
            if ($line -match "^([^,]+),(.*)$") {
                $ip = $matches[1].Trim()
                $comm = $matches[2].Trim()
            }
            else {
                $ip = $line
            }
            $cleanLines.Add($ip)
            $syncHash.Community[$ip] = $comm
            $syncHash.DeviceName[$ip] = $ip
            $syncHash.IsMonitored[$ip] = $true
            $syncHash.Group[$ip] = ""
            $syncHash.Image[$ip] = ""
            $syncHash.ConnectedTo[$ip] = ""
            
            # Default SNMPv3 params for migrated TXT lines
            $syncHash.SnmpVersion[$ip] = "v2c"
            $syncHash.SnmpUser[$ip] = ""
            $syncHash.SnmpAuthProto[$ip] = "none"
            $syncHash.SnmpAuthPass[$ip] = ""
            $syncHash.SnmpPrivProto[$ip] = "none"
            $syncHash.SnmpPrivPass[$ip] = ""
            
            $migratedArray += @{
                ip = $ip; community = $comm; name = $ip; enabled = $true; group = ""; image = ""; connectedTo = ""
                snmpVersion = "v2c"; snmpUser = ""; snmpAuthProto = "none"; snmpAuthPass = ""; snmpPrivProto = "none"; snmpPrivPass = ""
            }
        }
    }
    if ($migratedArray.Count -gt 0) {
        # 目印 (BOM) の付く UTF-8 で書く。Out-File -Encoding UTF8 は 5.1 と PowerShell 7 で目印の有無が変わるため、
        # 機器の一覧の保存 (Save-DevicesJson) と同じ書き方にそろえている
        [System.IO.File]::WriteAllText($devicesFileJson, (ConvertTo-Json -InputObject @($migratedArray) -Depth 5 -Compress), [System.Text.Encoding]::UTF8)
    }
}
$syncHash.Devices = $cleanLines.ToArray()

# 機器一覧の保存の入口。保存の処理そのものは ConfigStore.psm1 の Save-DevicesJson の 1 か所にまとめている
# (以前は同じ処理が 2 か所にあり、テストしていたのは監視中に使わないほうだった)
# 目的: 呼ぶ側が $syncHash を渡さなくても書けるようにする。入力は -Routine (頻繁な保存) だけ。
# 別スレッド (MAC 取得、SNMP 詳細) でも使うので、スクリプトとして持ち、各スレッドの先頭に連結している。
# 【変更するときの注意】
# - Import-Module は消さないこと。別スレッドは Server.ps1 のモジュールを引き継がない。読み込まないと
#   保存が黙って失敗し、自動で取得した MAC アドレスや接続先が保存されない (以前の不具合)。
# - 画面の操作の保存に失敗したときは例外にして、API の共通の catch からエラーを画面へ返す
#   (保存できていないのに「成功」と表示しないため)。頻繁な保存は、次の機会に保存し直すので止めない。
$saveDevicesJsonScript = {
    # 保存に必要な ConfigStore.psm1 だけを読み込む (パスワードの暗号化に使う Secrets.psm1 は ConfigStore.psm1 が読み込む)
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\core\ConfigStore.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    function Save-DevicesJson {
        param([switch]$Routine)
        $saved = ConfigStore\Save-DevicesJson -syncHash $syncHash -Routine:$Routine
        # 起動時に読めなかったときは、機器を守るために保存しない決まりなので、エラーにはしない
        if (-not $saved -and -not $Routine -and -not $syncHash.DevicesLoadFailed) {
            throw "機器一覧を保存できませんでした。詳しくは system\debug.log を確認してください。"
        }
    }
}

. ([scriptblock]::Create($saveDevicesJsonScript.ToString()))

$snmpHelpersScript = {
    # New-SnmpV3PrivacyProvider (SNMPv3 の暗号化方式の選択) を使うために読み込む。別スレッドは Server.ps1 のモジュールを引き継がない
    # 読み込めないときは呼び出しが失敗して v3 の問い合わせが止まる。暗号化せずに送ることはない
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\SnmpService.psm1") -DisableNameChecking -ErrorAction SilentlyContinue

    # Dynamically load SharpSnmpLib if not already loaded (fast in-memory check first)
    $snmpModule = Get-Module -Name SNMP | Select-Object -First 1
    if (-not $snmpModule) {
        $snmpModule = Get-Module -ListAvailable SNMP | Select-Object -First 1
    }
    if ($snmpModule) {
        Import-Module $snmpModule.Path -ErrorAction SilentlyContinue
        $moduleDir = Split-Path $snmpModule.Path
        $dllPath = Join-Path $moduleDir "SharpSnmpLib.dll"
        if (Test-Path $dllPath) {
            Add-Type -Path $dllPath -ErrorAction SilentlyContinue
        }
    }

    function Invoke-SnmpGetUnified {
        param(
            [string]$IP,
            [int]$Port = 161,
            [string]$Community = "public",
            [string]$Version = "v2c",
            [string]$User = "",
            [string]$AuthProto = "none",
            [string]$AuthPass = "",
            [string]$PrivProto = "none",
            [string]$PrivPass = "",
            [string[]]$Oids,
            [int]$Timeout = 2000
        )
        # SNMP ライブラリが読み込まれていない環境 (SNMP モジュール未インストール等) では何もせず空を返す
        # (以前は呼び出しのたびに「型 [Lextm.SharpSnmpLib...] が見つかりません」で失敗し、機器ごと・数十秒ごとに
        #  debug.log へ同じエラーが書かれ続け、1日に数十MB 増えていた。理由は最初の1回だけ記録する)
        if (-not ("Lextm.SharpSnmpLib.ObjectIdentifier" -as [type])) {
            if (-not $syncHash.SnmpLibMissingLogged) {
                $syncHash.SnmpLibMissingLogged = $true
                try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] SNMP library (SharpSnmpLib) is not loaded. SNMP queries are skipped until the SNMP module is installed and the server is restarted.`r`n", [System.Text.Encoding]::UTF8) } catch {}
            }
            return $null
        }
        
        $ipAddr = [System.Net.IPAddress]::Parse($IP)
        $endpoint = New-Object System.Net.IPEndPoint $ipAddr, $Port
        
        if ($Version -eq "v3") {
            try {
                $discovery = New-Object Lextm.SharpSnmpLib.Messaging.Discovery 1, 1, 1024
                $report = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($discovery, $Timeout, $endpoint)
                
                $authProvider = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair.AuthenticationProvider
                if ($AuthProto -eq "MD5") {
                    $authProvider = New-Object Lextm.SharpSnmpLib.Security.MD5AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
                }
                elseif ($AuthProto -eq "SHA") {
                    $authProvider = New-Object Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
                }
                
                $privacyProvider = New-SnmpV3PrivacyProvider -AuthProvider $authProvider -AuthProto $AuthProto -PrivProto $PrivProto -PrivPass $PrivPass
                
                $userObj = New-Object Lextm.SharpSnmpLib.Security.User (New-Object Lextm.SharpSnmpLib.OctetString $User), $privacyProvider
                $registry = New-Object Lextm.SharpSnmpLib.Security.UserRegistry
                $registry.Add($userObj) | Out-Null
                
                $variableList = New-Object Collections.Generic.List[Lextm.SharpSnmpLib.Variable]
                foreach ($oid in $Oids) {
                    $variableList.Add($(New-Object Lextm.SharpSnmpLib.Variable (New-Object Lextm.SharpSnmpLib.ObjectIdentifier $oid)))
                }
                
                $msgId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextMessageId
                $reqId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextRequestId
                $request = New-Object Lextm.SharpSnmpLib.Messaging.GetRequestMessage (
                    [Lextm.SharpSnmpLib.VersionCode]::V3,
                    $msgId,
                    $reqId,
                    (New-Object Lextm.SharpSnmpLib.OctetString $User),
                    $variableList,
                    $privacyProvider,
                    $report
                )
                
                $response = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($request, $Timeout, $endpoint, $registry)
                $resVars = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($response)
                
                foreach ($v in $resVars) {
                    New-Object PSObject -Property @{
                        OID  = $v.Id.ToString()
                        Data = $v.Data.ToString()
                    }
                }
            }
            catch {
                Write-Verbose "SNMPv3 Get Error for ${IP}: $($_.ToString())"
            }
        }
        else {
            $variableList = New-Object Collections.Generic.List[Lextm.SharpSnmpLib.Variable]
            foreach ($oid in $Oids) {
                $variableList.Add($(New-Object Lextm.SharpSnmpLib.ObjectIdentifier $oid))
            }
            try {
                $versionEnum = if ($Version -eq "V1" -or $Version -eq "v1") { [Lextm.SharpSnmpLib.VersionCode]::V1 } else { [Lextm.SharpSnmpLib.VersionCode]::V2 }
                $message = [Lextm.SharpSnmpLib.Messaging.Messenger]::Get(
                    $versionEnum, 
                    $endpoint, 
                    $Community, 
                    $variableList, 
                    $Timeout
                )
                foreach ($v in $message) {
                    New-Object PSObject -Property @{
                        OID  = $v.Id.ToString()
                        Data = $v.Data.ToString()
                    }
                }
            }
            catch {
                Write-Verbose "SNMPv2 Get Error for ${IP}: $($_.ToString())"
            }
        }
    }

    function Invoke-SnmpWalkUnified {
        param(
            [string]$IP,
            [int]$Port = 161,
            [string]$Community = "public",
            [string]$Version = "v2c",
            [string]$User = "",
            [string]$AuthProto = "none",
            [string]$AuthPass = "",
            [string]$PrivProto = "none",
            [string]$PrivPass = "",
            [string]$OIDStart,
            [int]$Timeout = 2000
        )
        # SNMP ライブラリが読み込まれていない環境 (SNMP モジュール未インストール等) では何もせず空を返す
        # (以前は呼び出しのたびに「型 [Lextm.SharpSnmpLib...] が見つかりません」で失敗し、機器ごと・数十秒ごとに
        #  debug.log へ同じエラーが書かれ続け、1日に数十MB 増えていた。理由は最初の1回だけ記録する)
        if (-not ("Lextm.SharpSnmpLib.ObjectIdentifier" -as [type])) {
            if (-not $syncHash.SnmpLibMissingLogged) {
                $syncHash.SnmpLibMissingLogged = $true
                try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] SNMP library (SharpSnmpLib) is not loaded. SNMP queries are skipped until the SNMP module is installed and the server is restarted.`r`n", [System.Text.Encoding]::UTF8) } catch {}
            }
            return $null
        }
        
        $ipAddr = [System.Net.IPAddress]::Parse($IP)
        $endpoint = New-Object System.Net.IPEndPoint $ipAddr, $Port
        $rootOid = New-Object Lextm.SharpSnmpLib.ObjectIdentifier $OIDStart
        
        if ($Version -eq "v3") {
            try {
                $discovery = New-Object Lextm.SharpSnmpLib.Messaging.Discovery 1, 1, 1024
                $report = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($discovery, $Timeout, $endpoint)
                
                $authProvider = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair.AuthenticationProvider
                if ($AuthProto -eq "MD5") {
                    $authProvider = New-Object Lextm.SharpSnmpLib.Security.MD5AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
                }
                elseif ($AuthProto -eq "SHA") {
                    $authProvider = New-Object Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
                }
                
                $privacyProvider = New-SnmpV3PrivacyProvider -AuthProvider $authProvider -AuthProto $AuthProto -PrivProto $PrivProto -PrivPass $PrivPass
                
                $userObj = New-Object Lextm.SharpSnmpLib.Security.User (New-Object Lextm.SharpSnmpLib.OctetString $User), $privacyProvider
                $registry = New-Object Lextm.SharpSnmpLib.Security.UserRegistry
                $registry.Add($userObj) | Out-Null
                
                # 1 行ずつ (GetNext を繰り返して) 読む処理は、SnmpService.psm1 の Get-SnmpV3SubtreeRows にまとめてある
                # (このスクリプトの先頭で読み込んでいる)。読み終わりの判定と、読む行数の上限もそこで決めている。
                # 以前はここに同じ処理の写しがあり、200 行で黙って止めていたため、MAC アドレスを 200 個より多く覚えた
                # v3 のスイッチでは、MAC アドレスの表やポートの表が途中までしか読めず、構成図の線に親のポートの通信量が出なかった。
                # 結果は 1 行ずつ返るので、そのままこの関数の結果になる (途中で失敗したときは、そこまでの行が残る)
                Get-SnmpV3SubtreeRows -Endpoint $endpoint -RootOid $rootOid -User $User -PrivacyProvider $privacyProvider -Report $report -Registry $registry -Timeout $Timeout
            }
            catch {
                Write-Verbose "SNMPv3 Walk Error for ${IP}: $($_.ToString())"
            }
        }
        else {
            try {
                $results = New-Object Collections.Generic.List[Lextm.SharpSnmpLib.Variable]
                $versionEnum = if ($Version -eq "V1" -or $Version -eq "v1") { [Lextm.SharpSnmpLib.VersionCode]::V1 } else { [Lextm.SharpSnmpLib.VersionCode]::V2 }
                [Lextm.SharpSnmpLib.Messaging.Messenger]::Walk(
                    $versionEnum, 
                    $endpoint, 
                    $Community, 
                    $rootOid, 
                    $results, 
                    $Timeout, 
                    [Lextm.SharpSnmpLib.Messaging.WalkMode]::WithinSubtree
                ) | Out-Null
                
                foreach ($v in $results) {
                    New-Object PSObject -Property @{
                        OID  = $v.Id.ToString()
                        Data = $v.Data.ToString()
                    }
                }
            }
            catch {
                Write-Verbose "SNMPv2 Walk Error for ${IP}: $($_.ToString())"
            }
        }
    }

    # 機器 1 台に、その機器の SNMP の設定 (コミュニティ名・v2c / v3 の認証) で Walk する。読めなければ空の配列
    # 目的: SNMP の取得ループ (通信量・エラー数) と SNMP 詳細のループ (速度・隣接機器・無線・MAC アドレス表・ポート名) が、
    #   同じ設定の読み方を使い回すため。以前は問い合わせごとに 6〜7 行の同じ読み方と、認証情報を並べた長い呼び出しが
    #   書かれていて、v3 の項目を増やすときに直し漏れが起きやすかった。
    # 入力: ip = 機器の IP、oid = 読み始める項目の番号、timeout = 1 回の問い合わせを待つ時間 (ミリ秒)
    # 変更時の注意: SNMP の設定の項目を増やすときは、ここだけ直せばよい ($syncHash の表から読むので、呼び出し側は変えなくてよい)。
    function Invoke-DeviceWalk {
        param([string]$ip, [string]$oid, [int]$timeout = 2000)
        $comm = if ($syncHash.Community.ContainsKey($ip)) { $syncHash.Community[$ip] } else { 'public' }
        $version = if ($syncHash.SnmpVersion.ContainsKey($ip)) { $syncHash.SnmpVersion[$ip] } else { "v2c" }
        $user = if ($syncHash.SnmpUser.ContainsKey($ip)) { $syncHash.SnmpUser[$ip] } else { "" }
        $authProto = if ($syncHash.SnmpAuthProto.ContainsKey($ip)) { $syncHash.SnmpAuthProto[$ip] } else { "none" }
        $authPass = if ($syncHash.SnmpAuthPass.ContainsKey($ip)) { $syncHash.SnmpAuthPass[$ip] } else { "" }
        $privProto = if ($syncHash.SnmpPrivProto.ContainsKey($ip)) { $syncHash.SnmpPrivProto[$ip] } else { "none" }
        $privPass = if ($syncHash.SnmpPrivPass.ContainsKey($ip)) { $syncHash.SnmpPrivPass[$ip] } else { "" }
        return @(Invoke-SnmpWalkUnified -IP $ip -Community $comm -Version $version -User $user -AuthProto $authProto -AuthPass $authPass -PrivProto $privProto -PrivPass $privPass -OIDStart $oid -TimeOut $timeout -ErrorAction SilentlyContinue)
    }
}

# Dot-source the SNMP helpers script block in the main thread scope immediately
. ([scriptblock]::Create($snmpHelpersScript.ToString()))

# Define Session Directory immediately
$sessionTimestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$ReportsDir = Join-Path $rootDir "Reports"
$sessionDir = Join-Path $ReportsDir $sessionTimestamp
if (-not (Test-Path $sessionDir)) { New-Item -ItemType Directory -Path $sessionDir | Out-Null }

$syncHash.SessionDir = $sessionDir
$syncHash.SessionTimestamp = $sessionTimestamp

# Issue 8: debug.log ローテーション（起動時に1MBを超えていたらdebug_1.logにリネームして新規作成）
$debugLogPath = Join-Path $PSScriptRoot "debug.log"
try {
    if ((Test-Path $debugLogPath) -and (Get-Item $debugLogPath).Length -gt 1MB) {
        $debugLogArchive = Join-Path $PSScriptRoot "debug_1.log"
        if (Test-Path $debugLogArchive) { Remove-Item $debugLogArchive -Force -ErrorAction SilentlyContinue }
        Move-Item -Path $debugLogPath -Destination $debugLogArchive -Force -ErrorAction SilentlyContinue
        Write-Host "debug.log rotated to debug_1.log" -ForegroundColor Gray
    }
}
catch {}

# Issue 1: 古いセッションレポートの自動クリーンアップ（起動時に保持日数を超過した過去ログをパージ）
if ($syncHash.LogRetentionDays -gt 0) {
    try {
        Invoke-PurgeOldReports -reportsDirectory $ReportsDir -retentionDays $syncHash.LogRetentionDays -activeSessionDir $syncHash.SessionDir | Out-Null
    }
    catch {}
}

# 機器ごとの記録の入れ物 (履歴、統計、ログの CSV ファイル) を用意する。入力は機器の IP アドレス。
# 機器の追加や監視の再開のときに呼ばれる。すでにある入れ物は作り直さないので、くり返し呼んでも統計は消えない。
# 一時停止中の機器は、ログファイルを作らないために何もしない。
# 統計の入れ物 ($syncHash.Stats) を作るのは、この関数だけにしている。
#   Ping の処理は、ここで作る項目 (RecentResults など) が全部そろっている前提で書き込む。
#   以前は IP の変更の処理が項目の足りない入れ物を別に作っていて、監視を再開すると Ping の処理ごと止まっていた。
# 変更するときの注意: 統計の項目を増やすときは、ここに足す。ほかの場所で入れ物を作らないこと
function Initialize-DeviceLog {
    param([string]$ip)
    
    # 監視対象から一時停止されている機器の場合はログファイルを生成しない
    if ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip]) {
        return
    }
    
    if (-not $syncHash.History.ContainsKey($ip)) {
        $syncHash.History[$ip] = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    }
    
    if (-not $syncHash.Stats.ContainsKey($ip)) {
        $syncHash.Stats[$ip] = [hashtable]::Synchronized(@{
                Total            = 0
                Success          = 0
                Failed           = 0
                MinLat           = [double]::MaxValue
                MaxLat           = 0.0
                SumLat           = 0.0
                LatCount         = 0
                OutageStartTime  = $null  # オフライン開始日時 [DateTime]
                CurrentOutageSec = 0.0    # 現在継続中のオフライン時間（秒）
                MaxOutageSec     = 0.0    # 復帰完了した瞬断の中での最大時間（秒）
                Outage600msCount = 0      # 閾値1以上の瞬断回数
                Outage5sCount    = 0      # 閾値2以上の瞬断回数
                OutageEvents     = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new()) # 瞬断発生履歴明細
                RecentResults    = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new()) # 直近30回の結果(1/0)
                RecentLatencies  = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new()) # 直近30回の遅延
                PacketLossRate   = 0.0    # 直近パケットロス率 (%)
                Jitter           = 0.0    # 直近ジッター (ms)
                JitterSum        = 0.0    # セッション累計ジッター合計（平均算出用）
                JitterCount      = 0      # セッション累計ジッター計測回数
                PreviousStatus   = "Initial"
                OfflineNotified  = $false  # 障害通知 (Webhook/メール) を実際に送ったか。送った機器にだけ復旧通知を送る
                PendingOfflineAlert = $false  # 通知を保留中 (親機器の障害での抑止中や、起動直後の待ち時間中)。条件がそろっても止まったままなら、その時点で通知する
                InitialDown      = $false     # 監視を始めた時点で止まっていた機器か (保留中の通知の文を変えるために覚えておく)
})
    }
    
    if ($syncHash.LoggingEnabled -eq $false) {
        return
    }
    
    $safeIp = $ip -replace '[\\/:*?"<>|]', '_'
    $csvPath = Join-Path $syncHash.SessionDir "${safeIp}.csv"
    if (-not (Test-Path $csvPath)) {
        $header = "タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms`r`n"
        try {
            [System.IO.File]::WriteAllText($csvPath, $header, [System.Text.Encoding]::GetEncoding(932))
        }
        catch {
            Write-Host "Error creating CSV log for $($ip): $($_.Exception.Message)" -ForegroundColor Red
        }
    }
}

# Helper: Safe CSV export with retries to prevent lock contention
function Safe-ExportCsv {
    param($Data, $Path, [switch]$Append)
    $retry = 0
    while ($retry -lt 5) {
        try {
            if ($Append) {
                $Data | Export-Csv -Path $Path -Append -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
            }
            else {
                $Data | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8 -ErrorAction Stop
            }
            return $true
        }
        catch {
            $retry++
            Start-Sleep -Milliseconds (100 * $retry)
        }
    }
    Write-Host "Failed to write to $Path after 5 retries." -ForegroundColor Red
    return $false
}

# Initialize logs for existing devices
Write-Host "Initializing logs for $($syncHash.Devices.Count) devices..." -ForegroundColor Cyan
foreach ($ip in $syncHash.Devices) {
    Initialize-DeviceLog -ip $ip
}

# 【落ちる前の、通知の状態を引き継ぐ】
# 目的: サーバーが異常終了して見張り (Watchdog) に再起動されたとき、
#   同じ障害を 2 度通知せず、復旧はきちんと通知し、まだ送れていなかった通知も送るため。
# 正しく終了したときはファイルを消しているので、ふだんの起動では何も引き継がれない (止まっている機器は通知される)。
# 変更するときの注意: 監視のスレッドを始める前に行うこと (始めたあとだと、引き継ぐ前の状態で通知が出てしまう)
$alertStatePath = Get-AlertStatePath -ReportsDirectory $ReportsDir
$syncHash.AlertStatePath = $alertStatePath
try {
    $restoredAlerts = Restore-AlertState -Shared $syncHash -Saved (Read-AlertState -Path $alertStatePath)
    if ($restoredAlerts.Devices -gt 0 -or $restoredAlerts.Queue -gt 0) {
        Write-Host "Restored alert state: $($restoredAlerts.Devices) notified device(s), $($restoredAlerts.Queue) unsent notification(s)." -ForegroundColor Cyan
    }
}
catch { Write-Host "Could not restore the alert state: $($_.Exception.Message)" -ForegroundColor Yellow }

# ─────────────────────────────────────────
# 1. Start background PING runspace (1s loop)
# ─────────────────────────────────────────
$runspace = [runspacefactory]::CreateRunspace()
$runspace.ApartmentState = "STA"
$runspace.ThreadOptions = "ReuseThread"
$runspace.Open()
$runspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$pingScript = {
    # 依存モジュールの明示的インポート（独立 Runspace スコープ保護）
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\PingEngine.psm1") -DisableNameChecking -Force -ErrorAction SilentlyContinue
    # 通知するかどうかの判定と、待ち行列へ入れる処理。送るのは別のスレッド ($alertSendScript) なので、監視は待たされない
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\AlertDelivery.psm1") -DisableNameChecking -Force -ErrorAction SilentlyContinue
    $startupGraceSec = Get-StartupGraceSeconds

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastSlowPingTime = [DateTime]::MinValue
    $lastArpCheckTime = [DateTime]::MinValue
    # 超高速モードの低頻度Ping (5秒ごと) は次サイクル以降に結果を回収する (100msループを待たせない)
    $pendingSlowPings = @{}
    # 統計の更新でエラーになった機器の IP。debug.log へは機器ごとに最初の 1 回だけ書くために使う (下の「統計の更新」の catch)
    $statsErrorLogged = @{}

    while ($syncHash.Running) {
        $syncHash.LastPingLoopUtc = [DateTime]::UtcNow
        if ($syncHash.PollInterval -lt 0) {
            Start-Sleep -Seconds 2
            continue
        }
        $sw.Restart()
        $devices = $syncHash.Devices
        if ($null -eq $devices -or $devices.Count -eq 0) {
            Start-Sleep -Milliseconds 1000
            continue
        }

        # Ultra-high-frequency mode (PollInterval <= 100ms): Dual-Rate Monitoring
        $isUltraHighFreq = ($syncHash.PollInterval -gt 0 -and $syncHash.PollInterval -le 100)
        $ultraTargets = if ($isUltraHighFreq -and $syncHash.HighFreqTargetIps) {
            @($syncHash.HighFreqTargetIps -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' } | Select-Object -First 2)
        }
        else { @() }

        $now = [DateTime]::Now
        # In ultra-high-freq mode, non-target devices are polled at low-rate interval (5.0 seconds = 5000ms)
        $isSlowPingDue = ($isUltraHighFreq -and ($now - $lastSlowPingTime).TotalMilliseconds -ge 5000)
        if ($isSlowPingDue -or -not $isUltraHighFreq) {
            $lastSlowPingTime = $now
        }

        # 起動直後の待ち時間の中か。この間は、監視を始めた時点で止まっている機器の通知を待つ
        # (PC の起動直後はネットワークがまだつながっておらず、全部の機器が止まって見えることがあるため)
        $inStartupGrace = ([DateTime]::UtcNow - $syncHash.StartTime).TotalSeconds -lt $startupGraceSec
        # この回で「監視を始めた時点で止まっていた」と通知する機器。回の最後に、まとめて 1 通にする
        $initialDownNow = [System.Collections.Generic.List[object]]::new()

        # Initiate asynchronous ping for devices
        $dataSize = if ($syncHash.PingDataSize) { [int]$syncHash.PingDataSize } else { 32 }
        $pingBuffer = [byte[]]::new($dataSize)

        $tasks = foreach ($ip in $devices) {
            # Disabled by user in configuration
            if ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip]) {
                [PSCustomObject]@{
                    IP = $ip; Ping = $null; Task = $null; Error = $false; Skipped = $true; KeepExisting = $false
                }
                continue
            }

            # Dual-rate filtering in ultra-high-frequency mode
            if ($isUltraHighFreq) {
                $isTarget = ($ultraTargets.Count -gt 0 -and $ip -in $ultraTargets)
                if (-not $isTarget -and (-not $isSlowPingDue -or $pendingSlowPings.ContainsKey($ip))) {
                    # Non-target device not due for slow ping: keep existing state without rewriting as Paused
                    [PSCustomObject]@{
                        IP = $ip; Ping = $null; Task = $null; Error = $false; Skipped = $true; KeepExisting = $true
                    }
                    continue
                }
            }

            $pingTimeoutMs = if ($isUltraHighFreq) {
                if ($ultraTargets.Count -gt 0 -and $ip -in $ultraTargets) {
                    [math]::Max(80, $syncHash.PollInterval)
                }
                else {
                    1000
                }
            }
            else {
                [math]::Min(1000, [math]::Max(200, $syncHash.PollInterval))
            }

            # ── TCPポート死活監視 または ICMP Ping の切り替え ──
            $isTcpCheck = ($syncHash.CheckType.ContainsKey($ip) -and $syncHash.CheckType[$ip] -eq "tcp" -and $syncHash.Port.ContainsKey($ip) -and $syncHash.Port[$ip] -gt 0)
            if ($isTcpCheck) {
                $targetPort = [int]$syncHash.Port[$ip]
                try {
                    # 非同期に接続し、接続が終わった時点の所要時間 (ms) を結果として受け取る (失敗は -1)
                    # (以前の Task.Factory.FromAsync($tcpClient.BeginConnect, ...) は PowerShell では引数を合わせられず
                    #  必ず失敗し、TCP 監視の機器は常に「Error/Failed」になっていた)
                    $task = [NdmTcpProbe]::ConnectTimed($ip, $targetPort)
                    [PSCustomObject]@{
                        IP = $ip; Ping = $null; TcpClient = $null; Task = $task; Stopwatch = $null; IsTcp = $true; Port = $targetPort; Error = $false; Skipped = $false; KeepExisting = $false
                    }
                }
                catch {
                    [PSCustomObject]@{
                        IP = $ip; Ping = $null; TcpClient = $null; Task = $null; Stopwatch = $null; IsTcp = $true; Port = $targetPort; Error = $true; Skipped = $false; KeepExisting = $false
                    }
                }
                continue
            }

            $ping = [System.Net.NetworkInformation.Ping]::new()
            try {
                $task = $ping.SendPingAsync($ip, $pingTimeoutMs, $pingBuffer)
                [PSCustomObject]@{
                    IP = $ip; Ping = $ping; TcpClient = $null; Task = $task; Stopwatch = $null; IsTcp = $false; Port = 0; Error = $false; Skipped = $false; KeepExisting = $false
                }
            }
            catch {
                [PSCustomObject]@{
                    IP = $ip; Ping = $ping; TcpClient = $null; Task = $null; Stopwatch = $null; IsTcp = $false; Port = 0; Error = $true; Skipped = $false; KeepExisting = $false
                }
            }
        }

        # 超高速モード: 対象外機器の低頻度Ping (タイムアウト1000ms) は保留リストへ移し、
        # 100msループをブロックせずに完了したものから後続サイクルで回収する
        if ($isUltraHighFreq) {
            $cycleTasks = [System.Collections.Generic.List[object]]::new()
            foreach ($t in @($tasks)) {
                if ($null -ne $t.Task -and -not ($ultraTargets.Count -gt 0 -and $t.IP -in $ultraTargets)) {
                    $pendingSlowPings[$t.IP] = @{ Item = $t; StartedAt = [DateTime]::UtcNow }
                }
                else {
                    $cycleTasks.Add($t)
                }
            }
            $tasks = $cycleTasks
        }
        elseif ($pendingSlowPings.Count -gt 0) {
            # 通常モードへ戻った場合は保留分を破棄 (今サイクルで改めて全機器をPing済み)
            foreach ($p in $pendingSlowPings.Values) {
                try { if ($null -ne $p.Item.Ping) { $p.Item.Ping.Dispose() } } catch {}
                try { if ($null -ne $p.Item.TcpClient) { $p.Item.TcpClient.Close(); $p.Item.TcpClient.Dispose() } } catch {}
            }
            $pendingSlowPings.Clear()
        }

        # Wait for all active pings to complete (up to PollInterval or 1000ms)
        $waitTimeout = if ($isUltraHighFreq) { [math]::Max(80, $syncHash.PollInterval) } else { if ($syncHash.PollInterval -gt 0) { $syncHash.PollInterval } else { 1000 } }
        $validTasks = @($tasks | Where-Object { $null -ne $_.Task })
        if ($validTasks.Count -gt 0) {
            try {
                $taskArray = [System.Threading.Tasks.Task[]]($validTasks.Task)
                [System.Threading.Tasks.Task]::WaitAll($taskArray, $waitTimeout) | Out-Null
            }
            catch { }
            # Issue 4: 未完了タスクをさらに短時間待機してからDisposeし、リソースリークを防ぐ
            # (機器ごとに50ms待つと台数分ループが止まるため、未完了分をまとめて最大50msだけ待機)
            $unfinished = @($validTasks | Where-Object { -not $_.Task.IsCompleted })
            if ($unfinished.Count -gt 0) {
                try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]($unfinished.Task), 50) | Out-Null } catch { }
            }
        }

        # 保留中の低頻度Pingのうち、完了したもの (またはTCP接続が1.5秒を超えたもの) を今サイクルで処理する
        if ($isUltraHighFreq -and $pendingSlowPings.Count -gt 0) {
            $collected = [System.Collections.Generic.List[object]]::new($tasks)
            foreach ($pIp in @($pendingSlowPings.Keys)) {
                $p = $pendingSlowPings[$pIp]
                if ($p.Item.Task.IsCompleted -or ([DateTime]::UtcNow - $p.StartedAt).TotalMilliseconds -ge 1500) {
                    $collected.Add($p.Item)
                    $pendingSlowPings.Remove($pIp)
                }
            }
            $tasks = $collected
        }

        # Process results
        foreach ($t in $tasks) {
            $ip = $t.IP
            if ($t.KeepExisting) {
                # Non-target during dual-rate intermediate cycle: keep last status without modification
                continue
            }

            $reply = $null
            $chkType = if ($t.IsTcp) { "tcp" } else { "icmp" }
            if ($t.Skipped) {
                $syncHash.Status[$ip] = @{ status = "Paused"; rawStatus = "Paused"; latency = $null; checkType = $chkType; port = $t.Port; timestamp = (Get-Date).ToUniversalTime().ToString("o") }
                continue
            }
            elseif ($t.Error) {
                $syncHash.Status[$ip] = @{ status = "Error"; rawStatus = "Failed"; latency = $null; checkType = $chkType; port = $t.Port; timestamp = (Get-Date).ToUniversalTime().ToString("o") }
            }
            else {
                if ($t.IsTcp) {
                    if ($t.Task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $t.Task.Result -ge 0) {
                        $status = "Success"
                        $latency = [math]::Max(1, [int]$t.Task.Result)
                    }
                    else {
                        $status = "Failed"
                        $latency = $null
                    }
                    try { $t.TcpClient.Close(); $t.TcpClient.Dispose() } catch {}
                }
                else {
                    if ($t.Task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
                        $reply = $t.Task.Result
                    }
                    $status = if ($reply -and $reply.Status -eq 'Success') { "Success" } else { "Failed" }
                    $latency = if ($status -eq "Success") { $reply.RoundtripTime } else { $null }
                }

                # ── 2段階ステータス判定 (Success / Warning / Failed) ──
                $stObj = $syncHash.Stats[$ip]
                $evalStatus = $status
                if ($null -ne $stObj) {
                    if ($status -eq "Success") {
                        $stObj.ConsecutiveFails = 0
                    }
                    else {
                        if ($null -eq $stObj.ConsecutiveFails) { $stObj.ConsecutiveFails = 0 }
                        $stObj.ConsecutiveFails = $stObj.ConsecutiveFails + 1
                    }
                    $latVal = if ($latency) { [double]$latency } else { 0.0 }
                    $warnThresh = if ($syncHash.LatencyWarningMs) { $syncHash.LatencyWarningMs } else { 80 }
                    $failThresh = if ($syncHash.ConsecutiveFailThresh) { $syncHash.ConsecutiveFailThresh } else { 2 }
                    $lossThresh = if ($syncHash.LossWarningThreshPercent) { [double]$syncHash.LossWarningThreshPercent } else { 5.0 }
                    $jitThresh = if ($syncHash.JitterWarningThreshMs) { [double]$syncHash.JitterWarningThreshMs } else { 20.0 }
                    $curLossRate = if ($null -ne $stObj.RecentResults -and $stObj.RecentResults.Count -gt 0) { $fCnt = $(if ($status -eq "Success") { 0 } else { 1 }); foreach ($r in $stObj.RecentResults) { if ($r -eq 0) { $fCnt++ } }; [math]::Round(($fCnt / [math]::Max(25, ($stObj.RecentResults.Count + 1))) * 100, 1) } elseif ($null -ne $stObj.PacketLossRate) { [double]$stObj.PacketLossRate } else { 0.0 }
                    $curJitter = if ($null -ne $stObj.Jitter) { [double]$stObj.Jitter } else { 0.0 }
                    try {
                        $evalStatus = Evaluate-DeviceStatus -isSuccess ($status -eq "Success") -latencyMs $latVal -consecutiveFails $stObj.ConsecutiveFails -latencyWarningMs $warnThresh -consecutiveFailThresh $failThresh -packetLossRate $curLossRate -lossWarningThreshPercent $lossThresh -jitterMs $curJitter -jitterWarningThreshMs $jitThresh
                    }
                    catch {
                        $evalStatus = $status
                    }
                }

                $syncHash.Status[$ip] = @{
                    status    = $evalStatus
                    rawStatus = $status
                    latency   = $latency
                    checkType = $chkType
                    port      = $t.Port
                    timestamp = (Get-Date).ToUniversalTime().ToString("o")
                }
            }

            # Record history as plain CSV string
            $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            $st = if ($syncHash.Status[$ip].status) { [string]$syncHash.Status[$ip].status } else { 'Unknown' }
            $lat = if ($syncHash.Status[$ip].latency -ne $null) { [string]$syncHash.Status[$ip].latency } else { '' }
            # 帯域_Mbps 列は常時の計測手段がないので「-」のまま残す (過去の CSV と列の並びをそろえるため)
            $bw = '-'

            # Outage duration for this record: 0 when online, current elapsed seconds when offline
            $outageSec = ''
            $statsNow = $syncHash.Stats[$ip]
            if ($null -ne $statsNow) {
                if ($st -eq 'Failed' -or $st -eq 'Error') {
                    $outageSec = if ($null -ne $statsNow.OutageStartTime) {
                        [math]::Round([math]::Max(0.0, ((Get-Date) - $statsNow.OutageStartTime).TotalSeconds), 1)
                    }
                    elseif ($statsNow.CurrentOutageSec -gt 0) {
                        [math]::Round($statsNow.CurrentOutageSec, 1)
                    }
                    else { 0.0 }
                }
                else {
                    $outageSec = ''   # empty = normal (online)
                }
            }

            $txStr = "-"; $rxStr = "-"
            if ($syncHash.Traffic.ContainsKey($ip) -and $null -ne $syncHash.Traffic[$ip]) {
                $txStr = [string]$syncHash.Traffic[$ip].tx
                $rxStr = [string]$syncHash.Traffic[$ip].rx
            }

            # Jitter for this record (ms) — calculated from recent 30 latency samples
            $jitterVal = if ($null -ne $statsNow -and $null -ne $statsNow.Jitter -and $statsNow.Jitter -gt 0) {
                [math]::Round($statsNow.Jitter, 2)
            }
            else { '' }

            $csvLine = "`"$ts`",`"$ip`",`"$st`",`"$lat`",`"$bw`",`"$txStr`",`"$rxStr`",`"$outageSec`",`"$jitterVal`""
            if ($syncHash.History.ContainsKey($ip)) {
                $historyQueue = $syncHash.History[$ip]
                $null = $historyQueue.Add($csvLine)
                # ドライブへの書き込みが止まったままだと保存処理側の上限が働かないので、ここでも古い記録を捨てて増えすぎを防ぐ
                if ($historyQueue.Count -gt 5500) {
                    [System.Threading.Monitor]::Enter($historyQueue.SyncRoot)
                    try { $historyQueue.RemoveRange(0, $historyQueue.Count - 5000) }
                    finally { [System.Threading.Monitor]::Exit($historyQueue.SyncRoot) }
                }
            }

            # Update stats
            $stats = $syncHash.Stats[$ip]
            if ($null -ne $stats) {
                [System.Threading.Monitor]::Enter($stats.SyncRoot)
                try {
                    $stats.Total = $stats.Total + 1
                    $devName = if ($syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
                    
                    # Track Recent Results (max 30 samples) - use RemoveRange for O(1) efficiency
                    $resVal = if ($status -eq "Success") { 1 } else { 0 }
                    $null = $stats.RecentResults.Add($resVal)
                    $excess = $stats.RecentResults.Count - 30
                    if ($excess -gt 0) { $stats.RecentResults.RemoveRange(0, $excess) }
                    
                    # Calculate Packet Loss Rate %
                    if ($stats.RecentResults.Count -gt 0) {
                        $failedRecent = 0
                        foreach ($r in $stats.RecentResults) { if ($r -eq 0) { $failedRecent++ } }
                        $stats.PacketLossRate = [math]::Round(($failedRecent / $stats.RecentResults.Count) * 100, 1)
                    }

                    # Dependency Check: is alert suppressed because all parent devices are offline?
                    $isSuppressed = $false
                    if ($syncHash.EnableParentSuppression -and $syncHash.ConnectedTo.ContainsKey($ip)) {
                        $parentStr = [string]$syncHash.ConnectedTo[$ip]
                        if (![string]::IsNullOrWhiteSpace($parentStr)) {
                            # 親が IP のないハブのときは、ハブの上の IP のある機器を親として判定する
                            # (例: スイッチ → ハブ → カメラ なら、スイッチが止まったときにカメラの通知を止める)。
                            # Resolve-ParentDeviceIps は PingEngine.psm1 にあり、このスレッドの先頭で読み込んでいる。
                            # 上に IP のある機器がいないハブだけが親なら、一覧は空になり、通知は止めない。
                            # 注意: 結果を @() で包まないこと (関数が「,配列」で返すので、包むと配列の中に配列が入り、数が 1 になる)
                            $parentIps = Resolve-ParentDeviceIps -ParentIds ($parentStr -split ',') -Hubs $syncHash.Hubs
                            if ($parentIps.Count -gt 0) {
                                # 親が「障害 (Failed/Error/Offline)」と確認できた場合だけ抑制する
                                # (以前は Warning・Paused・削除済みの親も「ダウン」扱いになり、子機器の本物の障害通知が出なかった)
                                $allParentsDown = $true
                                foreach ($pIp in $parentIps) {
                                    $pSt = if ($syncHash.Status.ContainsKey($pIp)) { [string]$syncHash.Status[$pIp].status } else { "" }
                                    if ($pSt -notin @("Failed", "Error", "Offline")) {
                                        $allParentsDown = $false
                                        break
                                    }
                                }
                                if ($allParentsDown) {
                                    $isSuppressed = $true
                                }
                            }
                        }
                    }
                    if ($syncHash.Status.ContainsKey($ip)) {
                        $syncHash.Status[$ip].isSuppressed = $isSuppressed
                    }

                    if ($syncHash.Status[$ip].rawStatus -eq "Success") {
                        # Webhook & Email on recovery (Offline -> Online)
                        # 障害通知を送った機器にだけ復旧通知を送る (親機器ダウンで障害通知を抑止した子機器まで
                        # 親の復旧時に一斉に「復旧」を送り、抑止したはずの通知の嵐になっていた)
                        if ($stats.PreviousStatus -eq "Failed" -and $stats.OfflineNotified) {
                            $null = Add-AlertNotification -Shared $syncHash -DeviceName $devName -Ip $ip -EventType "online" -Details "正常に応答が復旧しました。" `
                                -Subject "[復旧通知] ネットワーク機器 $devName ($ip) がオンラインに復旧しました" `
                                -Body "ネットワーク機器 $devName ($ip) のPing応答が正常に復旧しました。"
                        }
                        $stats.PreviousStatus = "Success"
                        $stats.OfflineNotified = $false
                        $stats.PendingOfflineAlert = $false
                        $stats.InitialDown = $false

                        # Device recovered from offline: finalize outage duration & check thresholds
                        if ($null -ne $stats.OutageStartTime -or $stats.CurrentOutageSec -gt 0) {
                            $endTime = Get-Date
                            $startTime = if ($null -ne $stats.OutageStartTime) { $stats.OutageStartTime } else { $endTime.AddSeconds(-$stats.CurrentOutageSec) }
                            $outageDurationSec = [math]::Max(0.0, ($endTime - $startTime).TotalSeconds)
                            $durationMs = [math]::Round($outageDurationSec * 1000, 0)
                            
                            # Update max outage only on successful recovery
                            if ($outageDurationSec -gt $stats.MaxOutageSec) {
                                $stats.MaxOutageSec = $outageDurationSec
                            }
                            
                            # Count thresholds upon recovery
                            $thresh1Sec = [double]$syncHash.OutageThresh1Ms / 1000.0
                            $thresh2Sec = [double]$syncHash.OutageThresh2Ms / 1000.0
                            $isThresh1 = ($outageDurationSec -ge $thresh1Sec)
                            $isThresh2 = ($outageDurationSec -ge $thresh2Sec)
                            
                            if ($isThresh1) { $stats.Outage600msCount = $stats.Outage600msCount + 1 }
                            if ($isThresh2) { $stats.Outage5sCount = $stats.Outage5sCount + 1 }

                            # 規定閾値1以上の瞬断イベントを明細として記録（最大200件まで保持）
                            if ($isThresh1 -or $isThresh2) {
                                $categoryLabel = if ($isThresh2) {
                                    if ($syncHash.OutageThresh2Ms -ge 1000) { "$([int]($syncHash.OutageThresh2Ms/1000))s以上 (重大)" } else { "$($syncHash.OutageThresh2Ms)ms以上" }
                                }
                                else {
                                    "$($syncHash.OutageThresh1Ms)ms以上"
                                }
                                $ev = @{
                                    StartTime  = $startTime.ToString("yyyy-MM-dd HH:mm:ss")
                                    EndTime    = $endTime.ToString("yyyy-MM-dd HH:mm:ss")
                                    DurationMs = $durationMs
                                    Category   = $categoryLabel
                                }
                                if ($null -eq $stats.OutageEvents) {
                                    $stats.OutageEvents = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
                                }
                                [System.Threading.Monitor]::Enter($stats.OutageEvents.SyncRoot)
                                try {
                                    if ($stats.OutageEvents.Count -ge 200) { $stats.OutageEvents.RemoveAt(0) }
                                    $null = $stats.OutageEvents.Add($ev)
                                }
                                finally {
                                    [System.Threading.Monitor]::Exit($stats.OutageEvents.SyncRoot)
                                }
                            }
                            
                            # Reset current outage tracking
                            $stats.OutageStartTime = $null
                            $stats.CurrentOutageSec = 0.0
                        }
                        $stats.Success = $stats.Success + 1
                        if ($syncHash.Status[$ip].latency -ne $null) {
                            $latVal = [double]$syncHash.Status[$ip].latency
                            if ($latVal -lt $stats.MinLat) {
                                $stats.MinLat = $latVal
                            }
                            if ($latVal -gt $stats.MaxLat) {
                                $stats.MaxLat = $latVal
                            }
                            $stats.SumLat = $stats.SumLat + $latVal
                            $stats.LatCount = $stats.LatCount + 1

                            # 直近 30 回の遅延を覚えておき、ジッター (隣り合う遅延の差の絶対値の平均) を計算する
                            $null = $stats.RecentLatencies.Add($latVal)
                            $excessLat = $stats.RecentLatencies.Count - 30
                            if ($excessLat -gt 0) { $stats.RecentLatencies.RemoveRange(0, $excessLat) }
                            if ($stats.RecentLatencies.Count -ge 2) {
                                $diffSum = 0.0
                                for ($idx = 1; $idx -lt $stats.RecentLatencies.Count; $idx++) {
                                    $diffSum += [math]::Abs([double]$stats.RecentLatencies[$idx] - [double]$stats.RecentLatencies[$idx - 1])
                                }
                                $stats.Jitter = [math]::Round($diffSum / ($stats.RecentLatencies.Count - 1), 2)
                                $stats.JitterSum = $stats.JitterSum + $stats.Jitter
                                $stats.JitterCount = $stats.JitterCount + 1
                            }
                        }
                    }
                    elseif ($syncHash.Status[$ip].rawStatus -ne "Success") {
                        # 障害の通知。通知するか・保留するかの決まりは AlertDelivery.psm1 の Get-OfflineAlertAction にある
                        # (親の機器の障害での抑止、起動時に止まっている機器、起動直後の待ち時間を、まとめて判断する)
                        if ($st -eq "Failed" -or $st -eq "Error") {
                            $alertAction = Get-OfflineAlertAction -PreviousStatus ([string]$stats.PreviousStatus) -Pending ([bool]$stats.PendingOfflineAlert) -InitialDown ([bool]$stats.InitialDown) -InGrace $inStartupGrace -IsSuppressed $isSuppressed
                            if ($alertAction -eq "send") {
                                $stats.OfflineNotified = $true
                                $stats.PendingOfflineAlert = $false
                                $null = Add-AlertNotification -Shared $syncHash -DeviceName $devName -Ip $ip -EventType "offline" -Details "Ping応答が途絶しました。" `
                                    -Subject "[障害検知] ネットワーク機器 $devName ($ip) がオフラインになりました" `
                                    -Body "ネットワーク機器 $devName ($ip) のPing応答が途絶しました。"
                            }
                            elseif ($alertAction -eq "sendInitial") {
                                $stats.OfflineNotified = $true
                                $stats.PendingOfflineAlert = $false
                                $stats.InitialDown = $false
                                $initialDownNow.Add(@{ Ip = $ip; Name = $devName })
                            }
                            elseif ($alertAction -eq "hold") {
                                if ($stats.PreviousStatus -ne "Success" -and $stats.PreviousStatus -ne "Failed") { $stats.InitialDown = $true }
                                if (-not $stats.PendingOfflineAlert) {
                                    $stats.PendingOfflineAlert = $true
                                    if ($isSuppressed) { Write-Host "Alert suppressed for $ip (Parent device is down)" -ForegroundColor Yellow }
                                }
                            }
                        }
                        if ($st -eq "Failed" -or $st -eq "Error") { $stats.PreviousStatus = "Failed" }

                        $stats.Failed = $stats.Failed + 1
                        
                        # Start or accumulate outage duration (do not update MaxOutageSec until recovery)
                        if ($null -eq $stats.OutageStartTime) {
                            $stats.OutageStartTime = Get-Date
                            $pollSec = if ($syncHash.PollInterval -gt 0) { [double]$syncHash.PollInterval / 1000.0 } else { 1.0 }
                            $stats.CurrentOutageSec = $pollSec
                        }
                        else {
                            $stats.CurrentOutageSec = ((Get-Date) - $stats.OutageStartTime).TotalSeconds
                        }
                    }
                }
                catch {
                    # 【1 台の統計の更新に失敗しても、ほかの機器の監視は続ける】
                    # 以前はここに catch が無く、1 台の統計のエラー (入れ物の項目が足りないなど) が Ping の処理の外まで伝わり、
                    #   処理そのものが終わっていた。そうなると全部の機器の状態の更新と障害の通知が止まり、
                    #   Watchdog がサーバーを再起動するまで戻らなかった。
                    # ここで受け止めるので、失敗した機器のこの回の統計が 1 回分抜けるだけで、次の機器へ進む。
                    # 同じ機器のエラーは最初の 1 回だけ debug.log に書く (毎秒同じ行が増え続けないようにするため)。
                    # 変更するときの注意: ここで throw し直さないこと。統計の入れ物は Initialize-DeviceLog だけで作ること
                    if (-not $statsErrorLogged.ContainsKey($ip)) {
                        $statsErrorLogged[$ip] = $true
                        try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Ping stats update error for ${ip} (monitoring continues): $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
                    }
                }
                finally {
                    [System.Threading.Monitor]::Exit($stats.SyncRoot)
                }
            }
            if ($null -ne $t.Ping) {
                try { $t.Ping.Dispose() } catch {}
            }
        }

        # 監視を始めた時点で止まっていた機器を、1 通にまとめて通知する
        if ($initialDownNow.Count -gt 0) {
            try {
                $notice = New-StartupOfflineNotice -Devices $initialDownNow.ToArray()
                $null = Add-AlertNotification -Shared $syncHash -DeviceName $notice.deviceName -Ip $notice.ip -EventType "offline" -Details $notice.details -Subject $notice.subject -Body $notice.body
            }
            catch { try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Startup offline notice error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {} }
        }

        # Record last ping loop timestamp for external watchdog health checking
        $syncHash.LastPingLoopUtc = [DateTime]::UtcNow

        $elapsed = $sw.ElapsedMilliseconds
        $targetInterval = if ($syncHash.PollInterval -gt 0) { $syncHash.PollInterval } else { 1000 }
        $sleepTime = $targetInterval - $elapsed
        if ($sleepTime -gt 0) {
            Start-Sleep -Milliseconds $sleepTime
        }
    }
}
$pipeline = $runspace.CreatePipeline()
$null = $pipeline.Commands.AddScript($pingScript)
$asyncResult = $pipeline.InvokeAsync()

# ─────────────────────────────────────────
# 1a. 通知の送信 Runspace (0.5 秒ごと)
# 目的: 待ち行列 ($syncHash.AlertDelivery) の通知を、送れるまで送り直す。
# 結果: 送れていないときは、画面に出す知らせを $syncHash.AlertIssues に入れる (/api/status の _recording で画面へ渡す)。
#       送れなかった理由と、送れるようになったことは、debug.log に残す。
# なぜ専用の Runspace か: 送り先の返事を待つ間 (最大で数秒) も、監視と記録を止めないため。
#       1 本だけにしているのは、送る順番を守るため (「復旧」が「障害」より先に届かないように)。
# 変更するときの注意: 送る順番・送り直す間隔・あきらめる条件は AlertDelivery.psm1 にある。ここは設定を読んで送ることだけを行う。
#       送り先の URL やパスワードは、送るたびに今の設定を読むこと (設定を直したら、たまっていた通知もそのまま送れるように)。
# ─────────────────────────────────────────
$alertRunspace = [runspacefactory]::CreateRunspace()
$alertRunspace.ApartmentState = "STA"
$alertRunspace.ThreadOptions = "ReuseThread"
$alertRunspace.Open()
$alertRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)
$alertSendScript = {
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\AlertManager.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\AlertDelivery.psm1") -DisableNameChecking -ErrorAction SilentlyContinue

    # 1 通を送る。結果は @{ Ok; StatusCode; Error }
    $sendOne = {
        param($item)
        if ($item.channel -eq "webhook") {
            $details = Get-AlertTextWithDelay -Text $item.details -CreatedUtc $item.createdUtc -NowUtc ([DateTime]::UtcNow)
            return (Send-WebhookNotification -url $syncHash.WebhookUrl -deviceName $item.deviceName -ip $item.ip -eventType $item.eventType -details $details -severity $item.severity -occurredAt $item.occurredAt -Detailed)
        }
        $body = Get-AlertTextWithDelay -Text $item.body -CreatedUtc $item.createdUtc -NowUtc ([DateTime]::UtcNow)
        return (Send-EmailNotification -smtpHost $syncHash.SmtpHost -smtpPort $syncHash.SmtpPort -useSsl $syncHash.SmtpSsl -smtpUser $syncHash.SmtpUser -smtpPass $syncHash.SmtpPass -from $syncHash.SmtpFrom -to $syncHash.SmtpTo -subject $item.subject -body "$body`n発生時刻: $($item.occurredAt)" -Detailed)
    }
    $writeLogs = {
        param($logs)
        foreach ($line in @($logs)) {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [ALERT] $line`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
    }

    while ($syncHash.Running) {
        try {
            $syncHash.AlertDelivery.LastLoopUtc = [DateTime]::UtcNow
            $logs = Invoke-AlertDeliveryPass -Shared $syncHash -Send $sendOne
            $syncHash.AlertIssues = Get-AlertDeliveryIssues -State $syncHash.AlertDelivery
            & $writeLogs $logs
        }
        catch { & $writeLogs @("通知の送信の処理でエラーが起きました (処理は続けます): $($_.Exception.Message)") }
        Start-Sleep -Milliseconds 500
    }
    # 終了するとき: 残っている通知を、待ち時間を無視して 1 回だけ送ってみる (終了の直前に起きた障害を、できるだけ届けるため)
    try { & $writeLogs (Invoke-AlertDeliveryPass -Shared $syncHash -Send $sendOne -Force) } catch {}
}
$alertPipeline = $alertRunspace.CreatePipeline()
$null = $alertPipeline.Commands.AddScript($alertSendScript)
$alertPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 1b. 記録ファイル書き込み専用 Runspace (CSV ログ: 10秒ごと / 統計チェックポイント: 60秒ごと)
# 以前は Ping 監視ループの中でファイルに書き込んでいたため、保存先のドライブ (Google ドライブの同期フォルダ等) が
# 書き込みで止まると Ping 監視そのものが止まり、障害の検知・通知もできなくなっていた。
# 書き込みを別スレッドに分け、ドライブが止まっても Ping 監視は動き続けるようにする。
# ─────────────────────────────────────────
$diskWriterRunspace = [runspacefactory]::CreateRunspace()
$diskWriterRunspace.ApartmentState = "STA"
$diskWriterRunspace.ThreadOptions = "ReuseThread"
$diskWriterRunspace.Open()
$diskWriterRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)
$diskWriterScript = {
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\ObrStatus.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    # 通知の状態 (通知済みの機器と、まだ送れていない通知) をファイルに残す処理。記録のドライブが止まっていると待たされるので、
    # 監視や通知の送信のスレッドではなく、記録のスレッドで行う
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\AlertDelivery.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    $lastAlertStateTime = [DateTime]::Now
    $lastAlertSaveTime = [DateTime]::Now
    $lastAlertStateText = ""
    $alertStateErrorLogged = $false
    $lastObrFlushTime = [DateTime]::Now
    $lastFlushTime = [DateTime]::Now
$lastCheckpointTime = [DateTime]::Now   # 60秒ごとに Stats を _checkpoint.json へ保存
    $sjisEncoding = [System.Text.Encoding]::GetEncoding(932)
    while ($syncHash.Running) {
        # Real-time 10-second log flush to disk (reduces disk I/O significantly for up to 50 devices)
        if (([DateTime]::Now - $lastFlushTime).TotalSeconds -ge 10.0) {
            $lastFlushTime = [DateTime]::Now
            $devicesToFlush = $syncHash.Devices
            if ($syncHash.LoggingEnabled -eq $false) {
                # If logging is disabled, clear memory queues to prevent growth
                foreach ($ip in $devicesToFlush) {
                    $historyList = $syncHash.History[$ip]
                    if ($null -ne $historyList) {
                        [System.Threading.Monitor]::Enter($historyList.SyncRoot)
                        try { $historyList.Clear() } finally { [System.Threading.Monitor]::Exit($historyList.SyncRoot) }
                    }
                }
            }
            else {
                foreach ($ip in $devicesToFlush) {
                    $historyList = $syncHash.History[$ip]
                    if ($null -eq $historyList) { continue }
                    
                    $linesToSave = @()
                    [System.Threading.Monitor]::Enter($historyList.SyncRoot)
                    try {
                        if ($historyList.Count -gt 0) {
                            $linesToSave = $historyList.ToArray()
                        }
                    }
                    finally {
                        [System.Threading.Monitor]::Exit($historyList.SyncRoot)
                    }
                    
                    if ($linesToSave.Count -gt 0) {
                        $safeIp = $ip -replace '[\\/:*?"<>|]', '_'
                        $csvPath = Join-Path $syncHash.SessionDir "${safeIp}.csv"
                        
                        # 記録の見守り用に、この機器の書き込み状況を残す表を用意する
                        if (-not $syncHash.RecordingState.ContainsKey($ip)) {
                            $syncHash.RecordingState[$ip] = [hashtable]::Synchronized(@{ LastWriteUtc = $null; WriteError = $null; BytesWritten = [long]0; DataLost = $false })
                        }
                        $recordingState = $syncHash.RecordingState[$ip]

                        $writeSuccess = $false
                        try {
                            # CSV log rotation (max 10MB, keep up to 10 old files as _1.csv, _2.csv, etc. => max ~100MB per device)
                            if (Test-Path $csvPath) {
                                $fileInfo = Get-Item $csvPath
                                if ($fileInfo.Length -gt 10MB) {
                                    # 変更するときの注意: 10MB と 10 世代を変えたら、RecordingHealth.psm1 の Get-CsvDataLossSeconds の標準値も変えること
                                    $maxRotations = 10
                                    # 一番古いファイルが残っている状態で世代交代すると、その分の記録が消える。記録の見守りが知らせるために覚えておく
                                    if (Test-Path (Join-Path $syncHash.SessionDir "${safeIp}_${maxRotations}.csv")) { $recordingState.DataLost = $true }
                                    for ($i = ($maxRotations - 1); $i -ge 1; $i--) {
                                        $oldPath = Join-Path $syncHash.SessionDir "${safeIp}_${i}.csv"
                                        $newPath = Join-Path $syncHash.SessionDir "${safeIp}_$( $i + 1 ).csv"
                                        if (Test-Path $oldPath) {
                                            Move-Item -Path $oldPath -Destination $newPath -Force
                                        }
                                    }
                                    Move-Item -Path $csvPath -Destination (Join-Path $syncHash.SessionDir "${safeIp}_1.csv") -Force
                                    $header = "タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms`r`n"
                                    [System.IO.File]::WriteAllText($csvPath, $header, $sjisEncoding)
                                }
                            }
                            
                            $contentToAppend = ($linesToSave -join "`r`n") + "`r`n"
                            [System.IO.File]::AppendAllText($csvPath, $contentToAppend, $sjisEncoding)
                            $writeSuccess = $true
                            # 増える速さを記録の見守りが計算するための累計。ファイルの大きさは世代交代で減るので使えない
                            $recordingState.BytesWritten = [long]$recordingState.BytesWritten + $sjisEncoding.GetByteCount($contentToAppend)
                        }
                        catch {
                            $recordingState.WriteError = $_.Exception.Message
                            # CSV書き込み失敗をdebug.logに記録
                            try {
                                $errMsg = "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] CSV write failed for ${ip}: $($_.Exception.Message)`r`n"
                                [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), $errMsg, [System.Text.Encoding]::UTF8)
                            }
                            catch {}
                        }

                        if ($writeSuccess) {
                            $syncHash.LastDiskWriteUtc = [DateTime]::UtcNow
                            $recordingState.LastWriteUtc = [DateTime]::UtcNow
                            $recordingState.WriteError = $null
                            [System.Threading.Monitor]::Enter($historyList.SyncRoot)
try {
                                # 保存した分だけ取り除く。書き込み中に古い記録が捨てられていても、未保存の新しい記録を消さないよう
                                # 保存した最後の行の位置を探して、そこまでを取り除く
                                $lastSaved = $linesToSave[$linesToSave.Count - 1]
                                $searchEnd = [math]::Min($historyList.Count, $linesToSave.Count) - 1
                                for ($idx = $searchEnd; $idx -ge 0; $idx--) {
                                    if ([object]::ReferenceEquals($historyList[$idx], $lastSaved)) {
                                        $historyList.RemoveRange(0, $idx + 1)
                                        break
                                    }
                                }
}
                            finally {
                                [System.Threading.Monitor]::Exit($historyList.SyncRoot)
                            }
                        }
                        else {
                            # 書き込み失敗時: メモリキューが上限（5000件）を超えたら古いエントリを強制削除してメモリ暴走を防ぐ
                            [System.Threading.Monitor]::Enter($historyList.SyncRoot)
                            try {
                                $maxQueueSize = 5000
                                if ($historyList.Count -gt $maxQueueSize) {
                                    $dropCount = $historyList.Count - $maxQueueSize
                                    $historyList.RemoveRange(0, $dropCount)
                                }
                            }
                            finally {
                                [System.Threading.Monitor]::Exit($historyList.SyncRoot)
                            }
                        }
                    }
                }
            }
        }

        # ── 60-second Stats checkpoint → _checkpoint.json ──────────────────
        # Writes current Stats to disk every 60s so that even on forced termination
        # the latest counters (total pings, packet loss, jitter avg, max outage…) are preserved.
        if (([DateTime]::Now - $lastCheckpointTime).TotalSeconds -ge 60.0 -and $syncHash.LoggingEnabled -ne $false) {
            try {
                $checkpoint = @{}
                foreach ($ip in $syncHash.Devices) {
                    $s = $syncHash.Stats[$ip]
                    if ($null -eq $s) { continue }
                    $checkpoint[$ip] = @{
                        savedAt      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
                        total        = $s.Total
                        success      = $s.Success
                        failed       = $s.Failed
                        reachRate    = if ($s.Total -gt 0) { [math]::Round($s.Success / $s.Total * 100, 2) } else { 0 }
                        packetLoss   = if ($s.Total -gt 0) { [math]::Round($s.Failed / $s.Total * 100, 1) } else { 0 }
                        minLat       = if ($s.LatCount -gt 0 -and $s.MinLat -ne [double]::MaxValue) { $s.MinLat } else { $null }
                        maxLat       = if ($s.LatCount -gt 0) { $s.MaxLat } else { $null }
                        avgLat       = if ($s.LatCount -gt 0) { [math]::Round($s.SumLat / $s.LatCount, 2) } else { $null }
                        maxOutageSec = if ($s.MaxOutageSec -gt 0) { [math]::Round($s.MaxOutageSec, 1) } else { 0 }
                        avgJitter    = if ($s.JitterCount -gt 0) { [math]::Round($s.JitterSum / $s.JitterCount, 2) } else { $null }
                        outage600ms  = $s.Outage600msCount
                        outage5s     = $s.Outage5sCount
                    }
                }
                $cpJson = $checkpoint | ConvertTo-Json -Depth 4
                $cpPath = Join-Path $syncHash.SessionDir "_checkpoint.json"
                [System.IO.File]::WriteAllText($cpPath, $cpJson, [System.Text.Encoding]::UTF8)
            }
            catch { } finally {
                $lastCheckpointTime = [DateTime]::Now
            }
        }


        # 通知の状態 (5 秒ごとに調べる)。落ちたあとの再起動で読む。
        # 書くのは、中身が変わったときと、2 分たったとき (古すぎる状態は使わない決まりなので、時刻を新しくしておく)。
        # 毎回書かないのは、Google ドライブなどの同期フォルダで、何も変わらないのに同期が続くのを避けるため
        if (([DateTime]::Now - $lastAlertStateTime).TotalSeconds -ge 5.0) {
            $lastAlertStateTime = [DateTime]::Now
            try {
                # 時刻を固定して作った文字どうしを比べると、時刻以外の中身が変わったかどうかがわかる
                $alertStateText = ConvertTo-AlertStateJson -Shared $syncHash -NowUtc ([DateTime]::MinValue)
                if ($alertStateText -cne $lastAlertStateText -or ([DateTime]::Now - $lastAlertSaveTime).TotalSeconds -ge 120) {
                    Save-AlertState -Path $syncHash.AlertStatePath -Json (ConvertTo-AlertStateJson -Shared $syncHash)
                    $lastAlertStateText = $alertStateText
                    $lastAlertSaveTime = [DateTime]::Now
                    $alertStateErrorLogged = $false
                }
            }
            catch {
                # 残せないと、落ちて再起動したときに同じ障害をもう一度通知してしまう。気づけるように、続けて失敗したうちの最初の 1 回を残す
                if (-not $alertStateErrorLogged) {
                    $alertStateErrorLogged = $true
                    try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [ALERT] 通知の状態をファイルに残せませんでした: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
                }
            }
        }

        # OBR の無線状態の履歴 (10 秒ごと)。書き込めなかった分は待ち行列に戻して次回書き直す
        if (([DateTime]::Now - $lastObrFlushTime).TotalSeconds -ge 10.0 -and $syncHash.ObrHistoryQueue.Count -gt 0) {
            $lastObrFlushTime = [DateTime]::Now
            $obrQueue = $syncHash.ObrHistoryQueue
            [System.Threading.Monitor]::Enter($obrQueue.SyncRoot)
            try { $obrRows = $obrQueue.ToArray(); $obrQueue.Clear() }
            finally { [System.Threading.Monitor]::Exit($obrQueue.SyncRoot) }
            if (-not (Write-ObrHistoryRows -SessionDir $syncHash.SessionDir -Rows $obrRows)) {
                [System.Threading.Monitor]::Enter($obrQueue.SyncRoot)
                try { $obrQueue.InsertRange(0, $obrRows) }
                finally { [System.Threading.Monitor]::Exit($obrQueue.SyncRoot) }
            }
        }
        Start-Sleep -Milliseconds 500
    }
}
$diskWriterPipeline = $diskWriterRunspace.CreatePipeline()
$null = $diskWriterPipeline.Commands.AddScript($diskWriterScript)
$diskWriterAsyncResult = $diskWriterPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 1c. 記録の見守り Runspace (15 秒ごと)
# 目的: 「監視は動いているのに CSV に残っていない」を、データ確認のときまで気づかない事態を防ぐ。
#       古いデータが消える前に、あと何時間で消えるかも知らせる。
# 結果: 知らせの一覧を $syncHash.RecordingIssues に入れる (/api/status の _recording で画面へ渡す)。
#       新しい異常と回復は Webhook とメールでも知らせる。
# なぜ記録の処理とは別の Runspace か: 書き込みの処理そのものが止まったときも検知するため。
#       ここで通知の完了を待っても、監視や記録は止まらない。
# 変更するときの注意: 判定は modules\monitoring\RecordingHealth.psm1 にある。ここは状態を集めて渡すことと、通知だけを行う。
#       機器ごとの情報 ($syncHash.RecordingState) は、ここで一覧にない機器の分を消すので、削除の API に消す処理を足す必要はない。
# ─────────────────────────────────────────
$recordingRunspace = [runspacefactory]::CreateRunspace()
$recordingRunspace.ApartmentState = "STA"
$recordingRunspace.ThreadOptions = "ReuseThread"
$recordingRunspace.Open()
$recordingRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)
$recordingScript = {
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\RecordingHealth.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\AlertDelivery.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    $notified = @{}
    # 機器を見始めた時刻。これより前の記録がなくても「止まっている」と判断しないための基準
    $watchStart = @{}
    # 機器ごとの (時刻, 累計バイト数) の履歴。直近 10 分の増え方から、データが消えるまでの時間を計算する
    $byteSamples = @{}
    $lastPass = [DateTime]::UtcNow

    # Webhook とメールの待ち行列に入れる。送るのは通知の送信のスレッドで、送れなければ送り直される
    $sendNotice = {
        param([string]$eventType, [string]$severity, [string]$subject, [string]$message)
        $null = Add-AlertNotification -Shared $syncHash -DeviceName "記録の見守り" -Ip "このPC" -EventType $eventType -Severity $severity -Details $message -Subject $subject -Body $message
    }
    while ($syncHash.Running) {
        try {
            $now = [DateTime]::UtcNow
            # PC のスリープなどで間が空いたときは、その間を「更新なし」と数えないよう見始めの時刻を取り直す
            if (($now - $lastPass).TotalSeconds -gt 60) { $watchStart = @{} }
            $lastPass = $now
            $loggingOn = $syncHash.LoggingEnabled -ne $false
            $devicesNow = @($syncHash.Devices)

            # 削除された機器の行を、機器ごとの表 (記録の書き込み状況 RecordingState も含む) から片付ける。
            # 理由は Remove-UnregisteredDeviceRows の説明のとおり。
            # なぜこのループで行うのか: このループは機器への問い合わせをせず、ほぼ一定の間隔 (約 15 秒) で回る。
            #   SNMP のループに置くと、監視の間隔や機器の応答の遅さで、片付けの間隔が何分にも延びてしまう。
            # 失敗しても記録の見守りは続ける (次の回でまた片付ける)
            try { $null = Remove-UnregisteredDeviceRows }
            catch { try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Remove-UnregisteredDeviceRows error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {} }
            foreach ($watchedKey in @($watchStart.Keys)) {
                if ($devicesNow -notcontains $watchedKey) { $watchStart.Remove($watchedKey) }
            }
            foreach ($sampleKey in @($byteSamples.Keys)) {
                if ($devicesNow -notcontains $sampleKey) { $byteSamples.Remove($sampleKey) }
            }

            $failedIps = @()
            $staleIps = @()
            $staleSeconds = Get-RecordingStaleSeconds -PollIntervalMs $(if ($syncHash.PollInterval -gt 0) { $syncHash.PollInterval } else { 1000 })
            foreach ($ip in $devicesNow) {
                # 記録がオフのときと、一時停止中の機器は、更新されなくて当たり前なので数えない
                if (-not $loggingOn -or ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip])) {
                    $watchStart.Remove($ip)
                    continue
                }
                if (-not $watchStart.ContainsKey($ip)) { $watchStart[$ip] = $now }
                $state = $syncHash.RecordingState[$ip]
                if ($null -ne $state -and $state.WriteError) {
                    $failedIps += $ip
                    continue
                }
                $lastWrite = if ($null -ne $state -and $state.LastWriteUtc -and $state.LastWriteUtc -gt $watchStart[$ip]) { $state.LastWriteUtc } else { $watchStart[$ip] }
                if (($now - $lastWrite).TotalSeconds -gt $staleSeconds) { $staleIps += $ip }
            }

            # 空き容量。ネットワークのドライブ (\\サーバー\共有) は調べられないので、そのときは知らせない
            $freeBytes = $null
            $driveName = ""
            try {
                $driveName = [System.IO.Path]::GetPathRoot($syncHash.SessionDir)
                $freeBytes = [long]([System.IO.DriveInfo]::new($driveName)).AvailableFreeSpace
            }
            catch {}

            $issues = Get-RecordingIssues -LoggingEnabled $loggingOn -FreeBytes $freeBytes -DriveName $driveName -WriteFailedIps $failedIps -StaleIps $staleIps

            # データが消えるまでの時間。増え方の履歴が 1 分たまるまでは計算しない (起動直後の値は当てにならないため)
            $csvLimits = @()
            $losingIps = @()
            foreach ($ip in $devicesNow) {
                $state = $syncHash.RecordingState[$ip]
                if ($null -eq $state) { continue }
                if ($state.DataLost) { $losingIps += $ip }
                if (-not $byteSamples.ContainsKey($ip)) { $byteSamples[$ip] = [System.Collections.ArrayList]::new() }
                $samples = $byteSamples[$ip]
                $null = $samples.Add(@{ At = $now; Bytes = [long]$state.BytesWritten })
                while ($samples.Count -gt 1 -and ($now - $samples[0].At).TotalMinutes -gt 10) { $samples.RemoveAt(0) }
                $elapsedSec = ($now - $samples[0].At).TotalSeconds
                if (-not $loggingOn -or $elapsedSec -lt 60) { continue }
                $safeIp = $ip -replace '[\\/:*?"<>|]', '_'
                $csvFile = Get-Item -LiteralPath (Join-Path $syncHash.SessionDir "${safeIp}.csv") -ErrorAction SilentlyContinue
                $rotatedCount = @(Get-ChildItem -LiteralPath $syncHash.SessionDir -Filter "${safeIp}_*.csv" -File -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -match '_\d+$' }).Count
                $secondsLeft = Get-CsvDataLossSeconds -CurrentBytes $(if ($csvFile) { $csvFile.Length } else { 0 }) -RotatedCount $rotatedCount -BytesPerSec (($state.BytesWritten - $samples[0].Bytes) / $elapsedSec)
                if ($null -ne $secondsLeft) { $csvLimits += [pscustomobject]@{ Ip = $ip; Seconds = $secondsLeft } }
            }
            $retentionDays = [int]$syncHash.LogRetentionDays
            $retentionItems = Get-RetentionExpiries -ReportsDirectory (Split-Path -Parent $syncHash.SessionDir) -RetentionDays $retentionDays -ActiveSessionDir $syncHash.SessionDir
            # 一度変数に入れてからつなぐ。@(関数の呼び出し) と書くと、配列のまま返す関数の結果が二重の配列になり、中身のない知らせが混ざる
            $lossIssues = Get-DataLossIssues -CsvLimits $csvLimits -LosingIps $losingIps -RetentionItems $retentionItems -RetentionDays $retentionDays
            $issues = @($issues) + $lossIssues

            # 通知の送信のスレッドが止まっていないかも、ここで見る。止まると障害が外部へ届かないのに、画面にも何も出ないため。
            # 送り先の返事を待つ時間 (1 通で十数秒になることがある) を考え、2 分動きがなければ止まったとみなす。
            # 通知の送信が止まっているので、外部への通知はしない (notify = $false)
            if (($now - $syncHash.AlertDelivery.LastLoopUtc).TotalSeconds -gt 120) {
                $issues = @($issues) + @(@{
                        kind     = "alert-sender-stopped"
                        severity = "critical"
                        title    = "障害の通知"
                        message  = "障害の通知を送る処理が止まっています。監視は続いていますが、Webhook とメールは届きません。監視を再起動してください。"
                        notify   = $false
                    })
            }

            $syncHash.RecordingIssues = $issues

            $changes = Get-IssueNotificationChanges -Notified $notified -Issues $issues
            $notified = $changes.Notified
            foreach ($issue in @($changes.New)) {
                & $sendNotice "recording" $issue.severity.ToUpper() "[記録の異常] 監視データの記録に問題があります" $issue.message
            }
            foreach ($kind in @($changes.Recovered)) {
                $recoveredMessage = Get-RecordingRecoveredMessage -Kind $kind
                & $sendNotice "recording-ok" "INFO" "[記録の回復] $recoveredMessage" $recoveredMessage
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Recording monitor error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        # 終了の指示にすぐ応じられるよう、1 秒ずつ待つ
        for ($waited = 0; $waited -lt 15 -and $syncHash.Running; $waited++) { Start-Sleep -Seconds 1 }
    }
}
$recordingPipeline = $recordingRunspace.CreatePipeline()
# 機器ごとの表の関数 (Remove-UnregisteredDeviceRows など) を、このスレッドでも使えるよう先頭に付ける
$recordingScriptCombined = [scriptblock]::Create($deviceTableHelpersScript.ToString() + "`n" + $recordingScript.ToString())
$null = $recordingPipeline.Commands.AddScript($recordingScriptCombined)
$recordingAsyncResult = $recordingPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 2.5 Start background SNMP runspace (5s loop)
# ─────────────────────────────────────────
$snmpRunspace = [runspacefactory]::CreateRunspace()
$snmpRunspace.ApartmentState = "STA"
$snmpRunspace.ThreadOptions = "ReuseThread"
$snmpRunspace.Open()
$snmpRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$snmpScriptBlock = {
    # 機器の通信量が「今は取れない」ことを記録する。value は画面に出す印 ("-" / "Error" / "Calc...")。
    # ポートごとの値 (PortTraffic) も同時に消すのは、構成図の線やポートの選択肢に、止まる前の古い値が残り続けないようにするため。
    # 変更時の注意: 通信量を数字以外にするときは、必ずこの関数を通すこと (Traffic だけ書き換えると古いポートの値が残る)。
    function Set-TrafficUnavailable {
        param([string]$ip, [string]$value)
        $syncHash.Traffic[$ip] = @{ tx = $value; rx = $value }
        if ($syncHash.PortTraffic.ContainsKey($ip)) { $syncHash.PortTraffic.Remove($ip) }
    }

    $lastOctets = @{}
    $lastErrors = @{} # Store prev error counts: { ip = { ifIndex = { in=X, out=Y } } }
    $snmpFailedDevices = @{}
    $lastSnmpQueryTime = @{}

    while ($syncHash.Running) {
        try {
            if ($syncHash.PollInterval -lt 0) {
                Start-Sleep -Seconds 2
                continue
            }
            # Snapshot array reference for thread-safety (Issue 8)
            $devices = $syncHash.Devices
            if ($null -eq $devices -or $devices.Count -eq 0) {
                Start-Sleep -Seconds 2
                continue
            }

            foreach ($ip in $devices) {
                if ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip]) {
                    Set-TrafficUnavailable $ip "-"
                    continue
                }
                
                $now = Get-Date
                # Backoff for failed devices: 1 fail = 30s, 2 fails = 60s, 3+ fails = 120s (Issue 3)
                $failCount = if ($snmpFailedDevices.ContainsKey($ip)) { [int]$snmpFailedDevices[$ip] } else { 0 }
                if ($failCount -ge 1) {
                    $backoffSec = if ($failCount -ge 3) { 120 } elseif ($failCount -ge 2) { 60 } else { 30 }
                    if ($lastSnmpQueryTime.ContainsKey($ip)) {
                        $elapsed = ($now - $lastSnmpQueryTime[$ip]).TotalSeconds
                        if ($elapsed -lt $backoffSec) {
                            continue
                        }
                    }
                }
                
                # 応答がある機器 (正常・警告) は通信量を取得する (コミュニティ名などの SNMP の設定は Invoke-DeviceWalk が読む)
                # (以前は「正常」のみで、揺らぎ等で「警告」になった機器は通信量が表示されなかった)
                if ($syncHash.Status.ContainsKey($ip) -and $syncHash.Status[$ip].status -in @("Success", "Warning")) {
                    $lastSnmpQueryTime[$ip] = $now
                    try {
                        # Initial probe (InOctets): if this times out, skip all subsequent 5 OID queries immediately (Issue 3)
                        # 待つ時間は 800 ミリ秒 (5 秒ごとに全機器を回るため、詳細のループの 2 秒より短くしている)
                        $inData = Invoke-DeviceWalk -ip $ip -oid "1.3.6.1.2.1.2.2.1.10" -timeout 800
                        if (-not $inData) {
                            $snmpFailedDevices[$ip] = [int]($snmpFailedDevices[$ip]) + 1
                            Set-TrafficUnavailable $ip "-"
                            continue
                        }

                        $outData = Invoke-DeviceWalk -ip $ip -oid "1.3.6.1.2.1.2.2.1.16" -timeout 800

                        # Fetch Error and Discard counters
                        $inErrData = Invoke-DeviceWalk -ip $ip -oid "1.3.6.1.2.1.2.2.1.14" -timeout 800
                        $outErrData = Invoke-DeviceWalk -ip $ip -oid "1.3.6.1.2.1.2.2.1.20" -timeout 800
                        $inDiscData = Invoke-DeviceWalk -ip $ip -oid "1.3.6.1.2.1.2.2.1.13" -timeout 800
                        $outDiscData = Invoke-DeviceWalk -ip $ip -oid "1.3.6.1.2.1.2.2.1.19" -timeout 800

                        if ($inData -and $outData) {
                            $snmpFailedDevices[$ip] = 0
                            # インターフェースごとのカウンタ値 (index -> octets)
                            # 合計してから差を取ると、1ポートのカウンタ一周・リセットで値が大きく狂う (負の値・数百Gbps等) ため、ポートごとに差分を取る
                            $inMap = @{}; $outMap = @{}
                            foreach ($x in $inData) { $ul = [uint64]0; if ([uint64]::TryParse([string]$x.Data, [ref]$ul)) { $inMap[([string]$x.OID -replace '^.*\.', '')] = [double]$ul } }
                            foreach ($x in $outData) { $ul = [uint64]0; if ([uint64]::TryParse([string]$x.Data, [ref]$ul)) { $outMap[([string]$x.OID -replace '^.*\.', '')] = [double]$ul } }

                            # 前回との差から、機器全体とポートごとの通信量を計算する (計算の中身は SnmpService.psm1 の Get-PortRateMap)
                            # ポートごとの値 (PortTraffic) は、構成図の線に「親のスイッチの、子がつながっているポートの値」を出すために使う
                            if ($lastOctets.ContainsKey($ip) -and $lastOctets[$ip].inMap) {
                                $prev = $lastOctets[$ip]
                                $sec = ($now - $prev.time).TotalSeconds
                                $rates = Get-PortRateMap -CurIn $inMap -CurOut $outMap -PrevIn $prev.inMap -PrevOut $prev.outMap -Seconds $sec
                                if ($rates) {
                                    $syncHash.Traffic[$ip] = @{ tx = $rates.tx; rx = $rates.rx }
                                    $syncHash.PortTraffic[$ip] = $rates.ports
                                }
                            }
                            else {
                                Set-TrafficUnavailable $ip "Calc..."
                            }
                            $lastOctets[$ip] = @{ inMap = $inMap; outMap = $outMap; time = $now }

                            # Process Errors and Discards
                            $currentIpErrors = @{}
                            foreach ($e in $inErrData) {
                                $idx = $e.Oid -replace '^.*\.1\.3\.6\.1\.2\.1\.2\.2\.1\.14\.', ''
                                if ($idx) {
                                    if (-not $currentIpErrors.ContainsKey($idx)) { $currentIpErrors[$idx] = @{ inErr = 0; outErr = 0; inDisc = 0; outDisc = 0; dInErr = 0; dOutErr = 0; dInDisc = 0; dOutDisc = 0 } }
                                    $currentIpErrors[$idx].inErr = [uint64]($e.Data)
                                }
                            }
                            foreach ($e in $outErrData) {
                                $idx = $e.Oid -replace '^.*\.1\.3\.6\.1\.2\.1\.2\.2\.1\.20\.', ''
                                if ($idx) {
                                    if (-not $currentIpErrors.ContainsKey($idx)) { $currentIpErrors[$idx] = @{ inErr = 0; outErr = 0; inDisc = 0; outDisc = 0; dInErr = 0; dOutErr = 0; dInDisc = 0; dOutDisc = 0 } }
                                    $currentIpErrors[$idx].outErr = [uint64]($e.Data)
                                }
                            }
                            foreach ($e in $inDiscData) {
                                $idx = $e.Oid -replace '^.*\.1\.3\.6\.1\.2\.1\.2\.2\.1\.13\.', ''
                                if ($idx) {
                                    if (-not $currentIpErrors.ContainsKey($idx)) { $currentIpErrors[$idx] = @{ inErr = 0; outErr = 0; inDisc = 0; outDisc = 0; dInErr = 0; dOutErr = 0; dInDisc = 0; dOutDisc = 0 } }
                                    $currentIpErrors[$idx].inDisc = [uint64]($e.Data)
                                }
                            }
                            foreach ($e in $outDiscData) {
                                $idx = $e.Oid -replace '^.*\.1\.3\.6\.1\.2\.1\.2\.2\.1\.19\.', ''
                                if ($idx) {
                                    if (-not $currentIpErrors.ContainsKey($idx)) { $currentIpErrors[$idx] = @{ inErr = 0; outErr = 0; inDisc = 0; outDisc = 0; dInErr = 0; dOutErr = 0; dInDisc = 0; dOutDisc = 0 } }
                                    $currentIpErrors[$idx].outDisc = [uint64]($e.Data)
                                }
                            }

                            if ($lastErrors.ContainsKey($ip)) {
                                foreach ($idx in $currentIpErrors.Keys) {
                                    if ($lastErrors[$ip].ContainsKey($idx)) {
                                        $prevE = $lastErrors[$ip][$idx]
                                        $currentIpErrors[$idx].dInErr = [math]::Max(0, $currentIpErrors[$idx].inErr - $prevE.inErr)
                                        $currentIpErrors[$idx].dOutErr = [math]::Max(0, $currentIpErrors[$idx].outErr - $prevE.outErr)
                                        $currentIpErrors[$idx].dInDisc = [math]::Max(0, $currentIpErrors[$idx].inDisc - $prevE.inDisc)
                                        $currentIpErrors[$idx].dOutDisc = [math]::Max(0, $currentIpErrors[$idx].outDisc - $prevE.outDisc)
                                    }
                                }
                            }
                            $lastErrors[$ip] = $currentIpErrors
                            $syncHash.InterfaceErrors[$ip] = $currentIpErrors
                        }
                        else {
                            $snmpFailedDevices[$ip] = [int]($snmpFailedDevices[$ip]) + 1
                            Set-TrafficUnavailable $ip "-"
                        }
                    }
                    catch {
                        $snmpFailedDevices[$ip] = [int]($snmpFailedDevices[$ip]) + 1
                        Set-TrafficUnavailable $ip "Error"
                    }
                }
                else {
                    Set-TrafficUnavailable $ip "-"
                }
            }
            $sleepSec = if ($null -ne $syncHash.PollInterval) { [math]::Max(5, [int]($syncHash.PollInterval / 1000)) } else { 5 }
            Start-Sleep -Seconds $sleepSec
        }
        catch {
            Start-Sleep -Seconds 2
        }
    }
}
$snmpScriptBlockCombined = [scriptblock]::Create($snmpHelpersScript.ToString() + "`n" + $snmpScriptBlock.ToString())
$snmpPipeline = $snmpRunspace.CreatePipeline()
$null = $snmpPipeline.Commands.AddScript($snmpScriptBlockCombined)
$snmpAsyncResult = $snmpPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 2.7 Start background MAC address runspace (60s loop)
# Strategy: 1) ARP table (fast, Windows built-in)
#            2) SNMP ifPhysAddress fallback if ARP has no entry
# ─────────────────────────────────────────
$macRunspace = [runspacefactory]::CreateRunspace()
$macRunspace.ApartmentState = "STA"
$macRunspace.ThreadOptions = "ReuseThread"
$macRunspace.Open()
$macRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$macScriptBlock = {
    # ARP (このPCが覚えている IP と MAC の対応表) から MAC アドレスを探す。結果は「AA:BB:CC:DD:EE:FF」の形で、なければ $null。
    # SNMP が使えない機器でも分かり、速いので最初に試す。対応表は通信した相手しか載らないので、先に Ping を 1 回送っている。
    # 注意: ルーターの先の機器は、MAC を直接取得できない。別のセグメントでは Get-MacFromSnmp に頼ることになる。
    function Get-MacFromArp {
        param([string]$ip)
        try {
            # Ping first to populate ARP cache, then read arp table
            $null = & ping.exe -n 1 -w 500 $ip 2>$null
            $arpOut = & arp.exe -a $ip 2>$null | Out-String
            # Match lines like "  192.168.1.1    aa-bb-cc-dd-ee-ff    dynamic"
            if ($arpOut -match [regex]::Escape($ip) + '\s+([0-9a-fA-F]{2}[-:][0-9a-fA-F]{2}[-:][0-9a-fA-F]{2}[-:][0-9a-fA-F]{2}[-:][0-9a-fA-F]{2}[-:][0-9a-fA-F]{2})') {
                $mac = $matches[1].ToUpper() -replace '-', ':'
                return $mac
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-MacFromArp error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return $null
    }

    # SNMP で機器自身に MAC アドレスを聞く。ARP で分からなかったときの予備で、機器の SNMP の設定をそのまま使う。
    # 読み取る値は機器によって形が違う (0x で始まる 16 進など) ので、中で揃えている。形を増やすときはここに追加する。
    function Get-MacFromSnmp {
        param([string]$ip)
        try {
            # OID 1.3.6.1.2.1.2.2.1.6 = ifPhysAddress (MAC of each interface)
            # コミュニティ名・SNMPv3 の認証は、Invoke-DeviceWalk が機器の設定から読む
            $data = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.2.1.2.2.1.6' -timeout 2000
            foreach ($row in $data) {
                $raw = [string]$row.Data
                # Filter out null/loopback (all zeros or empty)
                if ([string]::IsNullOrWhiteSpace($raw) -or $raw -match '^(Null|0x00+)$') { continue }
                # Data may come as hex string "0xAABBCCDDEEFF" or byte array string
                if ($raw -match '^0x([0-9A-Fa-f]{12})$') {
                    $hex = $matches[1]
                    $mac = ($hex -split '(?<=\G.{2})(?=.)') -join ':'
                    return $mac.ToUpper()
                }
                # Try parsing as space/colon/dash separated hex
                $cleaned = $raw -replace '[-: ]', ''
                if ($cleaned -match '^[0-9A-Fa-f]{12}$') {
                    $mac = ($cleaned -split '(?<=\G.{2})(?=.)') -join ':'
                    return $mac.ToUpper()
                }
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-MacFromSnmp error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return $null
    }

    # Wait a few seconds on first run for ping runspace to populate ARP cache
    Start-Sleep -Seconds 5
    $lastMacDiscoveryTime = [DateTime]::MinValue
    $lastArpCheckTime = [DateTime]::MinValue

    while ($syncHash.Running) {
        $now = [DateTime]::Now
        $devices = $syncHash.Devices

        # 1. IP conflict ARP check every 10s (moved out of 100ms Ping loop to prevent WMI/CIM stalls)
        if (($now - $lastArpCheckTime).TotalSeconds -ge 10) {
            $lastArpCheckTime = $now
            try {
                $arpEntries = @{}
                $neighbors = try { Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue } catch { $null }
                if ($neighbors) {
                    foreach ($n in $neighbors) {
                        if ($n.IPAddress -and $n.LinkLayerAddress -and $n.LinkLayerAddress -ne "00-00-00-00-00-00") {
                            $normMac = ($n.LinkLayerAddress -replace '[:-]', '-').ToUpper()
                            $arpEntries[$n.IPAddress] = $normMac
                        }
                    }
                }
                else {
                    $arpOut = try { arp -a } catch { $null }
                    if ($arpOut) {
                        foreach ($line in $arpOut) {
                            if ($line -match '^\s*(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})\s+([0-9a-fA-F:-]{11,17})') {
                                $aIp = $matches[1]
                                $aMac = ($matches[2] -replace '[:-]', '-').ToUpper()
                                if ($aMac -ne "00-00-00-00-00-00" -and $aMac -ne "FF-FF-FF-FF-FF-FF") {
                                    $arpEntries[$aIp] = $aMac
                                }
                            }
                        }
                    }
                }

                if ($devices) {
                    foreach ($devIp in $devices) {
                        if ($arpEntries.ContainsKey($devIp)) {
                            $detectedMac = $arpEntries[$devIp]
                            $expectedMac = if ($syncHash.Mac -and $syncHash.Mac.ContainsKey($devIp) -and $syncHash.Mac[$devIp]) {
                                ($syncHash.Mac[$devIp] -replace '[:-]', '-').ToUpper()
                            }
                            else { "" }

                            $learnedMac = if ($syncHash.LearnedMac -and $syncHash.LearnedMac.ContainsKey($devIp)) {
                                $syncHash.LearnedMac[$devIp]
                            }
                            else { "" }

                            $isConflict = $false
                            $conflictReason = ""
                            if ($expectedMac -and $detectedMac -ne $expectedMac) {
                                $isConflict = $true
                                $conflictReason = "登録MAC ($expectedMac) と異なるMAC ($detectedMac) が応答"
                            }
                            elseif ($learnedMac -and $detectedMac -ne $learnedMac) {
                                $isConflict = $true
                                $conflictReason = "前回MAC ($learnedMac) から別MAC ($detectedMac) へ急変"
                            }

                            if ($isConflict) {
                                $devName = if ($syncHash.DeviceName -and $syncHash.DeviceName.ContainsKey($devIp)) { $syncHash.DeviceName[$devIp] } else { $devIp }
                                $prevConflict = if ($syncHash.IpConflicts.ContainsKey($devIp)) { $syncHash.IpConflicts[$devIp] } else { $null }
                                $sameMacCount = if ($null -ne $prevConflict -and $prevConflict.detectedMac -eq $detectedMac -and $prevConflict.stableCount) { [int]$prevConflict.stableCount + 1 } else { 1 }

                                # 登録MACが無く「前回MACからの変化」だけで検知している場合、新しいMACが約1分 (10秒×6回) 安定して
                                # 応答し続けたら機器交換・NIC交換とみなして学習し直す
                                # (以前は学習済みMACが更新されず、交換後は再起動するまで重複警告が出続けた)
                                if (-not $expectedMac -and $sameMacCount -ge 6) {
                                    if ($syncHash.LearnedMac) { $syncHash.LearnedMac[$devIp] = $detectedMac }
                                    $syncHash.IpConflicts.Remove($devIp)
                                }
                                else {
                                    $syncHash.IpConflicts[$devIp] = @{
                                        ip          = $devIp
                                        deviceName  = $devName
                                        expectedMac = if ($expectedMac) { $expectedMac } else { $learnedMac }
                                        detectedMac = $detectedMac
                                        reason      = $conflictReason
                                        detectedAt  = if ($null -ne $prevConflict -and $prevConflict.detectedMac -eq $detectedMac -and $prevConflict.detectedAt) { $prevConflict.detectedAt } else { [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss") }
                                        stableCount = $sameMacCount
                                    }
                                }
                            }
                            else {
                                if ($syncHash.LearnedMac) { $syncHash.LearnedMac[$devIp] = $detectedMac }
                                if ($syncHash.IpConflicts -and $syncHash.IpConflicts.ContainsKey($devIp)) {
                                    $syncHash.IpConflicts.Remove($devIp)
                                }
                            }
                        }
                    }
                }
            }
            catch {}
        }

        # 2. Periodic MAC address discovery (every 60s for devices still missing MAC)
        if (($now - $lastMacDiscoveryTime).TotalSeconds -ge 60 -and $devices) {
            $lastMacDiscoveryTime = $now
            $changed = $false
            foreach ($ip in $devices) {
                if ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip]) { continue }
                $existingMac = if ($syncHash.Mac.ContainsKey($ip)) { $syncHash.Mac[$ip] } else { "" }
                if (-not [string]::IsNullOrWhiteSpace($existingMac)) { continue }
                $mac = Get-MacFromArp -ip $ip
                if ([string]::IsNullOrWhiteSpace($mac)) {
                    $mac = Get-MacFromSnmp -ip $ip
                }
                if (-not [string]::IsNullOrWhiteSpace($mac) -and $mac -ne $existingMac) {
                    $syncHash.Mac[$ip] = $mac
                    $changed = $true
                }
            }
            if ($changed) { Save-DevicesJson -Routine }
}
        Start-Sleep -Seconds 2
    }
}
$macScriptBlockCombined = [scriptblock]::Create($snmpHelpersScript.ToString() + "`n" + $saveDevicesJsonScript.ToString() + "`n" + $macScriptBlock.ToString())
$macPipeline = $macRunspace.CreatePipeline()
$null = $macPipeline.Commands.AddScript($macScriptBlockCombined)
$macAsyncResult = $macPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 2.9 Background SNMP Detail runspace (30s loop)
#   - Interface link speed  (ifHighSpeed / ifSpeed)
#   - Neighbor devices       (LLDP lldpRemSysName / Cisco CDP)
#   - Wireless frequency     (IEEE dot11CurrentChannel / Cisco LWAP)
# ─────────────────────────────────────────
$snmpDetailRunspace = [runspacefactory]::CreateRunspace()
$snmpDetailRunspace.ApartmentState = "STA"
$snmpDetailRunspace.ThreadOptions = "ReuseThread"
$snmpDetailRunspace.Open()
$snmpDetailRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$snmpDetailScriptBlock = {
    # (機器の SNMP の設定で Walk する Invoke-DeviceWalk は、共通の $snmpHelpersScript にある)

    # Returns the highest interface speed detected on the device
    function Get-InterfaceSpeed {
        param([string]$ip)
        try {
            # ifHighSpeed (OID .31) = Mbps, preferred for GigE and above
            $rows = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.2.1.31.1.1.1.15'
            $max = 0
            foreach ($r in $rows) {
                if ($r.Data -notmatch 'Null|^0$' -and [int64]::TryParse([string]$r.Data, [ref]$null)) {
                    $v = [int64]$r.Data; if ($v -gt $max) { $max = $v }
                }
            }
            if ($max -gt 0) { return "${max} Mbps" }

            # Fallback: ifSpeed (OID .2) = bps
            $rows2 = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.2.1.2.2.1.5'
            $maxBps = 0
            foreach ($r in $rows2) {
                if ($r.Data -notmatch 'Null|^0$' -and [int64]::TryParse([string]$r.Data, [ref]$null)) {
                    $v = [int64]$r.Data; if ($v -gt $maxBps) { $maxBps = $v }
                }
            }
            if ($maxBps -gt 0) {
                $m = [math]::Round($maxBps / 1000000)
                if ($m -ge 1000) { return "$(($m/1000)) Gbps" } else { return "${m} Mbps" }
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-InterfaceSpeed error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return ''
    }

    # Returns comma-separated list of neighbor device names via LLDP or CDP
    function Get-Neighbors {
        param([string]$ip)
        $list = [System.Collections.Generic.List[string]]::new()
        try {
            # LLDP: lldpRemSysName  1.0.8802.1.1.2.1.4.1.1.9
            $rows = Invoke-DeviceWalk -ip $ip -oid '1.0.8802.1.1.2.1.4.1.1.9'
            foreach ($r in $rows) {
                $n = ([string]$r.Data).Trim()
                if ($n -and $n -ne 'Null' -and -not $list.Contains($n)) { $list.Add($n) }
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-Neighbors LLDP error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        if ($list.Count -eq 0) {
            try {
                # CDP (Cisco): cdpCacheDeviceId  1.3.6.1.4.1.9.9.23.1.2.1.1.6
                $rows = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.4.1.9.9.23.1.2.1.1.6'
                foreach ($r in $rows) {
                    $n = (([string]$r.Data).Trim() -split '\.')[0]   # strip FQDN
                    if ($n -and $n -ne 'Null' -and -not $list.Contains($n)) { $list.Add($n) }
                }
            }
            catch {
                try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-Neighbors CDP error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
            }
        }
        return ($list | Select-Object -Unique) -join ', '
    }

    # Returns wireless band string, e.g. "5 GHz (Ch 36)"
    function Get-WirelessBand {
        param([string]$ip)
        try {
            # IEEE 802.11 MIB: dot11CurrentChannel  1.2.840.10036.1.1.1.9
            $rows = Invoke-DeviceWalk -ip $ip -oid '1.2.840.10036.1.1.1.9'
            foreach ($r in $rows) {
                $ch = $null
                if ([int]::TryParse([string]$r.Data, [ref]$null)) { $ch = [int]$r.Data }
                if ($null -ne $ch -and $ch -gt 0) {
                    if ($ch -le 14) { return "2.4 GHz (Ch $ch)" }
                    elseif ($ch -le 64) { return "5 GHz (Ch $ch)" }
                    elseif ($ch -le 177) { return "5 GHz (Ch $ch)" }
                    else { return "6 GHz (Ch $ch)" }
                }
            }

            # Cisco Lightweight AP: bsnAPIfPhyChannelNumber  1.3.6.1.4.1.14179.2.2.2.1.4
            $rows2 = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.4.1.14179.2.2.2.1.4'
            foreach ($r in $rows2) {
                $ch = $null
                if ([int]::TryParse([string]$r.Data, [ref]$null)) { $ch = [int]$r.Data }
                if ($null -ne $ch -and $ch -gt 0) {
                    if ($ch -le 14) { return "2.4 GHz (Ch $ch)" } else { return "5 GHz (Ch $ch)" }
                }
            }

            # Cisco Autonomous AP: cDot11IfCurrentChannel  1.3.6.1.4.1.9.9.272.1.2.1.1
            $rows3 = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.4.1.9.9.272.1.2.1.1'
            foreach ($r in $rows3) {
                $ch = $null
                if ([int]::TryParse([string]$r.Data, [ref]$null)) { $ch = [int]$r.Data }
                if ($null -ne $ch -and $ch -gt 0) {
                    if ($ch -le 14) { return "2.4 GHz (Ch $ch)" } else { return "5 GHz (Ch $ch)" }
                }
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-WirelessBand error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return ''
    }

    # Returns a list of learned MAC addresses from the device's FDB table (Bridge MIB)
    function Get-FdbAddresses {
        param([string]$ip)
        $list = [System.Collections.Generic.List[string]]::new()
        try {
            $rows = Invoke-DeviceWalk -ip $ip -oid '1.3.6.1.2.1.17.4.3.1.1'
            foreach ($r in $rows) {
                # 書き方 (区切り・Hex-STRING など) のそろえ方は SnmpService.psm1 の ConvertTo-MacKey に任せる。読めない値は空文字
                $mac = ConvertTo-MacKey ([string]$r.Data)
                if ($mac -and -not $list.Contains($mac)) { $list.Add($mac) }
            }
        }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Get-FdbAddresses error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return $list
    }

    # 機器のポート名の表 (ifIndex → "GigabitEthernet0/3" など) を作る
    # 目的: 構成図の線と、機器の編集画面の「親のポート」の選択肢に、番号ではなく名前を出すため
    # 短い名前 (ifName) を優先し、対応していない機器は説明 (ifDescr) を使う。どちらも読めなければ空の表
    function Get-PortNameMap {
        param([string]$ip)
        $names = @{}
        foreach ($oid in @('1.3.6.1.2.1.31.1.1.1.1', '1.3.6.1.2.1.2.2.1.2')) {
            foreach ($r in (Invoke-DeviceWalk -ip $ip -oid $oid)) {
                $idx = ([string]$r.OID) -replace '^.*\.', ''
                $name = ([string]$r.Data).Trim()
                if ($idx -and $name -and $name -ne 'Null' -and -not $names.ContainsKey($idx)) { $names[$idx] = $name }
            }
            if ($names.Count -gt 0) { break }
        }
        return $names
    }

    # 子の機器ごとに、親の機器の MAC アドレス表から「子がつながっている親のポート」を探し、AutoUplinkPort に入れる
    # 入力: $FullRefresh = $true のときは、ポートが見つかっている子も探し直す (配線の差し替えに追いつくため)。
    #       機器の一覧・接続先・MAC アドレスは $syncHash から読む。
    # 結果: $syncHash.AutoUplinkPort[子の IP] = @{ parent = 親の IP; ifIndex = 親のポート番号 }。見つからない子は表から消す。
    #       親の IP も一緒に持つのは、子の親を付け替えたときに、前の親のポート番号を新しい親に当てはめて
    #       無関係なポートの値を出さないため (使う側は parent が今の親と同じときだけ使う)。
    # なぜこの方法か: スイッチは「どの MAC アドレスがどのポートの先にいるか」を覚えている (MAC アドレス表)。
    #   子の MAC アドレスをその表で引けば、子がどのポートにつながっているかがわかる。
    # 変更時の注意:
    #   - MAC アドレス表は 1 行ずつ読む (GetNext) ので、大きなスイッチでは数千回の問い合わせになる。
    #     そのため、ポートがまだ見つかっていない子がいる親か、FullRefresh のときだけ読む。同じ親は 1 回だけ読んで使い回す。
    #   - dot1d (VLAN なし) は既定の VLAN の分しか答えない機器が多いので、dot1q (VLAN あり) も必ず読んで合わせる。
    #   - 間にハブや無線の中継機があると、別の機器の先にいる MAC も同じポートに見える。そのときは画面の手動指定で直してもらう。
    function Update-AutoUplinkPorts {
        param([bool]$FullRefresh = $false)
        $fdbCache = @{}
        foreach ($childIp in @($syncHash.Devices)) {
            $parent = $null
            foreach ($p in ([string]$syncHash.ConnectedTo[$childIp]).Split(',')) { $t = $p.Trim(); if ($t) { $parent = $t; break } }
            $childMac = if ($syncHash.Mac.ContainsKey($childIp)) { ConvertTo-MacKey ([string]$syncHash.Mac[$childIp]) } else { '' }
            $current = if ($syncHash.AutoUplinkPort.ContainsKey($childIp)) { $syncHash.AutoUplinkPort[$childIp] } else { $null }
            # 親がいない・MAC がわからない子、親が変わった子は、古い値を消す
            if (-not $parent -or -not $childMac -or ($current -and $current.parent -ne $parent)) {
                if ($current) { $syncHash.AutoUplinkPort.Remove($childIp); $current = $null }
                if (-not $parent -or -not $childMac) { continue }
            }
            # 手動で指定している子は、親の MAC アドレス表を読まずに済ませる (問い合わせを減らすため)
            if ($syncHash.UplinkPort.ContainsKey($childIp) -and $syncHash.UplinkPort[$childIp]) { continue }
            # すでに見つかっている子は、FullRefresh のときだけ探し直す
            if ($current -and -not $FullRefresh) { continue }
            # 親が応答していないときや SNMP の値が取れていない親は、問い合わせても待つだけなので飛ばす
            $parentStatus = if ($syncHash.Status.ContainsKey($parent)) { $syncHash.Status[$parent].status } else { '' }
            if ($parentStatus -notin @('Success', 'Warning') -or -not $syncHash.PortTraffic.ContainsKey($parent)) { continue }

            if (-not $fdbCache.ContainsKey($parent)) {
                $basePorts = Invoke-DeviceWalk -ip $parent -oid '1.3.6.1.2.1.17.1.4.1.2'
                $fdbRows = @(Invoke-DeviceWalk -ip $parent -oid '1.3.6.1.2.1.17.4.3.1.2') + @(Invoke-DeviceWalk -ip $parent -oid '1.3.6.1.2.1.17.7.1.2.2.1.2')
                $fdbCache[$parent] = Get-FdbPortMap -FdbPortRows $fdbRows -BasePortRows $basePorts
            }
            $map = $fdbCache[$parent]
            if ($map.ContainsKey($childMac)) {
                $syncHash.AutoUplinkPort[$childIp] = @{ parent = $parent; ifIndex = $map[$childMac] }
            }
            elseif ($current) {
                $syncHash.AutoUplinkPort.Remove($childIp)
            }
        }
    }

    # Automatically correct System Topology links based on CDP/LLDP neighbors & FDB MAC tables
    function Update-AutoTopology {
        $devices = @($syncHash.Devices)
        $deviceMap = @{}
        $macMap = @{}
        $nameMap = @{}
        
        foreach ($ip in $devices) {
            $isMon = if ($syncHash.IsMonitored.ContainsKey($ip)) { $syncHash.IsMonitored[$ip] } else { $true }
            if (-not $isMon) { continue }
            
            $name = if ($syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
            $mac = if ($syncHash.Mac.ContainsKey($ip)) { $syncHash.Mac[$ip] } else { "" }
            $image = if ($syncHash.Image.ContainsKey($ip)) { $syncHash.Image[$ip] } else { "" }
            
            $deviceMap[$ip] = @{
                ip          = $ip
                name        = $name
                mac         = $mac
                image       = $image
                status      = if ($syncHash.Status.ContainsKey($ip)) { $syncHash.Status[$ip].status } else { 'Failed' }
                connectedTo = if ($syncHash.ConnectedTo.ContainsKey($ip)) { $syncHash.ConnectedTo[$ip] } else { "" }
            }
            if ($mac -and $mac -ne '-') {
                $macMap[$mac.ToUpper()] = $ip
            }
            if ($name) {
                $nameMap[$name.ToLower().Trim()] = $ip
            }
        }

        $candidates = @{}

        foreach ($ip in $devices) {
            $dev = $deviceMap[$ip]
            if ($null -eq $dev -or $dev.status -ne 'Success') { continue }

            # 1. LLDP/CDP Neighbors
            $neighborsStr = if ($syncHash.SnmpDetail.ContainsKey($ip)) { $syncHash.SnmpDetail[$ip].neighbors } else { "" }
            if ($neighborsStr) {
                $neighbors = $neighborsStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
                foreach ($nb in $neighbors) {
                    $nbLower = $nb.ToLower()
                    $matchedIp = $null
                    if ($nameMap.ContainsKey($nbLower)) {
                        $matchedIp = $nameMap[$nbLower]
                    }
                    else {
                        foreach ($key in $nameMap.Keys) {
                            if ($nbLower.StartsWith($key) -or $key.StartsWith($nbLower)) {
                                $matchedIp = $nameMap[$key]
                                break
                            }
                        }
                    }
                    if (-not $matchedIp -and $nb -as [ipaddress]) {
                        if ($deviceMap.ContainsKey($nb)) { $matchedIp = $nb }
                    }
                    if ($matchedIp -and $matchedIp -ne $ip) {
                        $candidates[$ip] = $matchedIp
                    }
                }
            }

            # 2. Bridge FDB Table Fallback (Only APs, Switches, Routers auto-connect to others)
            if ($dev.image -eq 'ap' -or $dev.image -eq 'bridge' -or $dev.image -eq 'router') {
                $fdbs = Get-FdbAddresses -ip $ip
                foreach ($fdbMac in $fdbs) {
                    if ($macMap.ContainsKey($fdbMac)) {
                        $targetIp = $macMap[$fdbMac]
                        if ($targetIp -eq $ip) { continue }
                        
                        # Only link if target device doesn't have a configured connection
                        $targetDev = $deviceMap[$targetIp]
                        if ($targetDev -and [string]::IsNullOrWhiteSpace($targetDev.connectedTo)) {
                            # SWITCH or ROUTER to AP/Camera/PC
                            if ($dev.image -eq 'router' -or ($dev.image -eq 'switch' -and $targetDev.image -ne 'router')) {
                                $candidates[$targetIp] = $ip
                            }
                        }
                    }
                }
            }
        }

        # Apply candidates thread-safely
        $changed = $false
        foreach ($ip in $candidates.Keys) {
            $parent = $candidates[$ip]
            if ($syncHash.ConnectedTo.ContainsKey($ip)) {
                $curr = $syncHash.ConnectedTo[$ip]
                # 利用者が IP のないハブ (id は "hub_" で始まる) を親にした機器は、自動で付け替えない。
                # 安いハブは LLDP などの知らせをそのまま通すので、機器からはハブの上のスイッチが「隣」に見え、
                # 付け替えるとハブが構成図の通り道から外れてしまうため
                if ([string]$curr -match '(^|,)\s*hub_') { continue }
                if ([string]::IsNullOrWhiteSpace($curr) -or $curr -ne $parent) {
                    # Verify no loop creation
                    $loop = $false
                    $currParent = $parent
                    while ($currParent) {
                        if ($currParent -eq $ip) { $loop = $true; break }
                        $currParent = if ($syncHash.ConnectedTo.ContainsKey($currParent)) { $syncHash.ConnectedTo[$currParent] } else { $null }
                    }
                    
                    if (-not $loop) {
                        $syncHash.ConnectedTo[$ip] = $parent
                        $changed = $true
                    }
                }
            }
        }

        if ($changed) {
            Save-DevicesJson -Routine
        }
    }

    Start-Sleep -Seconds 8  # let other runspaces stabilize first

    # ループの回数。ポート名と MAC アドレス表は変わることが少なく、読むと問い合わせが多いので、
    # 10 回に 1 回 (30 秒ごとなら約 5 分ごと) だけ全部を読み直す。それ以外の回は、まだ値がないものだけ読む。
    # 変更時の注意: 配線を差し替えたときに線のポートが追いつくまでの時間は、最大でこの間隔になる。
    $detailCycle = 0
    $fullRefreshEvery = 10

    while ($syncHash.Running) {
        if ($syncHash.PollInterval -lt 0) {
            Start-Sleep -Seconds 5
            continue
        }
        $isFullRefresh = (($detailCycle % $fullRefreshEvery) -eq 0)
        $detailCycle++
        $devices = $syncHash.Devices
        foreach ($ip in $devices) {
            if ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip]) { continue }
            $stEntry = if ($syncHash.Status.ContainsKey($ip)) { $syncHash.Status[$ip] } else { $null }
            if ($null -eq $stEntry -or $stEntry.status -ne 'Success') { continue }

            try {
                $speed = Get-InterfaceSpeed -ip $ip
                $neighbors = Get-Neighbors     -ip $ip
                $wifiBand = Get-WirelessBand  -ip $ip

                $syncHash.SnmpDetail[$ip] = @{
                    speed     = if ($speed) { $speed }     else { '' }
                    neighbors = if ($neighbors) { $neighbors } else { '' }
                    wifiBand  = if ($wifiBand) { $wifiBand }  else { '' }
                }
                # ポート名は SNMP で通信量が取れている機器だけ読む (SNMP のない機器に問い合わせて待たないように)。
                # まだ名前がない機器は毎回、名前がある機器は全部を読み直す回だけ読む
                if ($syncHash.PortTraffic.ContainsKey($ip) -and ($isFullRefresh -or -not $syncHash.PortNames.ContainsKey($ip))) {
                    $portNames = Get-PortNameMap -ip $ip
                    if ($portNames.Count -gt 0) { $syncHash.PortNames[$ip] = $portNames }
                }
            }
            catch {
                try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] SNMPDetailRunspace inner query error for ${ip}: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
            }
        }
        Update-AutoTopology
        # 自動の構成図づけで接続先が変わったあとに、子のつながっている親のポートを探し直す
        try { Update-AutoUplinkPorts -FullRefresh $isFullRefresh }
        catch {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Update-AutoUplinkPorts error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        $sleepSec = if ($null -ne $syncHash.PollInterval) { [math]::Max(30, [int]($syncHash.PollInterval * 6 / 1000)) } else { 30 }
        Start-Sleep -Seconds $sleepSec
    }
}
$snmpDetailScriptBlockCombined = [scriptblock]::Create($snmpHelpersScript.ToString() + "`n" + $saveDevicesJsonScript.ToString() + "`n" + $snmpDetailScriptBlock.ToString())
$snmpDetailPipeline = $snmpDetailRunspace.CreatePipeline()
$null = $snmpDetailPipeline.Commands.AddScript($snmpDetailScriptBlockCombined)
$snmpDetailAsyncResult = $snmpDetailPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 2.10 Background Syslog Receiver Runspace (UDP 514 / Fallback)
# ─────────────────────────────────────────
$syslogRunspace = [runspacefactory]::CreateRunspace()
$syslogRunspace.ApartmentState = "STA"
$syslogRunspace.ThreadOptions = "ReuseThread"
$syslogRunspace.Open()
$syslogRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$syslogScriptBlock = {
    # 送信元の確認 (Test-LogSourceAllowed) にだけ使うので、AccessGuard.psm1 だけを読み込む
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\core\AccessGuard.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    # 受信ポートを開く。指定ポートが他のソフトに使われていれば 1514 で代わりに受信する
    # 実際に受信しているポートと失敗理由は画面に表示する (以前は 1514 に切り替わっても画面からは分からず、
    #  機器が 514 番へ送っても届かない原因がつかめなかった)
    $openSyslogPort = {
        param($wantPort)
        $client = $null
        $syncHash.SyslogListenPort = 0
        $syncHash.SyslogListenError = ""
        try {
            $client = [System.Net.Sockets.UdpClient]::new($wantPort)
            $syncHash.SyslogListenPort = $wantPort
        }
        catch {
            $firstErr = $_.Exception.InnerException.Message
            if (-not $firstErr) { $firstErr = $_.Exception.Message }
            try {
                $client = [System.Net.Sockets.UdpClient]::new(1514)
                $syncHash.SyslogListenPort = 1514
                $syncHash.SyslogListenError = "UDP $wantPort を開けなかったため 1514 で受信しています ($firstErr)"
            }
            catch {
                $syncHash.SyslogListenError = "UDP $wantPort / 1514 のどちらも開けません ($firstErr)"
            }
        }
        if ($null -ne $client) { $client.Client.ReceiveTimeout = 1000 }
        return $client
    }

    $wantedPort = if ($syncHash.SyslogPort) { [int]$syncHash.SyslogPort } else { 514 }
    $udpClient = & $openSyslogPort $wantedPort

    $remoteEP = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)

    while ($syncHash.Running) {
        # 設定でポート番号が変わったら開き直す (以前は再起動するまで反映されなかった)
        $newWanted = if ($syncHash.SyslogPort) { [int]$syncHash.SyslogPort } else { 514 }
        if ($newWanted -ne $wantedPort) {
            if ($null -ne $udpClient) { try { $udpClient.Close() } catch {} }
            $wantedPort = $newWanted
            $udpClient = & $openSyslogPort $wantedPort
        }
        if (-not $syncHash.SyslogEnabled -or $null -eq $udpClient) {
            Start-Sleep -Milliseconds 500
            continue
        }

        try {
            $bytes = $udpClient.Receive([ref]$remoteEP)
            if ($null -ne $bytes -and $bytes.Length -gt 0) {
                $rawMsg = [System.Text.Encoding]::UTF8.GetString($bytes)
                $srcIp = $remoteEP.Address.ToString()
                # 登録済みの機器からのログだけを受け付ける。無視した数と送信元は画面の受信状態に出す
                if (-not (Test-LogSourceAllowed -SourceIp $srcIp -Devices $syncHash.Devices)) {
                    # 送信元を先に書く。逆だと、画面が間に読んだとき「数は増えたのに送信元が空」に見える
                    $syncHash.LogRejectedLastIp = $srcIp
                    $syncHash.LogRejectedCount = [int]$syncHash.LogRejectedCount + 1
                    continue
                }
                $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                
                $severity = "Informational"
                $cleanMsg = $rawMsg
                # (?s): 改行を含む複数行メッセージでも重要度 (PRI) を読み取る
                # (以前は改行があると一致せず、重要度が常に Informational・先頭に "<189>" 等が残ったまま表示されていた)
                if ($rawMsg -match '(?s)^<(\d{1,3})>(.*)$') {
                    $pri = [int]$matches[1]
                    $cleanMsg = $matches[2].Trim()
                    $sevCode = $pri % 8
                    $sevMap = @{
                        0 = "Emergency"; 1 = "Alert"; 2 = "Critical"; 3 = "Error";
                        4 = "Warning"; 5 = "Notice"; 6 = "Informational"; 7 = "Debug"
                    }
                    if ($sevMap.ContainsKey($sevCode)) {
                        $severity = $sevMap[$sevCode]
                    }
                }

                $logEntry = @{
                    Timestamp = $ts
                    SourceIP  = $srcIp
                    Severity  = $severity
                    Message   = $cleanMsg
                    Kind      = "Syslog"
                }

                [System.Threading.Monitor]::Enter($syncHash.SyslogQueue.SyncRoot)
                try {
                    $syncHash.SyslogQueue.Insert(0, $logEntry)
                    while ($syncHash.SyslogQueue.Count -gt 500) {
                        $syncHash.SyslogQueue.RemoveAt($syncHash.SyslogQueue.Count - 1)
                    }
                }
                finally {
                    [System.Threading.Monitor]::Exit($syncHash.SyslogQueue.SyncRoot)
                }
            }
        }
        catch [System.Net.Sockets.SocketException] {
            # Timeout is normal for non-blocking receive
        }
        catch {
            Start-Sleep -Milliseconds 200
        }
    }

    if ($null -ne $udpClient) {
        try { $udpClient.Close(); $udpClient.Dispose() } catch {}
    }
}

$syslogPipeline = $syslogRunspace.CreatePipeline()
$null = $syslogPipeline.Commands.AddScript($syslogScriptBlock)
$syslogAsyncResult = $syslogPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 2.11 SNMP Trap 受信スレッド (UDP 162 / 開けないときは 1162)
# 機器が自分から送ってくる異常の知らせ (Trap) を受け取り、Syslog と同じ一覧に入れて画面に表示する。
# v1 / v2c に対応。v3 は暗号化されていて読めないため、届いたことだけを表示する。
# ─────────────────────────────────────────
$trapRunspace = [runspacefactory]::CreateRunspace()
$trapRunspace.ApartmentState = "STA"
$trapRunspace.ThreadOptions = "ReuseThread"
$trapRunspace.Open()
$trapRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$trapScriptBlock = {
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\SnmpService.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    # 送信元の確認 (Test-LogSourceAllowed) にだけ使うので、AccessGuard.psm1 だけを読み込む
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\core\AccessGuard.psm1") -DisableNameChecking -ErrorAction SilentlyContinue

    $openTrapPort = {
        param($wantPort)
        $client = $null
        $syncHash.TrapListenPort = 0
        $syncHash.TrapListenError = ""
        try {
            $client = [System.Net.Sockets.UdpClient]::new($wantPort)
            $syncHash.TrapListenPort = $wantPort
        }
        catch {
            $firstErr = $_.Exception.InnerException.Message
            if (-not $firstErr) { $firstErr = $_.Exception.Message }
            try {
                $client = [System.Net.Sockets.UdpClient]::new(1162)
                $syncHash.TrapListenPort = 1162
                $syncHash.TrapListenError = "UDP $wantPort を開けなかったため 1162 で受信しています。Windows の SNMP Trap サービスなどが使っている可能性があります ($firstErr)"
            }
            catch {
                $syncHash.TrapListenError = "UDP $wantPort / 1162 のどちらも開けません ($firstErr)"
            }
        }
        if ($null -ne $client) { $client.Client.ReceiveTimeout = 1000 }
        return $client
    }

    $addTrapEntry = {
        param($srcIp, $severity, $message)
        $entry = @{
            Timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            SourceIP  = $srcIp
            Severity  = $severity
            Message   = $message
            Kind      = "Trap"
        }
        [System.Threading.Monitor]::Enter($syncHash.SyslogQueue.SyncRoot)
        try {
            $syncHash.SyslogQueue.Insert(0, $entry)
            while ($syncHash.SyslogQueue.Count -gt 500) { $syncHash.SyslogQueue.RemoveAt($syncHash.SyslogQueue.Count - 1) }
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.SyslogQueue.SyncRoot)
        }
    }

    $wantedPort = if ($syncHash.TrapPort) { [int]$syncHash.TrapPort } else { 162 }
    $udpClient = & $openTrapPort $wantedPort
    $remoteEP = [System.Net.IPEndPoint]::new([System.Net.IPAddress]::Any, 0)
    $v3NoticeTimes = @{}   # 同じ機器からの v3 の案内は 1 分に 1 回までにする

    while ($syncHash.Running) {
        $newWanted = if ($syncHash.TrapPort) { [int]$syncHash.TrapPort } else { 162 }
        if ($newWanted -ne $wantedPort) {
            if ($null -ne $udpClient) { try { $udpClient.Close() } catch {} }
            $wantedPort = $newWanted
            $udpClient = & $openTrapPort $wantedPort
        }
        if (-not $syncHash.SyslogEnabled -or $null -eq $udpClient) {
            Start-Sleep -Milliseconds 500
            continue
        }

        try {
            $bytes = $udpClient.Receive([ref]$remoteEP)
        }
        catch {
            # 受信待ちの時間切れは正常 (1秒ごとに終了の確認をするため)
            continue
        }
        if ($null -eq $bytes -or $bytes.Length -eq 0) { continue }

        try {
            $srcIp = $remoteEP.Address.ToString()
            # 登録済みの機器からの Trap だけを受け付ける。未登録の相手には Inform の返事も送らない
            if (-not (Test-LogSourceAllowed -SourceIp $srcIp -Devices $syncHash.Devices)) {
                # 送信元を先に書く。逆だと、画面が間に読んだとき「数は増えたのに送信元が空」に見える
                $syncHash.LogRejectedLastIp = $srcIp
                $syncHash.LogRejectedCount = [int]$syncHash.LogRejectedCount + 1
                continue
            }
            $trap = ConvertFrom-SnmpTrapPacket -Packet $bytes
            if ($trap.Version -eq "v3") {
                $lastNotice = $v3NoticeTimes[$srcIp]
                if ($null -eq $lastNotice -or ((Get-Date) - $lastNotice).TotalSeconds -ge 60) {
                    $v3NoticeTimes[$srcIp] = Get-Date
                    & $addTrapEntry $srcIp "Notice" "[SNMP Trap v3] SNMPv3 の Trap が届きましたが、暗号化されているため内容は表示できません。機器側で v1 / v2c の Trap を送る設定にしてください。"
                }
                continue
            }
            # Inform は「受け取りました」の返事を待っているので、種類だけ Response に変えて送り返す
            if ($trap.Pdu -eq "Inform") {
                $reply = [byte[]]$bytes.Clone()
                $reply[$trap.PduTagOffset] = 0xA2
                $null = $udpClient.Send($reply, $reply.Length, $remoteEP)
            }
            $display = Get-SnmpTrapDisplay -Trap $trap
            & $addTrapEntry $srcIp $display.Severity $display.Message
        }
        catch {
            # SNMP として読めないデータは無視する (ネットワーク上の無関係なデータで一覧を埋めないため)
            continue
        }
    }

    if ($null -ne $udpClient) { try { $udpClient.Close(); $udpClient.Dispose() } catch {} }
}

$trapPipeline = $trapRunspace.CreatePipeline()
$null = $trapPipeline.Commands.AddScript($trapScriptBlock)
$trapAsyncResult = $trapPipeline.InvokeAsync()

# ─────────────────────────────────────────
# 2.12 OBR の無線接続状況を確認するスレッド (機器ごとに 10 秒間隔)
# 確認に時間がかかっても監視や画面を止めないよう、別スレッドで動かす
# ─────────────────────────────────────────
$obrRunspace = [runspacefactory]::CreateRunspace()
$obrRunspace.ApartmentState = "STA"
$obrRunspace.ThreadOptions = "ReuseThread"
$obrRunspace.Open()
$obrRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)

$obrScriptBlock = {
    # パスワードの復号 (Unprotect-SecretString) にだけ使うので、Secrets.psm1 だけを読み込む
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\core\Secrets.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
    Import-Module (Join-Path $syncHash.PSScriptRoot "modules\monitoring\ObrStatus.psm1") -DisableNameChecking -ErrorAction SilentlyContinue

    $nextCheck = @{}      # 機器ごとの次の確認時刻
    $lastPassword = @{}   # パスワードが変わったらすぐ確認し直すために覚えておく
    $runningChecks = @{}  # 確認中の機器 (応答の遅い機器が他の機器の確認を待たせないよう、同時に進める)
    $checkPoolState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
    $checkPoolState.ImportPSModule(@((Join-Path $syncHash.PSScriptRoot "modules\monitoring\ObrStatus.psm1")))
    $checkPool = [runspacefactory]::CreateRunspacePool(1, 8, $checkPoolState, $Host)
    $checkPool.Open()
    # 確認結果を履歴の待ち行列に入れる (ファイルへの書き込みは記録専用スレッドが行うので、ドライブが止まっても確認は止まらない)
    $addObrHistory = {
        param($deviceIp, $entry)
        if ($syncHash.LoggingEnabled -eq $false) { return }
        $queue = $syncHash.ObrHistoryQueue
        $null = $queue.Add(@{
                ip        = $deviceIp
                name      = if ($syncHash.DeviceName.ContainsKey($deviceIp)) { $syncHash.DeviceName[$deviceIp] } else { $deviceIp }
                state     = $entry.state
                ssid      = $entry.ssid
                bssid     = $entry.bssid
                channel   = $entry.channel
                signalDbm = $entry.signalDbm
                txBitrate = $entry.txBitrate
                checkedAt = $entry.checkedAt
            })
        if ($queue.Count -gt 5500) {
            [System.Threading.Monitor]::Enter($queue.SyncRoot)
            try { $queue.RemoveRange(0, $queue.Count - 5000) }
            finally { [System.Threading.Monitor]::Exit($queue.SyncRoot) }
        }
    }

    while ($syncHash.Running) {
        # 終わった確認の結果を受け取る
        foreach ($ip in @($runningChecks.Keys)) {
            $check = $runningChecks[$ip]
            if (-not $check.Handle.IsCompleted) { continue }
            $runningChecks.Remove($ip)
            $obr = $null
            try { $obr = @($check.Shell.EndInvoke($check.Handle)) | Select-Object -Last 1 } catch {}
            $check.Shell.Dispose()
            # 確認中にパスワードの変更や監視の停止があったときは、古い結果を使わない
            $stillEnabled = $syncHash.ObrEnabled.ContainsKey($ip) -and $syncHash.ObrEnabled[$ip] -and
                            -not ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip])
            if (-not $stillEnabled -or $lastPassword[$ip] -ne $check.Cipher) { continue }
            if ($null -eq $obr) {
                $syncHash.ObrStatus[$ip] = @{ state = "Unreachable"; checkedAt = $check.CheckedAt }
            }
            else {
                $syncHash.ObrStatus[$ip] = @{
                    state     = $obr.State
                    ssid      = $obr.Ssid
                    bssid     = $obr.Bssid
                    channel   = $obr.Channel
                    signalDbm = $obr.SignalDbm
                    txBitrate = $obr.TxBitrate
                    checkedAt = $check.CheckedAt
                }
                # パスワードが違うときは 5 分おきにする (短い間隔で失敗を繰り返すと機器側で拒否される恐れがあるため)
                if ($obr.State -eq "LoginFailed") { $nextCheck[$ip] = $check.StartedUtc.AddMinutes(5) }
            }
            & $addObrHistory $ip $syncHash.ObrStatus[$ip]
        }

        $now = [DateTime]::UtcNow
        foreach ($ip in @($syncHash.Devices)) {
            if (-not $syncHash.Running) { break }
            $enabled = $syncHash.ObrEnabled.ContainsKey($ip) -and $syncHash.ObrEnabled[$ip] -and
                       -not ($syncHash.IsMonitored.ContainsKey($ip) -and -not $syncHash.IsMonitored[$ip])
            if (-not $enabled) {
                if ($syncHash.ObrStatus.ContainsKey($ip)) { $syncHash.ObrStatus.Remove($ip) }
                $nextCheck.Remove($ip)
                continue
            }

            $cipher = if ($syncHash.ObrPassword.ContainsKey($ip)) { [string]$syncHash.ObrPassword[$ip] } else { "" }
            if ($lastPassword[$ip] -ne $cipher) {
                $lastPassword[$ip] = $cipher
                $nextCheck.Remove($ip)
            }
            if ($runningChecks.ContainsKey($ip)) { continue }
            if ($nextCheck.ContainsKey($ip) -and $now -lt $nextCheck[$ip]) { continue }
            $nextCheck[$ip] = $now.AddSeconds(10)

            $checkedAt = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            if ([string]::IsNullOrEmpty($cipher)) {
                $syncHash.ObrStatus[$ip] = @{ state = "NoPassword"; checkedAt = $checkedAt }
                continue
            }
            $password = Unprotect-SecretString $cipher
            if ([string]::IsNullOrEmpty($password)) {
                $syncHash.ObrStatus[$ip] = @{ state = "DecryptFailed"; checkedAt = $checkedAt }
                continue
            }
            # Ping が通っていない機器には問い合わせない (タイムアウト待ちを避ける)
            $pingEntry = if ($syncHash.Status.ContainsKey($ip)) { $syncHash.Status[$ip] } else { $null }
            if ($null -ne $pingEntry -and $pingEntry.status -in @("Failed", "Error")) {
                $syncHash.ObrStatus[$ip] = @{ state = "Unreachable"; checkedAt = $checkedAt }
                & $addObrHistory $ip $syncHash.ObrStatus[$ip]
                continue
            }
            $shell = [powershell]::Create()
            $shell.RunspacePool = $checkPool
            $null = $shell.AddScript({ param($target, $secret) Get-ObrWirelessStatus -HostName $target -Password $secret }).AddArgument($ip).AddArgument($password)
            $runningChecks[$ip] = @{ Shell = $shell; Handle = $shell.BeginInvoke(); Cipher = $cipher; CheckedAt = $checkedAt; StartedUtc = $now }
        }
        Start-Sleep -Seconds 1
    }

    # 終了時は確認の完了を待たない (機器が応答しないと終了が遅れるため)
    foreach ($check in $runningChecks.Values) { try { $null = $check.Shell.BeginStop($null, $null) } catch {} }
    try { $null = $checkPool.BeginClose($null, $null) } catch {}
}

$obrPipeline = $obrRunspace.CreatePipeline()
$null = $obrPipeline.Commands.AddScript($obrScriptBlock)
$obrAsyncResult = $obrPipeline.InvokeAsync()

# devices.json の 1 機器分を読み込む処理 (Set-DeviceRecordInSyncHash) は、起動時の読み込みの直前に移した。

# 応答の部品 (Write-JsonResponse / Get-MimeType / Read-JsonRequestBody) は modules\core\HttpResponse.psm1 にある (Common.psm1 経由で読み込み済み)。
# 以前はここにも同じ名前の関数があり、モジュールのものを上書きしていた。ここに作り直さないこと。



# ─────────────────────────────────────────
# 2.95 Shared RunspacePool for Async HTTP Tasks (Runspace-safe replacement for ThreadPool)
# ─────────────────────────────────────────
$iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
$iss.Variables.Add(([System.Management.Automation.Runspaces.SessionStateVariableEntry]::new("syncHash", $syncHash, $null)))
$iss.Variables.Add(([System.Management.Automation.Runspaces.SessionStateVariableEntry]::new("ReportsDir", $ReportsDir, $null)))
# 【このスレッド群で使える関数】下で読み込む 3 つのモジュールの関数を使う。
# 以前はここで、Server.ps1 の関数の写し (Write-JsonResponse・Invoke-SnmpGetUnified・Invoke-SnmpWalkUnified・
# Log-Audit・Test-WebAndSslEndpoint) も足していた。しかし $iss では、モジュールとして読み込んだ関数が、
# 同じ名前の写しより必ず優先される (足した順番によらない。PowerShell 5.1 で確かめた)。
# 5 つともモジュールに同じ名前の関数があるため、写しは一度も使われておらず、消した。
# 【変更するときの注意】
# - ここで Server.ps1 の関数を写しても、モジュールに同じ名前の関数があれば使われない。
#   別スレッドの動きを変えたいときは、モジュールの関数を直すこと。
# - 機器の詳細の SNMP 情報など、ここで動く SNMP の問い合わせは SnmpService.psm1 の Invoke-SnmpGetUnified /
#   Invoke-SnmpWalkUnified を使う (Server.ps1 の $snmpHelpersScript の同じ名前の関数ではない)。
# Webhook / メール送信関数は AlertManager.psm1 から読み込む
$iss.ImportPSModule(@((Join-Path $PSScriptRoot "modules\monitoring\AlertManager.psm1")))
# 操作履歴 (Log-Audit) と応答の部品 (Write-JsonResponse) のため、Common.psm1 (AppLog.psm1 などをまとめて読み込む入口) を読み込む
# (読み込まないと「モジュール 'Common' を読み込めません」で失敗し、リモート操作などで操作履歴が残らず、
#  エラー処理でも同じ失敗が起きて画面へ結果が返らずタイムアウトしていた)
$iss.ImportPSModule(@((Join-Path $PSScriptRoot "modules\core\Common.psm1")))
# SNMP の問い合わせ (Invoke-SnmpGetUnified など) と、Web / SSL の確認 (Test-WebAndSslEndpoint) のため、SnmpService.psm1 を読み込む
$iss.ImportPSModule(@((Join-Path $PSScriptRoot "modules\monitoring\SnmpService.psm1")))

$asyncWorkerPool = [runspacefactory]::CreateRunspacePool(1, 10, $iss, $Host)
$asyncWorkerPool.ThreadOptions = "ReuseThread"
$asyncWorkerPool.Open()
$script:AsyncHttpJobs = [System.Collections.ArrayList]::new()

# 時間のかかる API の処理を、共通のスレッド群 ($asyncWorkerPool) で動かす。メインのループを止めないために使う。
# 入力は処理の中身と引数。処理の中で応答を返すので、呼んだ側は応答を書かずに continue する。
# 終わった処理の後片付けは、次に呼ばれたときにここで行う (専用の見回りを増やさないため)。
# 注意: スクリプトブロックの中から外の変数は見えない。必要な値は -ArgumentList で渡す。
function Start-BackgroundScript {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [object[]]$ArgumentList = @()
    )
    for ($idx = $script:AsyncHttpJobs.Count - 1; $idx -ge 0; $idx--) {
        $jobItem = $script:AsyncHttpJobs[$idx]
        if ($jobItem.Handle.IsCompleted) {
            try { $null = $jobItem.PS.EndInvoke($jobItem.Handle) } catch {}
            try { $jobItem.PS.Dispose() } catch {}
            $script:AsyncHttpJobs.RemoveAt($idx)
        }
    }
    $psInst = [powershell]::Create()
    $psInst.RunspacePool = $asyncWorkerPool
    $null = $psInst.AddScript($ScriptBlock)
    foreach ($argItem in $ArgumentList) {
        $null = $psInst.AddArgument($argItem)
    }
    $asyncHandle = $psInst.BeginInvoke()
    $null = $script:AsyncHttpJobs.Add(@{ PS = $psInst; Handle = $asyncHandle })
}

# ─────────────────────────────────────────
# 3. HTTP Server – non-blocking with async GetContext
# ─────────────────────────────────────────
$listener = [System.Net.HttpListener]::new()
$listener.Prefixes.Add("http://localhost:$port/")
try {
    $listener.Start()
    $syncHash.Listener = $listener
    Write-Host "Network Monitor Server running at http://localhost:$port/" -ForegroundColor Green
    Write-Host "Press [Enter] to stop and save logs." -ForegroundColor Yellow
    # 監視画面 (ブラウザー) を閉じるとどうなるかは設定で変わるので、起動のたびに、今の動きを黒い画面に出す
    if ($syncHash.AutoShutdownOnDisconnect) {
        Write-Host "監視画面 (ブラウザー) を閉じると、約 10 秒後に監視も終わります。" -ForegroundColor Yellow
    }
    else {
        Write-Host "監視画面 (ブラウザー) を閉じても、監視は続きます。終えるときは、この黒い画面で Enter キーを押してください。" -ForegroundColor Yellow
        Write-Host "監視画面を開き直すときは、Start-Monitor.bat をダブルクリックしてください。" -ForegroundColor Yellow
    }
}
catch {
    Write-Host "Failed to start HTTP listener: $($_.Exception.Message)" -ForegroundColor Red
    $syncHash.Running = $false
    $runspace.Close(); $runspace.Dispose()
    exit
}

# Dedicated runspace: watch for Enter key, browser disconnect, or shutdown signal
$keyRunspace = [runspacefactory]::CreateRunspace()
$keyRunspace.ApartmentState = "STA"
$keyRunspace.ThreadOptions = "ReuseThread"
$keyRunspace.Open()
$keyRunspace.SessionStateProxy.SetVariable("syncHash", $syncHash)
$keyRunspace.SessionStateProxy.SetVariable("ListenerRef", $listener)

$keyScript = {
    # 黒い画面に 1 行出す (必要なら debug.log にも残す)
    # 入力: $Text = 出す文、$ToLog = debug.log にも残すか  結果: なし (書けなくても監視には影響させない)
    # なぜ Write-Host ではないか: このスレッドは黒い画面とつながっていないので、Write-Host では何も出ない。
    #   以前は終わった理由を Write-Host で書いていたので、監視が終わっても、どこにも理由が残っていなかった
    $writeNotice = {
        param([string]$Text, [bool]$ToLog = $false)
        try { [System.Console]::WriteLine($Text) } catch {}
        if ($ToLog) {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [SHUTDOWN] $Text`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
    }

    # 黒い画面が × で閉じられたときに、記録を保存してから終われるようにする (しくみは ConsoleGuard.psm1 の説明を参照)
    # 用意できなくても監視は続ける (× で閉じたときに、最後の記録と報告書が残らないだけ)。気づけるように debug.log に残す
    $hasConsoleGuard = $false
    try {
        Import-Module (Join-Path $syncHash.PSScriptRoot "modules\core\ConsoleGuard.psm1") -DisableNameChecking -ErrorAction Stop
        $hasConsoleGuard = Install-ConsoleCloseGuard
    }
    catch {
        try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [WARNING] 黒い画面を × で閉じたときの保存を用意できませんでした: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
    }

    $stopReason = ""   # 監視を終える理由。黒い画面と debug.log に残し、「なぜ終わったか」をあとから調べられるようにする
    # iperf3 の計測中か。計測の終わりに届くサーバー側のログを失わないよう、ブラウザを閉じたことによる終了を計測の完了まで待つ
    # DeadlineUtc を過ぎたら計測中とみなさない (iperf3 が応答しなくなっても、サーバーが止まれなくならないようにするため)
    $isIperfMeasuring = {
        $state = $syncHash.IperfState
        return ($state -and $state.Running -and $state.DeadlineUtc -and [DateTime]::UtcNow -lt $state.DeadlineUtc)
    }
    # UDP の計測中か。サーバー側のログがあるのは UDP だけなので、明示の終了操作は UDP のときだけ待つ
    $isUdpMeasuring = { return ((& $isIperfMeasuring) -and $syncHash.IperfState.IsUdp) }
    $enterPressedOnce = $false     # Enter キーを押して、計測の完了を待っているか
    $waitedForIperf = $false       # 「監視終了」ボタンの終了で、計測の完了を待っていたか
    while ($true) {
        # 0. 黒い画面が × で閉じられた。Windows に約 5 秒で止められるので、ほかの確認より先に調べる
        if ($hasConsoleGuard -and (Test-ConsoleClosing)) {
            $syncHash.ConsoleClosing = $true
            $stopReason = "黒い画面が閉じられたので、記録を保存して監視を終わります。"
            break
        }

        # 1. Console key detection (if console handle is available)
        try {
            if ([System.Console]::KeyAvailable) {
                $key = [System.Console]::ReadKey($true)
                if ($key.Key -eq [System.ConsoleKey]::Enter) {
                    # UDP の計測中は、1 回目は完了を待つ。急ぐときのために、2 回目はすぐに終了する
                    if ((& $isUdpMeasuring) -and -not $enterPressedOnce) {
                        $enterPressedOnce = $true
                        & $writeNotice "Enter キーが押されました。UDP の計測が終わるのを待っています (相手側のログを保存するため)。すぐに終えるときは、もう一度 Enter キーを押してください。"
                    }
                    else {
                        $stopReason = "黒い画面で Enter キーが押されたので、記録を保存して監視を終わります。"
                        break
                    }
                }
            }
        }
        catch { }

        if ($enterPressedOnce -and -not (& $isUdpMeasuring)) {
            $stopReason = "Enter キーが押され、UDP の計測も終わったので、記録を保存して監視を終わります。"
            break
        }

        # 2. Browser shutdown signal (/api/shutdown beacon)
        if ($syncHash.PendingShutdown -and [DateTime]::UtcNow -gt $syncHash.PendingShutdownTime) {
            # ブラウザを閉じたときはすべての計測を、「監視終了」ボタンのときは UDP の計測だけ、完了まで待つ
            $mustWait = if ($syncHash.PendingShutdownForced) { & $isUdpMeasuring } else { & $isIperfMeasuring }
            if ($mustWait) {
                $waitedForIperf = $true
            }
            elseif ($waitedForIperf -and $syncHash.PendingShutdownForced) {
                # 画面がサーバー側のログをダウンロードする時間を残すため、完了後 15 秒は動かしておく
                $waitedForIperf = $false
                $syncHash.PendingShutdownTime = [DateTime]::UtcNow.AddSeconds(15)
            }
            else {
                $stopReason = if ($syncHash.PendingShutdownForced) { "画面の「監視終了＆報告書」で、監視の終了が指示されました。" }
                else { "監視画面 (ブラウザー) が閉じられたので、記録を保存して監視を終わります (左のメニューの「画面を閉じても監視を続ける」が OFF のため)。" }
                break
            }
        }

        # 2b. 監視を続ける設定で、画面が閉じられた: 黒い画面に、続いていることと、終え方・開き直し方を出す
        #     再読み込み (F5) でも「閉じた」合図が届くので、10 秒待っても画面が戻らないときだけ出す (戻ると受付のループが $null に戻す)
        $screenClosedUtc = $syncHash.ScreenClosedUtc
        if ($null -ne $screenClosedUtc -and ([DateTime]::UtcNow - $screenClosedUtc).TotalSeconds -ge 10) {
            $syncHash.ScreenClosedUtc = $null
            & $writeNotice ""
            & $writeNotice "【お知らせ】監視画面 (ブラウザー) が閉じられました。監視は続いています ($((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')))。"
            & $writeNotice "  画面を開き直すとき: Start-Monitor.bat をダブルクリックしてください。"
            & $writeNotice "  監視を終えるとき  : この黒い画面で Enter キーを押してください。"
        }

        # 3. 「画面を閉じたら終わる」設定のとき: 画面からの通信が途絶えたまま HeartbeatTimeoutSec を過ぎたら終わる
        #    (ブラウザーが落ちたときなど、閉じた合図が届かなかった場合の備え)
        if ($syncHash.AutoShutdownOnDisconnect -eq $true) {
            $timeoutSec = if ($syncHash.HeartbeatTimeoutSec) { [int]$syncHash.HeartbeatTimeoutSec } else { 600 }
            
            if ($syncHash.HasClientConnected) {
                $timeSinceLastActivity = ([DateTime]::UtcNow - $syncHash.LastClientActivity).TotalSeconds
                if ($timeSinceLastActivity -gt $timeoutSec -and -not (& $isIperfMeasuring)) {
                    $stopReason = "監視画面 (ブラウザー) からの通信が $([int]$timeSinceLastActivity) 秒間ないので、記録を保存して監視を終わります (左のメニューの「画面を閉じても監視を続ける」が OFF のため)。"
                    break
                }
            }
        }

        [System.Threading.Thread]::Sleep(200)
    }

    & $writeNotice $stopReason $true
    $syncHash.Shutdown = $true
    try { $ListenerRef.Stop() } catch {}
}
# 定期メンテナンスの前回実行時刻 (起動時に同じ処理を済ませているので、次回は6時間後)
$script:LastMaintenanceUtc = [DateTime]::UtcNow


$keyPipeline = $keyRunspace.CreatePipeline()
$null = $keyPipeline.Commands.AddScript($keyScript)
$null = $keyPipeline.InvokeAsync()

try {
    while ($listener.IsListening) {
        $context = $null
        try { $context = $listener.GetContext() } catch { break }
        if ($null -eq $context) { break }

        $request = $context.Request
        $response = $context.Response
        $urlPath = $request.Url.LocalPath
        $method = $request.HttpMethod

        # 別サイトの画面の中に監視画面を埋め込ませない (見えない画面を重ねて誤操作させる攻撃を防ぐ)
        # nosniff は、ブラウザがファイルの種類を推測して別の形式として実行するのを防ぐ
        $response.Headers.Add("X-Frame-Options", "DENY")
        $response.Headers.Add("Content-Security-Policy", "frame-ancestors 'none'")
        $response.Headers.Add("X-Content-Type-Options", "nosniff")

        # このPC以外からの接続は、画面の表示も含めてすべて拒否する (コマンド実行などの API を他のPCから使わせない)
        $clientAllowed = $false
        try {
            $clientAllowed = Test-ClientAddressAllowed -Address $request.RemoteEndPoint.Address
        } catch {
            # AccessGuard.psm1 が読み込めないときも、このPCからの接続だけは受け付ける (Watchdog の確認を止めないため)
            Write-Host "Client address check unavailable: $($_.Exception.Message)" -ForegroundColor Red
            try { $clientAllowed = [System.Net.IPAddress]::IsLoopback($request.RemoteEndPoint.Address) } catch {}
        }
        if (-not $clientAllowed) {
            Write-Host "Blocked non-local request: $method $urlPath (From: $($request.RemoteEndPoint))" -ForegroundColor Red
            try { Write-JsonResponse $response @{ error = "Only connections from this PC are allowed"; success = $false; status = "FORBIDDEN_CLIENT" } 403 } catch {}
            try { $response.Close() } catch {}
            continue
        }

        # CSRF guard: reject /api/* calls made by other websites open in the same browser
        if ($urlPath.StartsWith("/api/")) {
            $reqOrigin = $request.Headers["Origin"]
            $reqFetchSite = $request.Headers["Sec-Fetch-Site"]
            try {
                $apiAllowed = Test-ApiRequestAllowed -Origin $reqOrigin -SecFetchSite $reqFetchSite -Port $port
            } catch {
                # AccessGuard.psm1 failed to load: fail closed for browser requests, keep header-less clients (Watchdog) working
                Write-Host "CSRF check unavailable: $($_.Exception.Message)" -ForegroundColor Red
                $apiAllowed = [string]::IsNullOrEmpty($reqOrigin) -and [string]::IsNullOrEmpty($reqFetchSite)
            }
            if (-not $apiAllowed) {
                Write-Host "Blocked cross-site API request: $method $urlPath (Origin: $reqOrigin, Sec-Fetch-Site: $reqFetchSite)" -ForegroundColor Red
                try { Write-JsonResponse $response @{ error = "Cross-site request blocked"; success = $false; status = "FORBIDDEN_ORIGIN" } 403 } catch {}
                try { $response.Close() } catch {}
                continue
            }
        }

        # 合言葉の確認。/api/health だけは Watchdog の死活確認に使うので対象外にする
        # ブラウザはクッキー、テストなどのプログラムは X-NDM-Auth ヘッダーで渡す
        if ($urlPath -ne "/api/health") {
            # Start-Monitor.bat が開く「/?auth=合言葉」: ブラウザに記憶させ、アドレス欄から合言葉を消すために「/」へ移動させる
            # HttpOnly: ページのスクリプトから読めない  SameSite=Strict: 別のサイトからの要求には付かない
            $queryToken = $request.QueryString["auth"]
            if ($urlPath -eq "/" -and $method -eq "GET" -and $queryToken -and (Test-AuthTokenValid -Provided $queryToken -Expected $appAuthToken)) {
                $response.AppendHeader("Set-Cookie", "NDM_Auth=$appAuthToken; Path=/; HttpOnly; SameSite=Strict; Max-Age=31536000")
                $response.StatusCode = 302
                $response.AddHeader("Location", "/")
                try { $response.Close() } catch {}
                continue
            }

            $authCookie = $request.Cookies["NDM_Auth"]
            $providedToken = if ($authCookie) { $authCookie.Value } else { $request.Headers["X-NDM-Auth"] }
            $isAuthorized = $false
            try { $isAuthorized = Test-AuthTokenValid -Provided $providedToken -Expected $appAuthToken } catch {}
            if (-not $isAuthorized) {
                if ($urlPath.StartsWith("/api/")) {
                    try { Write-JsonResponse $response @{ error = "Authentication required. Open the monitor from Start-Monitor.bat."; success = $false; status = "UNAUTHORIZED" } 401 } catch {}
                }
                else {
                    $deniedHtml = '<!DOCTYPE html><html lang="ja"><head><meta charset="utf-8"><title>Network Device Monitor</title></head><body style="font-family:sans-serif;margin:48px;line-height:1.8;"><h1 style="font-size:1.4rem;">このブラウザでは監視画面を開けません</h1><p>監視ツールを動かしているパソコンで <strong>Start-Monitor.bat</strong> をダブルクリックして開いてください。すでに起動中でも、そのまま画面が開きます。</p></body></html>'
                    $deniedBytes = [System.Text.Encoding]::UTF8.GetBytes($deniedHtml)
                    try {
                        $response.StatusCode = 401
                        $response.ContentType = "text/html; charset=utf-8"
                        $response.ContentLength64 = $deniedBytes.Length
                        $response.OutputStream.Write($deniedBytes, 0, $deniedBytes.Length)
                    } catch {}
                }
                try { $response.Close() } catch {}
                continue
            }
        }

        # 定期メンテナンス (6時間ごと): 保存期間を過ぎたレポートの削除と debug.log の世代交代
        # (以前は起動時・終了時・保存期間の変更時にしか行わず、無人運用で長期間動かすと
        #  Reports フォルダや debug.log が再起動まで増え続けていた)
        if (([DateTime]::UtcNow - $script:LastMaintenanceUtc).TotalHours -ge 6) {
            $script:LastMaintenanceUtc = [DateTime]::UtcNow
            if ($syncHash.LogRetentionDays -gt 0) {
                try { Invoke-PurgeOldReports -reportsDirectory $ReportsDir -retentionDays $syncHash.LogRetentionDays -activeSessionDir $syncHash.SessionDir | Out-Null } catch {}
            }
            try {
                if ((Test-Path -LiteralPath $debugLogPath) -and (Get-Item -LiteralPath $debugLogPath).Length -gt 5MB) {
                    Move-Item -LiteralPath $debugLogPath -Destination (Join-Path $PSScriptRoot "debug_1.log") -Force -ErrorAction SilentlyContinue
                }
            }
            catch {}
        }

        # Update client activity on any request from browser
        # /api/health は Watchdog が15秒ごとに呼ぶ死活確認で、画面 (ブラウザ) は使わない。これを「画面からの通信」と数えると
        # ブラウザを閉じても終了予約が取り消され、無通信10分での自動終了も働かなくなるため除外する
        $isBrowserActivity = ($urlPath -ne "/api/health")
        if ($isBrowserActivity) {
            $syncHash.HasClientConnected = $true
            $syncHash.LastClientActivity = [DateTime]::UtcNow
        }

        if ($isBrowserActivity -and $urlPath -ne "/api/shutdown") {
            $syncHash.ScreenClosedUtc = $null   # 画面が開いている (再読み込みや、別のタブが残っているときも含む)
            if ($syncHash.PendingShutdown -and -not $syncHash.PendingShutdownForced) {
                $syncHash.PendingShutdown = $false
                Write-Host "Shutdown cancelled (client reconnected/active)." -ForegroundColor Green
            }
        }

        # ここから API の振り分け。URL と HTTP の種類 (GET / POST) が一致した 1 か所だけを実行する
        # 探し方: system\api の中で「"/api/config"」のように検索する。各 API の先頭に、目的・入力・結果を書いてある
        # 応答の返し方は 3 通り:
        #   1. Write-JsonResponse: JSON を返して接続を閉じる。ふつうはこれを使う
        #   2. ファイルを直接書き込んで閉じる: ダウンロードの API
        #   3. Start-BackgroundScript で別スレッドに任せる: 時間のかかる API。応答はそのスレッドが返すので、ここでは閉じない
        # 変更するときの注意: このループは 1 本しかない。ここで長く待つと画面の更新や Watchdog の確認まで止まるので、時間のかかる処理は 3 にすること
        if ($urlPath.StartsWith("/api/")) {
            try {
                # 一致する API の処理を探して実行する。処理は system\api\*.ps1 にあり、起動時に Register-ApiRoute で登録している
                # 「.」(ドット) を付けて実行するのは、処理をこのループと同じ場所 (スコープ) で動かすため。
                # こうすると、処理の中から $request や $response などをそのまま使え、continue で次の要求へ進めます
                $apiRouteHandler = Find-ApiRoute -Method $method -Path $urlPath
                if ($null -ne $apiRouteHandler) {
                    . $apiRouteHandler
                }
                else {
                    # どの API にも当てはまらなかったとき
                    Write-JsonResponse $response @{ error = "Not found" } 404
                }
            }
            catch {
                # 各 API の中で予期しないエラーが起きたときの受け皿。サーバーは止めずに 500 を返し、次の要求の受付へ進む
                Write-JsonResponse $response @{ error = $_.Exception.Message } 500
            }
        }
        else {
            # Static files
            if ($urlPath -eq "/favicon.ico") {
                $response.StatusCode = 204
                try { $response.Close() } catch {}
                continue
            }
            if ($urlPath -eq "/") { $urlPath = "/index.html" }
            $safePath = $urlPath -replace "^/", "" -replace "/", "\"
            $filePath = Join-Path $publicDir $safePath

            # public フォルダの外を指すパスは拒否する
            # (以前は "/..%5c..%5cconfig.json" のような URL で public の外のファイル (設定ファイル等) を読み出せた)
            $isInsidePublic = $false
            $resolvedPath = ""
            try {
                $resolvedPath = [System.IO.Path]::GetFullPath($filePath)
                $isInsidePublic = $resolvedPath.StartsWith($publicRootFull, [System.StringComparison]::OrdinalIgnoreCase)
            } catch {
                $isInsidePublic = $false
            }

            if ($isInsidePublic) {
                $cached = $null
                $hasCached = $staticAssetCache.TryGetValue($resolvedPath, [ref]$cached)
                # 更新日時を調べられないとき (アクセス権がない・パスの形が特殊など) は例外になる。
                # この部分は受付のループの try の中で catch が無く、例外がそのまま出るとサーバーが止まってしまうので、
                # ここで受け止めて「見つからない」(404) として扱う
                $currentWriteTime = $null
                try { $currentWriteTime = [System.IO.File]::GetLastWriteTimeUtc($resolvedPath) } catch { $cached = $null; $hasCached = $false }

                # まだ覚えていないか、ファイルが更新されていたら、ディスクから読み直す
                # (更新日時は 1 回の問い合わせで分かるので、毎回中身を読むより軽い)
                if ($null -eq $currentWriteTime) {
                    # 上で更新日時を調べられなかった。中身も配信しない (下の 404 へ進む)
                }
                elseif (-not $hasCached -or $cached.LastWriteTimeUtc -ne $currentWriteTime) {
                    if ([System.IO.File]::Exists($resolvedPath)) {
                        try {
                            $ext = [System.IO.Path]::GetExtension($resolvedPath)
                            $cached = [pscustomobject]@{
                                Buffer           = [System.IO.File]::ReadAllBytes($resolvedPath)
                                ContentType      = Get-MimeType $ext
                                LastWriteTimeUtc = $currentWriteTime
                            }
                            # 覚えてよいファイルだけ入れ物に入れる。覚えないファイル (アップロードした画像・大きいファイル) も、
                            # 今回読んだ中身で応答はする。以前に覚えていた古い中身が残らないよう、外しておく
                            if (Test-StaticAssetCacheable -FullPath $resolvedPath -Length $cached.Buffer.Length) {
                                $staticAssetCache[$resolvedPath] = $cached
                            }
                            elseif ($hasCached) {
                                $null = $staticAssetCache.TryRemove($resolvedPath, [ref]$null)
                            }
                        } catch {
                            $cached = $null
                        }
                    } else {
                        # ファイルが消されていたら、覚えていた中身も捨てる (消したファイルを配信し続けないため)
                        if ($hasCached) {
                            $null = $staticAssetCache.TryRemove($resolvedPath, [ref]$null)
                        }
                        $cached = $null
                    }
                }

                if ($null -ne $cached) {
                    $response.ContentType = $cached.ContentType
                    $response.StatusCode = 200
                    $buffer = $cached.Buffer
                    try { $response.ContentLength64 = $buffer.Length; $response.OutputStream.Write($buffer, 0, $buffer.Length) } catch {}
                } else {
                    $response.StatusCode = 404
                    try { $response.ContentLength64 = $notFoundBytes.Length; $response.OutputStream.Write($notFoundBytes, 0, $notFoundBytes.Length) } catch {}
                }
            } else {
                $response.StatusCode = 404
                try { $response.ContentLength64 = $notFoundBytes.Length; $response.OutputStream.Write($notFoundBytes, 0, $notFoundBytes.Length) } catch {}
            }
            try { $response.Close() } catch {}
        }
    }
}
finally {
    $syncHash.Running = $false

    if ($syncHash.Shutdown) {
        Write-Host "Stopping server..." -ForegroundColor Yellow
    }

    # 黒い画面が × で閉じられたときは、Windows に約 5 秒で止められる。記録の保存を先に済ませるため、
    # 通知の送信を待つ・記録に関係のないスレッドを閉じる・古い記録を削除する、の 3 つを飛ばす
    # (スレッドはプログラムが終わると一緒に止まる。古い記録の削除は、次の起動のときにも行われる)
    $isConsoleClosing = [bool]$syncHash.ConsoleClosing

    # Stop and close the background runspaces first to ensure no concurrent writes
    if ($null -ne $runspace) { try { $runspace.Close(); $runspace.Dispose() } catch {} }
    # 通知の送信のスレッドが、残りの通知を送ってみるのを待つ (最大 10 秒。送り先が不通のときに、終了が長引かないようにするため)
    if ($null -ne $alertPipeline -and -not $isConsoleClosing) {
        $alertWaitUntil = [DateTime]::UtcNow.AddSeconds(10)
        while ($alertPipeline.PipelineStateInfo.State -eq "Running" -and [DateTime]::UtcNow -lt $alertWaitUntil) { Start-Sleep -Milliseconds 100 }
    }
    if ($null -ne $diskWriterRunspace) { try { $diskWriterRunspace.Close(); $diskWriterRunspace.Dispose() } catch {} }
    # 記録に関係のないスレッド。応答のない機器を待っている途中だと、閉じるのに数秒かかることがある
    if (-not $isConsoleClosing) {
        if ($null -ne $alertRunspace) { try { $alertRunspace.Close(); $alertRunspace.Dispose() } catch {} }
        if ($null -ne $recordingRunspace) { try { $recordingRunspace.Close(); $recordingRunspace.Dispose() } catch {} }
        if ($null -ne $trapRunspace) { try { $trapRunspace.Close(); $trapRunspace.Dispose() } catch {} }
        if ($null -ne $obrRunspace) { try { $obrRunspace.Close(); $obrRunspace.Dispose() } catch {} }
        if ($null -ne $snmpRunspace) { try { $snmpRunspace.Close(); $snmpRunspace.Dispose() } catch {} }
        if ($null -ne $macRunspace) { try { $macRunspace.Close(); $macRunspace.Dispose() } catch {} }
        if ($null -ne $snmpDetailRunspace) { try { $snmpDetailRunspace.Close(); $snmpDetailRunspace.Dispose() } catch {} }
        if ($null -ne $asyncWorkerPool) { try { $asyncWorkerPool.Close(); $asyncWorkerPool.Dispose() } catch {} }
    }

    # 正しく終了したので、通知の状態のファイルを消す (次の起動では、止まっている機器を改めて通知するため)。
    # 送れずに残った通知があれば、失われることを debug.log に残す
    $unsentAlerts = @($syncHash.AlertDelivery.Queue.ToArray())
    if ($unsentAlerts.Count -gt 0) {
        $unsentText = ($unsentAlerts | Select-Object -First 20 | ForEach-Object { "$($_.channel):$($_.eventType) $($_.deviceName) $($_.occurredAt)" }) -join " / "
        try { [System.IO.File]::AppendAllText((Join-Path $PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] [ALERT] 送れないまま終了した通知が $($unsentAlerts.Count) 件あります: $unsentText`r`n", [System.Text.Encoding]::UTF8) } catch {}
    }
    foreach ($alertFile in @($alertStatePath, "$alertStatePath.tmp")) {
        try { if ([System.IO.File]::Exists($alertFile)) { [System.IO.File]::Delete($alertFile) } } catch {}
    }

    # 終了時に、まだ書き込んでいない OBR の無線状態の履歴を保存する
    if ($syncHash.ObrHistoryQueue.Count -gt 0) {
        try { $null = Write-ObrHistoryRows -SessionDir $syncHash.SessionDir -Rows $syncHash.ObrHistoryQueue.ToArray() } catch {}
    }

    # Save remaining history and append summary block for each device
$devices = $syncHash.Devices
    if ($syncHash.LoggingEnabled -ne $false -and $null -ne $devices) {
        $sjisEncoding = [System.Text.Encoding]::GetEncoding(932)
        foreach ($ip in $devices) {
            $safeIp = $ip -replace '[\\/:*?"<>|]', '_'
            $csvPath = Join-Path $syncHash.SessionDir "${safeIp}.csv"
            if (-not (Test-Path $csvPath)) {
                $altSafeIp = $ip -replace '[\.:_]', '_'
                $altCsvPath = Join-Path $syncHash.SessionDir "${altSafeIp}.csv"
                if (Test-Path $altCsvPath) { $csvPath = $altCsvPath }
            }
            
            # Skip if the CSV log file does not exist (meaning the device was never monitored/initialized this session)
            if (-not (Test-Path $csvPath)) {
                continue
            }
            
            $historyList = $syncHash.History[$ip]
            $linesToSave = @()
            if ($null -ne $historyList) {
                [System.Threading.Monitor]::Enter($historyList.SyncRoot)
                try {
                    if ($historyList.Count -gt 0) {
                        $linesToSave = $historyList.ToArray()
                        $historyList.Clear()
                    }
                }
                finally {
                    [System.Threading.Monitor]::Exit($historyList.SyncRoot)
                }
            }

            # Create file with header if it doesn't exist
            if (-not (Test-Path $csvPath)) {
                $header = "タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms`r`n"
                try {
                    [System.IO.File]::WriteAllText($csvPath, $header, $sjisEncoding)
                }
                catch {
                    Write-Host "Error creating CSV file on exit: $($_.Exception.Message)" -ForegroundColor Red
                }
            }

            if ($linesToSave.Count -gt 0) {
                $contentToAppend = ($linesToSave -join "`r`n") + "`r`n"
                try {
                    [System.IO.File]::AppendAllText($csvPath, $contentToAppend, $sjisEncoding)
                }
                catch {}
            }

            # Write summary block
            $stats = $syncHash.Stats[$ip]
            if ($null -ne $stats) {
                $total = $stats.Total
                $success = $stats.Success
                $failed = $stats.Failed
                $reachRate = if ($total -gt 0) { [math]::Round($success / $total * 100, 2) } else { 0 }
                
                $minLat = if ($stats.LatCount -gt 0 -and $stats.MinLat -ne [double]::MaxValue) { $stats.MinLat } else { 'N/A' }
                $maxLat = if ($stats.LatCount -gt 0) { $stats.MaxLat } else { 'N/A' }
                $avgLat = if ($stats.LatCount -gt 0) { [math]::Round($stats.SumLat / $stats.LatCount, 2) } else { 'N/A' }
                
                $Tstr = $syncHash.SessionTimestamp

                $maxOutageMs = if ($stats.MaxOutageSec -gt 0) { [math]::Round($stats.MaxOutageSec * 1000, 0) } else { 'N/A' }
                $out600ms = $stats.Outage600msCount
                $out5s = $stats.Outage5sCount
                $thresh1Label = "$($syncHash.OutageThresh1Ms)ms"
                $thresh2Label = if ($syncHash.OutageThresh2Ms -ge 1000) { "$([int]($syncHash.OutageThresh2Ms/1000))s" } else { "$($syncHash.OutageThresh2Ms)ms" }

                $packetLossRate = if ($total -gt 0) { [math]::Round(($failed / $total) * 100, 1) } else { 0 }
                $jitterVal = if ($stats.JitterCount -gt 0) {
                    [math]::Round($stats.JitterSum / $stats.JitterCount, 2)
                }
                else { 'N/A' }

                # Japanese labels via Base64 (avoids PS5 source-encoding issues)
                $pingB64 = "eyJoZWFkZXIiOiItLS0g6KiI5ris44K144Oe44Oq44O8IC0tLSIsImZhaWxlZCI6IuWkseaVl+aVsO+8iOW/nOetlOOBquOBl+ODu+OCv+OCpOODoOOCouOCpuODiO+8iSIsInJlYWNoIjoi5Yiw6YGU546HIC8g5o6l57aa5oCnICglKSIsIm91dGFnZURldGFpbENvbHMiOiJObyznnqzmlq3plovlp4vml6XmmYIs5b6p5pen5a6M5LqG5pel5pmCLOe2mee2muaZgumWk19tcyzliKTlrprljLrliIYiLCJwYWNrZXRMb3NzIjoi44OR44Kx44OD44OI5pCN5aSx546HICglKSIsImlwIjoiSVDjgqLjg4njg6zjgrkiLCJsYXRBdmciOiLlubPlnYfpgYXlu7YgKG1zKSIsImppdHRlciI6IuW5s+Wdh+OCuOODg+OCv+ODvCAobXMpIiwibm90ZSI6IuWCmeiAg++8iOeerOaWreWbnuaVsOOBrumbhuioiOOBq+OBpOOBhOOBpu+8iSIsIm91dGFnZURldGFpbE5vbmUiOiLvvIjopo/lrprplr7lgKTku6XkuIrjga7nnqzmlq3jga/nmbrnlJ/jgZfjgb7jgZvjgpPjgafjgZfjgZ/vvIkiLCJzdWNjZXNzIjoi5oiQ5Yqf5pWw77yI5b+c562U44GC44KK77yJIiwibm90ZVZhbCI6IuOCquODleODqeOCpOODs+OBi+OCieOCquODs+ODqeOCpOODs+OBq+W+qeW4sOOBl+OBn+aZgueCueOBp+OCq+OCpuODs+ODiOOAguOCu+ODg+OCt+ODp+ODs+e1guS6huaZgueCueOBp+e2mee2muS4reOBrueerOaWreOBr+WQq+OBv+OBvuOBm+OCkyIsIm91dGFnZUFib3ZlIjoi5Lul5LiK44Gu556s5pat5Zue5pWw77yI5pat44GM55m655Sf44GX44Gf5Zue5pWw77yJIiwibGF0TWluIjoi5pyA5bCP6YGF5bu2IChtcykiLCJ0b3RhbFBpbmdzIjoi57ePUGluZ+mAgeS/oeaVsO+8iOippuihjOWbnuaVsO+8iSIsInNlc3Npb24iOiLjgrvjg4Pjgrfjg6fjg7PvvIjoqIjmuKzlm57vvIkiLCJtYXhPdXRhZ2UiOiLmnIDlpKfnnqzmlq3mmYLplpPvvIjmnIDlpKfpgJrkv6HlgZzmraLmmYLplpPvvIkgKG1zKSIsIm91dGFnZURldGFpbEhlYWRlciI6Ii0tLSDnnqzmlq3jg7vpgJrkv6HliIfmlq0g55m655Sf5bGl5q205piO57SwIC0tLSIsImxhdE1heCI6IuacgOWkp+mBheW7tiAobXMpIn0="
                $pL = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($pingB64)) | ConvertFrom-Json

                $baseIntervalMs = if ($syncHash.PollInterval -gt 0) { [int]$syncHash.PollInterval } else { 1000 }
                $highFreqIps = if ($syncHash.HighFreqTargetIps) { ($syncHash.HighFreqTargetIps -split ',') | ForEach-Object { $_.Trim() } } else { @() }
                $isUltraHighFreq = ($baseIntervalMs -le 100)

                $devIntervalStr = if ($isUltraHighFreq) {
                    if ($highFreqIps -contains $ip) { "0.1s (100ms)" } else { "5.0s (5秒)" }
                }
                else {
                    if ($baseIntervalMs -ge 1000) {
                        if ($baseIntervalMs % 1000 -eq 0) { "$([int]($baseIntervalMs / 1000))s ($([int]($baseIntervalMs / 1000))秒)" } else { "$([math]::Round($baseIntervalMs / 1000, 1))s" }
                    }
                    else {
                        "$([math]::Round($baseIntervalMs / 1000, 2))s (${baseIntervalMs}ms)"
                    }
                }

                $lines = [System.Collections.Generic.List[string]]::new()
                $lines.Add("")
                $lines.Add($pL.header)
                $lines.Add($pL.ip + "," + $ip)
                $lines.Add("監視頻度（Ping間隔）," + $devIntervalStr)
                $lines.Add($pL.totalPings + "," + $total)
                $lines.Add($pL.success + "," + $success)
                $lines.Add($pL.failed + "," + $failed)
                $lines.Add($pL.reach + "," + $reachRate)
                $lines.Add($pL.packetLoss + "," + $packetLossRate)
                $lines.Add($pL.jitter + "," + $jitterVal)
                $lines.Add($pL.latMin + "," + $minLat)
                $lines.Add($pL.latMax + "," + $maxLat)
                $lines.Add($pL.latAvg + "," + $avgLat)
                $lines.Add($pL.maxOutage + "," + $maxOutageMs)
                $lines.Add($thresh1Label + $pL.outageAbove + "," + $out600ms)
                $lines.Add($thresh2Label + $pL.outageAbove + "," + $out5s)
                $lines.Add($pL.note + "," + $pL.noteVal)

                # 瞬断発生履歴明細（どこからどこまでの期間瞬断したか）の出力
                $lines.Add("")
                $lines.Add($pL.outageDetailHeader)
                if ($stats.OutageEvents -and $stats.OutageEvents.Count -gt 0) {
                    $lines.Add($pL.outageDetailCols)
                    $evIdx = 1
                    foreach ($ev in $stats.OutageEvents) {
                        $lines.Add("$evIdx,$($ev.StartTime),$($ev.EndTime),$($ev.DurationMs),$($ev.Category)")
                        $evIdx++
                    }
                }
                else {
                    $lines.Add($pL.outageDetailNone)
                }

                $summaryBlock = ($lines -join "`r`n") + "`r`n"
                try {
                    [System.IO.File]::AppendAllText($csvPath, $summaryBlock, $sjisEncoding)
                    Write-Host "Appended final summary for $ip to $csvPath" -ForegroundColor Cyan
                }
                catch {}
            }
        }
    }

    # Generate graphical HTML report in session directory (chart.js is embedded inline, no external file needed)
    if ($syncHash.LoggingEnabled -ne $false -and $syncHash.SessionDir -and (Test-Path $syncHash.SessionDir)) {
        try {
            $reportFile = Join-Path $syncHash.SessionDir "report.html"
            $reportArgs = Get-SessionReportArguments
            $null = Generate-SessionReportHtml @reportArgs -period "Session" -savePath $reportFile
            Write-Host "Generated graph inspection report: $reportFile" -ForegroundColor Green
        }
        catch {
            Write-Host "Error generating final HTML report: $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    # Auto-purge old reports exceeding retention days on server shutdown
    if ($syncHash.LogRetentionDays -gt 0 -and -not $isConsoleClosing) {
        try {
            Invoke-PurgeOldReports -reportsDirectory $ReportsDir -retentionDays $syncHash.LogRetentionDays -activeSessionDir $syncHash.SessionDir | Out-Null
        }
        catch {}
    }

    if ($null -ne $syncHash.IperfServerState.Process -and -not $syncHash.IperfServerState.Process.HasExited) {
        try { $syncHash.IperfServerState.Process.Kill() } catch {}
    }
    if ($null -ne $syncHash.IperfState.Process -and -not $syncHash.IperfState.Process.HasExited) {
        try { $syncHash.IperfState.Process.Kill() } catch {}
    }

    # ここまでで保存は済んだので、× で閉じられたときに待たせていた Windows に返事を返す (直後にプログラムが終わる)
    try { Complete-ConsoleClose } catch {}

    if ($null -ne $listener) { try { $listener.Stop(); $listener.Close() } catch {} }
    if ($null -ne $syslogRunspace) { try { $syslogRunspace.Close(); $syslogRunspace.Dispose() } catch {} }
    if ($null -ne $keyRunspace) { try { $keyRunspace.Close(); $keyRunspace.Dispose() } catch {} }
    Write-Host "Server stopped gracefully." -ForegroundColor Gray
}
