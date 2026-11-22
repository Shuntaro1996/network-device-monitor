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

# データが消える前に知らせ始める時間。
# CSV は 0.1 秒間隔だと 1 台あたり約 33 時間で上限に達するので、夜をまたいでも気づける 12 時間前から知らせる。
# 保存日数による削除は日単位の話で、対処 (日数を延ばす、コピーする) に余裕がいるので 3 日前から知らせる
$script:CsvLimitWarningSeconds = 12 * 3600
$script:RetentionWarningSeconds = 72 * 3600

# 「回復」を通知しない知らせの種類。消える予定がなくなるのは、問題が直ったという意味ではないため
$script:NoRecoveryNoticeKinds = @("data-limit", "data-losing", "retention")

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
    $issues = [System.Collections.Generic.List[object]]::new(4)

    if (-not $LoggingEnabled) {
        $issues.Add(@{
            kind     = "logging-off"
            severity = "info"
            message  = "記録の設定がオフのため、監視データをファイルに残していません。残す場合は、システム設定で記録をオンにしてください。"
            notify   = $false
        })
    }

    if (@($WriteFailedIps).Count -gt 0) {
        $issues.Add(@{
            kind     = "write-failed"
            severity = "critical"
            message  = "記録ファイルに書き込めません（$(Format-DeviceList $WriteFailedIps)）。ファイルを開いているソフトや、ドライブの状態を確認してください。書き込めるまではメモリに一時保管しますが、1 台あたり 5000 件を超えると古い分から失われます。"
            notify   = $true
        })
    }

    if (@($StaleIps).Count -gt 0) {
        $issues.Add(@{
            kind     = "not-updating"
            severity = "critical"
            message  = "記録ファイルが更新されていません（$(Format-DeviceList $StaleIps)）。監視を再起動しても直らないときは、system\debug.log を確認してください。"
            notify   = $true
        })
    }

    if ($null -ne $FreeBytes -and $FreeBytes -lt $script:DiskWarningBytes) {
        $isCritical = $FreeBytes -lt $script:DiskCriticalBytes
        $freeText = if ($FreeBytes -ge 1GB) { "$([math]::Round($FreeBytes / 1GB, 1)) GB" } else { "$([math]::Round($FreeBytes / 1MB)) MB" }
        $issues.Add(@{
            kind     = "disk-low"
            severity = if ($isCritical) { "critical" } else { "warning" }
            message  = "記録先のドライブ（$DriveName）の空き容量が少なくなっています（残り $freeText）。不要なファイルを消すか、古い記録を別の場所へ移してください。空きがなくなると記録できなくなります。"
            notify   = $true
        })
    }

    # 先頭の「,」は配列を配列のまま返すための書き方 (付けないと 1 件のとき配列でなくなる)
    return , $issues.ToArray()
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
    $newIssues = [System.Collections.Generic.List[object]]::new()
    foreach ($issue in @($Issues)) {
        if (-not $issue.notify) { continue }
        $next[$issue.kind] = $issue.severity
        $isNew = -not $Notified.ContainsKey($issue.kind)
        $isWorse = (-not $isNew) -and $Notified[$issue.kind] -ne "critical" -and $issue.severity -eq "critical"
        if ($isNew -or $isWorse) { $newIssues.Add($issue) }
    }
    $recovered = [System.Collections.Generic.List[object]]::new()
    foreach ($kind in $Notified.Keys) {
        if (-not $next.ContainsKey($kind) -and $script:NoRecoveryNoticeKinds -notcontains $kind) {
            $recovered.Add($kind)
        }
    }
    return @{ New = $newIssues.ToArray(); Recovered = $recovered.ToArray(); Notified = $next }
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

function Get-CsvDataLossSeconds {
    <#
    .SYNOPSIS
        この機器の CSV で、古い記録が消え始めるまでの秒数を計算します。
    .PARAMETER CurrentBytes
        今書いている CSV の大きさ。
    .PARAMETER RotatedCount
        世代交代で残っている古いファイルの数 (_1.csv, _2.csv ...)。
    .PARAMETER BytesPerSec
        1 秒あたりに増える大きさ。
    .PARAMETER RotationBytes
        世代交代する大きさ。Server.ps1 の記録の処理と同じ値にしてください。
    .PARAMETER MaxRotations
        残す世代の数。Server.ps1 の記録の処理と同じ値にしてください。
    .OUTPUTS
        秒数。増えていない機器 (一時停止中など) は、いつ消えるか分からないので $null。
    .NOTES
        古いファイルが上限まであるときに、今のファイルが次の世代交代の大きさに達すると、一番古いファイルが消えます。
        つまり「まだ増やせるファイルの数 × 1 ファイルの大きさ + 今のファイルの残り」を書くと消え始めます。
    #>
    param(
        [long]$CurrentBytes,
        [int]$RotatedCount,
        [double]$BytesPerSec,
        [long]$RotationBytes = 10MB,
        [int]$MaxRotations = 10
    )
    if ($BytesPerSec -le 0) { return $null }
    $freeFiles = [math]::Max(0, $MaxRotations - $RotatedCount)
    $roomInCurrent = [math]::Max(0, $RotationBytes - $CurrentBytes)
    return (($freeFiles * $RotationBytes) + $roomInCurrent) / $BytesPerSec
}

