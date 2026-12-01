# ==============================================================================
# api\Devices.ps1 - 機器の登録・編集・削除・並べ替えと、全機器の現在の状態
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (機器一覧の画面、構成図、機器の追加・編集の画面) から呼ばれる API の処理です。
# Server.ps1 が起動時にこのファイルを読み込み、Register-ApiRoute で「HTTP の種類と URL」と処理を結び付けます。
# 要求が来ると、Server.ps1 の受付のループが一致する処理を探して実行します。
#
# 【処理の中で使えるもの】
# 各処理は Server.ps1 の受付のループの中で、ループと同じ場所 (スコープ) で実行されます。そのため次のものをそのまま使えます。
#   $request / $response (要求と応答)、$method / $urlPath、$syncHash (監視の共有データ)、
#   $ReportsDir (記録のフォルダ)、$ServerRoot (system フォルダ)、Server.ps1 とモジュールの関数
# continue を書くと、そこで処理を終えて次の要求の受付へ進みます (応答を返したあとに使います)。
#
# 【変更するときの注意】
# - $PSScriptRoot は使わないでください。このファイルの場所 (system\api) になります。system フォルダは $ServerRoot です。
# - 処理は 1 本の受付のループで動きます。時間のかかる処理は Start-BackgroundScript で別スレッドに任せてください。
# - 同じ「HTTP の種類と URL」を 2 回登録すると、起動時にエラーになります。
# ==============================================================================

# 機器ごとの表の名前の一覧は Server.ps1 の $syncHash.DeviceTableNames、
# その表を扱う関数 (IP の行を消す Remove-DeviceTableEntries、全部を空にする Clear-DeviceTables、
# キーを安全に写す Get-SyncTableKeys) は Server.ps1 の $deviceTableHelpersScript にある
# (記録の見守りのループも、登録されていない IP の行を片付けるのに同じ関数を使うため)。

# 接続先 (connectedTo、「,」区切りの親の IP) から「最初の親」を取り出す。/api/status・一括操作・編集の共通の処理
# 入力: $ConnectedTo = 例 "10.0.0.1, 10.0.0.2" / ",10.0.0.1" / "" / $null
# 結果: 空でない最初の値を前後の空白を除いて返す。親がいなければ $null
#       例: ",10.0.0.1" → "10.0.0.1"（先頭の空欄は飛ばす）、" , " → $null
# なぜこの方法か: /api/status は数秒ごとに全機器分呼ばれるので、パイプライン (| Where-Object) を使わず
#   foreach で書いて速くしている。
# 【変更するときの注意】「最初のカンマより前」だけを見る書き方に変えないこと。",10.0.0.1" のような値で
#   親がいないことになり、構成図のリンクの通信量が出なくなったり、手動で選んだ親のポートが編集のたびに消えたりする。
#   3 か所 (状態の一覧・一括操作・編集) が同じ判定を使うことが大事なので、ここだけを直す。
function Get-FirstParentIp {
    param($ConnectedTo)
    if ($null -eq $ConnectedTo) { return $null }
    foreach ($part in ([string]$ConnectedTo).Split(',')) {
        $trimmed = $part.Trim()
        if ($trimmed.Length -gt 0) { return $trimmed }
    }
    return $null
}

