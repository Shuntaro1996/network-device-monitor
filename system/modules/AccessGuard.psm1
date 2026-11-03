# ==============================================================================
# AccessGuard.psm1 - 蜿励￠莉倥￠縺ｦ繧医＞逶ｸ謇九°縺ｩ縺・°縺ｮ蛻､螳・# ==============================================================================
# 縲仙・蠢・・髄縺代・邁｡蜊倥↑隗｣隱ｬ縲・# 逶｣隕悶し繝ｼ繝舌・縺ｫ螻翫＞縺滄壻ｿ｡繧偵∝・逅・☆繧句燕縺ｫ縲悟女縺台ｻ倥￠縺ｦ繧医＞逶ｸ謇九°縲阪〒謖ｯ繧雁・縺代ｋ縺溘ａ縺ｮ蛻､螳壹ｒ髮・ａ縺ｦ縺・∪縺吶・#   1. 謗･邯壼・縺後％縺ｮPC閾ｪ霄ｫ縺・(Test-ClientAddressAllowed)
#   2. 蛻･縺ｮWeb繧ｵ繧､繝医°繧芽｣上〒蜻ｼ縺ｰ繧後※縺・↑縺・° (Test-ApiRequestAllowed)
#   3. 蜷郁ｨ闡峨′豁｣縺励＞縺・(Get-AppAuthToken / Test-AuthTokenValid)
#   4. Syslog / SNMP Trap 縺ｮ騾∽ｿ｡蜈・′逋ｻ骭ｲ貂医∩縺ｮ讖溷勣縺・(Test-LogSourceAllowed)
#
# 縲舌％縺ｮ繝｢繧ｸ繝･繝ｼ繝ｫ縺ｮ遽・峇縲・# 縺ｩ繧後ｂ縲悟､繧貞女縺大叙縺｣縺ｦ縲・壹＠縺ｦ繧医＞縺九ｒ霑斐☆縲阪□縺代〒縺吶ょｿ懃ｭ斐ｒ霑斐＠縺溘ｊ縲∬ｨ倬鹸繧呈嶌縺・◆繧翫・縺励∪縺帙ｓ縲・# 螳滄圀縺ｫ諡貞凄縺吶ｋ蜃ｦ逅・・ Server.ps1 縺ｮ蜿嶺ｻ倥・繝ｫ繝ｼ繝励↓縺ゅｊ縺ｾ縺吶・#
# 縲仙､画峩縺吶ｋ縺ｨ縺阪・豕ｨ諢上・# - 蛻､螳壹ｒ繧・ｋ繧√ｋ縺ｨ縲√⊇縺九・PC繧・挨縺ｮ繧ｵ繧､繝医°繧画桃菴懊〒縺阪ｋ繧医≧縺ｫ縺ｪ繧翫∪縺吶・claude/CLAUDE.md 縺ｮ
#   縲後そ繧ｭ繝･繝ｪ繝・ぅ荳翫・蜑肴署縲阪ｒ遒ｺ隱阪＠縺ｦ縺九ｉ螟画峩縺励※縺上□縺輔＞縲・# - 繝・せ繝医・ tests/Auth.Tests.ps1縲》ests/LogSource.Tests.ps1縲》ests/Monitor.Tests.ps1 縺ｧ縺吶・# ==============================================================================

