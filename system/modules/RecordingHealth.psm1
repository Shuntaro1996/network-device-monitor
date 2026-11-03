# ==============================================================================
# RecordingHealth.psm1 - 監視データの記録の見守り
# ==============================================================================
# 【初心者向けの簡単な解説】
# 「監視は動いているのに、データがファイルに残っていなかった」という事態を防ぐ部品です。
# Server.ps1 の見守りの処理が、今の状態をこのファイルの関数へ渡し、知らせる内容を受け取ります。
#
# 【なぜ判定と処理を分けているか】
# ディスクの空きが少ない状態などは、実際に作って試すのが難しいためです。
# 判定をファイルや時刻に触らない関数にしておくと、どんな状態でもテストで確かめられます。
#
# 【変更するときの注意】
# - 知らせの種類 (kind) は、画面 (app.js) が「閉じる」を覚えるときの目印にも使います。
# - テストは tests/RecordingHealth.Tests.ps1 です。
# ==============================================================================

# 空き容量の基準。CSV は 0.1 秒間隔でも 1 台あたり 1 時間に 3MB ほどなので、
# 1GB あれば気づいてから対処する時間が十分にあり、200MB を切ると機器の台数によっては数時間で尽きる
$script:DiskWarningBytes = 1GB
$script:DiskCriticalBytes = 200MB

function Format-DeviceList {
    <#
    .SYNOPSIS
        機器の一覧を、短い文章にします。
    .OUTPUTS
        1 台なら「192.0.2.1」、複数なら「192.0.2.1 ほか 2 台」。
    .NOTES
        機器が多いと通知が読めない長さになるので、先頭の 1 台と台数だけを書きます。
    #>
    param([string[]]$Ips)
    $list = @($Ips)
    if ($list.Count -le 1) { return ($list -join "") }
    return "$($list[0]) ほか $($list.Count - 1) 台"
}

function Get-RecordingStaleSeconds {
    <#
    .SYNOPSIS
        CSV が何秒更新されなければ「止まっている」と判断するかを返します。
    .PARAMETER PollIntervalMs
        監視の間隔 (ミリ秒)。
    .NOTES
        書き込みは 10 秒ごとなので、短くしすぎると正常でも誤報になります。下限は 120 秒にします。
        監視の間隔が長い設定では、1 回の測定の間も書き込みが起きないので、間隔の 3 回分を待ちます。
    #>
    param([double]$PollIntervalMs = 1000)
    return [math]::Max(120, ($PollIntervalMs * 3 / 1000) + 30)
}

