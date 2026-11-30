# ==============================================================================
# NtpServer.psm1 - この PC を NTP サーバー (時刻を配るサーバー) として使うための、状態の読み取りと設定の部品
# ==============================================================================
# 【初心者向けの簡単な解説】
# NTP は、ネットワークの機器どうしで時計を合わせるためのしくみです。
# この PC を NTP サーバーにすると、スイッチやルーターなどの機器が「今何時？」とこの PC に聞いて、時計を合わせます。
# 機器どうしの時計がそろうと、Syslog や障害の記録の時刻を照らし合わせやすくなります。
#
# 時刻を配る仕事は、このアプリではなく Windows に最初からある「Windows Time サービス (W32Time)」が行います
# (利用者と決めた方式。アプリを閉じていても時刻を配り続けられ、動きも安定しているため)。
# このモジュールは、そのサービスの設定と状態を読み取り、設定を変える手順をまとめたものです。
#
# 【使う場所】
#   - 状態の読み取り (Get-NtpServerStatus): 画面の「NTP サーバー」の表示 (api\Ntp.ps1 の /api/ntp/status)
#   - 設定の変更 (Enable-NtpServerSetting / Disable-NtpServerSetting): tools\Set-NtpServer.ps1 (管理者として実行する)
#
# 【変更するときの注意】
# - 設定を変える関数は、Windows の設定 (レジストリ・サービス・ファイアウォール) を変えます。
#   サーバー (Server.ps1) からは呼ばないでください。サーバーは管理者の権限で動いていないので失敗し、
#   画面から Windows の設定を変えられるようにすることにもなるためです。
# - レジストリの場所と値の意味は、下の「設定の場所」の説明を参照してください。
# ==============================================================================

# ── 設定の場所 ────────────────────────────────────────────────────────────
# NtpServer の Enabled: 1 にすると、Windows Time サービスが NTP の問い合わせに答えるようになる (0 は答えない。初期値)
$script:NtpServerKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\TimeProviders\NtpServer'
# Config の AnnounceFlags: 「この PC は信頼できる時刻の配り元です」と名乗るかどうか。
#   5 = いつも信頼できる配り元として名乗る。インターネットにつながらない閉じたネットワークでも、
#       この PC の時計を基準に時刻を配れる (10 などのままだと、この PC 自身が時刻を合わせられていないとき、
#       機器から「信頼できない時刻」とみなされて合わせてもらえないことがある)
#   10 = 初期値 (ドメインに参加していない PC の場合)
# Config の LocalClockDispersion: この PC の時計だけを基準にしているとき (合わせ先が Local CMOS Clock)、
#   機器に伝える「時刻の誤差の見込み」(秒)。初期値は 10 秒。
#   Linux を中で使う機器 (多くのスイッチや AP) は、誤差の見込みが大きい (おおむね 1.5〜3 秒を超える) サーバーを
#   信用せず、時刻を合わせない。閉じたネットワークではこの PC の時計が基準そのものなので、0 にして受け入れてもらう。
#   インターネットなどで時刻を合わせているときは、この値は使われない (合わせ先から求めた値を伝える)。
$script:W32TimeConfigKey = 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Config'
# ファイアウォールの許可の名前。NTP は UDP の 123 番を使う。
# 同じ名前で探して消せるよう、名前は固定にする (変えると、古い名前の許可が消せずに残る)
$script:FirewallRuleName = 'NetworkDeviceMonitor-NTP-Server'
$script:FirewallRuleDisplayName = 'NetworkDeviceMonitor NTP サーバー (UDP 123)'

function Get-NtpServerConfig {
    <#
    .SYNOPSIS
        Windows Time サービスの、NTP サーバーにかかわる設定を読み取ります (読むだけで、変えません)。
    .OUTPUTS
        @{ ntpServerEnabled; announceFlags; localClockDispersion; serviceStartType; serviceStatus; firewallRule }
        読めなかった項目は $null。firewallRule は許可があれば $true、無ければ $false、調べられなければ $null。
    .NOTES
        管理者の権限は要りません。ファイアウォールの確認は 1〜2 秒かかることがあるので、
        サーバーからは別スレッド (Start-BackgroundScript) で呼んでください。
    #>
    $result = @{ ntpServerEnabled = $null; announceFlags = $null; localClockDispersion = $null; serviceStartType = $null; serviceStatus = $null; firewallRule = $null }
    try { $result.ntpServerEnabled = [int](Get-ItemProperty -Path $script:NtpServerKey -Name Enabled -ErrorAction Stop).Enabled } catch {}
    try { $result.announceFlags = [int](Get-ItemProperty -Path $script:W32TimeConfigKey -Name AnnounceFlags -ErrorAction Stop).AnnounceFlags } catch {}
    try { $result.localClockDispersion = [int](Get-ItemProperty -Path $script:W32TimeConfigKey -Name LocalClockDispersion -ErrorAction Stop).LocalClockDispersion } catch {}
    try {
        $svc = Get-Service -Name W32Time -ErrorAction Stop
        $result.serviceStatus = [string]$svc.Status
        # StartType は PowerShell 5.1 の Get-Service で読める (Automatic / Manual / Disabled)
        $result.serviceStartType = [string]$svc.StartType
    } catch {}
    try {
        $rule = Get-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction SilentlyContinue
        $result.firewallRule = ($null -ne $rule)
    } catch {}
    return $result
}

