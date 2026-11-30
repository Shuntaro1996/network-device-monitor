# ==============================================================================
# PingEngine.psm1 - ICMP Ping & TCPポート死活監視・多段アラート判定モジュール
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器が応答しているかを調べる部品と、その結果を「正常・注意・障害」に分ける部品です。
#
# 【このファイルにないもの】
# 実際に Ping を送るループと、連続失敗回数・パケットロス率・ジッターの計算は Server.ps1 にあります。
# このファイルの判定は、計算済みの値を受け取るだけです。
#
# 【変更するときの注意】
# - 判定を変えると、画面の色と通知の両方が変わります。テストは tests/Monitor.Tests.ps1 の 2 と 7 です。
# ==============================================================================

$script:ArpLineRegex = [System.Text.RegularExpressions.Regex]::new(
    '^\s*(\d{1,3}(?:\.\d{1,3}){3})\s+([0-9a-fA-F]{2}(?:-[0-9a-fA-F]{2}){5})\s',
    [System.Text.RegularExpressions.RegexOptions]::Multiline
)

function Test-TcpPortEndpoint {
    <#
    .SYNOPSIS
        指定されたIPアドレス・ポート番号に対してTCP 3-way handshake接続を試行し、
        死活と応答時間（ms）を測定します（Web: 80/443, SSH: 22, DNS: 53など）。
    .DESCRIPTION
        Ping に応答しない設定の機器でも、サービスのポートに接続できれば動いていると判断できます。
    .OUTPUTS
        Success (接続できたか) / Status / ResponseTimeMs / Latency / Error を持つハッシュテーブル。
        失敗しても例外にはせず、理由を Error に入れて返します。
    .NOTES
        応答時間は最小 1 ms にしています。同じPC内などで 0 ms になると、値がないものと区別しにくいためです。
    #>
    param(
        [string]$IP,
        [int]$Port = 80,
        [int]$TimeoutMs = 1000
    )
    $res = @{
        Success        = $false
        Status         = "Failed"
        ResponseTimeMs = 0
        Latency        = $null
        Error          = ""
    }
    if ([string]::IsNullOrWhiteSpace($IP) -or $Port -le 0 -or $Port -gt 65535) {
        $res.Error = "Invalid IP or Port"
        return $res
    }

    # TcpClient の Connect は相手が応答しないと長く待つので、BeginConnect と WaitOne で待ち時間を TimeoutMs に抑える
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $client = [System.Net.Sockets.TcpClient]::new()
    $asyncResult = $null
    try {
        $asyncResult = $client.BeginConnect($IP, $Port, $null, $null)
        $waitSuccess = $asyncResult.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        $sw.Stop()
        if ($waitSuccess -and $client.Connected) {
            $client.EndConnect($asyncResult)
            $res.Success = $true
            $res.Status  = "Success"
            $res.ResponseTimeMs = [int][math]::Max(1, $sw.ElapsedMilliseconds)
            $res.Latency = $res.ResponseTimeMs
        } else {
            $res.Error = "Connection timeout (${TimeoutMs}ms)"
        }
    } catch {
        $sw.Stop()
        $res.Error = $_.Exception.Message
    } finally {
        if ($null -ne $asyncResult -and $null -ne $asyncResult.AsyncWaitHandle) {
            try { $asyncResult.AsyncWaitHandle.Dispose() } catch {}
        }
        if ($null -ne $client) {
            try { $client.Close() } catch {}
            try { $client.Dispose() } catch {}
        }
    }
    return $res
}

