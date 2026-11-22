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
            # CSV の見出しの行から、項目ごとの「何列目か」を調べる。見出しは英語の場合と日本語の場合があるので、どちらでも探す。
            # 見出しが無い・見つからない項目は、サーバーが書く CSV の標準の並び
            # (タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms) の列を使う。
            # 変更するときの注意: Server.ps1 で CSV の列を増やす・並べ替えるときは、下の標準の列番号も合わせること。
            $idxTs = -1; $idxIp = -1; $idxStatus = -1; $idxLat = -1; $idxTx = -1; $idxRx = -1; $idxJitter = -1
            if ($null -ne $headerLine) {
                $hCols = $headerLine.Split(',')
                for ($c = 0; $c -lt $hCols.Length; $c++) {
                    $col = $hCols[$c].Trim().Trim('"').Trim("'")
                    switch ($col) {
                        'Timestamp'      { $idxTs = $c; break }
                        'タイムスタンプ' { $idxTs = $c; break }
                        'IP'             { $idxIp = $c; break }
                        'IPアドレス'     { $idxIp = $c; break }
                        'Status'         { $idxStatus = $c; break }
                        'ステータス'     { $idxStatus = $c; break }
                        'Latency_ms'     { $idxLat = $c; break }
                        '遅延_ms'        { $idxLat = $c; break }
                        'Tx_Mbps'        { $idxTx = $c; break }
                        '送信_Mbps'      { $idxTx = $c; break }
                        'Rx_Mbps'        { $idxRx = $c; break }
                        '受信_Mbps'      { $idxRx = $c; break }
                        'Jitter_ms'      { $idxJitter = $c; break }
                        'ジッター_ms'    { $idxJitter = $c; break }
                    }
                }
            }
            if ($idxTs -lt 0) { $idxTs = 0 }
            if ($idxIp -lt 0) { $idxIp = 1 }
            if ($idxStatus -lt 0) { $idxStatus = 2 }
            if ($idxLat -lt 0) { $idxLat = 3 }
            if ($idxTx -lt 0) { $idxTx = 5 }
            if ($idxRx -lt 0) { $idxRx = 6 }
            if ($idxJitter -lt 0) { $idxJitter = 8 }

            # 1 行ずつ「,」で分けて、画面に返す形 (英語と日本語の両方の名前) を直接作る。
            # なぜ ConvertFrom-Csv を使わないのか: 最大 1000 行を数秒ごとに読むので、CSV を一度オブジェクトにしてから
            #   作り直すと遅い。サーバーが書く値には「,」が入らないので、単純に分けても読める。
            # 変更するときの注意: 「,」を含む値 (機器名など) を CSV に足すなら、この読み方では列がずれるので
            #   ConvertFrom-Csv か Microsoft.VisualBasic.FileIO.TextFieldParser に戻すこと。
            $normalizedData = [System.Collections.Generic.List[PSCustomObject]]::new($dataLines.Count)
            foreach ($dl in $dataLines) {
                $parts = $dl.Split(',')
                $pCount = $parts.Length
                
                $ts = if ($idxTs -ge 0 -and $idxTs -lt $pCount) { $parts[$idxTs].Trim().Trim('"') } else { "" }
                $ipVal = if ($idxIp -ge 0 -and $idxIp -lt $pCount) { $parts[$idxIp].Trim().Trim('"') } else { "" }
                $stVal = if ($idxStatus -ge 0 -and $idxStatus -lt $pCount) { $parts[$idxStatus].Trim().Trim('"') } else { "" }
                
                $latRaw = if ($idxLat -ge 0 -and $idxLat -lt $pCount) { $parts[$idxLat].Trim().Trim('"') } else { "" }
                $lat = if ($latRaw -ne "") { $latRaw } else { "0" }
                
                $txRaw = if ($idxTx -ge 0 -and $idxTx -lt $pCount) { $parts[$idxTx].Trim().Trim('"') } else { "" }
                $tx = if ($txRaw -ne "") { $txRaw } else { "0" }
                
                $rxRaw = if ($idxRx -ge 0 -and $idxRx -lt $pCount) { $parts[$idxRx].Trim().Trim('"') } else { "" }
                $rx = if ($rxRaw -ne "") { $rxRaw } else { "0" }
                
                $jitRaw = if ($idxJitter -ge 0 -and $idxJitter -lt $pCount) { $parts[$idxJitter].Trim().Trim('"') } else { "" }
                $jit = if ($jitRaw -ne "") { $jitRaw } else { "0" }

                $normalizedData.Add([PSCustomObject]@{
                    Timestamp      = $ts
                    'タイムスタンプ' = $ts
                    IP             = $ipVal
                    Status         = $stVal
                    Latency_ms     = $lat
                    '遅延_ms'       = $lat
                    Tx_Mbps        = $tx
                    '送信_Mbps'     = $tx
                    Rx_Mbps        = $rx
                    '受信_Mbps'     = $rx
                    Jitter_ms      = $jit
                })
            }
            Write-JsonResponse $response @{ status = "success"; data = $normalizedData.ToArray() }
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
    Start-BackgroundScript -ArgumentList @($response, (Join-Path $modulesDir "monitoring\ObrStatus.psm1"), $syncHash.SessionDir, $ip, ($syncHash.LoggingEnabled -ne $false)) -ScriptBlock {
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
            # 最後の 200 行だけを写してから逆順にする (Select-Object -Last より速い)
            $all = [System.IO.File]::ReadAllLines($auditFile, [System.Text.Encoding]::UTF8)
            $count = $all.Length
            if ($count -gt 0) {
                $take = [math]::Min(200, $count)
                $lines = [string[]]::new($take)
                [Array]::Copy($all, $count - $take, $lines, 0, $take)
                [Array]::Reverse($lines)
            }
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
    # 変更するときの注意: 集計の中身は modules\reports\PeriodCompare.psm1 にある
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
        Start-BackgroundScript -ArgumentList @($response, (Join-Path $modulesDir "reports\PeriodCompare.psm1"), $ReportsDir, $compareDates, $compareNames) -ScriptBlock {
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