function ConvertFrom-W32tmStatusText {
    <#
    .SYNOPSIS
        「w32tm /query /status」の表示から、時刻の合わせ先 (source) と最後に合わせた日時 (lastSync) を取り出します。
    .PARAMETER Lines
        w32tm の表示の行。
    .OUTPUTS
        @{ source; lastSync }。取り出せないときは $null。
    .NOTES
        なぜ行の順番で取り出すか: w32tm の表示は Windows の言語で変わる (日本語なら「ソース:」、英語なら「Source:」)。
        項目名では探せないので、表示の順番 (7 行目が最後に合わせた日時、8 行目が合わせ先) で取り出す。
        この順番は Windows 10 / 11 で同じ。順番が変わった Windows では、画面に「取得できません」と出るだけで、ほかは動く。
        値は、最初の「: 」より後ろ。
    #>
    param([string[]]$Lines)
    $result = @{ source = $null; lastSync = $null }
    $valueLines = @($Lines | Where-Object { $_ -match ':\s' })
    if ($valueLines.Count -ge 8) {
        $pick = { param($line) $i = $line.IndexOf(': '); if ($i -ge 0) { $line.Substring($i + 2).Trim() } else { $null } }
        $result.lastSync = & $pick $valueLines[6]
        $result.source = & $pick $valueLines[7]
    }
    return $result
}

function Get-NtpLocalAddressList {
    <#
    .SYNOPSIS
        機器に「NTP サーバーのアドレス」として設定する、この PC の IPv4 アドレスの一覧を返します。
    .NOTES
        自分自身を指す 127.x.x.x と、ネットワークにつながっていないときに Windows が自動で付ける 169.254.x.x は除きます。
    #>
    try {
        return @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } |
            ForEach-Object { [string]$_.IPAddress } | Sort-Object -Unique)
    }
    catch { return @() }
}

function Get-NtpServerStatus {
    <#
    .SYNOPSIS
        画面に出す NTP サーバーの状態をまとめて返します (読むだけで、変えません)。
    .OUTPUTS
        Get-NtpServerConfig の項目に、次を足したもの。
          active:     NTP サーバーとして時刻を配っているか (サービスが動いていて、NtpServer が有効で、ファイアウォールの許可がある)
          source:     この PC 自身が時刻を合わせている先 (例: time.windows.com、Local CMOS Clock = この PC の時計だけ)
          lastSync:   この PC が最後に時刻を合わせた日時
          addresses:  機器に設定するこの PC の IP アドレスの一覧
    #>
    $status = Get-NtpServerConfig
    $w32 = @{ source = $null; lastSync = $null }
    try {
        $lines = @(& w32tm.exe /query /status 2>$null)
        if ($LASTEXITCODE -eq 0) { $w32 = ConvertFrom-W32tmStatusText -Lines $lines }
    } catch {}
    $status.source = $w32.source
    $status.lastSync = $w32.lastSync
    $status.addresses = @(Get-NtpLocalAddressList)
    $status.active = ($status.serviceStatus -eq 'Running' -and $status.ntpServerEnabled -eq 1 -and $status.firewallRule -eq $true)
    return $status
}