function Evaluate-DeviceStatus {
    <#
    .SYNOPSIS
        監視結果から 2段階ステータス（Success / Warning / Failed）を判定します。
        遅延超過に加え、パケット損失率異常・ジッター急増（品質劣化）も検知します。
    .DESCRIPTION
        判定の順番: 応答がなければ、連続失敗回数で Failed か Warning。
        応答があれば、遅延 → パケット損失率 → ジッターの順に確かめ、1 つでも超えていれば Warning。
    .PARAMETER consecutiveFailThresh
        この回数以上連続で失敗すると Failed にします。1 回の失敗で障害扱いにしないのは、単発の取りこぼしで誤報を出さないためです。
    .PARAMETER latencyWarningMs
        遅延の警告しきい値。損失率とジッターも含め、しきい値に 0 を指定するとその確認をしません。
    .PARAMETER currentOutageSec
        現在は判定に使っていません。
    .OUTPUTS
        "Success" / "Warning" / "Failed" のいずれかの文字列。
    .NOTES
        遅延だけ「より大きい」(-gt) で判定し、損失率とジッターは「以上」(-ge) で判定しています。
    #>
    param(
        [bool]$isSuccess,
        [double]$latencyMs,
        [int]$consecutiveFails,
        [int]$latencyWarningMs = 80,
        [int]$consecutiveFailThresh = 2,
        [double]$currentOutageSec = 0,
        [double]$packetLossRate = 0.0,
        [double]$lossWarningThreshPercent = 5.0,
        [double]$jitterMs = 0.0,
        [double]$jitterWarningThreshMs = 20.0
    )
    if (-not $isSuccess) {
        if ($consecutiveFails -ge $consecutiveFailThresh) {
            return "Failed"   # 重大障害 (Critical)
        }
        return "Warning"      # 単発パケロス / 初期瞬断 (Warning)
    }

    # 応答成功時: 遅延・損失率・ジッターのいずれかが警告閾値を超過していれば Warning
    if (($latencyWarningMs -gt 0 -and $latencyMs -gt $latencyWarningMs) -or
        ($lossWarningThreshPercent -gt 0 -and $packetLossRate -ge $lossWarningThreshPercent) -or
        ($jitterWarningThreshMs -gt 0 -and $jitterMs -ge $jitterWarningThreshMs)) {
        return "Warning"
    }

    return "Success"
}

function ConvertFrom-ArpTable {
    <#
    .SYNOPSIS
        arp.exe -a の出力から、IP アドレスと機器番号 (MAC アドレス) の対応を取り出します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        MAC アドレスは機器ごとの番号です。Ping を送った直後なら、同じネットワークの機器の番号を Windows が覚えています。
        ルーターの先の機器は番号が分からないので、一覧に出ません。
    .OUTPUTS
        IP アドレスをキー、"aa-bb-cc-dd-ee-ff" を値とするハッシュテーブル。
    .NOTES
        列の見出しは Windows の言語で変わるので、見出しではなく値の形で読み取ります。
    #>
    param([string]$ArpOutput)

    $table = @{}
    if ([string]::IsNullOrWhiteSpace($ArpOutput)) { return $table }

    $matches = $script:ArpLineRegex.Matches($ArpOutput)
    foreach ($m in $matches) {
        $table[$m.Groups[1].Value] = $m.Groups[2].Value.ToLowerInvariant()
    }
    return $table
}

function Get-ScanDeviceHint {
    <#
    .SYNOPSIS
        スキャンで見つけた機器が「どんな機器か」の説明を作ります。
    .DESCRIPTION
        機器自身が SNMP で教えてくれた説明があれば、それを使います。
        なければ Ping の応答の TTL (通過できる機器の数の残り) から推測します。OS ごとに初期値が違うためです。
    .OUTPUTS
        説明の文字列。TTL からの推測は確実ではないので「可能性」と書きます。
    .NOTES
        TTL は設定で変えられ、途中の機器を通るたびに減ります。推測の根拠としては弱いので、断定する表現にしないでください。
    #>
    param([string]$SnmpDescription, $Ttl)

    if (-not [string]::IsNullOrWhiteSpace($SnmpDescription)) {
        $oneLine = ($SnmpDescription -replace '\s+', ' ').Trim()
        if ($oneLine.Length -gt 160) { return $oneLine.Substring(0, 160) + "..." }
        return $oneLine
    }
    $ttlValue = 0
    if (-not [int]::TryParse([string]$Ttl, [ref]$ttlValue) -or $ttlValue -le 0) { return "不明" }
    if ($ttlValue -le 64) { return "Linux 系の機器やネットワーク機器の可能性" }
    if ($ttlValue -le 128) { return "Windows の可能性" }
    return "ネットワーク機器の可能性"
}