function Get-RetentionExpiries {
    <#
    .SYNOPSIS
        保存日数を過ぎて削除される監視記録のフォルダと、その期限を調べます。
    .PARAMETER ReportsDirectory
        Reports フォルダ。
    .PARAMETER RetentionDays
        保存日数。0 以下は「削除しない」設定なので、何も返しません。
    .PARAMETER ActiveSessionDir
        今記録しているフォルダ。削除されないので除きます。
    .OUTPUTS
        Name (フォルダ名) / ExpiresAt (期限) の一覧。期限の早い順。
    .NOTES
        判定は Server.ps1 の Invoke-PurgeOldReports と同じにしてください
        (device_logs と Configs は残す、フォルダ名の日時で判断し、読めなければ更新日時を使う)。
    #>
    param(
        [string]$ReportsDirectory,
        [int]$RetentionDays,
        [string]$ActiveSessionDir = ""
    )
    if ($RetentionDays -le 0 -or -not (Test-Path -LiteralPath $ReportsDirectory)) { return @() }
    $items = [System.Collections.Generic.List[object]]::new()
    foreach ($dir in @(Get-ChildItem -LiteralPath $ReportsDirectory -Directory -ErrorAction SilentlyContinue)) {
        if ($dir.Name -in @("device_logs", "Configs")) { continue }
        if ($ActiveSessionDir -and $dir.FullName -eq $ActiveSessionDir) { continue }
        $folderDate = [datetime]::MinValue
        $isDateName = [DateTime]::TryParseExact($dir.Name, "yyyyMMdd_HHmmss", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$folderDate)
        $baseDate = if ($isDateName) { $folderDate } else { $dir.LastWriteTime }
        $items.Add([pscustomobject]@{ Name = $dir.Name; ExpiresAt = $baseDate.AddDays($RetentionDays) })
    }
    return @($items | Sort-Object ExpiresAt)
}

function Format-HoursLeft {
    <#
    .SYNOPSIS
        残りの秒数を「約 5.2 時間」のような文章にします。
    .NOTES
        増え方や整理のタイミングで前後するので、必ず「約」を付けます。1 時間未満は数字の細かさに意味がないので、まとめます。
    #>
    param([double]$Seconds)
    if ($Seconds -lt 3600) { return "1 時間以内" }
    return "約 $([math]::Round($Seconds / 3600, 1)) 時間"
}

function Get-DataLossIssues {
    <#
    .SYNOPSIS
        データが消える前の知らせを組み立てます。
    .PARAMETER CsvLimits
        機器ごとの残り時間。それぞれ Ip / Seconds (Get-CsvDataLossSeconds の結果)。
    .PARAMETER LosingIps
        すでに古い記録が消え始めている機器。
    .PARAMETER RetentionItems
        Get-RetentionExpiries の結果。
    .PARAMETER RetentionDays
        保存日数。文章に入れます。
    .PARAMETER Now
        今の時刻。テストで時刻を指定できるようにしています。
    .OUTPUTS
        知らせの一覧 (形は Get-RecordingIssues と同じ)。残り時間を hoursLeft に入れます。
    .NOTES
        消え始めている機器は、残り時間の知らせと重なるので、残り時間の知らせからは除きます。
    #>
    param(
        [object[]]$CsvLimits = @(),
        [string[]]$LosingIps = @(),
        [object[]]$RetentionItems = @(),
        [int]$RetentionDays = 0,
        [datetime]$Now = (Get-Date)
    )
    $issues = [System.Collections.Generic.List[object]]::new(3)

    if (@($LosingIps).Count -gt 0) {
        $issues.Add(@{
            kind     = "data-losing"
            severity = "critical"
            message  = "古い記録が消え始めています（$(Format-DeviceList $LosingIps)）。1 台あたりの記録は約 110MB までです。残したい記録は、Reports フォルダからコピーしてください。"
            notify   = $true
        })
    }

    $soon = @(@($CsvLimits) | Where-Object { $null -ne $_ -and $LosingIps -notcontains $_.Ip -and $_.Seconds -le $script:CsvLimitWarningSeconds } | Sort-Object Seconds)
    if ($soon.Count -gt 0) {
        $ips = @($soon | ForEach-Object { $_.Ip })
        $issues.Add(@{
            kind      = "data-limit"
            severity  = "warning"
            hoursLeft = [math]::Round($soon[0].Seconds / 3600, 1)
            message   = "あと$(Format-HoursLeft $soon[0].Seconds)で、古い記録が消え始めます（$(Format-DeviceList $ips)）。1 台あたりの記録は約 110MB までです。監視の間隔を広げるか、残したい記録を Reports フォルダからコピーしてください。"
            notify    = $true
        })
    }

    $expiring = @(@($RetentionItems) | Where-Object { $null -ne $_ -and ($_.ExpiresAt - $Now).TotalSeconds -le $script:RetentionWarningSeconds })
    if ($expiring.Count -gt 0) {
        $first = $expiring[0]
        $secondsLeft = [math]::Max(0, ($first.ExpiresAt - $Now).TotalSeconds)
        $others = if ($expiring.Count -gt 1) { " ほか $($expiring.Count - 1) 件" } else { "" }
        $issues.Add(@{
            kind      = "retention"
            severity  = "warning"
            hoursLeft = [math]::Round($secondsLeft / 3600, 1)
            message   = "あと$(Format-HoursLeft $secondsLeft)で保存期間（$RetentionDays 日）を過ぎ、過去の記録 $($first.Name)$others が削除されます。残したい場合は、システム設定の「ログ保守」で日数を延ばすか、Reports フォルダからコピーしてください。"
            notify    = $true
        })
    }

    return , $issues.ToArray()
}

Export-ModuleMember -Function Format-DeviceList, Get-RecordingStaleSeconds, Get-RecordingIssues, Get-IssueNotificationChanges, Get-RecordingRecoveredMessage, Get-CsvDataLossSeconds, Get-RetentionExpiries, Format-HoursLeft, Get-DataLossIssues
