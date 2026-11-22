# ==============================================================================
# api\DeviceSnmp.ps1 - SNMP で機器の詳しい情報 (インターフェース・無線など) を取得する
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (機器の詳細の「SNMP 情報」と「個別仕様」) から呼ばれる API の処理です。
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

Register-ApiRoute "GET" "/api/device/snmp-details" {
    # 【機器の詳細情報 (SNMP)】機器に問い合わせて、ポート・経路・ARP・TCP・CPU・メモリなどの情報を集める
    # 入力: ?ip=機器の IP  結果: 集めた情報 / ip が無いとき 400、未登録の機器は 404
    # SNMP で読めなかったときも 200 で返し、理由を snmpError に入れる (画面に理由を表示するため)
    # 別スレッドで行う理由: ポート 1 個につき 10 回など問い合わせる回数が多く、応答の遅い機器では長くかかるため
    $ip = $request.QueryString["ip"]
    if ($null -eq $ip -or $ip -eq "") {
        Write-JsonResponse $response @{ error = "Missing 'ip' parameter" } 400
        continue
    }
    
    $device = $null
    if ($syncHash.Devices -contains $ip) {
        $device = @{
            ip        = $ip
            community = if ($syncHash.Community.ContainsKey($ip)) { $syncHash.Community[$ip] } else { "public" }
            name      = if ($syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
            image     = if ($syncHash.Image.ContainsKey($ip)) { $syncHash.Image[$ip] } else { "" }
            enabled   = if ($syncHash.IsMonitored.ContainsKey($ip)) { $syncHash.IsMonitored[$ip] } else { $true }
        }
    }
    
    if ($null -eq $device) {
        Write-JsonResponse $response @{ error = "Device not found" } 404
        continue
    }
    
    $respRef = $response
    $devRef = $device
    $ipRef = $ip
    
    Start-BackgroundScript -ArgumentList @($respRef, $devRef, $ipRef) -ScriptBlock {
        param($respRef, $devRef, $ipRef)
        try {
            $community = $devRef.community
            # Ping状態に関係なくSNMP問い合わせを試みる
            # (警告中・超高速モードの低頻度監視中・Ping遮断機器でもSNMPは応答する場合があるため)
            $pingStatus = if ($syncHash.Status.ContainsKey($ipRef)) { [string]$syncHash.Status[$ipRef].status } else { "" }
            $snmpLibLoaded = [bool]("Lextm.SharpSnmpLib.Messaging.Messenger" -as [type])
            $failReason = ""

            $snmpData = @{}
            $success = $false

            if (-not $snmpLibLoaded) {
                $failReason = "SNMPライブラリ (SharpSnmpLib) が読み込まれていません。前提モジュール (SNMP) のインストール状態を確認してください。"
            }
            else {
                try {
                    # 注意: 変数名を $version にすると下のラッパー関数の引数 $Version と衝突し (PowerShellは大文字小文字を区別しない)、
                    #       SNMPv3機器でも常に v2c で問い合わせてしまうため別名にする
                    $snmpVer = if ($syncHash.SnmpVersion.ContainsKey($ipRef)) { $syncHash.SnmpVersion[$ipRef] } else { "v2c" }
                    $user = if ($syncHash.SnmpUser.ContainsKey($ipRef)) { $syncHash.SnmpUser[$ipRef] } else { "" }
                    $authProto = if ($syncHash.SnmpAuthProto.ContainsKey($ipRef)) { $syncHash.SnmpAuthProto[$ipRef] } else { "none" }
                    $authPass = if ($syncHash.SnmpAuthPass.ContainsKey($ipRef)) { $syncHash.SnmpAuthPass[$ipRef] } else { "" }
                    $privProto = if ($syncHash.SnmpPrivProto.ContainsKey($ipRef)) { $syncHash.SnmpPrivProto[$ipRef] } else { "none" }
                    $privPass = if ($syncHash.SnmpPrivPass.ContainsKey($ipRef)) { $syncHash.SnmpPrivPass[$ipRef] } else { "" }

                    # Scoped wrappers to route through our unified helpers
                    function Invoke-SnmpGet {
                        param([string]$IP, [string]$Community, [string]$OID, $Version, $TimeOut, $ErrorAction)
                        Invoke-SnmpGetUnified -IP $IP -Community $Community -Version $snmpVer -User $user -AuthProto $authProto -AuthPass $authPass -PrivProto $privProto -PrivPass $privPass -Oids $OID -Timeout $TimeOut -ErrorAction $ErrorAction
                    }
                    # Invoke-SnmpGet と同じ役割で、まとめて読むほうの入口。引数の形を揃えるための薄い包みで、$Version は使わない。
                    function Invoke-SnmpWalk {
                        param([string]$IP, [string]$Community, [string]$OID, $Version, $TimeOut, $ErrorAction)
                        Invoke-SnmpWalkUnified -IP $IP -Community $Community -Version $snmpVer -User $user -AuthProto $authProto -AuthPass $authPass -PrivProto $privProto -PrivPass $privPass -OIDStart $OID -Timeout $TimeOut -ErrorAction $ErrorAction
                    }
                    
                    # 機器の名前・説明・起動からの時間を読む。説明 (sysDescr) が読めたかどうかで、SNMP が使えるかを判断している
                    $sysName = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.1.5.0" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue).Data
                    $sysDescr = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.1.1.0" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue).Data
                    $sysUpTimeTicks = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.1.3.0" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue).Data
                    
                    if ($sysDescr) {
                        $success = $true
                        
                        # 起動からの時間は 0.01 秒単位の数で届くので、「日 時 分」に直す
                        $uptimeStr = ""
                        if ($sysUpTimeTicks -and [int64]::TryParse($sysUpTimeTicks, [ref]$null)) {
                            $ticks = [int64]$sysUpTimeTicks
                            $totalSec = $ticks / 100
                            $days = [math]::Floor($totalSec / 86400)
                            $hours = [math]::Floor(($totalSec % 86400) / 3600)
                            $mins = [math]::Floor(($totalSec % 3600) / 60)
                            $uptimeStr = "$($days)d $($hours)h $($mins)m"
                        }
                        else {
                            $uptimeStr = "Unknown"
                        }
                        
                        # Interfaces Table
                        # ポートの一覧: まず番号の一覧を読み、番号ごとに名前・状態・速度などを 1 つずつ問い合わせる
                        $ifIndexes = Invoke-SnmpWalk -IP $ipRef -Community $community -OID "1.3.6.1.2.1.2.2.1.1" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue
                        $ifTable = [System.Collections.Generic.List[hashtable]]::new()
                        foreach ($row in $ifIndexes) {
                            $idx = $row.Data
                            if ($idx) {
                                $ifDesc = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.2.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $ifName = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.31.1.1.1.1.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $admin = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.7.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $oper = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.8.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $speed = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.5.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $highSpeed = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.31.1.1.1.15.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $inOctets = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.10.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $outOctets = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.16.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $inErrors = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.14.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $outErrors = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.2.2.1.20.$idx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                
                                # 速度は高速用の項目 (Mbps 単位) を優先し、無ければ bps 単位の項目を Mbps に直す
                                $speedStr = ""
                                if ($highSpeed -and $highSpeed -ne "Null" -and [int64]$highSpeed -gt 0) {
                                    $speedStr = "$highSpeed Mbps"
                                }
                                elseif ($speed -and $speed -ne "Null" -and [int64]$speed -gt 0) {
                                    $mb = [math]::Round([int64]$speed / 1000000)
                                    $speedStr = "$mb Mbps"
                                }
                                
                                $currentBw = "-"
                                if ($syncHash.Traffic.ContainsKey($ipRef) -and $null -ne $syncHash.Traffic[$ipRef]) {
                                    $currentBw = "Tx: $($syncHash.Traffic[$ipRef].tx) / Rx: $($syncHash.Traffic[$ipRef].rx) Mbps"
                                }
                                
                                $ifTable.Add(@{
                                    index       = $idx
                                    name        = if ($ifName -and $ifName -ne "Null") { $ifName } else { $ifDesc }
                                    adminStatus = if ($admin -eq "1") { "up" } else { "down" }
                                    operStatus  = if ($oper -eq "1") { "up" } else { "down" }
                                    speed       = $speedStr
                                    inOctets    = $inOctets
                                    outOctets   = $outOctets
                                    inErrors    = $inErrors
                                    outErrors   = $outErrors
                                    bandwidth   = $currentBw
                                })
                            }
                        }
                        
                        # Routing Table
                        # 経路表 (宛先ごとに、次にどこへ渡すかの一覧)。type と proto は番号で届くので、読める名前に直す
                        $routeRows = Invoke-SnmpWalk -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.21.1.1" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue
                        $routingTable = [System.Collections.Generic.List[hashtable]]::new()
                        foreach ($rRow in $routeRows) {
                            $dest = $rRow.Data
                            if ($dest -and $dest -ne "Null") {
                                $nextHop = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.21.1.7.$dest" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $mask = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.21.1.11.$dest" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $ifIndex = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.21.1.2.$dest" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $type = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.21.1.8.$dest" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $proto = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.21.1.9.$dest" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                
                                $typeStr = switch ($type) {
                                    "1" { "other" }
                                    "2" { "invalid" }
                                    "3" { "direct" }
                                    "4" { "indirect" }
                                    default { "unknown" }
                                }
                                
                                $protoStr = switch ($proto) {
                                    "1" { "other" }
                                    "2" { "local" }
                                    "3" { "netmgmt" }
                                    "4" { "icmp" }
                                    "5" { "egp" }
                                    "6" { "ggp" }
                                    "7" { "hello" }
                                    "8" { "rip" }
                                    "9" { "is-is" }
                                    "10" { "es-is" }
                                    "11" { "ciscoIgrp" }
                                    "12" { "bbnSpfIgp" }
                                    "13" { "ospf" }
                                    "14" { "bgp" }
                                    default { "static" }
                                }
                                
                                $routingTable.Add(@{
                                    destination = $dest
                                    nextHop     = $nextHop
                                    mask        = $mask
                                    interface   = $ifIndex
                                    type        = $typeStr
                                    proto       = $protoStr
                                })
                            }
                        }
                        
                        # ARP Table
                        # ARP 表 (IP アドレスと MAC アドレスの対応表)。OID の末尾が「ポート番号.IP アドレス」になっているので、そこからポートを取り出す
                        $arpRows = Invoke-SnmpWalk -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.22.1.3" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue
                        $arpTable = [System.Collections.Generic.List[hashtable]]::new()
                        foreach ($aRow in $arpRows) {
                            $netAddr = $aRow.Data
                            if ($netAddr -and $netAddr -ne "Null") {
                                $instance = $aRow.Oid -replace '^.*\.1\.3\.6\.1\.2\.1\.4\.22\.1\.3\.', ''
                                if ($instance) {
                                    $physAddr = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.4.22.1.2.$instance" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                    $ifIdx = $instance -replace '\..*$', ''
                                    $arpTable.Add(@{
                                        interface  = $ifIdx
                                        ipAddress  = $netAddr
                                        macAddress = $physAddr
                                    })
                                }
                            }
                        }
                        
                        # TCP Connections
                        # TCP の接続一覧。OID の末尾が「自分の IP (4 つ).自分のポート.相手の IP (4 つ).相手のポート」の 10 個の数になっている
                        $tcpRows = Invoke-SnmpWalk -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.6.13.1.1" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue
                        $tcpConnections = [System.Collections.Generic.List[hashtable]]::new()
                        foreach ($tRow in $tcpRows) {
                            $instance = $tRow.Oid -replace '^.*\.1\.3\.6\.1\.2\.1\.6\.13\.1\.1\.', ''
                            if ($instance) {
                                $parts = $instance -split '\.'
                                if ($parts.Count -eq 10) {
                                    $localIp = ($parts[0..3]) -join '.'
                                    $localPort = $parts[4]
                                    $remIp = ($parts[5..8]) -join '.'
                                    $remPort = $parts[9]
                                    
                                    $stateVal = $tRow.Data
                                    $stateStr = switch ($stateVal) {
                                        "1" { "CLOSED" }
                                        "2" { "LISTEN" }
                                        "3" { "SYN_SENT" }
                                        "4" { "SYN_RECEIVED" }
                                        "5" { "ESTABLISHED" }
                                        "6" { "FIN_WAIT_1" }
                                        "7" { "FIN_WAIT_2" }
                                        "8" { "CLOSE_WAIT" }
                                        "9" { "LAST_ACK" }
                                        "10" { "CLOSING" }
                                        "11" { "TIME_WAIT" }
                                        default { "UNKNOWN" }
                                    }
                                    
                                    $tcpConnections.Add(@{
                                        localAddress  = "$($localIp):$($localPort)"
                                        remoteAddress = "$($remIp):$($remPort)"
                                        state         = $stateStr
                                    })
                                }
                            }
                        }
                        
                        # CPU Load
                        # CPU の使用率。コアごとの値を平均して 1 つにする
                        $cpuLoad = $null
                        $cpuLoads = Invoke-SnmpWalk -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.25.3.3.1.2" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue
                        if ($cpuLoads) {
                            $totalCpu = 0
                            $cnt = 0
                            foreach ($c in $cpuLoads) {
                                if ([int]::TryParse($c.Data, [ref]$null)) {
                                    $totalCpu += [int]$c.Data
                                    $cnt++
                                }
                            }
                            if ($cnt -gt 0) {
                                $cpuLoad = [math]::Round($totalCpu / $cnt)
                            }
                        }
                        
                        # Memory/Storage
                        # メモリとディスク。値は「単位の大きさ × 個数」で届くのでバイトに直す。
                        # 同じ種類が複数あると、最後に読んだものが残る
                        $ramUsed = $null; $ramTotal = $null
                        $diskUsed = $null; $diskTotal = $null
                        $storageIndexes = Invoke-SnmpWalk -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.25.2.3.1.1" -Version V2 -TimeOut 1000 -ErrorAction SilentlyContinue
                        foreach ($sRow in $storageIndexes) {
                            $sIdx = $sRow.Data
                            if ($sIdx) {
                                $sType = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.25.2.3.1.2.$sIdx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $sUnits = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.25.2.3.1.4.$sIdx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $sSize = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.25.2.3.1.5.$sIdx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                $sUsed = (Invoke-SnmpGet -IP $ipRef -Community $community -OID ".1.3.6.1.2.1.25.2.3.1.6.$sIdx" -Version V2 -TimeOut 500 -ErrorAction SilentlyContinue).Data
                                
                                if ($sUnits -and $sSize -and [int64]::TryParse($sUnits, [ref]$null) -and [int64]::TryParse($sSize, [ref]$null)) {
                                    $units = [int64]$sUnits
                                    $sizeBytes = [int64]$sSize * $units
                                    $usedBytes = [int64]$sUsed * $units
                                    
                                    if ($sType -like "*hrStorageRam*" -or $sType -eq ".1.3.6.1.2.1.25.2.1.2") {
                                        $ramTotal = $sizeBytes
                                        $ramUsed = $usedBytes
                                    }
                                    elseif ($sType -like "*hrStorageFixedDisk*" -or $sType -eq ".1.3.6.1.2.1.25.2.1.4") {
                                        $diskTotal = $sizeBytes
                                        $diskUsed = $usedBytes
                                    }
                                }
                            }
                        }
                        
                        # Vendor Details
                        # 「個別仕様」タブの項目。今は機器から読み取っていないので、値はすべて N/A (未計測) を返す。
                        # 種類は画像の設定と機器名から推測するので、実際の機種と違うことがある。
                        # なぜ固定の数字を返さないか: 42.0 °C のような見本の値は、実機の測定値と見分けがつかず、誤った判断につながるため。
                        # 変更するときの注意: 実際の値を読めるようにするときは、機種ごとに読み取る場所 (OID) が違うので、読めなかったときも N/A を返すこと
                        $vendor = @{}
                        if ($devRef.image -eq "camera" -or $devRef.name -like "*カメラ*") {
                            $vendor.type = "Camera"
                            $vendor.resolution = "N/A"
                            $vendor.fps = "N/A"
                            $vendor.temperature = "N/A"
                            $vendor.fanSpeed = "N/A"
                        }
                        elseif ($devRef.image -eq "power" -or $devRef.name -like "*UPS*" -or $devRef.name -like "*電源*") {
                            $vendor.type = "UPS"
                            $vendor.batteryStatus = "N/A"
                            $vendor.voltage = "N/A"
                            $vendor.load = "N/A"
                        }
                        elseif ($devRef.image -eq "switch" -or $devRef.image -eq "bridge" -or $devRef.name -like "*Switch*" -or $devRef.name -like "*SW*" -or $devRef.name -like "*BR*") {
                            $vendor.type = "Switch"
                            $vendor.fanStatus = "N/A"
                            $vendor.powerRedundancy = "N/A"
                            $vendor.chassisTemp = "N/A"
                        }
                        
                        # Enhance interface data with errors/discards
                        # エラー数と破棄数は、監視の処理が集めた値で上書きする。集めた値が無いポートは 0 にする
                        # (上のポート一覧で読んだ inErrors / outErrors は、ここで置き換わる)
                        $ifErrors = if ($syncHash.InterfaceErrors.ContainsKey($ipRef)) { $syncHash.InterfaceErrors[$ipRef] } else { @{} }
                        foreach ($iface in $ifTable) {
                            $idx = [string]$iface.index
                            if ($ifErrors.ContainsKey($idx)) {
                                $err = $ifErrors[$idx]
                                $iface.inErrors = $err.inErr
                                $iface.outErrors = $err.outErr
                                $iface.inDiscards = $err.inDisc
                                $iface.outDiscards = $err.outDisc
                                $iface.deltaInErrors = $err.dInErr
                                $iface.deltaOutErrors = $err.dOutErr
                                $iface.deltaInDiscards = $err.dInDisc
                                $iface.deltaOutDiscards = $err.dOutDisc
                            }
                            else {
                                $iface.inErrors = 0; $iface.outErrors = 0
                                $iface.inDiscards = 0; $iface.outDiscards = 0
                                $iface.deltaInErrors = 0; $iface.deltaOutErrors = 0
                                $iface.deltaInDiscards = 0; $iface.deltaOutDiscards = 0
                            }
                        }

                        $snmpData = @{
                            sysName    = $sysName
                            sysDescr   = $sysDescr
                            sysUpTime  = $uptimeStr
                            interfaces = $ifTable.ToArray()
                            routes     = $routingTable.ToArray()
                            arp        = $arpTable.ToArray()
                            tcp        = $tcpConnections.ToArray()
                            cpu        = $cpuLoad
                            ramUsed    = $ramUsed
                            ramTotal   = $ramTotal
                            diskUsed   = $diskUsed
                            diskTotal  = $diskTotal
                            vendor     = $vendor
                        }
                    }
                }
                catch {
                    $success = $false
                    $failReason = "SNMP取得中にエラーが発生しました: $($_.Exception.Message)"
                }
                if (-not $success -and -not $failReason) {
                    $verLabel = if ($snmpVer -eq "v3") { "SNMPv3 (ユーザー名・認証/暗号化設定)" } else { "コミュニティ名 ($community)" }
                    $failReason = "SNMP応答がありません。機器でSNMPが有効か、$verLabel が機器の設定と一致しているか、UDP 161番ポートが遮断されていないかを確認してください。"
                    if ($pingStatus -in @("Failed", "Error", "Offline")) {
                        $failReason += " (現在Ping応答もありません)"
                    }
                }
            }

            if (-not $success) {
                # SNMP failed or timed out: Return minimal info (no mock data)
                $snmpData = @{
                    snmpError  = $failReason
                    sysName    = $devRef.name
                    sysDescr   = "N/A (SNMP Response Timeout)"
                    sysUpTime  = "N/A"
                    interfaces = @()
                    routes     = @()
                    arp        = @()
                    tcp        = @()
                    cpu        = $null
                    ramUsed    = $null
                    ramTotal   = $null
                    diskUsed   = $null
                    diskTotal  = $null
                    vendor     = @{}
                }
            }
            
            Write-JsonResponse $respRef $snmpData
        }
        catch {
            Write-JsonResponse $respRef @{ error = "SNMP details error: $($_.Exception.Message)" } 500
        }
    }
    # 応答は別スレッドが返すので、ここでは閉じずに次の要求の受付へ進む
    continue
}
