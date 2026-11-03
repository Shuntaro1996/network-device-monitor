# ==============================================================================
# api\History.ps1 - 過去の記録の参照 (監視の履歴・OBR の無線履歴・期間の比較・点検報告書・Syslog・操作履歴)
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (履歴・レポート・ログの画面) から呼ばれる API の処理です。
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

Register-ApiRoute "GET" "/api/history" {
    # 【機器の履歴 (グラフ用)】CSV の記録から直近 1000 行を返す
    # 入力: ?ip=機器の IP  結果: { status, data: [行, ...] } / ip が不正なとき 400、記録が無いとき 404
    $ip = $request.QueryString["ip"]
    if (-not $ip) {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
        continue
    }
    if ($ip -notmatch '^[a-zA-Z0-9\.\-]+$') {
        Write-JsonResponse $response @{ error = "Invalid IP address" } 400
        continue
    }
    
    $safeIp = $ip -replace '[\\/:*?"<>|]', '_'
    $csvPath = Join-Path $syncHash.SessionDir "${safeIp}.csv"
    if (-not (Test-Path $csvPath)) {
        $altSafeIp = $ip -replace '[\.:_]', '_'
        $altCsvPath = Join-Path $syncHash.SessionDir "${altSafeIp}.csv"
        if (Test-Path $altCsvPath) { $csvPath = $altCsvPath }
    }
    
    if (Test-Path $csvPath) {
        # 0.1秒監視ではCSVが数十MBになり、読み込み中はHTTP受付ループ全体が止まるため別スレッドで処理する
        Start-BackgroundScript -ArgumentList @($response, $csvPath, $syncHash.SessionDir) -ScriptBlock {
        param($response, $csvPath, $sessionDir)
        try {
            # Read CSV with Shift-JIS (CP932) encoding, support rotated _1.csv, and slice last 1000 rows before ConvertFrom-Csv
            $baseNoExt = [System.IO.Path]::GetFileNameWithoutExtension($csvPath)
            $rot1Path = Join-Path $sessionDir "${baseNoExt}_1.csv"
            # 直近1000行だけをリングバッファで保持 (ファイル全体をメモリに読み込まない)
            $dataLines = [System.Collections.Generic.Queue[string]]::new(1024)
            $headerLine = $null
            # 分割された古いファイル (_1) があれば先に読み、そのあと今のファイルを読む (時刻の順になるように)
            $segFiles = if (Test-Path $rot1Path) { @($rot1Path, $csvPath) } else { @($csvPath) }
            foreach ($sf in $segFiles) {
                # 監視ループが追記中でも読めるよう FileShare.ReadWrite で開き、読み終えたら必ず閉じる
                $fsHist = [System.IO.FileStream]::new($sf, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                $srHist = [System.IO.StreamReader]::new($fsHist, [System.Text.Encoding]::GetEncoding(932))
                try {
                    $firstLine = $true
                    while ($null -ne ($ln = $srHist.ReadLine())) {
                        if ([string]::IsNullOrWhiteSpace($ln) -or $ln.StartsWith("---")) {
                            if (-not $firstLine) { break }
                            continue
                        }
                        if ($firstLine) {
                            $firstLine = $false
                            if ($null -eq $headerLine) { $headerLine = $ln }
                            continue
                        }
                        $dataLines.Enqueue($ln)
                        if ($dataLines.Count -gt 1000) { $null = $dataLines.Dequeue() }
                    }
                }
                finally {
                    $srHist.Dispose()
                    $fsHist.Dispose()
                }
            }
            $tailLines = [System.Collections.Generic.List[string]]::new(1001)
            if ($null -ne $headerLine) { $tailLines.Add($headerLine) }
            foreach ($dl in $dataLines) { $tailLines.Add($dl) }
            $rawRows = if ($tailLines.Count -gt 1) { @($tailLines | ConvertFrom-Csv) } else { @() }
            # CSV の見出しは英語の場合と日本語の場合があるので、どちらからでも読み、両方の名前で返す
            $normalizedData = foreach ($r in $rawRows) {
                $ts = if ($r.Timestamp) { $r.Timestamp } elseif ($r.'タイムスタンプ') { $r.'タイムスタンプ' } else { "" }
                $lat = if ($null -ne $r.Latency_ms -and $r.Latency_ms -ne "") { $r.Latency_ms } elseif ($null -ne $r.'遅延_ms' -and $r.'遅延_ms' -ne "") { $r.'遅延_ms' } else { "0" }
                $tx = if ($null -ne $r.Tx_Mbps -and $r.Tx_Mbps -ne "") { $r.Tx_Mbps } elseif ($null -ne $r.'送信_Mbps' -and $r.'送信_Mbps' -ne "") { $r.'送信_Mbps' } else { "0" }
                $rx = if ($null -ne $r.Rx_Mbps -and $r.Rx_Mbps -ne "") { $r.Rx_Mbps } elseif ($null -ne $r.'受信_Mbps' -and $r.'受信_Mbps' -ne "") { $r.'受信_Mbps' } else { "0" }
                
                [PSCustomObject]@{
                    Timestamp  = $ts
                    'タイムスタンプ'  = $ts
                    IP         = if ($r.IP) { $r.IP } elseif ($r.'IPアドレス') { $r.'IPアドレス' } else { "" }
                    Status     = if ($r.Status) { $r.Status } elseif ($r.'ステータス') { $r.'ステータス' } else { "" }
                    Latency_ms = $lat
                    '遅延_ms'    = $lat
                    Tx_Mbps    = $tx
                    '送信_Mbps'  = $tx
                    Rx_Mbps    = $rx
                    '受信_Mbps'  = $rx
                    Jitter_ms  = if ($null -ne $r.Jitter_ms -and $r.Jitter_ms -ne "") { $r.Jitter_ms } elseif ($null -ne $r.'ジッター_ms' -and $r.'ジッター_ms' -ne "") { $r.'ジッター_ms' } else { "0" }
                }
            }
            Write-JsonResponse $response @{ status = "success"; data = $normalizedData }
        }
        catch {
            Write-JsonResponse $response @{ error = "Failed to read history data" } 500
        }
        }
    }
    else {
        Write-JsonResponse $response @{ error = "No history log found for this device" } 404
    }
}

Register-ApiRoute "GET" "/api/obr/history" {
    # 【OBR の無線の履歴】入力: ?ip=機器の IP  結果: ObrStatus.psm1 の Get-ObrHistoryView の内容に status と loggingEnabled を足したもの
    # loggingEnabled は、記録が止まっているときに画面で知らせるために返す
    $ip = $request.QueryString["ip"]
    if (-not $ip -or $ip -notmatch '^[a-zA-Z0-9\.\-]+$') {
        Write-JsonResponse $response @{ error = "Invalid IP address" } 400
        continue
    }
    # 長く動かすと CSV が 15 万行ほどになり、読み込み中に画面全体が止まらないよう別スレッドで処理する
    Start-BackgroundScript -ArgumentList @($response, (Join-Path $modulesDir "ObrStatus.psm1"), $syncHash.SessionDir, $ip, ($syncHash.LoggingEnabled -ne $false)) -ScriptBlock {
        param($response, $obrModulePath, $sessionDir, $ip, $loggingEnabled)
        try {
            Import-Module $obrModulePath -DisableNameChecking -ErrorAction Stop
            $view = Get-ObrHistoryView -SessionDir $sessionDir -Ip $ip
            $view.status = "success"
            $view.loggingEnabled = $loggingEnabled
            Write-JsonResponse $response $view
        }
        catch {
            Write-JsonResponse $response @{ error = "Failed to read OBR history" } 500
        }
    }
}

Register-ApiRoute "GET" "/api/syslog" {
    # 【Syslog の受信記録】入力: なし
    # 結果: { logs: [...], enabled, 受信に使っているポートと起動時のエラー, rejectedCount: 登録外の機器から届いて捨てた数, rejectedLastIp }
    $logs = @()
    [System.Threading.Monitor]::Enter($syncHash.SyslogQueue.SyncRoot)
    try {
        $logs = $syncHash.SyslogQueue.ToArray()
    }
    finally {
        [System.Threading.Monitor]::Exit($syncHash.SyslogQueue.SyncRoot)
    }
    Write-JsonResponse $response @{
        logs        = $logs
        enabled     = [bool]$syncHash.SyslogEnabled
        listenPort  = [int]$syncHash.SyslogListenPort
        listenError = [string]$syncHash.SyslogListenError
        trapListenPort  = [int]$syncHash.TrapListenPort
        trapListenError = [string]$syncHash.TrapListenError
        rejectedCount   = [int]$syncHash.LogRejectedCount
        rejectedLastIp  = [string]$syncHash.LogRejectedLastIp
}
}

Register-ApiRoute "POST" "/api/syslog/clear" {
    # 【Syslog の受信記録の消去】画面用にためた記録を消す。入力: なし  結果: { status: "success" }
    [System.Threading.Monitor]::Enter($syncHash.SyslogQueue.SyncRoot)
    try {
        $syncHash.SyslogQueue.Clear()
    }
    finally {
        [System.Threading.Monitor]::Exit($syncHash.SyslogQueue.SyncRoot)
    }
    Log-Audit -action "SYSLOG_CLEAR" -target "SyslogQueue" -details "Syslog buffer cleared" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
    Write-JsonResponse $response @{ status = "success" }
}

Register-ApiRoute "GET" "/api/audit-logs" {
    # 【操作履歴】audit.log の最後の 200 行を新しい順に返す。入力: なし  結果: { logs: [...] }
    $auditFile = Join-Path $ReportsDir "audit.log"
    $lines = @()
    if (Test-Path $auditFile) {
        try {
            $all = [System.IO.File]::ReadAllLines($auditFile, [System.Text.Encoding]::UTF8)
            $lines = @($all | Select-Object -Last 200)
            [Array]::Reverse($lines)
        }
        catch {}
    }
    Write-JsonResponse $response @{ logs = $lines }
}

Register-ApiRoute "GET" "/api/reports/compare" {
    # 【期間の比較】2 つの期間の監視記録を集計し、機器ごとの到達率・遅延・瞬断を並べて返す
    # 入力: ?fromA=&toA=&fromB=&toB= (すべて yyyy-MM-dd)  結果: { status, periodA, periodB, devices: [{ ip, name, a, b }] }
    # 失敗: 日付が足りない・形が違う・開始が終了より後のとき 400
    # なぜ別スレッドか: 記録のフォルダが多いと読み込みに時間がかかり、メインのループを止めてしまうため
    # 変更するときの注意: 集計の中身は modules\PeriodCompare.psm1 にある
    $compareDates = @{}
    $compareValid = $true
    foreach ($dateKey in @("fromA", "toA", "fromB", "toB")) {
        $parsedDate = [datetime]::MinValue
        if ([DateTime]::TryParseExact([string]$request.QueryString[$dateKey], "yyyy-MM-dd", [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsedDate)) {
            $compareDates[$dateKey] = $parsedDate
        }
        else { $compareValid = $false }
    }
    if ($compareValid -and ($compareDates.fromA -gt $compareDates.toA -or $compareDates.fromB -gt $compareDates.toB)) { $compareValid = $false }
    if (-not $compareValid) {
        Write-JsonResponse $response @{ error = "Invalid period" } 400
    }
    else {
        # 機器名の表は、別スレッドで読む間に変わらないよう写しを渡す
        $compareNames = @{}
        foreach ($nameKey in @($syncHash.DeviceName.Keys)) { $compareNames[$nameKey] = $syncHash.DeviceName[$nameKey] }
        Start-BackgroundScript -ArgumentList @($response, (Join-Path $modulesDir "PeriodCompare.psm1"), $ReportsDir, $compareDates, $compareNames) -ScriptBlock {
            param($response, $modulePath, $reportsDirectory, $dates, $names)
            try {
                Import-Module $modulePath -DisableNameChecking -ErrorAction Stop
                $comparison = Get-PeriodComparison -ReportsDirectory $reportsDirectory -FromA $dates.fromA -ToA $dates.toA -FromB $dates.fromB -ToB $dates.toB -DeviceNames $names
                $comparison.status = "success"
                Write-JsonResponse $response $comparison
            }
            catch {
                Write-JsonResponse $response @{ error = "Failed to compare periods" } 500
            }
        }
    }
}

Register-ApiRoute "GET" "/api/reports/export" {
    # 【レポートの出力】入力: ?period=期間 (省略すると today)  結果: レポートの HTML
    $period = if ($request.QueryString["period"]) { $request.QueryString["period"] } else { "today" }
    $reportArgs = Get-SessionReportArguments
    $reportHtml = Generate-SessionReportHtml @reportArgs -period $period
    $respBytes = [System.Text.Encoding]::UTF8.GetBytes($reportHtml)
    $response.ContentType = "text/html; charset=utf-8"
    $response.ContentLength64 = $respBytes.Length
    $response.OutputStream.Write($respBytes, 0, $respBytes.Length)
    $response.Close()
}