function Test-ApiRequestAllowed {
    <#
    .SYNOPSIS
        /api/* へのリクエストが「この監視画面自身」から来たものかを判定します（CSRF 対策）。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        監視サーバーは自分のPC（localhost）からしか接続を受け付けませんが、同じPCのブラウザで
        開いた「別のWebサイト」が裏でこっそりAPIを呼ぶことはできてしまいます。
        ブラウザはリクエストに「どのサイトから来たか」（Origin / Sec-Fetch-Site ヘッダー）を
        自動で付けるので、それが監視画面以外なら拒否します。
        PowerShell やテストツールなどブラウザ以外からの呼び出しはこれらのヘッダーを付けないため、
        従来どおり利用できます。
    #>
    param(
        [string]$Origin,
        [string]$SecFetchSite,
        [int]$Port
    )

    # same-site は「同じPCの別ポートのサイト」も含むため、same-origin / none 以外は拒否
    if (-not [string]::IsNullOrWhiteSpace($SecFetchSite)) {
        $site = $SecFetchSite.Trim().ToLower()
        if ($site -ne "same-origin" -and $site -ne "none") { return $false }
    }

    if (-not [string]::IsNullOrWhiteSpace($Origin)) {
        $allowed = @("http://localhost:$Port", "http://127.0.0.1:$Port", "http://[::1]:$Port")
        $normalized = $Origin.Trim().TrimEnd('/')
        foreach ($a in $allowed) {
            if ([string]::Equals($normalized, $a, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
        return $false
    }

    return $true
}

function Test-ClientAddressAllowed {
    <#
    .SYNOPSIS
        接続してきた相手が「このPC自身」かどうかを、接続元の IP アドレスで判定します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        待ち受け先を http://localhost にしていても、Windows は「宛先名が localhost」と書かれた通信を
        ネットワーク側からも受け取ってしまいます。宛先名は送る側が自由に書けるので、当てになりません。
        そこで偽れない接続元のアドレスを見て、このPC自身 (127.0.0.1 や ::1) からの接続だけを許可します。
    #>
    param([System.Net.IPAddress]$Address)

    if ($null -eq $Address) { return $false }
    # ::ffff:127.0.0.1 は IPv6 の形で書いた 127.0.0.1 なので、IPv4 に直してから判定する
    if ($Address.IsIPv4MappedToIPv6) { $Address = $Address.MapToIPv4() }
    return [System.Net.IPAddress]::IsLoopback($Address)
}

function Get-AppAuthToken {
    <#
    .SYNOPSIS
        画面と API の利用に必要な合言葉を返します。まだなければ作って保存します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        同じPCの別のユーザーや別のブラウザから操作されないよう、起動したユーザーだけが読める場所に
        長いランダムな合言葉を置きます。Start-Monitor.bat がこれをブラウザに渡し、ブラウザが記憶します。
        保存先は Windows のユーザーごとのフォルダ (AppData\Local) で、他のユーザーは標準では読めません。
        プロジェクトの中に置かないのは、Git やフォルダの同期で外に出ないようにするためです。
    .PARAMETER Path
        保存先。テスト以外では省略します。
    .OUTPUTS
        64 文字の合言葉 (0-9 と a-f)。保存できないときは例外になります。
    .NOTES
        同じ Windows ユーザーで動くプログラムと管理者は、このファイルを読めます。それらからの操作は防げません。
        ファイルを消すと次の起動で作り直され、それまでブラウザが記憶していた合言葉は使えなくなります。
    #>
    param([string]$Path = (Join-Path $env:LOCALAPPDATA "NetworkDeviceMonitor\auth_token.txt"))

    $readToken = {
        if (-not (Test-Path -LiteralPath $Path)) { return "" }
        $text = ([System.IO.File]::ReadAllText($Path)).Trim()
        if ($text -cmatch '^[0-9a-f]{64}$') { return $text }
        return ""
    }
    $existing = & $readToken
    if ($existing) { return $existing }

    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { $null = New-Item -ItemType Directory -Path $dir -Force }
    $bytes = New-Object byte[] 32
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $token = (($bytes | ForEach-Object { $_.ToString("x2") }) -join "")
    [System.IO.File]::WriteAllText($Path, $token, (New-Object System.Text.UTF8Encoding($false)))
    # Watchdog とサーバーがほぼ同時に作ったときに食い違わないよう、保存された内容を読み直して返す
    return (& $readToken)
}

function Test-AuthTokenValid {
    <#
    .SYNOPSIS
        渡された合言葉が正しいかを判定します。
    .OUTPUTS
        一致すれば $true。どちらかが空なら $false (合言葉を用意できなかったときに、誰でも通してしまわないようにするため)。
    .NOTES
        途中で比較を打ち切らず最後まで比べます。一致した文字数を応答時間から推測されにくくするためです。
    #>
    param([string]$Provided, [string]$Expected)

    if ([string]::IsNullOrEmpty($Provided) -or [string]::IsNullOrEmpty($Expected) -or $Provided.Length -ne $Expected.Length) { return $false }
    $difference = 0
    for ($index = 0; $index -lt $Expected.Length; $index++) {
        $difference = $difference -bor ([int]$Provided[$index] -bxor [int]$Expected[$index])
    }
    return ($difference -eq 0)
}

function Test-LogSourceAllowed {
    <#
    .SYNOPSIS
        Syslog / SNMP Trap の送信元が、登録済みの機器かどうかを判定します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        Syslog と Trap は同じネットワークの誰からでも届きます。そのままでは、無関係な機器のログや
        偽の警報が一覧に混ざるので、機器一覧に登録されたアドレスから届いたものだけを受け付けます。
    .PARAMETER SourceIp
        受信したデータの送信元アドレス。
    .PARAMETER Devices
        登録済みの機器のアドレスの一覧 ($syncHash.Devices)。
    .OUTPUTS
        登録済みなら $true、それ以外は $false。
    .NOTES
        UDP の送信元は偽装できるので、悪意のある相手を完全に防ぐものではありません。
        機器の管理用とは別のアドレスから送る機器は、そのアドレスも登録しないと受け付けません。
    #>
    param([string]$SourceIp, [string[]]$Devices)

    if ([string]::IsNullOrWhiteSpace($SourceIp) -or $null -eq $Devices) { return $false }
    # ::ffff:192.168.1.1 は IPv6 の形で書いた 192.168.1.1 なので、IPv4 の形にそろえて比べる
    $normalized = $SourceIp -replace '^::ffff:', ''
    return ($Devices -contains $normalized)
}

Export-ModuleMember -Function Test-ApiRequestAllowed, Test-ClientAddressAllowed, Get-AppAuthToken, Test-AuthTokenValid, Test-LogSourceAllowed
