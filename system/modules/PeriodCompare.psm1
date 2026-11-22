# ==============================================================================
# PeriodCompare.psm1 - 複数の期間をまたいだ比較
# ==============================================================================
# 【初心者向けの簡単な解説】
# 監視の記録は起動ごとに別のフォルダへ保存されます。ここでは、2 つの期間のフォルダをそれぞれ集計して、
# 「先週と今週で、到達率や遅延がどう変わったか」を機器ごとに並べられるようにします。
#
# 【何を集計するか】
# 各フォルダの _checkpoint.json です。記録の処理が 60 秒ごとに、機器ごとの統計を保存しています。
# CSV を読み直さないのは、1 台あたり最大約 110MB あり、期間が長いと時間がかかりすぎるためです。
#
# 【変更するときの注意】
# - 平均は単純に平均せず、測定回数で重みを付けます (短い監視記録が結果を歪めないように)。
# - フォルダは「監視を始めた日」で期間に振り分けます。日をまたいだ監視は、始めた日の側に入ります。
# - _checkpoint.json は 60 秒ごとなので、最後の 1 分未満の分と、1 分未満で終えた監視記録は入りません。
# - テストは tests/PeriodCompare.Tests.ps1 です。
# ==============================================================================

function Get-PeriodStats {
    <#
    .SYNOPSIS
        1 つの期間の監視記録を、機器ごとに集計します。
    .PARAMETER ReportsDirectory
        Reports フォルダ。
    .PARAMETER From
        期間の最初の日。
    .PARAMETER To
        期間の最後の日 (この日も含みます)。
    .OUTPUTS
        from / to (yyyy-MM-dd) / sessions (集計できた数) / skipped (統計がなく集計できなかった数) /
        devices (IP アドレスごとの集計)。
    .NOTES
        読めない _checkpoint.json があっても、ほかの記録の集計は続けます。数を skipped で返すので、画面で分かります。
    #>
    param(
        [string]$ReportsDirectory,
        [datetime]$From,
        [datetime]$To
    )
    $start = $From.Date
    $endExclusive = $To.Date.AddDays(1)
    $sum = @{}
    $sessions = 0
    $skipped = 0

    foreach ($dir in @(Get-ChildItem -LiteralPath $ReportsDirectory -Directory -ErrorAction SilentlyContinue)) {
        $startedAt = [datetime]::MinValue
        if (-not [DateTime]::TryParseExact($dir.Name, "yyyyMMdd_HHmmss", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$startedAt)) { continue }
        if ($startedAt -lt $start -or $startedAt -ge $endExclusive) { continue }

        $checkpointPath = Join-Path $dir.FullName "_checkpoint.json"
        $checkpoint = $null
        try {
            if (Test-Path -LiteralPath $checkpointPath) {
                $checkpoint = [System.IO.File]::ReadAllText($checkpointPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            }
        }
        catch { $checkpoint = $null }
        if ($null -eq $checkpoint) {
            $skipped++
            continue
        }
        $sessions++

        foreach ($property in $checkpoint.PSObject.Properties) {
            $ip = $property.Name
            $stat = $property.Value
            if ([long]$stat.total -le 0) { continue }
            if (-not $sum.ContainsKey($ip)) {
                $sum[$ip] = @{ total = [long]0; success = [long]0; failed = [long]0; latSum = 0.0; latWeight = [long]0; jitterSum = 0.0; jitterWeight = [long]0; minLat = $null; maxLat = $null; maxOutageSec = 0.0; outage600ms = [long]0; outage5s = [long]0 }
            }
            $entry = $sum[$ip]
            $entry.total += [long]$stat.total
            $entry.success += [long]$stat.success
            $entry.failed += [long]$stat.failed
            if ($null -ne $stat.avgLat -and [long]$stat.success -gt 0) {
                $entry.latSum += [double]$stat.avgLat * [long]$stat.success
                $entry.latWeight += [long]$stat.success
            }
            if ($null -ne $stat.avgJitter) {
                $entry.jitterSum += [double]$stat.avgJitter * [long]$stat.total
                $entry.jitterWeight += [long]$stat.total
            }
            if ($null -ne $stat.minLat -and ($null -eq $entry.minLat -or [double]$stat.minLat -lt $entry.minLat)) { $entry.minLat = [double]$stat.minLat }
            if ($null -ne $stat.maxLat -and ($null -eq $entry.maxLat -or [double]$stat.maxLat -gt $entry.maxLat)) { $entry.maxLat = [double]$stat.maxLat }
            if ($null -ne $stat.maxOutageSec -and [double]$stat.maxOutageSec -gt $entry.maxOutageSec) { $entry.maxOutageSec = [double]$stat.maxOutageSec }
            if ($null -ne $stat.outage600ms) { $entry.outage600ms += [long]$stat.outage600ms }
            if ($null -ne $stat.outage5s) { $entry.outage5s += [long]$stat.outage5s }
        }
    }

    $devices = @{}
    foreach ($ip in @($sum.Keys)) {
        $entry = $sum[$ip]
        $devices[$ip] = @{
            total        = $entry.total
            reachRate    = [math]::Round($entry.success / $entry.total * 100, 2)
            avgLat       = if ($entry.latWeight -gt 0) { [math]::Round($entry.latSum / $entry.latWeight, 2) } else { $null }
            minLat       = $entry.minLat
            maxLat       = $entry.maxLat
            avgJitter    = if ($entry.jitterWeight -gt 0) { [math]::Round($entry.jitterSum / $entry.jitterWeight, 2) } else { $null }
            maxOutageSec = $entry.maxOutageSec
            outage600ms  = $entry.outage600ms
            outage5s     = $entry.outage5s
        }
    }
    return @{ from = $start.ToString("yyyy-MM-dd"); to = $To.Date.ToString("yyyy-MM-dd"); sessions = $sessions; skipped = $skipped; devices = $devices }
}

function Get-PeriodComparison {
    <#
    .SYNOPSIS
        2 つの期間を集計して、機器ごとに並べます。
    .PARAMETER DeviceNames
        IP アドレスから機器名を引く表。今は登録されていない機器は IP アドレスを名前にします。
    .OUTPUTS
        periodA / periodB (期間の情報) / devices (ip / name / a / b の一覧。a か b が $null なら、その期間に記録がない)。
    .NOTES
        どちらか一方の期間にしかない機器も残します。「先週はなかった機器」が分かるようにするためです。
    #>
    param(
        [string]$ReportsDirectory,
        [datetime]$FromA,
        [datetime]$ToA,
        [datetime]$FromB,
        [datetime]$ToB,
        [hashtable]$DeviceNames = @{}
    )
    $a = Get-PeriodStats -ReportsDirectory $ReportsDirectory -From $FromA -To $ToA
    $b = Get-PeriodStats -ReportsDirectory $ReportsDirectory -From $FromB -To $ToB

    $ipSet = [System.Collections.Generic.SortedSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $a.devices) {
        foreach ($ip in $a.devices.Keys) { [void]$ipSet.Add($ip) }
    }
    if ($null -ne $b.devices) {
        foreach ($ip in $b.devices.Keys) { [void]$ipSet.Add($ip) }
    }

    $rows = [System.Collections.Generic.List[object]]::new($ipSet.Count)
    foreach ($ip in $ipSet) {
        $rows.Add(@{
            ip   = $ip
            name = if ($DeviceNames.ContainsKey($ip)) { $DeviceNames[$ip] } else { $ip }
            a    = if ($null -ne $a.devices) { $a.devices[$ip] } else { $null }
            b    = if ($null -ne $b.devices) { $b.devices[$ip] } else { $null }
        })
    }
    return @{
        periodA = @{ from = $a.from; to = $a.to; sessions = $a.sessions; skipped = $a.skipped }
        periodB = @{ from = $b.from; to = $b.to; sessions = $b.sessions; skipped = $b.skipped }
        devices = $rows.ToArray()
    }
}

Export-ModuleMember -Function Get-PeriodStats, Get-PeriodComparison