# 機器を監視の一覧と、機器ごとの表から消す。1 台の削除 (/api/devices/delete) と一括削除 (/api/devices/bulk-action の delete) の共通の処理
# 入力: $Ips = 消す機器の IP の配列
# 結果: $syncHash.Devices から外し、$syncHash.DeviceTableNames の表 (監視の状態・統計・SNMP の詳細なども含む) から
#       その機器の行を消す。消さないと、状態の一覧 (/api/status) に削除した機器が出続ける。
#       残った機器の接続先 (connectedTo) からも消した機器を外す
#       (残ると構成図で存在しない親を指し続け、リンク追加時の「親は最大2台」の枠も1つ埋まったままになる)。
# なぜ 1 か所にまとめたか: 以前は 2 つの削除の処理が、それぞれ別の表の一覧を持っていて食い違っていた
#   (1 台の削除では SNMP の認証情報や OBR の設定が、一括削除では保守連絡先などが、消えずに残っていた)。
#   残った値は、同じ IP の機器を登録し直したときに、項目を省いた取り込み (CSV など) で引き継がれてしまう。
# 変更するときの注意:
#   - 機器ごとの表を新しく増やしたら、Server.ps1 の $syncHash.DeviceTableNames に名前を足すこと (足さないと削除しても値が残る)。
#   - 呼び出す側で $syncHash.DevicesLock を取ってから呼ぶこと (この関数は鍵を取らない)。
#   - devices.json への保存と CSV の削除は呼び出す側で行う。
function Remove-DevicesFromSyncHash {
    param([string[]]$Ips)
    # 配列は途中の要素だけを消せないので、消す機器以外で作り直して入れ替える
    $kept = [System.Collections.Generic.List[string]]::new()
    foreach ($d in $syncHash.Devices) {
        if ($Ips -notcontains $d) { $kept.Add($d) }
    }
    $syncHash.Devices = $kept.ToArray()

    Remove-DeviceTableEntries -Ips $Ips

    foreach ($ctKey in @(Get-SyncTableKeys $syncHash.ConnectedTo)) {
        $ctVal = [string]$syncHash.ConnectedTo[$ctKey]
        if ([string]::IsNullOrWhiteSpace($ctVal)) { continue }
        $parts = @($ctVal -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
        $remaining = @($parts | Where-Object { $Ips -notcontains $_ })
        if ($remaining.Count -ne $parts.Count) {
            $syncHash.ConnectedTo[$ctKey] = ($remaining -join ',')
        }
    }

    # IP のない機器 (ハブ) の親からも、消した機器を外す (残ると、構成図でハブの上の線が消えた機器を指し続ける)。
    # ハブは config.json に保存しているので、直したときは Update-HubParentReferences (Server.ps1) が config.json も保存する
    $removeMap = @{}
    foreach ($removedIp in $Ips) { $removeMap[$removedIp] = '' }
    $null = Update-HubParentReferences -Map $removeMap
}

Register-ApiRoute "GET" "/api/devices" {
    # 【機器の一覧】画面が機器の一覧と設定を読み込むための窓口
    # 入力: なし  結果: { devices: [機器 1 台分の設定, ...] }
    # 機器の情報は項目ごとに別々の表 ($syncHash.Community など) に入っているので、IP アドレスで引いて 1 台分にまとめ直す。
    # 表に無い項目は標準値で埋める (古い devices.json から読み込んだ機器でも、画面が同じ形で扱えるように)
    # 変更するときの注意: パスワード類は平文で返さず、暗号化した形のまま返すこと。この応答はエクスポートにも使われる
    $count = if ($syncHash.Devices) { $syncHash.Devices.Count } else { 0 }
    $devArr = [System.Collections.Generic.List[hashtable]]::new($count)
    if ($syncHash.Devices) {
        foreach ($ip in $syncHash.Devices) {
            $devArr.Add(@{
                ip            = $ip
                community     = if ($syncHash.Community.ContainsKey($ip)) { $syncHash.Community[$ip] } else { "public" }
                name          = if ($syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
                enabled       = if ($syncHash.IsMonitored.ContainsKey($ip)) { $syncHash.IsMonitored[$ip] } else { $true }
                group         = if ($syncHash.Group.ContainsKey($ip)) { $syncHash.Group[$ip] } else { "" }
                image         = if ($syncHash.Image.ContainsKey($ip)) { $syncHash.Image[$ip] } else { "" }
                connectedTo   = if ($syncHash.ConnectedTo.ContainsKey($ip)) { $syncHash.ConnectedTo[$ip] } else { "" }
                uplinkPort    = if ($syncHash.UplinkPort.ContainsKey($ip)) { [string]$syncHash.UplinkPort[$ip] } else { "" }   # 手動で選んだ親のポート (空 = 自動)
                x             = if ($syncHash.X.ContainsKey($ip)) { $syncHash.X[$ip] } else { $null }
                y             = if ($syncHash.Y.ContainsKey($ip)) { $syncHash.Y[$ip] } else { $null }
                mac           = if ($syncHash.Mac.ContainsKey($ip)) { $syncHash.Mac[$ip] } else { "" }
                vendorContact = if ($syncHash.VendorContact.ContainsKey($ip)) { $syncHash.VendorContact[$ip] } else { "" }
                deviceType    = if ($syncHash.DeviceType.ContainsKey($ip)) { $syncHash.DeviceType[$ip] } else { "network" }
                webUrl        = if ($syncHash.WebUrl.ContainsKey($ip)) { $syncHash.WebUrl[$ip] } else { "" }
                checkType     = if ($syncHash.CheckType.ContainsKey($ip)) { $syncHash.CheckType[$ip] } else { "icmp" }
                port          = if ($syncHash.Port.ContainsKey($ip)) { $syncHash.Port[$ip] } else { 0 }
                sslExpiryDays = if ($syncHash.SslExpiryDays.ContainsKey($ip)) { $syncHash.SslExpiryDays[$ip] } else { $null }
                httpStatus    = if ($syncHash.HttpStatus.ContainsKey($ip)) { $syncHash.HttpStatus[$ip] } else { $null }
                snmpVersion   = if ($syncHash.SnmpVersion.ContainsKey($ip)) { $syncHash.SnmpVersion[$ip] } else { "v2c" }
                snmpUser      = if ($syncHash.SnmpUser.ContainsKey($ip)) { $syncHash.SnmpUser[$ip] } else { "" }
                snmpAuthProto = if ($syncHash.SnmpAuthProto.ContainsKey($ip)) { $syncHash.SnmpAuthProto[$ip] } else { "none" }
                snmpAuthPass  = if ($syncHash.SnmpAuthPass.ContainsKey($ip) -and $syncHash.SnmpAuthPass[$ip]) { Protect-SecretString $syncHash.SnmpAuthPass[$ip] } else { "" }   # 平文で画面やエクスポートファイルに出さない (暗号化した形で返す)
                snmpPrivProto = if ($syncHash.SnmpPrivProto.ContainsKey($ip)) { $syncHash.SnmpPrivProto[$ip] } else { "none" }
                snmpPrivPass  = if ($syncHash.SnmpPrivPass.ContainsKey($ip) -and $syncHash.SnmpPrivPass[$ip]) { Protect-SecretString $syncHash.SnmpPrivPass[$ip] } else { "" }
                obrEnabled    = if ($syncHash.ObrEnabled.ContainsKey($ip)) { [bool]$syncHash.ObrEnabled[$ip] } else { $false }
                obrPassword   = if ($syncHash.ObrPassword.ContainsKey($ip)) { [string]$syncHash.ObrPassword[$ip] } else { "" }
                remote        = if ($syncHash.Remote -and $syncHash.Remote.ContainsKey($ip)) { $syncHash.Remote[$ip] } else { $null }
            })
        }
    }
    # hubs: IP のない機器 (スイッチングハブ・PoE ハブ) の一覧。構成図と「親の機器」の選択肢に使う (中身は Server.ps1 の ConvertTo-HubList の説明を参照)。
    #   機器の一覧と同じ応答で返すのは、画面が機器とハブを同じときに読み直し、親子のつながりが食い違わないようにするため。
    #   @() は 0 件・1 件でも配列として返すため
    Write-JsonResponse $response @{ devices = $devArr.ToArray(); hubs = @($syncHash.Hubs) }
}

Register-ApiRoute "GET" "/api/status" {
    # 【全機器の現在の状態】画面が定期的に呼び、一覧や構成図の表示を更新するための窓口
    # 入力: なし  結果: { "機器の IP": { 状態・遅延・通信量・断の統計 など }, "_iperf": {...}, "_ipConflicts": [...], "_recording": [...] }
    # 「_」で始まるキーは機器ではなく、画面全体で使う情報。機器の一覧として数えるときは除くこと
    # 変更するときの注意: 呼ばれる回数が多く、メインのループで動く。ここを重くすると全ての API の応答が遅れるので、
    # 時間のかかる計算やファイルの読み書きを足さないこと
    # 監視の処理が同時に表を書き換えるので、キーの一覧は鍵をかけて写し取り (Get-SyncTableKeys)、そのあとは写しを順に見ていく
    $keys = @(Get-SyncTableKeys $syncHash.Status)
    $statusCopy = [hashtable]::new($keys.Count + 4)
    $parentPortsCache = @{}
    $parentPortNamesCache = @{}

    foreach ($key in $keys) {
        # 状態の行は 1 回だけ取り出して使う。
        # なぜか: キーを写したあとで、別スレッドの片付け (Remove-UnregisteredDeviceRows) が、削除された機器の行を消すことがある。
        #   そのたびに表から読み直すと、途中から $null になって例外になり、状態の一覧がまるごと返せなくなる。
        #   消えていた機器は、一覧に出さずに飛ばす (削除済みなので、出さないのが正しい)。
        $row = $syncHash.Status[$key]
        if ($null -eq $row) { continue }
        $st = @{
            status    = $row.status
            rawStatus = if ($row.ContainsKey('rawStatus')) { $row.rawStatus } else { $row.status }
            latency   = $row.latency
            checkType = if ($row.ContainsKey('checkType')) { $row.checkType } else { "icmp" }
            port      = if ($row.ContainsKey('port')) { $row.port } else { 0 }
            timestamp = $row.timestamp
        }
        
        # 他の表から、この機器の通信量・SNMP の情報・エラー数を集める。まだ値が無い機器は「-」や空の値で返す
        if ($syncHash.Traffic.ContainsKey($key) -and $null -ne $syncHash.Traffic[$key]) {
            $st.tx = $syncHash.Traffic[$key].tx
            $st.rx = $syncHash.Traffic[$key].rx
        }
        else {
            $st.tx = "-"
            $st.rx = "-"
        }
        $st.mac = if ($syncHash.Mac.ContainsKey($key)) { $syncHash.Mac[$key] } else { '' }
        if ($syncHash.SnmpDetail.ContainsKey($key)) {
            $d = $syncHash.SnmpDetail[$key]
            $st.speed = $d.speed
            $st.neighbors = $d.neighbors
            $st.wifiBand = $d.wifiBand
        }
        else {
            $st.speed = ''; $st.neighbors = ''; $st.wifiBand = ''
        }
        if ($syncHash.InterfaceErrors.ContainsKey($key)) {
            $st.errors = $syncHash.InterfaceErrors[$key]
        }
        else {
            $st.errors = @{}
        }
        # Include max outage stats
        if ($syncHash.Stats.ContainsKey($key)) {
            $s = $syncHash.Stats[$key]
            # いま続いている断の長さ。断が続いている間は開始時刻から計算し、それ以外は記録済みの値を使う
            $curOutage = if ($null -ne $s.OutageStartTime) {
                [math]::Max(0.0, ((Get-Date) - $s.OutageStartTime).TotalSeconds)
            }
            elseif ($s.CurrentOutageSec -gt 0) {
                $s.CurrentOutageSec
            }
            else {
                0.0
            }
            $st.maxOutageSec = if ($s.MaxOutageSec -gt 0) { [math]::Round($s.MaxOutageSec, 1) } else { 0 }
            $st.currentOutageSec = if ($curOutage -gt 0) { [math]::Round($curOutage, 1) } else { 0 }
            $st.outage600msCount = $s.Outage600msCount
            $st.outage5sCount = $s.Outage5sCount
            # パイプライン (Select-Object) は0.1秒ごとの呼び出しでは重いため配列スライスで直近5件を取得
            $evArr = if ($s.OutageEvents) { @($s.OutageEvents) } else { @() }
            $st.outageEvents = @(if ($evArr.Count -gt 5) { $evArr[($evArr.Count - 5)..($evArr.Count - 1)] } else { $evArr })
            $st.packetLossRate = if ($null -ne $s.PacketLossRate) { $s.PacketLossRate } else { 0.0 }
            $st.jitter = if ($null -ne $s.Jitter) { $s.Jitter } else { 0.0 }
            $st.avgJitter = if ($s.JitterCount -gt 0) { [math]::Round($s.JitterSum / $s.JitterCount, 2) } else { 0.0 }
        }
        else {
            $st.maxOutageSec = 0; $st.currentOutageSec = 0
            $st.outage600msCount = 0; $st.outage5sCount = 0; $st.outageEvents = @()
            $st.packetLossRate = 0.0; $st.jitter = 0.0; $st.avgJitter = 0.0
        }
        # 状態の行は 1 回だけ読んで変数に入れる。2 回読むと、その間に削除の片付けで行が消えたとき
        # 2 回目が $null になり、.isSuppressed の読み取りで例外になる (この API が 500 で失敗する)
        $statusRow = $syncHash.Status[$key]
        $st.isSuppressed = if ($null -ne $statusRow -and $statusRow.ContainsKey('isSuppressed')) { $statusRow.isSuppressed } else { $false }
        $st.connectedTo = if ($syncHash.ConnectedTo.ContainsKey($key)) { $syncHash.ConnectedTo[$key] } else { '' }
        # 構成図の線 (この機器 → 最初の親) に出す、親のポートの通信量 (中身は SnmpService.psm1 の Get-UplinkTraffic)。
        # ポートが決まらないときは $null で、画面は子の機器自身の値を出す。
        # 親の SNMP が取れなくなると、取得ループ (Set-TrafficUnavailable) が PortTraffic を消すので、古い値は出ない。
        # 自動のポートは、見つけたときの親が今の親と同じときだけ使う (親を付け替えた直後に、前の親のポート番号を使わないため)。
        # 注意: この API は頻繁に呼ばれるので、親のいない機器は計算を飛ばし、パイプラインも使わない
        $st.uplink = $null
        $parentIp = Get-FirstParentIp $st.connectedTo
        if ($parentIp) {
            $auto = if ($syncHash.AutoUplinkPort.ContainsKey($key)) { $syncHash.AutoUplinkPort[$key] } else { $null }
            $parentPorts = if ($parentPortsCache.ContainsKey($parentIp)) {
                $parentPortsCache[$parentIp]
            } else {
                $pVal = if ($syncHash.PortTraffic.ContainsKey($parentIp)) { $syncHash.PortTraffic[$parentIp] } else { $null }
                $parentPortsCache[$parentIp] = $pVal
                $pVal
            }
            $parentPortNames = if ($parentPortNamesCache.ContainsKey($parentIp)) {
                $parentPortNamesCache[$parentIp]
            } else {
                $pnVal = if ($syncHash.PortNames.ContainsKey($parentIp)) { $syncHash.PortNames[$parentIp] } else { $null }
                $parentPortNamesCache[$parentIp] = $pnVal
                $pnVal
            }
            $st.uplink = Get-UplinkTraffic -ConnectedTo $parentIp `
                -ManualPort $(if ($syncHash.UplinkPort.ContainsKey($key)) { [string]$syncHash.UplinkPort[$key] } else { '' }) `
                -AutoPort $(if ($auto -and $auto.parent -eq $parentIp) { [string]$auto.ifIndex } else { '' }) `
                -ParentPorts $parentPorts `
                -ParentPortNames $parentPortNames
        }
        $st.obr = if ($syncHash.ObrStatus.ContainsKey($key)) { $syncHash.ObrStatus[$key] } else { $null }
        $st.ipConflict = if ($syncHash.IpConflicts -and $syncHash.IpConflicts.ContainsKey($key)) { $syncHash.IpConflicts[$key] } else { $null }
        $statusCopy[$key] = $st
    }
    # IperfState には実行中の Process オブジェクトと全出力ログが入っており、そのまま JSON 化すると
    # 1回あたり約0.3秒・50KB超かかってサーバー全体が止まるため、軽い項目だけを返す
    $statusCopy["_iperf"] = @{
        Running = [bool]$syncHash.IperfState.Running
        Target  = $syncHash.IperfState.Target
        Command = $syncHash.IperfState.Command
    }
    # 先頭の「,」は配列を配列のまま渡すための書き方
    # (付けないと、0件のときは {}、1件のときは配列でない値になり、画面側の処理が毎回エラーになる)
    $statusCopy["_ipConflicts"] = if ($syncHash.IpConflicts) { , @($syncHash.IpConflicts.Values) } else { , @() }
    # 記録の見守りの知らせ。ここは作ってある一覧を渡すだけで、ファイルには触らない
    # 注意: 上の _ipConflicts と違って「,」を付けない。if の出力を通さず直接入れるので、付けると二重の配列になる
    # 通知を送れていないことの知らせ (AlertIssues) も、同じ帯に出すので一緒に渡す
    $statusCopy["_recording"] = @($syncHash.RecordingIssues) + @($syncHash.AlertIssues)
    Write-JsonResponse $response $statusCopy
}

Register-ApiRoute "GET" "/api/device/ports" {
    # 【機器のポートの一覧】機器の編集画面の「親のポート」の選択肢を作るための窓口
    # 入力: ?ip=親の機器の IP  &child=編集中の子の機器の IP (任意)
    # 結果: { ports: [ { index, name, tx, rx }, ... ], autoPort: 自動で見つけた子のポート (child を渡したときだけ。なければ "") }
    #   tx / rx はそのポートの今の送信・受信 (Mbps)。まだ値がないポートは "-"
    # なぜこの方法か: SNMP の問い合わせはせず、監視のループがすでに集めた値 (PortTraffic / PortNames) を返すだけにしている。
    #   画面を開くたびに機器へ問い合わせると、ポートの多いスイッチでは数秒待たされ、その間ほかの API も止まるため。
    # 変更時の注意: 親が SNMP に対応していないときや、起動直後でまだ値が集まっていないときは、ports が空になる。
    $ip = [string]$request.QueryString["ip"]
    $child = [string]$request.QueryString["child"]
    if (-not $ip -or $ip -notmatch '^[a-zA-Z0-9\.\-]+$') {
        Write-JsonResponse $response @{ error = "Invalid IP address" } 400
        continue
    }
    $rates = if ($syncHash.PortTraffic.ContainsKey($ip)) { $syncHash.PortTraffic[$ip] } else { @{} }
    $names = if ($syncHash.PortNames.ContainsKey($ip)) { $syncHash.PortNames[$ip] } else { @{} }
    # 通信量の表と名前の表の、どちらかにあるポートをすべて出す (名前は 30 秒ごと、通信量は 5 秒ごとに集めるため、片方だけのことがある)
    $indexes = @(@($rates.Keys) + @($names.Keys) | Where-Object { [string]$_ -match '^\d+$' } | ForEach-Object { [int]$_ } | Sort-Object -Unique)
    $ports = @(foreach ($idx in $indexes) {
        $k = [string]$idx
        @{
            index = $k
            name  = if ($names.ContainsKey($k)) { [string]$names[$k] } else { "ポート $k" }
            tx    = if ($rates.ContainsKey($k)) { $rates[$k].tx } else { '-' }
            rx    = if ($rates.ContainsKey($k)) { $rates[$k].rx } else { '-' }
        }
    })
    # 自動のポートは、この親で見つけたものだけ返す (別の親で見つけた番号を、この親のポートとして見せないため)
    $auto = if ($child -and $syncHash.AutoUplinkPort.ContainsKey($child)) { $syncHash.AutoUplinkPort[$child] } else { $null }
    $autoPort = if ($auto -and $auto.parent -eq $ip) { [string]$auto.ifIndex } else { '' }
    # 注意: ports の前に「,」を付けないこと。$ports は @(...) で作ってあるので 0 件・1 件でも配列のまま JSON になる。
    #   ハッシュテーブルに直接入れる値に「,」を付けると [[...]] の二重の配列になり、画面の選択肢が「undefined」になる
    Write-JsonResponse $response @{ ports = $ports; autoPort = $autoPort }
}

Register-ApiRoute "GET" "/api/ip-conflicts" {
    # 【IP アドレスの重複の一覧】入力: なし  結果: { status, conflicts: [重複の情報, ...] }
    # 同じ内容は /api/status の _ipConflicts でも返している
    Write-JsonResponse $response @{
        status    = "success"
        conflicts = if ($syncHash.IpConflicts) { @($syncHash.IpConflicts.Values) } else { @() }
    }
}

Register-ApiRoute "POST" "/api/devices/delete" {
    # 【機器の削除】1 台を監視から外し、その機器の CSV も消す
    # 入力: { ip }  結果: 成功 { status: "success" } / ip が無いとき 400
    # 手順: 一覧と各表から消す → 他の機器の接続先からも外す → devices.json に保存 → CSV を削除 → 操作履歴に記録
    # 変更するときの注意: 機器ごとの表を新しく増やしたら、Server.ps1 の $syncHash.DeviceTableNames に足すこと (一括削除も同じ関数を使う)
    $payload = Read-JsonRequestBody $request

    if ($payload.ip) {
        $ipToRemove = $payload.ip.Trim()
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            Remove-DevicesFromSyncHash -Ips @($ipToRemove)
            Save-DevicesJson
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }

        # 仕様書準拠: 関連履歴・ログファイルのクリーンアップ
        try {
            # CSVは「192.168.10.1.csv」のようにドットを残した名前で保存される (/api/history と同じ命名)
            # ※ 以前は存在しない引数 -DisableNameChecking を Remove-Item に渡して例外になり、さらに
            #    ドットを "_" に置き換えた名前を探していたため、CSVが一度も削除されていなかった
            $safeIp = $ipToRemove -replace '[\\/:*?"<>|]', '_'
            $altSafeIp = $ipToRemove -replace '[\.:_]', '_'
            if ($syncHash.SessionDir -and (Test-Path $syncHash.SessionDir)) {
                $targetCsvs = @(
                    (Join-Path $syncHash.SessionDir "${safeIp}.csv"),
                    (Join-Path $syncHash.SessionDir "${safeIp}_1.csv"),
                    (Join-Path $syncHash.SessionDir "${altSafeIp}.csv")
                )
                foreach ($tCsv in $targetCsvs) {
                    if (Test-Path -LiteralPath $tCsv) { Remove-Item -LiteralPath $tCsv -Force -ErrorAction SilentlyContinue }
                }
                # ローテーション済みの分割CSV (_1, _2, ...) もまとめて削除
                Get-ChildItem -LiteralPath $syncHash.SessionDir -Filter "${safeIp}_*.csv" -File -ErrorAction SilentlyContinue |
                    Remove-Item -Force -ErrorAction SilentlyContinue
            }
        }
        catch {}

        Log-Audit -action "DEVICE_DELETE" -target $ipToRemove -details "Device $ipToRemove deleted" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
        
        Write-JsonResponse $response @{ status = "success" }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
    }
}

Register-ApiRoute "POST" "/api/device" {
    # 【機器の登録】1 台を登録する。同じ IP がすでにあれば、その機器の設定を上書きする
    # 入力: { ip, name, community, group, enabled, SNMP・OBR の設定, x, y など }  結果: 成功 { status: "success" } / IP が不正なとき 400
    # 変更するときの注意: 送らなかった項目は、登録済みの値を残さず標準値に戻す (ip と x・y を除く)。
    # 一部の項目だけを変えたいときは /api/device/edit を使う
    $payload = Read-JsonRequestBody $request

    if ($payload.ip) {
        $ip = $payload.ip.Trim()
        $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        if ($ip -notmatch $ipRegex) {
            Write-JsonResponse $response @{ error = "Invalid IP Address format" } 400
            continue
        }
        
        $comm = if ($payload.community) { $payload.community.Trim() } else { "public" }
        $name = if ($payload.name) { $payload.name.Trim() } else { $ip }
        $group = if ($null -ne $payload.group) { $payload.group.Trim() } else { "" }
        # 使えないグループ名 ("constructor" など。画面の構成図が描けなくなる) は、何も変えずに断る (Server.ps1 の Get-GroupNameProblem)
        $groupProblem = Get-GroupNameProblem $group
        if ($groupProblem) {
            Write-JsonResponse $response @{ error = $groupProblem } 400
            continue
        }
        $enabled = if ($null -ne $payload.enabled) { [bool]$payload.enabled } else { $true }
        $image = if ($payload.image) { $payload.image.Trim() } else { "" }
        $connectedTo = if ($payload.connectedTo) { $payload.connectedTo.Trim() } else { "" }
        # 親に IP のないハブ (ポート数を決めたもの) を選んだときは、ハブのポートに空きがなければ、何も変えずに断る
        # (Server.ps1 の Get-HubPortProblem)。同じ IP の機器を上書きするときは、その機器の今の線は数えない
        $hubPortProblem = Get-HubPortProblem -ChildId $ip -NewParentIds (Split-HubParentList $connectedTo)
        if ($hubPortProblem) {
            Write-JsonResponse $response @{ error = $hubPortProblem } 400
            continue
        }

        # SNMPv3 parameters
        $snmpVersion = if ($payload.snmpVersion) { $payload.snmpVersion.Trim() } else { "v2c" }
        $snmpUser = if ($payload.snmpUser) { $payload.snmpUser.Trim() } else { "" }
        $snmpAuthProto = if ($payload.snmpAuthProto) { $payload.snmpAuthProto.Trim() } else { "none" }
        $snmpAuthPass = if ($payload.snmpAuthPass) { Unprotect-SecretString ([string]$payload.snmpAuthPass) } else { "" }   # 暗号化された形 (enc:...) で届いても使えるように復号
        $snmpPrivProto = if ($payload.snmpPrivProto) { $payload.snmpPrivProto.Trim() } else { "none" }
        $snmpPrivPass = if ($payload.snmpPrivPass) { Unprotect-SecretString ([string]$payload.snmpPrivPass) } else { "" }
        
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            $isNew = $true
            foreach ($d in $syncHash.Devices) {
                if ($d -eq $ip) { $isNew = $false; break }
            }
            
            # 新しい機器なら一覧の末尾に足す。配列は途中で伸ばせないので、作り直して入れ替える
            if ($isNew) {
                $newArr = [System.Collections.Generic.List[string]]::new()
                foreach ($d in $syncHash.Devices) { $newArr.Add($d) }
                $newArr.Add($ip)
                $syncHash.Devices = $newArr.ToArray()
                
                if ($enabled) {
                    Initialize-DeviceLog -ip $ip
                }
            }
            
            # グループが変わったら、構成図で保存していた位置を消す
            if ($syncHash.Group.ContainsKey($ip) -and $syncHash.Group[$ip] -ne $group) {
                $syncHash.X[$ip] = $null
                $syncHash.Y[$ip] = $null
            }

            $syncHash.Community[$ip] = $comm
            $syncHash.DeviceName[$ip] = $name
            $syncHash.Group[$ip] = $group
            $syncHash.IsMonitored[$ip] = $enabled
            $syncHash.Image[$ip] = $image
            $syncHash.ConnectedTo[$ip] = $connectedTo
            $syncHash.UplinkPort[$ip] = if ($payload.uplinkPort) { ([string]$payload.uplinkPort).Trim() } else { "" }

            $syncHash.SnmpVersion[$ip] = $snmpVersion
            $syncHash.SnmpUser[$ip] = $snmpUser
            $syncHash.SnmpAuthProto[$ip] = $snmpAuthProto
            $syncHash.SnmpAuthPass[$ip] = $snmpAuthPass
            $syncHash.SnmpPrivProto[$ip] = $snmpPrivProto
            $syncHash.SnmpPrivPass[$ip] = $snmpPrivPass
            $syncHash.ObrEnabled[$ip] = [bool]$payload.obrEnabled
            $syncHash.ObrPassword[$ip] = if ($payload.obrPassword) { Protect-SecretString ([string]$payload.obrPassword) } else { "" }
            $syncHash.VendorContact[$ip] = if ($null -ne $payload.vendorContact) { [string]$payload.vendorContact } else { "" }
            $syncHash.DeviceType[$ip] = if ($null -ne $payload.deviceType) { [string]$payload.deviceType } else { "network" }
            $syncHash.WebUrl[$ip] = if ($null -ne $payload.webUrl) { [string]$payload.webUrl } else { "" }
            $syncHash.CheckType[$ip] = if ($null -ne $payload.checkType) { [string]$payload.checkType } else { "icmp" }
            $syncHash.Port[$ip] = if ($null -ne $payload.port) { [int]$payload.port } else { 0 }

            if ($null -ne $payload.x) { $syncHash.X[$ip] = $payload.x }
            if ($null -ne $payload.y) { $syncHash.Y[$ip] = $payload.y }
            
            if ($enabled) {
                Initialize-DeviceLog -ip $ip
            }

            Save-DevicesJson
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        Log-Audit -action "DEVICE_ADD" -target $ip -details "Device $name ($ip) registered" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
        Write-JsonResponse $response @{ status = "success" }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
    }
}

Register-ApiRoute "POST" "/api/devices/bulk" {
    # 【機器の一括登録・更新】複数台をまとめて登録する。登録済みの機器は上書きする
    # 入力: 機器の配列 (形は /api/device と同じ)  結果: 成功 { status: "success", skipped, skippedIps } / 本文が無いとき 400
    # /api/device と違い、送らなかった項目は今の値を残す。IP の形が不正な行は、エラーにせず飛ばす
    # 中身に問題がある行 (数値でない port、暗号化できないパスワードなど) も飛ばし、その数を skipped、IP を skippedIps で返す。
    # 飛ばした行は何も変えない (登録済みの機器なら、前の値のまま)。
    # 変更するときの注意: 呼び出し側 (画面) は、応答が 200 でも skipped を確かめること。1 台だけの登録で飛ばされると、
    #   200 なのに機器は登録されていない
    $payload = Read-JsonRequestBody $request

    if ($null -ne $payload) {
        $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            $devList = [System.Collections.Generic.List[string]]::new()
            if ($syncHash.Devices) {
                foreach ($d in $syncHash.Devices) { $devList.Add($d) }
            }
            $devSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($d in $devList) { [void]$devSet.Add($d) }
            $devicesChanged = $false
            # 例外で飛ばした行の IP。数を結果の skipped、IP の一覧を skippedIps で画面に返す
            # (画面は、これを見て「登録できなかった機器」を知らせる。以前は 200 の応答だけを見て、成功したように見せていた)
            $skippedIps = [System.Collections.Generic.List[string]]::new()
            # 飛ばした行の IP と理由の組。skippedDetails で画面に返す ([{ ip, reason }])
            $skippedDetails = [System.Collections.Generic.List[object]]::new()
            # 項目を 1 つ取り出す共通の部品。送られてきた項目があればその値 (前後の空白を除く)、
            # 無ければ登録済みの値 ($table[$ip])、それも無ければ $default を返す。
            # 中で使う $item と $ip は、呼び出したときのループの値 (& で呼ぶと呼んだ側の変数が見える)。
            # なぜ部品にするのか: 同じ判定を項目ごとに並べると、決まりを変えるときに直し漏れが出るため。
            #   ループの外で 1 回だけ作るので、行ごとに作り直す手間もかからない。
            # 変更するときの注意: パスワードの項目は復号が要るので、この部品を使わず個別に書いている
            $bulkField = {
                param([string]$fieldName, $table, $default)
                if ($null -ne $item.PSObject.Properties[$fieldName] -and $null -ne $item.$fieldName) { return ([string]$item.$fieldName).Trim() }
                if ($null -ne $table -and $table.ContainsKey($ip)) { return $table[$ip] }
                return $default
            }

            foreach ($item in $payload) {
                if ($item.ip) {
                    # [string] を付ける: ip が数 (JSON の 123 など) で届いたときに .Trim() が無くて、要求全体が 500 で止まらないように
                    $ip = ([string]$item.ip).Trim()
                    if ($ip -notmatch $ipRegex) { continue }

                    # 1 行ずつ try で包む。途中の行で例外 (数値でない port など) が起きても、その行だけ飛ばして残りを登録する。
                    # 以前は例外がそのまま外へ出て、それまでに処理した新しい機器が一覧 ($syncHash.Devices) に入らないまま
                    # 表の行だけ残り、記録の見守りのループに「登録されていない IP の行」として消されていた。
                    #
                    # 【1 行の処理は 2 段に分けている】
                    #   1. 準備: 失敗するかもしれない処理 (パスワードの復号・暗号化、数への変換、親の IP の読み取り) を、
                    #      機器の表 ($syncHash) に書く前にすべて済ませ、結果を変数に入れておく
                    #   2. 書き込み: 準備した値を表に書く。ここには失敗しない代入だけを置く
                    #   なぜ分けるか: 以前は書きながら変換していたため、途中 (数でない port など) で失敗すると、
                    #   その行は「飛ばした」と返るのに、それまでに書いた名前・グループ・SNMP の設定などが変わったまま
                    #   devices.json に保存されていた (登録済みの機器の行で起きる)。
                    # 変更するときの注意:
                    #   - 項目を足すときは、失敗するかもしれない処理 ([int] などの変換、暗号化) を 1 の準備に置くこと。
                    #   - 一覧へ足すのは、書き込みが全部終わったあと (この try の最後) にすること。
                    # この行のグループ名の問題 (下の catch で理由に使う)。前の行の値が残らないよう、行ごとに空に戻す
                    $groupProblem = $null
                    try {
                        # ── 1. 準備 (ここではまだ機器の表に書かない) ──────────────────────
                        # 送られてきた項目だけ更新する。項目がなければ、登録済みの機器は今の値のまま、新しい機器は標準値にする
                        # (以前は省略した項目が標準値で上書きされ、CSV インポートなどで SNMPv3 のパスワード等が消えてしまう形だった)
                        $itemProps = $item.PSObject.Properties

                        $comm = & $bulkField 'community' $syncHash.Community "public"
                        if ([string]::IsNullOrWhiteSpace($comm)) { $comm = "public" }

                        $name = & $bulkField 'name' $syncHash.DeviceName $ip
                        if ([string]::IsNullOrWhiteSpace($name)) { $name = $ip }

                        $group = & $bulkField 'group' $syncHash.Group ""
                        # 使えないグループ名 ("constructor" など) の行は、例外にして行ごと飛ばす。理由は skippedDetails で画面に返す
                        $groupProblem = Get-GroupNameProblem $group
                        if ($groupProblem) { throw $groupProblem }
                        $enabled = if ($null -ne $item.enabled) { [bool]$item.enabled } elseif ($syncHash.IsMonitored.ContainsKey($ip)) { $syncHash.IsMonitored[$ip] } else { $true }
                        $image = & $bulkField 'image' $syncHash.Image ""
                        $connectedTo = & $bulkField 'connectedTo' $syncHash.ConnectedTo ""

                        # SNMPv3 parameters
                        $snmpVersion = & $bulkField 'snmpVersion' $syncHash.SnmpVersion "v2c"
                        if ([string]::IsNullOrWhiteSpace($snmpVersion)) { $snmpVersion = "v2c" }
                        $snmpUser = & $bulkField 'snmpUser' $syncHash.SnmpUser ""
                        $snmpAuthProto = & $bulkField 'snmpAuthProto' $syncHash.SnmpAuthProto "none"
                        if ([string]::IsNullOrWhiteSpace($snmpAuthProto)) { $snmpAuthProto = "none" }
                        $snmpAuthPass = if ($null -ne $itemProps['snmpAuthPass']) { Unprotect-SecretString ([string]$item.snmpAuthPass) } elseif ($syncHash.SnmpAuthPass.ContainsKey($ip)) { $syncHash.SnmpAuthPass[$ip] } else { "" }
                        $privProto = & $bulkField 'snmpPrivProto' $syncHash.SnmpPrivProto "none"
                        if ([string]::IsNullOrWhiteSpace($privProto)) { $privProto = "none" }
                        $privPass = if ($null -ne $itemProps['snmpPrivPass']) { Unprotect-SecretString ([string]$item.snmpPrivPass) } elseif ($syncHash.SnmpPrivPass.ContainsKey($ip)) { $syncHash.SnmpPrivPass[$ip] } else { "" }
                        # 以前はこの API で保守連絡先等が保存されず、機器の新規登録画面で入力しても消えていた
                        $vendorContact = & $bulkField 'vendorContact' $syncHash.VendorContact ""
                        $deviceType = & $bulkField 'deviceType' $syncHash.DeviceType "network"
                        $webUrl = & $bulkField 'webUrl' $syncHash.WebUrl ""

                        # 親が変わったら、前の親のポート番号は意味がなくなるので消す (送られてきたときはその値を使う)
                        # $uplinkPort が $null のときは「今の値のまま」(書き込まない) の意味
                        $prevParent = if ($syncHash.ConnectedTo.ContainsKey($ip)) { Get-FirstParentIp $syncHash.ConnectedTo[$ip] } else { $null }
                        $newParent = Get-FirstParentIp $connectedTo
                        $uplinkPort = if ($null -ne $itemProps['uplinkPort']) { ([string]$item.uplinkPort).Trim() } elseif ($prevParent -ne $newParent) { "" } else { $null }

                        # OBR (無線ルーター) の設定。送られてこなかった項目は $null のままにして、今の値を残す
                        $obrEnabled = if ($null -ne $itemProps['obrEnabled'] -and $null -ne $item.obrEnabled) { [bool]$item.obrEnabled } else { $null }
                        $hasObrPassword = $null -ne $itemProps['obrPassword']
                        $obrPassword = if ($hasObrPassword -and $item.obrPassword) { Protect-SecretString ([string]$item.obrPassword) } else { "" }

                        # 監視方式とポート番号。数でない port ("80/tcp" など) は、ここで例外になって行ごと飛ばす
                        # 変数の名前の注意: $port という名前にしないこと。API の処理はサーバーのループと同じ場所で動くので、
                        #   サーバー自身のポート番号 ($port。要求の送り元の確かめに使う) を上書きし、画面からの操作が拒否されてしまう
                        $checkType = if ($null -ne $item.checkType) { [string]$item.checkType } else { $null }
                        $devicePort = if ($null -ne $item.port) { [int]$item.port } else { $null }

                        # リモート接続の設定は、受け取った形によらず同じ形の表に直し、パスワードは暗号化してから持つ
                        $rHash = $null
                        if ($null -ne $item.remote) {
                            $rHash = @{}
                            if ($item.remote -is [System.Collections.IDictionary]) {
                                foreach ($k in $item.remote.Keys) { $rHash[$k] = $item.remote[$k] }
                            }
                            elseif ($null -ne $item.remote.PSObject) {
                                foreach ($prop in $item.remote.PSObject.Properties) { $rHash[$prop.Name] = $prop.Value }
                            }
                            if ($rHash.ContainsKey('password') -and -not [string]::IsNullOrWhiteSpace($rHash['password'])) {
                                $rHash['password'] = Protect-SecretString ([string]$rHash['password'])
                            }
                        }

                        # ── 2. 書き込み (ここから下は、失敗しない代入だけにする) ──────────────
                        $syncHash.VendorContact[$ip] = $vendorContact
                        $syncHash.DeviceType[$ip] = $deviceType
                        $syncHash.WebUrl[$ip] = $webUrl

                        # グループが変わったら、構成図で保存していた位置を消す
                        if ($syncHash.Group.ContainsKey($ip) -and $syncHash.Group[$ip] -ne $group) {
                            $syncHash.X[$ip] = $null
                            $syncHash.Y[$ip] = $null
                        }

                        $syncHash.Community[$ip] = $comm
                        $syncHash.DeviceName[$ip] = $name
                        $syncHash.Group[$ip] = $group
                        $syncHash.IsMonitored[$ip] = $enabled
                        $syncHash.Image[$ip] = $image
                        if ($null -ne $uplinkPort) { $syncHash.UplinkPort[$ip] = $uplinkPort }
                        $syncHash.ConnectedTo[$ip] = $connectedTo

                        $syncHash.SnmpVersion[$ip] = $snmpVersion
                        $syncHash.SnmpUser[$ip] = $snmpUser
                        $syncHash.SnmpAuthProto[$ip] = $snmpAuthProto
                        $syncHash.SnmpAuthPass[$ip] = $snmpAuthPass
                        $syncHash.SnmpPrivProto[$ip] = $privProto
                        $syncHash.SnmpPrivPass[$ip] = $privPass
                        if ($null -ne $obrEnabled) { $syncHash.ObrEnabled[$ip] = $obrEnabled }
                        if ($hasObrPassword) { $syncHash.ObrPassword[$ip] = $obrPassword }
                        if ($null -ne $checkType) { $syncHash.CheckType[$ip] = $checkType }
                        if ($null -ne $devicePort) { $syncHash.Port[$ip] = $devicePort }

                        if ($null -ne $item.x) { $syncHash.X[$ip] = $item.x }
                        if ($null -ne $item.y) { $syncHash.Y[$ip] = $item.y }

                        if ($null -ne $rHash) {
                            if (-not $syncHash.Remote) {
                                $syncHash.Remote = [hashtable]::Synchronized(@{})
                            }
                            $syncHash.Remote[$ip] = $rHash
                        }

                        # 新しい機器なら一覧に足す (この行の項目をすべて入れ終えてから)
                        if (-not $devSet.Contains($ip)) {
                            [void]$devSet.Add($ip)
                            $devList.Add($ip)
                            $devicesChanged = $true
                        }
                    }
                    catch {
                        $skippedIps.Add($ip)
                        # 画面に出す理由。使えないグループ名は、その理由の文をそのまま出す。
                        # それ以外 (数でない port など) は .NET の英語のエラー文なので、分かりやすい文に置き換える (詳しくは黒い画面に出す)
                        $reasonText = if ($groupProblem) { $groupProblem } else { "登録できない値が入っています (ポート番号が数でない、パスワードを暗号化できない など)" }
                        $skippedDetails.Add(@{ ip = $ip; reason = $reasonText })
                        Write-Host "[一括登録] $ip の行を飛ばしました: $($_.Exception.Message)" -ForegroundColor Yellow
                        continue
                    }

                    # 記録用のファイル (CSV) の準備は、行の登録が終わってから行う。
                    # 機器はもう登録済みなので、ここで失敗しても「飛ばした行」とは数えない
                    # (以前は try の中にあり、ここで失敗すると、登録できたのに「飛ばした」と返していた)
                    if ($enabled) {
                        try { Initialize-DeviceLog -ip $ip }
                        catch { Write-Host "[一括登録] $ip の記録ファイルを準備できませんでした: $($_.Exception.Message)" -ForegroundColor Yellow }
                    }
                }
            }
            if ($devicesChanged) {
                $syncHash.Devices = $devList.ToArray()
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        # 全部の行を処理してから 1 回だけ保存する
        Save-DevicesJson
        # skipped: 中身に問題があって登録できなかった行の数 (0 なら全部登録できた)、skippedIps: その行の IP の一覧、
        # skippedDetails: その行の IP と理由の組 ([{ ip, reason }])。画面 (app.js の describeBulkSkipped) が理由つきで知らせる
        # 全部の行を飛ばしたときも 200 で返す (どの行を飛ばしたかを画面で知らせるため)。画面は skipped を必ず確かめること
        Write-JsonResponse $response @{ status = "success"; skipped = $skippedIps.Count; skippedIps = $skippedIps.ToArray(); skippedDetails = $skippedDetails.ToArray() }
    }
    else {
        Write-JsonResponse $response @{ error = "Invalid payload" } 400
    }
}

Register-ApiRoute "POST" "/api/device/edit" {
    # 【機器の編集】機器の設定を変更する。IP アドレスの変更にも対応する
    # 入力: { oldIp, newIp, 変更する項目 }  結果: 成功 { status: "success" } / 不正な IP は 400、変更先の IP が使用中なら 409
    # 送らなくても今の値が残る項目: SNMP・OBR・保守連絡先・種類・URL・監視方式・ポート・リモート設定
    # 送らないと標準値に戻る項目: community・name・group・enabled・image・connectedTo。画面からは必ず送ること
    # 変更するときの注意: 機器ごとの表を新しく増やしたら、Server.ps1 の $syncHash.DeviceTableNames に名前を足すこと
    #   (IP の変更で古い IP の行が消える)。新しい IP へ値を引き継ぐ表なら、下の「IP アドレスの変更」の引き継ぎにも足すこと
    $payload = Read-JsonRequestBody $request

    if ($payload.oldIp -and $payload.newIp) {
        $oldIp = $payload.oldIp.Trim()
        $newIp = $payload.newIp.Trim()
        
        $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        if ($oldIp -notmatch $ipRegex -or $newIp -notmatch $ipRegex) {
            Write-JsonResponse $response @{ error = "Invalid IP Address format" } 400
            continue
        }
        # 変更先のIPを別の機器が既に使っている場合は拒否する
        # (以前はそのまま進み、相手機器の設定を上書きした上で編集中の機器のデータも消していた)
        if ($oldIp -ne $newIp -and ($syncHash.Devices -contains $newIp)) {
            Write-JsonResponse $response @{ error = "IP address $newIp is already used by another device" } 409
            continue
        }

        $comm = if ($payload.community) { $payload.community.Trim() } else { "public" }
        $name = if ($payload.name) { $payload.name.Trim() } else { $newIp }
        $group = if ($null -ne $payload.group) { $payload.group.Trim() } else { "" }
        # 使えないグループ名 ("constructor" など。画面の構成図が描けなくなる) は、何も変えずに断る (Server.ps1 の Get-GroupNameProblem)
        $groupProblem = Get-GroupNameProblem $group
        if ($groupProblem) {
            Write-JsonResponse $response @{ error = $groupProblem } 400
            continue
        }
        $enabled = if ($null -ne $payload.enabled) { [bool]$payload.enabled } else { $true }
        $image = if ($payload.image) { $payload.image.Trim() } else { "" }
        $connectedTo = if ($payload.connectedTo) { $payload.connectedTo.Trim() } else { "" }
        # 親に IP のないハブ (ポート数を決めたもの) を選んだときは、ハブのポートに空きがなければ、何も変えずに断る。
        # 構成図のリンク追加もここを通る。この機器の今の線 (古い IP の分) は数えない (つなぎ直さないだけの編集で断らないため)
        $hubPortProblem = Get-HubPortProblem -ChildId $oldIp -NewParentIds (Split-HubParentList $connectedTo)
        if ($hubPortProblem) {
            Write-JsonResponse $response @{ error = $hubPortProblem } 400
            continue
        }

        # 送信されなかった項目は既存値を維持する
        # (構成図のリンク追加・削除などは一部の項目だけを送るため、既定値で上書きすると
        #  SNMPv3認証情報・保守連絡先等が消えてしまう)
        $props = $payload.PSObject.Properties

        # SNMPv3 parameters
        $snmpVersion = if ($null -ne $props['snmpVersion']) { if ($payload.snmpVersion) { ([string]$payload.snmpVersion).Trim() } else { "v2c" } } elseif ($syncHash.SnmpVersion.ContainsKey($oldIp)) { $syncHash.SnmpVersion[$oldIp] } else { "v2c" }
        $snmpUser = if ($null -ne $props['snmpUser']) { if ($payload.snmpUser) { ([string]$payload.snmpUser).Trim() } else { "" } } elseif ($syncHash.SnmpUser.ContainsKey($oldIp)) { $syncHash.SnmpUser[$oldIp] } else { "" }
        $snmpAuthProto = if ($null -ne $props['snmpAuthProto']) { if ($payload.snmpAuthProto) { ([string]$payload.snmpAuthProto).Trim() } else { "none" } } elseif ($syncHash.SnmpAuthProto.ContainsKey($oldIp)) { $syncHash.SnmpAuthProto[$oldIp] } else { "none" }
        $snmpAuthPass = if ($null -ne $props['snmpAuthPass']) { if ($payload.snmpAuthPass) { Unprotect-SecretString ([string]$payload.snmpAuthPass) } else { "" } } elseif ($syncHash.SnmpAuthPass.ContainsKey($oldIp)) { $syncHash.SnmpAuthPass[$oldIp] } else { "" }
        $snmpPrivProto = if ($null -ne $props['snmpPrivProto']) { if ($payload.snmpPrivProto) { ([string]$payload.snmpPrivProto).Trim() } else { "none" } } elseif ($syncHash.SnmpPrivProto.ContainsKey($oldIp)) { $syncHash.SnmpPrivProto[$oldIp] } else { "none" }
        $snmpPrivPass = if ($null -ne $props['snmpPrivPass']) { if ($payload.snmpPrivPass) { Unprotect-SecretString ([string]$payload.snmpPrivPass) } else { "" } } elseif ($syncHash.SnmpPrivPass.ContainsKey($oldIp)) { $syncHash.SnmpPrivPass[$oldIp] } else { "" }
        $obrEnabledVal = if ($null -ne $props['obrEnabled']) { [bool]$payload.obrEnabled } elseif ($syncHash.ObrEnabled.ContainsKey($oldIp)) { [bool]$syncHash.ObrEnabled[$oldIp] } else { $false }
        $obrPasswordVal = if ($null -ne $props['obrPassword']) { if ($payload.obrPassword) { Protect-SecretString ([string]$payload.obrPassword) } else { "" } } elseif ($syncHash.ObrPassword.ContainsKey($oldIp)) { [string]$syncHash.ObrPassword[$oldIp] } else { "" }
        $vendorContactVal = if ($null -ne $props['vendorContact']) { [string]$payload.vendorContact } elseif ($syncHash.VendorContact.ContainsKey($oldIp)) { [string]$syncHash.VendorContact[$oldIp] } else { "" }
        $deviceTypeVal = if ($null -ne $props['deviceType']) { [string]$payload.deviceType } elseif ($syncHash.DeviceType.ContainsKey($oldIp)) { [string]$syncHash.DeviceType[$oldIp] } else { "network" }
        $webUrlVal = if ($null -ne $props['webUrl']) { [string]$payload.webUrl } elseif ($syncHash.WebUrl.ContainsKey($oldIp)) { [string]$syncHash.WebUrl[$oldIp] } else { "" }
        # 監視方式 (ICMP / TCP) とポート: 以前は編集APIで反映されず、画面で変更しても保存されなかった
        $checkTypeVal = if ($null -ne $props['checkType']) { if ($payload.checkType) { [string]$payload.checkType } else { "icmp" } } elseif ($syncHash.CheckType.ContainsKey($oldIp)) { [string]$syncHash.CheckType[$oldIp] } else { "icmp" }
        $portVal = if ($null -ne $props['port']) { [int]$payload.port } elseif ($syncHash.Port.ContainsKey($oldIp)) { [int]$syncHash.Port[$oldIp] } else { 0 }
        # 親のポート (手動の指定): 送られてきたらその値。送られていないときは今の値を保つが、
        # 構成図のリンクの付け替えなどで最初の親が変わったときは、前の親のポート番号なので消す (自動に戻す)
        $prevConn = if ($syncHash.ConnectedTo.ContainsKey($oldIp)) { [string]$syncHash.ConnectedTo[$oldIp] } else { "" }
        $prevFirstParent = Get-FirstParentIp $prevConn
        $newFirstParent = Get-FirstParentIp $connectedTo

        $uplinkPortVal = if ($null -ne $props['uplinkPort']) { ([string]$payload.uplinkPort).Trim() }
                         elseif ($prevFirstParent -ne $newFirstParent) { "" }
                         elseif ($syncHash.UplinkPort.ContainsKey($oldIp)) { [string]$syncHash.UplinkPort[$oldIp] }
                         else { "" }

        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            $oldGroup = if ($syncHash.Group.ContainsKey($oldIp)) { $syncHash.Group[$oldIp] } else { "" }

            # IP アドレスの変更: 機器のデータは IP をキーにしているので、一覧・CSV・履歴・統計・各表を新しい IP へ移し替える
            if ($oldIp -ne $newIp) {
                if (-not ($syncHash.Devices -contains $newIp)) {
                    $newArr = [System.Collections.Generic.List[string]]::new()
                    foreach ($d in $syncHash.Devices) {
                        if ($d -eq $oldIp) { $newArr.Add($newIp) }
                        else { $newArr.Add($d) }
                    }
                    $syncHash.Devices = $newArr.ToArray()
                    
                    # Rename CSV file and rotated files if they exist
                    $oldSafeIp = $oldIp -replace '[\\/:*?"<>|]', '_'
                    $newSafeIp = $newIp -replace '[\\/:*?"<>|]', '_'
                    # 記録の CSV は、今のセッションのフォルダの中だけ新しい名前に変える (以前のセッションのものは変えない)
                    $oldCsvPath = Join-Path $syncHash.SessionDir "${oldSafeIp}.csv"
                    $newCsvPath = Join-Path $syncHash.SessionDir "${newSafeIp}.csv"
                    if (Test-Path $oldCsvPath) {
                        Rename-Item -Path $oldCsvPath -NewName "${newSafeIp}.csv" -Force
                    }
                    # Also rename any rotated files
                    Get-ChildItem -Path $syncHash.SessionDir -Filter "${oldSafeIp}_*.csv" -ErrorAction SilentlyContinue | ForEach-Object {
                        $renamed = $_.Name -replace "^$([regex]::Escape($oldSafeIp))_", "${newSafeIp}_"
                        Rename-Item -Path $_.FullName -NewName $renamed -Force
                    }
                    # OBR の無線履歴も新しい IP アドレスへ引き継ぐ (失敗しても機器の変更は止めない)
                    try { Rename-ObrHistoryFiles -SessionDir $syncHash.SessionDir -OldIp $oldIp -NewIp $newIp }
                    catch { Write-Host "OBR history rename failed: $($_.Exception.Message)" -ForegroundColor Yellow }
                    
                    # メモリ上の履歴と統計は、あれば新しい IP へ引き継ぐ。
                    # 無いとき (一時停止のまま登録した機器など) は、ここでは作らない。
                    #   監視するときに、下の Initialize-DeviceLog (監視の再開の API でも呼ばれる) が、全部の項目がそろった形で作る。
                    # なぜここで作らないのか: 以前はここで統計を手で作っていたが、一部の項目 (直近の結果の一覧 RecentResults など) が
                    #   抜けていた。Initialize-DeviceLog は「もうある入れ物は作り直さない」ので、監視を再開しても抜けたままになり、
                    #   Ping の処理が足りない項目を使うところでエラーになって、全部の機器の監視が止まっていた。
                    # 変更するときの注意: 統計の入れ物は Initialize-DeviceLog (Server.ps1) だけで作ること。別の場所で作ると、
                    #   項目を増やしたときに片方だけ直して、また同じことが起きる
                    if ($syncHash.History.ContainsKey($oldIp)) {
                        $syncHash.History[$newIp] = $syncHash.History[$oldIp]
                        $syncHash.History.Remove($oldIp)
                    }

                    if ($syncHash.Stats.ContainsKey($oldIp)) {
                        $syncHash.Stats[$newIp] = $syncHash.Stats[$oldIp]
                        $syncHash.Stats.Remove($oldIp)
                    }

                    # 新しい IP へ引き継ぐものを、古い IP の行を消す前に写す。
                    #   X / Y / Remote : 構成図の位置と、リモート管理の設定
                    #   AutoUplinkPort : この機器が「親のどのポートにつながっているか」を自動で見つけた結果
                    #   PortTraffic / PortNames / SnmpDetail : この機器のポートごとの通信量・ポート名・SNMP の詳細
                    # なぜ SNMP で取った値も引き継ぐのか: 機器そのものは同じで、IP が変わっただけだから。
                    #   引き継がないと、SNMP の処理が新しい IP で取り直すまで (監視の間隔によっては何分も)、
                    #   構成図の線の通信量や SNMP の詳細が消えたままになる。
                    #   親のポートの自動の割り出しは、親の PortTraffic が無いと動かないので、子の線の通信量にも効く。
                    # ほかの項目は、このあとの共通の処理で、画面から届いた値を新しい IP に入れる
                    # 変更するときの注意: 表の中身をそのまま写すだけなので、IP を中に持つ値 (下の parent など) は別に直すこと
                    foreach ($carryName in @('X', 'Y', 'Remote', 'AutoUplinkPort', 'PortTraffic', 'PortNames', 'SnmpDetail')) {
                        $carryTable = $syncHash[$carryName]
                        if ($carryTable -and $carryTable.ContainsKey($oldIp)) { $carryTable[$newIp] = $carryTable[$oldIp] }
                    }

                    # 子の機器が「自動で見つけた親のポート」の親を、新しい IP に付け替える。
                    # 機器そのものは同じなのでポート番号はそのまま使える。付け替えないと、SNMP の処理が
                    # 親のポートを探し直すまで、構成図の線の通信量が出なくなる。
                    # キーは Get-SyncTableKeys で写す: SNMP の処理が同時に書き込むので、そのまま順に見ると例外になり、
                    #   IP の変更が途中 (機器の一覧だけ新しい IP) で止まってしまう
                    foreach ($childIp in @(Get-SyncTableKeys $syncHash.AutoUplinkPort)) {
                        $auto = $syncHash.AutoUplinkPort[$childIp]
                        if ($null -ne $auto -and [string]$auto.parent -eq $oldIp) {
                            $syncHash.AutoUplinkPort[$childIp] = @{ parent = $newIp; ifIndex = $auto.ifIndex }
                        }
                    }

                    # 古い IP の行を、機器ごとの表 ($syncHash.DeviceTableNames) からまとめて消す。
                    # 監視の状態 (Status / Traffic) や SNMP の詳細は、新しい IP で監視の処理が作り直す
                    Remove-DeviceTableEntries -Ips @($oldIp)
                }
            }

            # グループが変わったら、構成図で保存していた位置を消す
            if ($oldGroup -ne $group) {
                $syncHash.X[$newIp] = $null
                $syncHash.Y[$newIp] = $null
            }

            $syncHash.Community[$newIp] = $comm
            $syncHash.DeviceName[$newIp] = $name
            $syncHash.Group[$newIp] = $group
            $syncHash.IsMonitored[$newIp] = $enabled
            $syncHash.Image[$newIp] = $image
            $syncHash.ConnectedTo[$newIp] = $connectedTo
            $syncHash.UplinkPort[$newIp] = $uplinkPortVal

            $syncHash.SnmpVersion[$newIp] = $snmpVersion
            $syncHash.SnmpUser[$newIp] = $snmpUser
            $syncHash.SnmpAuthProto[$newIp] = $snmpAuthProto
            $syncHash.SnmpAuthPass[$newIp] = $snmpAuthPass
            $syncHash.SnmpPrivProto[$newIp] = $snmpPrivProto
            $syncHash.SnmpPrivPass[$newIp] = $snmpPrivPass
            $syncHash.ObrEnabled[$newIp] = $obrEnabledVal
            $syncHash.ObrPassword[$newIp] = $obrPasswordVal

            $syncHash.VendorContact[$newIp] = $vendorContactVal
            $syncHash.DeviceType[$newIp] = $deviceTypeVal
            $syncHash.WebUrl[$newIp] = $webUrlVal
            $syncHash.CheckType[$newIp] = $checkTypeVal
            $syncHash.Port[$newIp] = $portVal

            # Update Remote configuration
            # リモート接続の設定: 届いたパスワードは暗号化して持つ。空で届いたときは今のパスワードを残す
            if ($null -ne $payload.remote) {
                $rHash = @{}
                if ($payload.remote -is [System.Collections.IDictionary]) {
                    foreach ($k in $payload.remote.Keys) { $rHash[$k] = $payload.remote[$k] }
                }
                elseif ($null -ne $payload.remote.PSObject) {
                    foreach ($prop in $payload.remote.PSObject.Properties) { $rHash[$prop.Name] = $prop.Value }
                }
                
                $newPass = if ($rHash.ContainsKey('password')) { [string]$rHash['password'] } else { "" }
                if (-not [string]::IsNullOrWhiteSpace($newPass)) {
                    $rHash['password'] = Protect-SecretString $newPass
                }
                elseif ($syncHash.Remote -and $syncHash.Remote.ContainsKey($newIp) -and $null -ne $syncHash.Remote[$newIp]) {
                    # Retain existing password if blank in edit payload
                    $prevRemote = $syncHash.Remote[$newIp]
                    $prevPass = if ($prevRemote -is [System.Collections.IDictionary]) { if ($prevRemote.ContainsKey('password')) { $prevRemote['password'] } else { "" } } elseif ($null -ne $prevRemote.PSObject -and $null -ne $prevRemote.PSObject.Properties['password']) { $prevRemote.password } else { "" }
                    if (-not [string]::IsNullOrWhiteSpace($prevPass)) {
                        $rHash['password'] = $prevPass
                    }
                }
                if (-not $syncHash.Remote) {
                    $syncHash.Remote = [hashtable]::Synchronized(@{})
                }
                $syncHash.Remote[$newIp] = $rHash
            }

            if ($oldIp -ne $newIp) {
                # (古い IP の行は、上の Remove-DeviceTableEntries で消してある)
                # 他の機器の接続先 (connectedTo) に旧IPが残っていると構成図のリンクが消えるため新IPへ付け替える
                foreach ($ctKey in @(Get-SyncTableKeys $syncHash.ConnectedTo)) {
                    $ctVal = [string]$syncHash.ConnectedTo[$ctKey]
                    if ([string]::IsNullOrWhiteSpace($ctVal)) { continue }
                    $parts = @($ctVal -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                    if ($parts -contains $oldIp) {
                        $syncHash.ConnectedTo[$ctKey] = (@($parts | ForEach-Object { if ($_ -eq $oldIp) { $newIp } else { $_ } } | Select-Object -Unique) -join ',')
                    }
                }
                # IP のない機器 (ハブ) の親に旧 IP があれば、同じく新しい IP へ付け替える (直したときは config.json も保存される)
                $null = Update-HubParentReferences -Map @{ $oldIp = $newIp }
            }

            if ($enabled) {
                Initialize-DeviceLog -ip $newIp
            }

            Save-DevicesJson
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        Log-Audit -action "DEVICE_EDIT" -target $newIp -details "Device $name ($newIp) updated (was $oldIp)" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
        Write-JsonResponse $response @{ status = "success" }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing oldIp or newIp" } 400
    }
}

Register-ApiRoute "POST" "/api/devices/reorder" {
    # 【並び順とグループの保存】入力: 新しい順の配列 [{ ip, group }, ...]  結果: { status: "success" } / 本文が無いとき 400
    # 変更するときの注意: group を省くと「グループなし」になるので、画面からは今のグループも送ること
    #   使えないグループ名 ("constructor" など) が 1 つでも入っていたら、並び順も含めて何も変えずに 400 で断る
    $payload = Read-JsonRequestBody $request

    $reorderGroupProblem = $null
    foreach ($item in @($payload)) {
        if ($null -ne $item -and $null -ne $item.group) {
            $reorderGroupProblem = Get-GroupNameProblem ([string]$item.group)
            if ($reorderGroupProblem) { break }
        }
    }
    if ($reorderGroupProblem) {
        Write-JsonResponse $response @{ error = $reorderGroupProblem } 400
        continue
    }

    if ($null -ne $payload) {
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            $newArr = [System.Collections.Generic.List[string]]::new()
            foreach ($item in $payload) {
                if ($item.ip) {
                    $ipStr = [string]$item.ip
                    $newArr.Add($ipStr)
                    if ($syncHash.Devices -contains $ipStr) {
                        $grpVal = if ($null -ne $item.group) { $item.group.Trim() } else { "" }
                        if ($syncHash.Group.ContainsKey($ipStr) -and $syncHash.Group[$ipStr] -ne $grpVal) {
                            $syncHash.X[$ipStr] = $null
                            $syncHash.Y[$ipStr] = $null
                        }
                        $syncHash.Group[$ipStr] = $grpVal
                    }
                }
            }
            
            # 登録されていない IP は捨て、送られなかった機器は末尾に足す。送信の漏れで機器が消えないようにするため
            $validArr = [System.Collections.Generic.List[string]]::new()
            foreach ($ip in $newArr) {
                if ($syncHash.Devices -contains $ip) { $validArr.Add($ip) }
            }
            
            foreach ($ip in $syncHash.Devices) {
                if (-not $validArr.Contains($ip)) { $validArr.Add($ip) }
            }

            $syncHash.Devices = $validArr.ToArray()
            Save-DevicesJson
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        Write-JsonResponse $response @{ status = "success" }
    }
    else {
        Write-JsonResponse $response @{ error = "Invalid payload" } 400
    }
}

Register-ApiRoute "POST" "/api/devices/positions" {
    # 【構成図の位置の保存】入力: [{ ip, x, y }, ...]  結果: { status: "success" } / 本文が無いとき 400
    # -Routine を付けると、変更前の控え (スナップショット) を作る間隔が 60 秒以上あく
    # ip に IP のない機器 (ハブ) の id ("hub_..." ) が来たときは、ハブの位置として config.json に保存する。
    #   画面は機器とハブを同じ構成図で動かすので、送り分けずに 1 回で送れるようにしている。
    #   登録されていない IP やハブの id は捨てる (消した機器の行が位置の表に戻らないように)。
    #   ハブの位置を config.json に保存できなかったときは 500 を返す (機器の位置は保存済み)
    $payload = Read-JsonRequestBody $request

    if ($null -ne $payload) {
        $hubPositions = @{}
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            $deviceMoved = $false
            foreach ($item in $payload) {
                $ip = [string]$item.ip
                if (-not $ip) { continue }
                if (Test-HubId $ip) {
                    $hubPositions[$ip] = $item
                }
                elseif ($syncHash.Devices -contains $ip) {
                    $syncHash.X[$ip] = $item.x
                    $syncHash.Y[$ip] = $item.y
                    $deviceMoved = $true
                }
            }
            if ($deviceMoved) { Save-DevicesJson -Routine }
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        $hubSaved = $true
        if ($hubPositions.Count -gt 0) {
            # 一覧は丸ごと作り直して入れ替える (Set-HubList の説明を参照)。位置の値の確かめは ConvertTo-HubCoordinate
            $newHubs = foreach ($h in @($syncHash.Hubs)) {
                if ($null -eq $h) { continue }
                if ($hubPositions.ContainsKey([string]$h.id)) {
                    $copy = @{}
                    foreach ($k in $h.Keys) { $copy[$k] = $h[$k] }
                    $copy.x = ConvertTo-HubCoordinate $hubPositions[[string]$h.id].x
                    $copy.y = ConvertTo-HubCoordinate $hubPositions[[string]$h.id].y
                    $copy
                }
                else { $h }
            }
            $hubSaved = Set-HubList -Hubs @($newHubs)
        }
        if ($hubSaved) {
            Write-JsonResponse $response @{ status = "success" }
        }
        else {
            Write-JsonResponse $response @{ status = "error"; error = "ハブの位置を config.json に保存できませんでした。再起動すると元の位置に戻ります。" } 500
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Invalid payload" } 400
    }
}

Register-ApiRoute "POST" "/api/device/toggle" {
    # 【監視のオン・オフの切り替え】入力: { ip }  結果: { status, enabled: 切り替え後の値 } / 未登録は 404、ip が無いときは 400
    $payload = Read-JsonRequestBody $request

    if ($payload.ip) {
        $ipToToggle = $payload.ip.Trim()
        if ($syncHash.Devices -contains $ipToToggle) {
            $current = if ($syncHash.IsMonitored.ContainsKey($ipToToggle)) { $syncHash.IsMonitored[$ipToToggle] } else { $true }
            $newEnabled = -not $current
            $syncHash.IsMonitored[$ipToToggle] = $newEnabled
            if ($newEnabled) {
                Initialize-DeviceLog -ip $ipToToggle
            }
            Save-DevicesJson
            
            Write-JsonResponse $response @{ status = "success"; enabled = $newEnabled }
        }
        else {
            Write-JsonResponse $response @{ error = "Device not found" } 404
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
    }
}

Register-ApiRoute "POST" "/api/devices/import" {
    # 【機器一覧の取り込み】今の機器をすべて消して、届いた一覧に置き換える (追加ではなく入れ替え)
    # 入力: 機器の配列
    # 結果: { status, count: 取り込んだ台数 }
    #       / 機器が 1 台も無いとき 400
    #       / 登録できない行が 1 行でもあるとき 400 { error: 理由の文, invalidRows: [{ row, ip, reason }] }。このときは何も変えない
    # 入れ替えの処理は Server.ps1 の Import-DeviceListToSyncHash にまとめている (行の確かめ・途中で失敗したときの巻き戻し・
    #   統計を引き継ぐかどうか)。以前は 1 行のエラーで機器が全部消えていた
    $payload = Read-JsonRequestBody $request

    if ($null -ne $payload) {
        $items = @($payload | Where-Object { $null -ne $_ })
        if ($items.Count -gt 0) {
            $result = Import-DeviceListToSyncHash -Items $items -ProtectRemotePassword
            if ($result.ok) {
                Save-DevicesJson
                # 重複を除いた、実際に取り込んだ台数を返す
                Write-JsonResponse $response @{ status = "success"; count = $result.count }
            }
            else {
                Write-JsonResponse $response @{ error = $result.message; invalidRows = $result.problems } 400
            }
        }
        else {
            Write-JsonResponse $response @{ error = "No valid devices found in payload" } 400
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Invalid payload" } 400
    }
}

Register-ApiRoute "POST" "/api/devices/bulk-action" {
    $payload = Read-JsonRequestBody $request

    if ($payload.ips -and $payload.action) {
        # 【複数の機器への一括操作】入力: { ips: [...], action, group }  結果: { status: "success" } / ips か action が無いとき、知らない action のとき 400
        # action は pause・disable (監視を止める) / resume・enable (再開) / delete (削除) / change-group (グループの変更)
        # なぜ知らない action を 400 にするか: 成功を返すと、名前を間違えた呼び出しが「何も変わらないのに成功」になり、誤りに気づけないため
        # 変更するときの注意: action を増やしたら、下の elseif と app.js の doBulkAction の呼び出しをそろえること
        $action = $payload.action.Trim().ToLower()
        $ips = @($payload.ips)
        $isKnownAction = $true
        # グループの変更で、使えないグループ名 ("constructor" など) が来たら、何も変えずに断る (Server.ps1 の Get-GroupNameProblem)
        if ($action -eq "change-group") {
            $groupProblem = Get-GroupNameProblem ([string]$payload.group)
            if ($groupProblem) {
                Write-JsonResponse $response @{ error = $groupProblem } 400
                continue
            }
        }

        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            if ($action -eq "pause" -or $action -eq "disable") {
                foreach ($ip in $ips) {
                    if ($syncHash.Devices -contains $ip) {
                        $syncHash.IsMonitored[$ip] = $false
                    }
                }
            }
            elseif ($action -eq "resume" -or $action -eq "enable") {
                foreach ($ip in $ips) {
                    if ($syncHash.Devices -contains $ip) {
                        $syncHash.IsMonitored[$ip] = $true
                        Initialize-DeviceLog -ip $ip
                    }
                }
            }
            elseif ($action -eq "delete") {
                # 1 台の削除と同じ処理 (消す表の一覧は Remove-DevicesFromSyncHash の 1 か所にある)
                Remove-DevicesFromSyncHash -Ips @($ips | ForEach-Object { [string]$_ })
            }
            elseif ($action -eq "change-group") {
                $newGroup = if ($null -ne $payload.group) { $payload.group.Trim() } else { "" }
                foreach ($ip in $ips) {
                    if ($syncHash.Devices -contains $ip) {
                        if ($syncHash.Group[$ip] -ne $newGroup) {
                            $syncHash.X[$ip] = $null
                            $syncHash.Y[$ip] = $null
                        }
                        $syncHash.Group[$ip] = $newGroup
                    }
                }
            }
            else {
                $isKnownAction = $false
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        
        if ($isKnownAction) {
            Save-DevicesJson
            Write-JsonResponse $response @{ status = "success" }
        }
        else {
            Write-JsonResponse $response @{ error = "Unknown action" } 400
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ips or action" } 400
    }
}

Register-ApiRoute "POST" "/api/device/upload-image" {
    # 【機器の画像のアップロード】画像を public\uploads に保存し、画面から使う URL を返す
    # 入力: ヘッダー X-Device-IP と X-File-Name、本文は画像そのもの
    # 結果: { status, path } / ヘッダーが無いとき 400、大きすぎるとき 413 (上限 10MB)、画像以外は 415
    $ip = $request.Headers["X-Device-IP"]
    $filename = $request.Headers["X-File-Name"]
    $maxUploadBytes = 10MB
    # 画面側は日本語のファイル名を送れるよう URL エンコードして送ってくるので元に戻す
    if ($filename) { try { $filename = [System.Uri]::UnescapeDataString($filename) } catch {} }
    $uploadExt = if ($filename) { [System.IO.Path]::GetExtension([System.IO.Path]::GetFileName($filename)).ToLower() } else { "" }
    if (-not ($ip -and $filename)) {
        Write-JsonResponse $response @{ error = "Missing IP or Filename headers" } 400
    }
    elseif ($uploadExt -notin @(".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp", ".ico")) {
        # HTML や SVG などを置けると、監視画面と同じ場所からスクリプトが動いてしまうため画像形式のみ許可
        Write-JsonResponse $response @{ error = "画像ファイル (png / jpg / gif / webp / bmp / ico) のみアップロードできます" } 415
    }
    elseif ($request.ContentLength64 -gt $maxUploadBytes) {
        Write-JsonResponse $response @{ error = "画像のサイズが大きすぎます (上限 10MB)" } 413
    }
    else {
        $uploadsDir = Join-Path $publicDir "uploads"
        if (-not (Test-Path $uploadsDir)) { [System.IO.Directory]::CreateDirectory($uploadsDir) | Out-Null }

        # IP やファイル名に「..\」などが入っていても uploads フォルダの外に書き込まないよう、使える文字だけにする
        $safeIp = $ip -replace '[^A-Za-z0-9._-]', '_'
        $safeFilename = [System.IO.Path]::GetFileName($filename) -replace '[\\/:*?"<>|\x00-\x1f%#]', '_'
        $destPath = Join-Path $uploadsDir "$($safeIp)_$safeFilename"

        # 事前に申告されたサイズが正しいとは限らないので、受け取りながらも数えて、上限を超えたら保存をやめて消す
        $inputStream = $request.InputStream
        $fileStream = [System.IO.File]::Create($destPath)
        $totalBytes = 0
        $tooLarge = $false
        try {
            $buffer = [byte[]]::new(65536)
            while (($bytesRead = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $totalBytes += $bytesRead
                if ($totalBytes -gt $maxUploadBytes) { $tooLarge = $true; break }
                $fileStream.Write($buffer, 0, $bytesRead)
            }
        }
        finally {
            if ($null -ne $fileStream) {
                $fileStream.Dispose()
            }
        }

        if ($tooLarge) {
            try { Remove-Item -LiteralPath $destPath -Force -ErrorAction SilentlyContinue } catch {}
            Write-JsonResponse $response @{ error = "画像のサイズが大きすぎます (上限 10MB)" } 413
        }
        else {
            $webPath = "/uploads/" + [System.Uri]::EscapeDataString("$($safeIp)_$safeFilename")
            Write-JsonResponse $response @{ status = "success"; path = $webPath }
        }
    }
}