function Get-RecordingIssues {
    <#
    .SYNOPSIS
        記録の状態から、利用者に知らせる内容を組み立てます。
    .PARAMETER LoggingEnabled
        記録の設定が有効か。
    .PARAMETER FreeBytes
        記録先のドライブの空き容量。調べられなかったときは $null (知らせない)。
    .PARAMETER DriveName
        記録先のドライブの名前。文章に入れます。
    .PARAMETER WriteFailedIps
        CSV に書き込めなかった機器。
    .PARAMETER StaleIps
        CSV が更新されていない機器。
    .OUTPUTS
        知らせの一覧。それぞれ kind (種類) / severity (warning か critical、info) / message / notify (外部へ通知するか)。
    .NOTES
        記録を自分で切っている場合は異常ではないので、画面に出すだけで外部へは通知しません。
    #>
    param(
        [bool]$LoggingEnabled = $true,
        [Nullable[long]]$FreeBytes = $null,
        [string]$DriveName = "",
        [string[]]$WriteFailedIps = @(),
        [string[]]$StaleIps = @()
    )
    $issues = @()

    if (-not $LoggingEnabled) {
        $issues += @{
            kind     = "logging-off"
            severity = "info"
            message  = "記録の設定がオフのため、監視データをファイルに残していません。残す場合は、システム設定で記録をオンにしてください。"
            notify   = $false
        }
    }

    if (@($WriteFailedIps).Count -gt 0) {
        $issues += @{
            kind     = "write-failed"
            severity = "critical"
            message  = "記録ファイルに書き込めません（$(Format-DeviceList $WriteFailedIps)）。ファイルを開いているソフトや、ドライブの状態を確認してください。書き込めるまではメモリに一時保管しますが、1 台あたり 5000 件を超えると古い分から失われます。"
            notify   = $true
        }
    }

    if (@($StaleIps).Count -gt 0) {
        $issues += @{
            kind     = "not-updating"
            severity = "critical"
            message  = "記録ファイルが更新されていません（$(Format-DeviceList $StaleIps)）。監視を再起動しても直らないときは、system\debug.log を確認してください。"
            notify   = $true
        }
    }

    if ($null -ne $FreeBytes -and $FreeBytes -lt $script:DiskWarningBytes) {
        $isCritical = $FreeBytes -lt $script:DiskCriticalBytes
        $freeText = if ($FreeBytes -ge 1GB) { "$([math]::Round($FreeBytes / 1GB, 1)) GB" } else { "$([math]::Round($FreeBytes / 1MB)) MB" }
        $issues += @{
            kind     = "disk-low"
            severity = if ($isCritical) { "critical" } else { "warning" }
            message  = "記録先のドライブ（$DriveName）の空き容量が少なくなっています（残り $freeText）。不要なファイルを消すか、古い記録を別の場所へ移してください。空きがなくなると記録できなくなります。"
            notify   = $true
        }
    }

    # 先頭の「,」は配列を配列のまま返すための書き方 (付けないと 1 件のとき配列でなくなる)
    return , $issues
}

function Get-IssueNotificationChanges {
    <#
    .SYNOPSIS
        前回からの変化を調べ、新しく知らせる内容と、回復を知らせる内容に分けます。
    .PARAMETER Notified
        これまでに通知した内容。キーは kind、値は severity。
    .PARAMETER Issues
        今の知らせの一覧 (Get-RecordingIssues の結果)。
    .OUTPUTS
        New (新しく通知する知らせ) / Recovered (回復した kind) / Notified (次回に渡す内容)。
    .NOTES
        同じ異常で何度も通知が飛ばないよう、種類ごとに 1 回だけ通知します。
        ただし警告から重大に悪化したときは、状況が変わったので通知し直します。
        通知しない知らせ (notify が false) は対象にしません。
    #>
    param(
        [hashtable]$Notified = @{},
        [object[]]$Issues = @()
    )
    $next = @{}
    $newIssues = @()
    foreach ($issue in @($Issues)) {
        if (-not $issue.notify) { continue }
        $next[$issue.kind] = $issue.severity
        $isNew = -not $Notified.ContainsKey($issue.kind)
        $isWorse = (-not $isNew) -and $Notified[$issue.kind] -ne "critical" -and $issue.severity -eq "critical"
        if ($isNew -or $isWorse) { $newIssues += $issue }
    }
    $recovered = @($Notified.Keys | Where-Object { -not $next.ContainsKey($_) })
    return @{ New = $newIssues; Recovered = $recovered; Notified = $next }
}

function Get-RecordingRecoveredMessage {
    <#
    .SYNOPSIS
        回復を知らせる文章を返します。
    .PARAMETER Kind
        回復した知らせの種類 (Get-RecordingIssues の kind)。
    .NOTES
        種類を増やしたら、ここにも文章を足してください。足さないと、一般的な文章になります。
    #>
    param([string]$Kind)
    switch ($Kind) {
        "write-failed" { return "記録ファイルに書き込めるようになりました。" }
        "not-updating" { return "記録ファイルの更新が再開しました。" }
        "disk-low" { return "記録先のドライブの空き容量が回復しました。" }
        default { return "記録の問題が解消しました。" }
    }
}

Export-ModuleMember -Function Format-DeviceList, Get-RecordingStaleSeconds, Get-RecordingIssues, Get-IssueNotificationChanges, Get-RecordingRecoveredMessage
