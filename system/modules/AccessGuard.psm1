# ==============================================================================
# AccessGuard.psm1 - 受け付けてよい相手かどうかの判定
# ==============================================================================
# 【初心者向けの簡単な解説】
# 監視サーバーに届いた通信を、処理する前に「受け付けてよい相手か」で振り分けるための判定を集めています。
#   1. 接続元がこのPC自身か (Test-ClientAddressAllowed)
#   2. 別のWebサイトから裏で呼ばれていないか (Test-ApiRequestAllowed)
#   3. 合言葉が正しいか (Get-AppAuthToken / Test-AuthTokenValid)
#   4. Syslog / SNMP Trap の送信元が登録済みの機器か (Test-LogSourceAllowed)
#
# 【このモジュールの範囲】
# どれも「値を受け取って、通してよいかを返す」だけです。応答を返したり、記録を書いたりはしません。
# 実際に拒否する処理は Server.ps1 の受付のループにあります。
#
# 【変更するときの注意】
# - 判定をゆるめると、ほかのPCや別のサイトから操作できるようになります。claude/CLAUDE.md の
#   「セキュリティ上の前提」を確認してから変更してください。
# - テストは tests/Auth.Tests.ps1、tests/LogSource.Tests.ps1、tests/Monitor.Tests.ps1 です。
# ==============================================================================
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
        $normalized = $Origin.Trim().TrimEnd('/')
        if ([string]::Equals($normalized, "http://localhost:$Port", [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($normalized, "http://127.0.0.1:$Port", [System.StringComparison]::OrdinalIgnoreCase) -or
            [string]::Equals($normalized, "http://[::1]:$Port", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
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
    $bytes = [byte[]]::new(32)
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    $token = [System.BitConverter]::ToString($bytes).Replace("-", "").ToLowerInvariant()
    [System.IO.File]::WriteAllText($Path, $token, [System.Text.UTF8Encoding]::new($false))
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