function Enable-NtpServerSetting {
    <#
    .SYNOPSIS
        この PC を NTP サーバーにします。管理者の権限が必要です。
    .PARAMETER BackupPath
        変える前の設定を残すファイル。すでにあるときは上書きしません (2 回実行しても、最初の元の設定を残すため)。
    .NOTES
        変えるもの:
          1. NtpServer の Enabled を 1 に (NTP の問い合わせに答える)
          2. AnnounceFlags を 5 に (閉じたネットワークでも、この PC の時計を基準に配る)
          3. LocalClockDispersion を 0 に (この PC の時計だけで配るとき、誤差の見込みを 0 秒と伝え、
             Linux を中で使う機器にも受け入れてもらう。上の「設定の場所」の説明を参照)
          4. Windows Time サービスを「自動」で起動するようにして、起動し直す (PC を再起動しても動くように)
          5. ファイアウォールで UDP 123 番の受信を、同じネットワーク (LocalSubnet) の相手からだけ許可する
        なぜ LocalSubnet か: 同じネットワークの機器に配れれば目的を果たせる。ほかのネットワークからの問い合わせには答えない。
        なぜすべてのネットワークの種類 (プロファイル) で許可するか: 閉じたネットワークは Windows に「パブリック」と
        判定されることが多く、プライベートだけに許可すると機器から届かないため (相手は LocalSubnet に絞っている)。
        -WhatIf を付けると、何も変えずに、変える内容だけを表示します。
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$BackupPath)

    if (-not (Test-Path -LiteralPath $BackupPath)) {
        $before = Get-NtpServerConfig
        if ($PSCmdlet.ShouldProcess($BackupPath, "変える前の設定を保存")) {
            $dir = Split-Path -Parent $BackupPath
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            $json = @{ ntpServerEnabled = $before.ntpServerEnabled; announceFlags = $before.announceFlags; localClockDispersion = $before.localClockDispersion; serviceStartType = $before.serviceStartType; savedAt = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json
            [System.IO.File]::WriteAllText($BackupPath, $json, (New-Object System.Text.UTF8Encoding($false)))
        }
    }
    else {
        # 控えのファイルが前からあるときは、元の値をそのまま残す (上書きすると、変えたあとの値が「元の値」になってしまう)。
        # ただし、後から足した項目 (LocalClockDispersion) が無い古いファイルには、まだ変えていない今の値を足しておく。
        # 足さないと、やめるときに元の値がわからず、Windows の初期値に戻すしかなくなるため
        try {
            $saved = [System.IO.File]::ReadAllText($BackupPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -eq $saved.PSObject.Properties['localClockDispersion']) {
                $current = (Get-NtpServerConfig).localClockDispersion
                if ($null -ne $current -and $PSCmdlet.ShouldProcess($BackupPath, "変える前の LocalClockDispersion ($current) を控えに足す")) {
                    $saved | Add-Member -NotePropertyName localClockDispersion -NotePropertyValue $current
                    [System.IO.File]::WriteAllText($BackupPath, ($saved | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
                }
            }
        } catch {}
    }
    if ($PSCmdlet.ShouldProcess($script:NtpServerKey, "Enabled を 1 にする (NTP の問い合わせに答える)")) {
        Set-ItemProperty -Path $script:NtpServerKey -Name Enabled -Value 1 -Type DWord -ErrorAction Stop
    }
    if ($PSCmdlet.ShouldProcess($script:W32TimeConfigKey, "AnnounceFlags を 5 にする (信頼できる配り元として名乗る)")) {
        Set-ItemProperty -Path $script:W32TimeConfigKey -Name AnnounceFlags -Value 5 -Type DWord -ErrorAction Stop
    }
    if ($PSCmdlet.ShouldProcess($script:W32TimeConfigKey, "LocalClockDispersion を 0 にする (この PC の時計だけで配るときも、機器に受け入れてもらう)")) {
        Set-ItemProperty -Path $script:W32TimeConfigKey -Name LocalClockDispersion -Value 0 -Type DWord -ErrorAction Stop
    }
    if ($PSCmdlet.ShouldProcess("W32Time", "サービスを「自動」で起動するようにして、起動し直す")) {
        Set-Service -Name W32Time -StartupType Automatic -ErrorAction Stop
        Restart-Service -Name W32Time -Force -ErrorAction Stop
        # 変えた設定を、動いているサービスに読み込ませる
        & w32tm.exe /config /update | Out-Null
    }
    if (-not (Get-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction SilentlyContinue)) {
        if ($PSCmdlet.ShouldProcess($script:FirewallRuleDisplayName, "ファイアウォールで UDP 123 番の受信を、同じネットワークの相手からだけ許可する")) {
            New-NetFirewallRule -Name $script:FirewallRuleName -DisplayName $script:FirewallRuleDisplayName `
                -Direction Inbound -Protocol UDP -LocalPort 123 -RemoteAddress LocalSubnet -Action Allow -Profile Any -ErrorAction Stop | Out-Null
        }
    }
}

function Get-NtpServiceRestoreAction {
    <#
    .SYNOPSIS
        NTP サーバーをやめるとき、Windows Time サービスをどうするかを決めます (Disable-NtpServerSetting から使います)。
    .PARAMETER StartType
        戻す起動のしかた (Automatic / Manual / Disabled)。
    .OUTPUTS
        'Stop' (止める) か 'Restart' (起動し直して、戻した設定を読み込ませる)。
    .NOTES
        なぜ分けるか: 起動のしかたを「無効」にしても、動いているサービスはそのまま動き続け、
        NTP サーバーの設定のまま時刻を配り続けるため。無効にするときだけは止めます。
        Windows の設定を変えない関数なので、テストから直接呼んで確かめられます (tests\NtpServer.Tests.ps1)。
    #>
    param([string]$StartType)
    if ($StartType -eq 'Disabled') { return 'Stop' }
    return 'Restart'
}

function Disable-NtpServerSetting {
    <#
    .SYNOPSIS
        NTP サーバーをやめて、Enable-NtpServerSetting の前の設定に戻します。管理者の権限が必要です。
    .PARAMETER BackupPath
        Enable-NtpServerSetting が残した、変える前の設定のファイル。無いときは Windows の初期値
        (Enabled = 0、AnnounceFlags = 10、LocalClockDispersion = 10、サービスは「手動」) に戻します。
        ファイルにある項目だけをその値に戻し、無い項目は初期値に戻します
        (LocalClockDispersion は後から足した項目なので、古いファイルには無いことがある)。戻し終えたらファイルを消します。
    .NOTES
        -WhatIf を付けると、何も変えずに、変える内容だけを表示します。
        サービスの扱いは、戻す起動のしかたで変わります (Get-NtpServiceRestoreAction)。
          - 元が「自動」か「手動」: 起動し直して、戻した設定を読み込ませる。この PC 自身が時刻を合わせる働き
            (インターネットなどから時刻をもらう) は続きます。
          - 元が「無効」: サービスを止める。止めないと、動いているサービスが NTP サーバーの設定のまま時刻を
            配り続けます (以前は止めておらず、再起動するまで配り続けていた)。
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][string]$BackupPath)

    $restore = @{ ntpServerEnabled = 0; announceFlags = 10; localClockDispersion = 10; serviceStartType = 'Manual' }
    if (Test-Path -LiteralPath $BackupPath) {
        try {
            $saved = [System.IO.File]::ReadAllText($BackupPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($null -ne $saved.ntpServerEnabled) { $restore.ntpServerEnabled = [int]$saved.ntpServerEnabled }
            if ($null -ne $saved.announceFlags) { $restore.announceFlags = [int]$saved.announceFlags }
            if ($null -ne $saved.localClockDispersion) { $restore.localClockDispersion = [int]$saved.localClockDispersion }
            if ($saved.serviceStartType -in @('Automatic', 'Manual', 'Disabled')) { $restore.serviceStartType = [string]$saved.serviceStartType }
        } catch {}
    }
    if ($PSCmdlet.ShouldProcess($script:NtpServerKey, "Enabled を $($restore.ntpServerEnabled) に戻す")) {
        Set-ItemProperty -Path $script:NtpServerKey -Name Enabled -Value $restore.ntpServerEnabled -Type DWord -ErrorAction Stop
    }
    if ($PSCmdlet.ShouldProcess($script:W32TimeConfigKey, "AnnounceFlags を $($restore.announceFlags) に戻す")) {
        Set-ItemProperty -Path $script:W32TimeConfigKey -Name AnnounceFlags -Value $restore.announceFlags -Type DWord -ErrorAction Stop
    }
    if ($PSCmdlet.ShouldProcess($script:W32TimeConfigKey, "LocalClockDispersion を $($restore.localClockDispersion) に戻す")) {
        Set-ItemProperty -Path $script:W32TimeConfigKey -Name LocalClockDispersion -Value $restore.localClockDispersion -Type DWord -ErrorAction Stop
    }
    if (Get-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction SilentlyContinue) {
        if ($PSCmdlet.ShouldProcess($script:FirewallRuleDisplayName, "ファイアウォールの許可を消す")) {
            Remove-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction Stop
        }
    }
    $serviceAction = Get-NtpServiceRestoreAction -StartType $restore.serviceStartType
    $serviceActionText = if ($serviceAction -eq 'Stop') { "止める" } else { "起動し直す" }
    if ($PSCmdlet.ShouldProcess("W32Time", "サービスの起動のしかたを「$($restore.serviceStartType)」に戻して、$serviceActionText")) {
        Set-Service -Name W32Time -StartupType $restore.serviceStartType -ErrorAction Stop
        if ($serviceAction -eq 'Stop') {
            # 「無効」にしても、動いているサービスは止まらない。止めないと、戻す前の設定のまま時刻を配り続ける
            Stop-Service -Name W32Time -Force -ErrorAction Stop
        }
        else {
            Restart-Service -Name W32Time -Force -ErrorAction Stop
            & w32tm.exe /config /update | Out-Null
        }
    }
    if ((Test-Path -LiteralPath $BackupPath) -and $PSCmdlet.ShouldProcess($BackupPath, "変える前の設定のファイルを消す")) {
        Remove-Item -LiteralPath $BackupPath -Force -ErrorAction SilentlyContinue
    }
}

Export-ModuleMember -Function Get-NtpServerConfig, ConvertFrom-W32tmStatusText, Get-NtpLocalAddressList, Get-NtpServerStatus, Enable-NtpServerSetting, Get-NtpServiceRestoreAction, Disable-NtpServerSetting