# ─────────────────────────────────────────
# IP アドレスのない機器 (スイッチングハブ・PoE ハブ) と親子のつながり
# ─────────────────────────────────────────
# 【初心者向けの簡単な解説】
# 構成図には、IP アドレスを持たないハブも「通り道の機器」として登録できます (Server.ps1 の $syncHash.Hubs)。
# ハブは Ping で見張れないので、機器の親 (connectedTo) がハブのときは、ハブの上にいる IP のある機器を
# 「本当の親」として扱います。例: スイッチ → ハブ → カメラ なら、カメラの本当の親はスイッチです。
# この 2 つの関数は、Ping のループ (別スレッド) と API の両方から使うので、どこからでも読み込めるこのモジュールに置いています。

function Test-HubId {
    <#
    .SYNOPSIS
        文字列が「IP のない機器 (ハブ)」の見分ける名前 (id) の形かどうかを返します。
    .DESCRIPTION
        id は "hub_" と 16 けたの英数字 (0-9 と a-f) です。例: hub_3f2a9c1b7d4e5f60
        IP アドレスと見分けがつくように、また構成図の線の名前 (edge-子-親) を「-」で分けて読む画面の処理を
        壊さないように、「-」や「.」は使いません。
    .OUTPUTS
        形が正しければ $true、違えば $false。
    .NOTES
        画面 (app.js の isHubId) にも同じ形の確かめがあります。形を変えるときは両方を直してください
        (tests\Hubs.Tests.ps1 が両方を比べます)。
    #>
    param([string]$Id)
    if ([string]::IsNullOrEmpty($Id)) { return $false }
    return ($Id -cmatch '^hub_[0-9a-f]{16}$')
}

function Resolve-ParentDeviceIps {
    <#
    .SYNOPSIS
        機器の親の一覧 (connectedTo を「,」で分けたもの) のうち、ハブを「ハブの上の IP のある機器」に置き換えて返します。
    .DESCRIPTION
        目的: 親の機器が止まったときに子の通知を止める判定 (親の障害による抑止) で、
              親がハブのときも、ハブの上のスイッチなどの状態で判定できるようにするためです。
        入力: ParentIds = 親の一覧 (IP アドレスまたはハブの id)。空の値と前後の空白は無視します。
              Hubs      = ハブの一覧 ($syncHash.Hubs。各項目は id と connectedTo を持つ)
        結果: IP のある親の一覧 (重複なし、見つけた順)。
              - ハブの親がまたハブなら、さらに上へたどります。
              - 上に IP のある機器がいないハブ (いちばん上のハブなど) からは、何も出てきません。
              - ハブの一覧に無い値 (IP アドレスや、消したハブの id) は、そのまま返します。
                IP アドレスはそのまま親として使い、消したハブの id は状態が見つからないので「止まっていない親」として扱われます。
    .NOTES
        なぜこの方法か: 親子のつながりが輪になっていても止まらないよう、一度たどったハブは覚えておき、二度たどりません。
        変更するときの注意: 画面 (app.js の resolveParentDeviceIps) にも同じ処理があります。決まりを変えるときは両方を直してください。
    #>
    param([string[]]$ParentIds, $Hubs)

    $hubMap = @{}
    foreach ($h in @($Hubs)) {
        if ($null -ne $h -and $h.id) { $hubMap[[string]$h.id] = $h }
    }
    $result = [System.Collections.Generic.List[string]]::new()
    $visitedHubs = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $queue = [System.Collections.Generic.Queue[string]]::new()
    foreach ($p in @($ParentIds)) {
        $t = ([string]$p).Trim()
        if ($t) { $queue.Enqueue($t) }
    }
    while ($queue.Count -gt 0) {
        $id = $queue.Dequeue()
        if ($hubMap.ContainsKey($id)) {
            if (-not $visitedHubs.Add($id)) { continue }   # 一度たどったハブ (輪になっているとき)
            foreach ($p in ([string]$hubMap[$id].connectedTo).Split(',')) {
                $t = $p.Trim()
                if ($t) { $queue.Enqueue($t) }
            }
        }
        elseif (-not $result.Contains($id)) {
            $result.Add($id)
        }
    }
    return , $result.ToArray()
}

Export-ModuleMember -Function Test-TcpPortEndpoint, Evaluate-DeviceStatus, ConvertFrom-ArpTable, Get-ScanDeviceHint, Test-HubId, Resolve-ParentDeviceIps
