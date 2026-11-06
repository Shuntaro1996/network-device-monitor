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

Register-ApiRoute "GET" "/api/devices" {
    # 【機器の一覧】画面が機器の一覧と設定を読み込むための窓口
    # 入力: なし  結果: { devices: [機器 1 台分の設定, ...] }
    # 機器の情報は項目ごとに別々の表 ($syncHash.Community など) に入っているので、IP アドレスで引いて 1 台分にまとめ直す。
    # 表に無い項目は標準値で埋める (古い devices.json から読み込んだ機器でも、画面が同じ形で扱えるように)
    # 変更するときの注意: パスワード類は平文で返さず、暗号化した形のまま返すこと。この応答はエクスポートにも使われる
    $devArr = @()
    if ($syncHash.Devices) {
        foreach ($ip in $syncHash.Devices) {
            $devArr += @{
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
            }
        }
    }
    Write-JsonResponse $response @{ devices = $devArr }
}

Register-ApiRoute "GET" "/api/status" {
    # 【全機器の現在の状態】画面が定期的に呼び、一覧や構成図の表示を更新するための窓口
    # 入力: なし  結果: { "機器の IP": { 状態・遅延・通信量・断の統計 など }, "_iperf": {...}, "_ipConflicts": [...], "_recording": [...] }
    # 「_」で始まるキーは機器ではなく、画面全体で使う情報。機器の一覧として数えるときは除くこと
    # 変更するときの注意: 呼ばれる回数が多く、メインのループで動く。ここを重くすると全ての API の応答が遅れるので、
    # 時間のかかる計算やファイルの読み書きを足さないこと
    $statusCopy = @{}
    $keys = @()
    # 監視の処理が同時に表を書き換えるので、キーの一覧は鍵をかけて写し取り、そのあとは写しを順に見ていく
    $syncRoot = $syncHash.Status.SyncRoot
    [System.Threading.Monitor]::Enter($syncRoot)
    try {
        $keys = @($syncHash.Status.Keys)
    }
    finally {
        [System.Threading.Monitor]::Exit($syncRoot)
    }
    
    foreach ($key in $keys) {
        $st = @{
            status    = $syncHash.Status[$key].status
            rawStatus = if ($syncHash.Status[$key].ContainsKey('rawStatus')) { $syncHash.Status[$key].rawStatus } else { $syncHash.Status[$key].status }
            latency   = $syncHash.Status[$key].latency
            checkType = if ($syncHash.Status[$key].ContainsKey('checkType')) { $syncHash.Status[$key].checkType } else { "icmp" }
            port      = if ($syncHash.Status[$key].ContainsKey('port')) { $syncHash.Status[$key].port } else { 0 }
            timestamp = $syncHash.Status[$key].timestamp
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
        $st.isSuppressed = if ($syncHash.Status.ContainsKey($key) -and $syncHash.Status[$key].ContainsKey('isSuppressed')) { $syncHash.Status[$key].isSuppressed } else { $false }
        $st.connectedTo = if ($syncHash.ConnectedTo.ContainsKey($key)) { $syncHash.ConnectedTo[$key] } else { '' }
        # 構成図の線 (この機器 → 最初の親) に出す、親のポートの通信量 (中身は SnmpService.psm1 の Get-UplinkTraffic)。
        # ポートが決まらないときは $null で、画面は子の機器自身の値を出す。
        # 親の SNMP が取れなくなると、取得ループ (Set-TrafficUnavailable) が PortTraffic を消すので、古い値は出ない。
        # 自動のポートは、見つけたときの親が今の親と同じときだけ使う (親を付け替えた直後に、前の親のポート番号を使わないため)。
        # 注意: この API は頻繁に呼ばれるので、親のいない機器は計算を飛ばし、パイプラインも使わない
        $st.uplink = $null
        $parentIp = $null
        foreach ($p in ([string]$st.connectedTo).Split(',')) { $t = $p.Trim(); if ($t) { $parentIp = $t; break } }
        if ($parentIp) {
            $auto = if ($syncHash.AutoUplinkPort.ContainsKey($key)) { $syncHash.AutoUplinkPort[$key] } else { $null }
            $st.uplink = Get-UplinkTraffic -ConnectedTo $parentIp `
                -ManualPort $(if ($syncHash.UplinkPort.ContainsKey($key)) { [string]$syncHash.UplinkPort[$key] } else { '' }) `
                -AutoPort $(if ($auto -and $auto.parent -eq $parentIp) { [string]$auto.ifIndex } else { '' }) `
                -ParentPorts $(if ($syncHash.PortTraffic.ContainsKey($parentIp)) { $syncHash.PortTraffic[$parentIp] } else { $null }) `
                -ParentPortNames $(if ($syncHash.PortNames.ContainsKey($parentIp)) { $syncHash.PortNames[$parentIp] } else { $null })
        }
        $st.obr =if ($syncHash.ObrStatus.ContainsKey($key)) { $syncHash.ObrStatus[$key] } else { $null }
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
    $statusCopy["_recording"] = @($syncHash.RecordingIssues)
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
    # 変更するときの注意: 機器ごとの表を新しく増やしたら、ここと /api/devices/bulk-action の delete にも消す処理を足すこと
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

    if ($payload.ip) {
        $ipToRemove = $payload.ip.Trim()
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            # 配列は途中の要素だけを消せないので、消す機器以外で作り直して入れ替える
            $newArr = [System.Collections.Generic.List[string]]::new()
            foreach ($d in $syncHash.Devices) {
                if ($d -ne $ipToRemove) { $newArr.Add($d) }
            }
            $syncHash.Devices = $newArr.ToArray()
            
            if ($syncHash.Community.ContainsKey($ipToRemove)) { $syncHash.Community.Remove($ipToRemove) }
            if ($syncHash.DeviceName.ContainsKey($ipToRemove)) { $syncHash.DeviceName.Remove($ipToRemove) }
            if ($syncHash.IsMonitored.ContainsKey($ipToRemove)) { $syncHash.IsMonitored.Remove($ipToRemove) }
            if ($syncHash.Group.ContainsKey($ipToRemove)) { $syncHash.Group.Remove($ipToRemove) }
            if ($syncHash.Image.ContainsKey($ipToRemove)) { $syncHash.Image.Remove($ipToRemove) }
            if ($syncHash.ConnectedTo.ContainsKey($ipToRemove)) { $syncHash.ConnectedTo.Remove($ipToRemove) }
            if ($syncHash.History.ContainsKey($ipToRemove)) { $syncHash.History.Remove($ipToRemove) }
            
            if ($syncHash.VendorContact.ContainsKey($ipToRemove)) { $syncHash.VendorContact.Remove($ipToRemove) }
            if ($syncHash.DeviceType.ContainsKey($ipToRemove)) { $syncHash.DeviceType.Remove($ipToRemove) }
            if ($syncHash.WebUrl.ContainsKey($ipToRemove)) { $syncHash.WebUrl.Remove($ipToRemove) }
            if ($syncHash.CheckType.ContainsKey($ipToRemove)) { $syncHash.CheckType.Remove($ipToRemove) }
            if ($syncHash.Port.ContainsKey($ipToRemove)) { $syncHash.Port.Remove($ipToRemove) }

            # 他の機器の接続先から削除した機器を外す
            # (残ると構成図で存在しない親を指し続け、リンク追加時の「親は最大2台」の枠も1つ埋まったままになる)
            foreach ($ctKey in @($syncHash.ConnectedTo.Keys)) {
                $ctVal = [string]$syncHash.ConnectedTo[$ctKey]
                if ([string]::IsNullOrWhiteSpace($ctVal)) { continue }
                $parts = @($ctVal -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                if ($parts -contains $ipToRemove) {
                    $syncHash.ConnectedTo[$ctKey] = (@($parts | Where-Object { $_ -ne $ipToRemove }) -join ',')
                }
            }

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
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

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
        $enabled = if ($null -ne $payload.enabled) { [bool]$payload.enabled } else { $true }
        $image = if ($payload.image) { $payload.image.Trim() } else { "" }
        $connectedTo = if ($payload.connectedTo) { $payload.connectedTo.Trim() } else { "" }
        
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
    # 入力: 機器の配列 (形は /api/device と同じ)  結果: 成功 { status: "success" } / 本文が無いとき 400
    # /api/device と違い、送らなかった項目は今の値を残す。IP の形が不正な行は、エラーにせず飛ばす
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

    if ($null -ne $payload) {
        $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            foreach ($item in $payload) {
                if ($item.ip) {
                    $ip = $item.ip.Trim()
                    if ($ip -notmatch $ipRegex) { continue }
                    
                    # 送られてきた項目だけ更新する。項目がなければ、登録済みの機器は今の値のまま、新しい機器は標準値にする
                    # (以前は省略した項目が標準値で上書きされ、CSV インポートなどで SNMPv3 のパスワード等が消えてしまう形だった)
                    $bulkItem = $item
                    $bulkIp = $ip
                    $bulkField = {
                        param($fieldName, $table, $default)
                        if ($null -ne $bulkItem.PSObject.Properties[$fieldName] -and $null -ne $bulkItem.$fieldName) { return ([string]$bulkItem.$fieldName).Trim() }
                        if ($null -ne $table -and $table.ContainsKey($bulkIp)) { return $table[$bulkIp] }
                        return $default
                    }
                    $comm = & $bulkField 'community' $syncHash.Community "public"
                    if ([string]::IsNullOrWhiteSpace($comm)) { $comm = "public" }
                    $name = & $bulkField 'name' $syncHash.DeviceName $ip
                    if ([string]::IsNullOrWhiteSpace($name)) { $name = $ip }
                    $group = & $bulkField 'group' $syncHash.Group ""
                    $enabled = if ($null -ne $item.enabled) { [bool]$item.enabled } elseif ($syncHash.IsMonitored.ContainsKey($ip)) { $syncHash.IsMonitored[$ip] } else { $true }
                    $image = & $bulkField 'image' $syncHash.Image ""
                    $connectedTo = & $bulkField 'connectedTo' $syncHash.ConnectedTo ""

                    # SNMPv3 parameters
                    $snmpVersion = & $bulkField 'snmpVersion' $syncHash.SnmpVersion "v2c"
                    if ([string]::IsNullOrWhiteSpace($snmpVersion)) { $snmpVersion = "v2c" }
                    $snmpUser = & $bulkField 'snmpUser' $syncHash.SnmpUser ""
                    $snmpAuthProto = & $bulkField 'snmpAuthProto' $syncHash.SnmpAuthProto "none"
                    if ([string]::IsNullOrWhiteSpace($snmpAuthProto)) { $snmpAuthProto = "none" }
                    $snmpAuthPass = if ($null -ne $item.PSObject.Properties['snmpAuthPass']) { Unprotect-SecretString ([string]$item.snmpAuthPass) } elseif ($syncHash.SnmpAuthPass.ContainsKey($ip)) { $syncHash.SnmpAuthPass[$ip] } else { "" }
                    $privProto = & $bulkField 'snmpPrivProto' $syncHash.SnmpPrivProto "none"
                    if ([string]::IsNullOrWhiteSpace($privProto)) { $privProto = "none" }
                    $privPass = if ($null -ne $item.PSObject.Properties['snmpPrivPass']) { Unprotect-SecretString ([string]$item.snmpPrivPass) } elseif ($syncHash.SnmpPrivPass.ContainsKey($ip)) { $syncHash.SnmpPrivPass[$ip] } else { "" }
                    # 以前はこの API で保守連絡先等が保存されず、機器の新規登録画面で入力しても消えていた
                    $syncHash.VendorContact[$ip] = & $bulkField 'vendorContact' $syncHash.VendorContact ""
                    $syncHash.DeviceType[$ip] = & $bulkField 'deviceType' $syncHash.DeviceType "network"
                    $syncHash.WebUrl[$ip] = & $bulkField 'webUrl' $syncHash.WebUrl ""

$isNew = $true
                    foreach ($d in $syncHash.Devices) {
                        if ($d -eq $ip) { $isNew = $false; break }
                    }
                    
                    # 新しい機器なら一覧の末尾に足す
                    if ($isNew) {
                        $newArr = [System.Collections.Generic.List[string]]::new()
                        foreach ($d in $syncHash.Devices) { $newArr.Add($d) }
                        $newArr.Add($ip)
                        $syncHash.Devices = $newArr.ToArray()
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
                    # 親が変わったら、前の親のポート番号は意味がなくなるので消す (送られてきたときはその値を使う)
                    $prevParent = if ($syncHash.ConnectedTo.ContainsKey($ip)) { @(([string]$syncHash.ConnectedTo[$ip]) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })[0] } else { $null }
                    $newParent = @(([string]$connectedTo) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })[0]
                    if ($null -ne $item.PSObject.Properties['uplinkPort']) { $syncHash.UplinkPort[$ip] = ([string]$item.uplinkPort).Trim() }
                    elseif ($prevParent -ne $newParent) { $syncHash.UplinkPort[$ip] = "" }
                    $syncHash.ConnectedTo[$ip] = $connectedTo

                    $syncHash.SnmpVersion[$ip] = $snmpVersion
                    $syncHash.SnmpUser[$ip] = $snmpUser
                    $syncHash.SnmpAuthProto[$ip] = $snmpAuthProto
                    $syncHash.SnmpAuthPass[$ip] = $snmpAuthPass
                    $syncHash.SnmpPrivProto[$ip] = $privProto
                    $syncHash.SnmpPrivPass[$ip] = $privPass
                    if ($null -ne $item.PSObject.Properties['obrEnabled'] -and $null -ne $item.obrEnabled) { $syncHash.ObrEnabled[$ip] = [bool]$item.obrEnabled }
                    if ($null -ne $item.PSObject.Properties['obrPassword']) { $syncHash.ObrPassword[$ip] = if ($item.obrPassword) { Protect-SecretString ([string]$item.obrPassword) } else { "" } }
                    if ($null -ne $item.checkType) { $syncHash.CheckType[$ip] = [string]$item.checkType }
                    if ($null -ne $item.port) { $syncHash.Port[$ip] = [int]$item.port }

                    if ($null -ne $item.x) { $syncHash.X[$ip] = $item.x }
                    if ($null -ne $item.y) { $syncHash.Y[$ip] = $item.y }

                    # Ingest remote configuration
                    # リモート接続の設定は、受け取った形によらず同じ形の表に直し、パスワードは暗号化してから持つ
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
                        if (-not $syncHash.Remote) {
                            $syncHash.Remote = [hashtable]::Synchronized(@{})
                        }
                        $syncHash.Remote[$ip] = $rHash
                    }

                    if ($enabled) {
                        Initialize-DeviceLog -ip $ip
                    }
                }
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
        }
        # 全部の行を処理してから 1 回だけ保存する
        Save-DevicesJson
        Write-JsonResponse $response @{ status = "success" }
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
    # 変更するときの注意: 機器ごとの表を新しく増やしたら、下の「IP アドレスの変更」にも移し替えの処理を足すこと
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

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
        $enabled = if ($null -ne $payload.enabled) { [bool]$payload.enabled } else { $true }
        $image = if ($payload.image) { $payload.image.Trim() } else { "" }
        $connectedTo = if ($payload.connectedTo) { $payload.connectedTo.Trim() } else { "" }

        # 送信されなかった項目は既存値を維持する
        # (構成図のリンク追加・削除などは一部の項目だけを送るため、既定値で上書きすると
        #  SNMPv3認証情報・保守連絡先等が消えてしまう)
        $hasField = { param($n) $null -ne $payload.PSObject.Properties[$n] }
        $prevValue = { param($table, $default) if ($null -ne $table -and $table.ContainsKey($oldIp)) { $table[$oldIp] } else { $default } }

        # SNMPv3 parameters
        $snmpVersion = if (& $hasField 'snmpVersion') { if ($payload.snmpVersion) { $payload.snmpVersion.Trim() } else { "v2c" } } else { & $prevValue $syncHash.SnmpVersion "v2c" }
        $snmpUser = if (& $hasField 'snmpUser') { if ($payload.snmpUser) { $payload.snmpUser.Trim() } else { "" } } else { & $prevValue $syncHash.SnmpUser "" }
        $snmpAuthProto = if (& $hasField 'snmpAuthProto') { if ($payload.snmpAuthProto) { $payload.snmpAuthProto.Trim() } else { "none" } } else { & $prevValue $syncHash.SnmpAuthProto "none" }
        $snmpAuthPass = if (& $hasField 'snmpAuthPass') { if ($payload.snmpAuthPass) { Unprotect-SecretString ([string]$payload.snmpAuthPass) } else { "" } } else { & $prevValue $syncHash.SnmpAuthPass "" }
        $snmpPrivProto = if (& $hasField 'snmpPrivProto') { if ($payload.snmpPrivProto) { $payload.snmpPrivProto.Trim() } else { "none" } } else { & $prevValue $syncHash.SnmpPrivProto "none" }
        $snmpPrivPass = if (& $hasField 'snmpPrivPass') { if ($payload.snmpPrivPass) { Unprotect-SecretString ([string]$payload.snmpPrivPass) } else { "" } } else { & $prevValue $syncHash.SnmpPrivPass "" }
        $obrEnabledVal = if (& $hasField 'obrEnabled') { [bool]$payload.obrEnabled } else { [bool](& $prevValue $syncHash.ObrEnabled $false) }
        $obrPasswordVal = if (& $hasField 'obrPassword') { if ($payload.obrPassword) { Protect-SecretString ([string]$payload.obrPassword) } else { "" } } else { & $prevValue $syncHash.ObrPassword "" }
        $vendorContactVal = if (& $hasField 'vendorContact') { [string]$payload.vendorContact } else { & $prevValue $syncHash.VendorContact "" }
        $deviceTypeVal = if (& $hasField 'deviceType') { [string]$payload.deviceType } else { & $prevValue $syncHash.DeviceType "network" }
        $webUrlVal = if (& $hasField 'webUrl') { [string]$payload.webUrl } else { & $prevValue $syncHash.WebUrl "" }
        # 監視方式 (ICMP / TCP) とポート: 以前は編集APIで反映されず、画面で変更しても保存されなかった
        $checkTypeVal = if (& $hasField 'checkType') { if ($payload.checkType) { [string]$payload.checkType } else { "icmp" } } else { & $prevValue $syncHash.CheckType "icmp" }
        $portVal = if (& $hasField 'port') { [int]$payload.port } else { [int](& $prevValue $syncHash.Port 0) }
        # 親のポート (手動の指定): 送られてきたらその値。送られていないときは今の値を保つが、
        # 構成図のリンクの付け替えなどで最初の親が変わったときは、前の親のポート番号なので消す (自動に戻す)
        $prevFirstParent = @(([string](& $prevValue $syncHash.ConnectedTo "")) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })[0]
        $newFirstParent = @(([string]$connectedTo) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })[0]
        $uplinkPortVal = if (& $hasField 'uplinkPort') { ([string]$payload.uplinkPort).Trim() }
                         elseif ($prevFirstParent -ne $newFirstParent) { "" }
                         else { [string](& $prevValue $syncHash.UplinkPort "") }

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
                    
                    # メモリ上の履歴と統計は引き継ぐ。無ければ空のものを作り、監視の処理がそのまま書き込めるようにする
                    if ($syncHash.History.ContainsKey($oldIp)) {
                        $syncHash.History[$newIp] = $syncHash.History[$oldIp]
                        $syncHash.History.Remove($oldIp)
                    }
                    else {
                        $syncHash.History[$newIp] = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
                    }

                    if ($syncHash.Stats.ContainsKey($oldIp)) {
                        $syncHash.Stats[$newIp] = $syncHash.Stats[$oldIp]
                        $syncHash.Stats.Remove($oldIp)
                    }
                    else {
                        $syncHash.Stats[$newIp] = [hashtable]::Synchronized(@{
                                Total    = 0
                                Success  = 0
                                MinLat   = [double]::MaxValue
                                MaxLat   = 0.0
                                SumLat   = 0.0
                                LatCount = 0
                            })
                    }

                    # 古い IP の項目を消す。新しい IP の値は、このあとの共通の処理で入れる
                    if ($syncHash.Status.ContainsKey($oldIp)) { $syncHash.Status.Remove($oldIp) }
                    if ($syncHash.Traffic.ContainsKey($oldIp)) { $syncHash.Traffic.Remove($oldIp) }
                    
                    if ($syncHash.Community.ContainsKey($oldIp)) { $syncHash.Community.Remove($oldIp) }
                    if ($syncHash.DeviceName.ContainsKey($oldIp)) { $syncHash.DeviceName.Remove($oldIp) }
                    if ($syncHash.Group.ContainsKey($oldIp)) { $syncHash.Group.Remove($oldIp) }
                    if ($syncHash.IsMonitored.ContainsKey($oldIp)) { $syncHash.IsMonitored.Remove($oldIp) }
                    if ($syncHash.Image.ContainsKey($oldIp)) { $syncHash.Image.Remove($oldIp) }
                    if ($syncHash.ConnectedTo.ContainsKey($oldIp)) { $syncHash.ConnectedTo.Remove($oldIp) }
                    
                    if ($syncHash.SnmpVersion.ContainsKey($oldIp)) { $syncHash.SnmpVersion.Remove($oldIp) }
                    if ($syncHash.SnmpUser.ContainsKey($oldIp)) { $syncHash.SnmpUser.Remove($oldIp) }
                    if ($syncHash.SnmpAuthProto.ContainsKey($oldIp)) { $syncHash.SnmpAuthProto.Remove($oldIp) }
                    if ($syncHash.SnmpAuthPass.ContainsKey($oldIp)) { $syncHash.SnmpAuthPass.Remove($oldIp) }
                    if ($syncHash.SnmpPrivProto.ContainsKey($oldIp)) { $syncHash.SnmpPrivProto.Remove($oldIp) }
                    if ($syncHash.SnmpPrivPass.ContainsKey($oldIp)) { $syncHash.SnmpPrivPass.Remove($oldIp) }
                    foreach ($obrTable in @($syncHash.ObrEnabled, $syncHash.ObrPassword, $syncHash.ObrStatus)) { if ($obrTable.ContainsKey($oldIp)) { $obrTable.Remove($oldIp) } }

                    if ($syncHash.X.ContainsKey($oldIp)) {
                        $syncHash.X[$newIp] = $syncHash.X[$oldIp]
                        $syncHash.X.Remove($oldIp)
                    }
                    if ($syncHash.Y.ContainsKey($oldIp)) {
                        $syncHash.Y[$newIp] = $syncHash.Y[$oldIp]
                        $syncHash.Y.Remove($oldIp)
                    }

                    if ($syncHash.Remote -and $syncHash.Remote.ContainsKey($oldIp)) {
                        $oldRemote = $syncHash.Remote[$oldIp]
                        $syncHash.Remote.Remove($oldIp)
                        $syncHash.Remote[$newIp] = $oldRemote
                    }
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
                if ($syncHash.VendorContact.ContainsKey($oldIp)) { $syncHash.VendorContact.Remove($oldIp) }
                if ($syncHash.DeviceType.ContainsKey($oldIp)) { $syncHash.DeviceType.Remove($oldIp) }
                if ($syncHash.WebUrl.ContainsKey($oldIp)) { $syncHash.WebUrl.Remove($oldIp) }
                if ($syncHash.CheckType.ContainsKey($oldIp)) { $syncHash.CheckType.Remove($oldIp) }
                if ($syncHash.Port.ContainsKey($oldIp)) { $syncHash.Port.Remove($oldIp) }

                # 他の機器の接続先 (connectedTo) に旧IPが残っていると構成図のリンクが消えるため新IPへ付け替える
                foreach ($ctKey in @($syncHash.ConnectedTo.Keys)) {
                    $ctVal = [string]$syncHash.ConnectedTo[$ctKey]
                    if ([string]::IsNullOrWhiteSpace($ctVal)) { continue }
                    $parts = @($ctVal -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                    if ($parts -contains $oldIp) {
                        $syncHash.ConnectedTo[$ctKey] = (@($parts | ForEach-Object { if ($_ -eq $oldIp) { $newIp } else { $_ } } | Select-Object -Unique) -join ',')
                    }
                }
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
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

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
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

    if ($null -ne $payload) {
        [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
        try {
            foreach ($item in $payload) {
                $ip = $item.ip
                if ($ip) {
                    $syncHash.X[$ip] = $item.x
                    $syncHash.Y[$ip] = $item.y
                }
            }
            Save-DevicesJson -Routine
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

Register-ApiRoute "POST" "/api/device/toggle" {
    # 【監視のオン・オフの切り替え】入力: { ip }  結果: { status, enabled: 切り替え後の値 } / 未登録は 404、ip が無いときは 400
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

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
    # 入力: 機器の配列  結果: { status, count: 取り込んだ台数 } / 有効な機器が 1 台も無いとき 400
    # 有効な機器が 1 台も無ければ何も消さない。間違ったファイルで一覧が空にならないようにするため
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

    if ($null -ne $payload) {
        $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        
        $validPayload = @()
        foreach ($item in $payload) {
            if ($item.ip) {
                $ip = $item.ip.Trim()
                if ($ip -match $ipRegex) {
                    $validPayload += $item
                }
            }
        }

        if ($validPayload.Count -gt 0) {
            [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
            try {
                $syncHash.Devices = @()
                $syncHash.Community.Clear()
                $syncHash.DeviceName.Clear()
                $syncHash.IsMonitored.Clear()
                $syncHash.Group.Clear()
                $syncHash.Image.Clear()
                $syncHash.ConnectedTo.Clear()
                $syncHash.X.Clear()
                $syncHash.Y.Clear()
                $syncHash.Mac.Clear()
                $syncHash.SnmpVersion.Clear()
                $syncHash.SnmpUser.Clear()
                $syncHash.SnmpAuthProto.Clear()
                $syncHash.SnmpAuthPass.Clear()
                $syncHash.SnmpPrivProto.Clear()
                $syncHash.SnmpPrivPass.Clear()
                $syncHash.ObrEnabled.Clear(); $syncHash.ObrPassword.Clear(); $syncHash.ObrStatus.Clear()
                $syncHash.UplinkPort.Clear(); $syncHash.AutoUplinkPort.Clear()
                if ($syncHash.Remote) { $syncHash.Remote.Clear() }
                $syncHash.Status.Clear()
                $syncHash.Traffic.Clear()
                $syncHash.SnmpDetail.Clear()
                $syncHash.History.Clear()

                $newArr = [System.Collections.Generic.List[string]]::new()
                foreach ($item in $validPayload) {
                    # 同じIPが複数行あると、同じ機器が二重に監視・表示されるため最初の1件だけ使う
                    if ($newArr.Contains(([string]$item.ip).Trim())) { continue }
                    # 起動時と同じ全項目を読み込む (以前は監視方式・ポート・保守連絡先等が読み込まれず消えていた)
                    $ip = Set-DeviceRecordInSyncHash $item
                    if (-not $ip) { continue }
                    $newArr.Add($ip)
                    # 平文で渡されたリモート接続パスワードは保存前に暗号化
                    if ($syncHash.Remote.ContainsKey($ip)) {
                        $rHash = $syncHash.Remote[$ip]
                        if ($rHash.ContainsKey('password') -and -not [string]::IsNullOrWhiteSpace($rHash['password'])) {
                            $rHash['password'] = Protect-SecretString ([string]$rHash['password'])
                        }
                    }
                    if ($syncHash.IsMonitored[$ip]) {
                        Initialize-DeviceLog -ip $ip
                    }
                }
                $syncHash.Devices = $newArr.ToArray()
            }
            finally {
                [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
            }
            
            Save-DevicesJson
            # 重複を除いた、実際に取り込んだ台数を返す
            Write-JsonResponse $response @{ status = "success"; count = @($syncHash.Devices).Count }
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
    $reader = New-Object System.IO.StreamReader($request.InputStream, [System.Text.Encoding]::UTF8)
    $jsonBody = $reader.ReadToEnd()
    $payload = $jsonBody | ConvertFrom-Json

    if ($payload.ips -and $payload.action) {
        # 【複数の機器への一括操作】入力: { ips: [...], action, group }  結果: { status: "success" } / ips か action が無いとき、知らない action のとき 400
        # action は pause・disable (監視を止める) / resume・enable (再開) / delete (削除) / change-group (グループの変更)
        # なぜ知らない action を 400 にするか: 成功を返すと、名前を間違えた呼び出しが「何も変わらないのに成功」になり、誤りに気づけないため
        # 変更するときの注意: action を増やしたら、下の elseif と app.js の doBulkAction の呼び出しをそろえること
        $action = $payload.action.Trim().ToLower()
        $ips = @($payload.ips)
        $isKnownAction = $true
        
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
                $newArr = [System.Collections.Generic.List[string]]::new()
                foreach ($d in $syncHash.Devices) {
                    if (-not $ips.Contains($d)) {
                        $newArr.Add($d)
                    }
                    else {
                        if ($syncHash.Community.ContainsKey($d)) { $syncHash.Community.Remove($d) }
                        if ($syncHash.DeviceName.ContainsKey($d)) { $syncHash.DeviceName.Remove($d) }
                        if ($syncHash.IsMonitored.ContainsKey($d)) { $syncHash.IsMonitored.Remove($d) }
                        if ($syncHash.Group.ContainsKey($d)) { $syncHash.Group.Remove($d) }
                        if ($syncHash.Image.ContainsKey($d)) { $syncHash.Image.Remove($d) }
                        if ($syncHash.ConnectedTo.ContainsKey($d)) { $syncHash.ConnectedTo.Remove($d) }
                        if ($syncHash.History.ContainsKey($d)) { $syncHash.History.Remove($d) }
                        if ($syncHash.X.ContainsKey($d)) { $syncHash.X.Remove($d) }
                        if ($syncHash.Y.ContainsKey($d)) { $syncHash.Y.Remove($d) }
                        if ($syncHash.Mac.ContainsKey($d)) { $syncHash.Mac.Remove($d) }
                        if ($syncHash.SnmpVersion.ContainsKey($d)) { $syncHash.SnmpVersion.Remove($d) }
                        if ($syncHash.SnmpUser.ContainsKey($d)) { $syncHash.SnmpUser.Remove($d) }
                        if ($syncHash.SnmpAuthProto.ContainsKey($d)) { $syncHash.SnmpAuthProto.Remove($d) }
                        if ($syncHash.SnmpAuthPass.ContainsKey($d)) { $syncHash.SnmpAuthPass.Remove($d) }
                        if ($syncHash.SnmpPrivProto.ContainsKey($d)) { $syncHash.SnmpPrivProto.Remove($d) }
                        if ($syncHash.SnmpPrivPass.ContainsKey($d)) { $syncHash.SnmpPrivPass.Remove($d) }
                        foreach ($obrTable in @($syncHash.ObrEnabled, $syncHash.ObrPassword, $syncHash.ObrStatus)) { if ($obrTable.ContainsKey($d)) { $obrTable.Remove($d) } }
                        if ($syncHash.Remote -and $syncHash.Remote.ContainsKey($d)) { $syncHash.Remote.Remove($d) }
                    }
                }
                $syncHash.Devices = $newArr.ToArray()

                # 残った機器の接続先から、一括削除した機器を外す (単体削除と同じ扱い)
                foreach ($ctKey in @($syncHash.ConnectedTo.Keys)) {
                    $ctVal = [string]$syncHash.ConnectedTo[$ctKey]
                    if ([string]::IsNullOrWhiteSpace($ctVal)) { continue }
                    $parts = @($ctVal -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
                    $kept = @($parts | Where-Object { -not $ips.Contains($_) })
                    if ($kept.Count -ne $parts.Count) {
                        $syncHash.ConnectedTo[$ctKey] = ($kept -join ',')
                    }
                }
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
        if (-not (Test-Path $uploadsDir)) { New-Item -ItemType Directory -Path $uploadsDir | Out-Null }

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
            $buffer = New-Object byte[] 64kb
            while (($bytesRead = $inputStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                $totalBytes += $bytesRead
                if ($totalBytes -gt $maxUploadBytes) { $tooLarge = $true; break }
                $fileStream.Write($buffer, 0, $bytesRead)
            }
        }
        finally {
            $fileStream.Close()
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
