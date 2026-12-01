# ==============================================================================
# api\SystemControl.ps1 - サーバー自身の管理 (生存確認・終了・古い記録の削除・動作に必要なものの確認)
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (画面の共通部分、Watchdog、システム診断) から呼ばれる API の処理です。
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

Register-ApiRoute "POST" "/api/test-results" {
    # 【画面の自動テストの結果の保存】app.js の自動テストが送った本文を、そのまま system\test_results.json に保存する
    # 入力: 結果の JSON  結果: { status: "success" }
    # 本文を読む部品は、失敗しても finally で必ず閉じる
    $reader = $null
    try {
        $reader = [System.IO.StreamReader]::new($request.InputStream, [System.Text.Encoding]::UTF8)
        $jsonBody = $reader.ReadToEnd()
        $testResultsPath = Join-Path $syncHash.PSScriptRoot "test_results.json"
        [System.IO.File]::WriteAllText($testResultsPath, $jsonBody, [System.Text.Encoding]::UTF8)
        Write-Host "Test results received and written to test_results.json" -ForegroundColor Green
        Write-JsonResponse $response @{ status = "success" }
    }
    finally {
        if ($null -ne $reader) { $reader.Dispose() }
    }
}

Register-ApiRoute "POST" "/api/system/cleanup-reports" {
    # 【古いレポートの手動削除】入力: { retentionDays } (省略すると設定の保存期間)
    # 結果: { status, deletedCount, freedMb, retentionDays, details }
    # 今のセッションのフォルダは Invoke-PurgeOldReports が残す
    $retDays = $syncHash.LogRetentionDays
    try {
        $payload = Read-JsonRequestBody $request
        if ($null -ne $payload -and $null -ne $payload.retentionDays) {
            $retDays = [int]$payload.retentionDays
        }
    }
    catch {}

    if ($retDays -le 0) { $retDays = 30 } # 手動クリーンアップで0の場合は安全のため30日以上前を対象
    $purgeRes = Invoke-PurgeOldReports -reportsDirectory $ReportsDir -retentionDays $retDays -activeSessionDir $syncHash.SessionDir
    Log-Audit -action "CLEANUP_REPORTS" -target "Reports" -details "Manual cleanup executed (Retention: $retDays days). Deleted $($purgeRes.DeletedCount) sessions, freed $($purgeRes.FreedMb) MB." -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
    Write-JsonResponse $response @{
        status        = "success"
        deletedCount  = $purgeRes.DeletedCount
        freedMb       = $purgeRes.FreedMb
        retentionDays = $retDays
        details       = $purgeRes.Details
    }
}

Register-ApiRoute "*" "/api/heartbeat" {
    # 【画面の接続の合図】画面が開いていることを知らせ、無通信での自動終了を防ぐ。入力: なし  結果: { status: "alive", time }
    $syncHash.HasClientConnected = $true
    $syncHash.LastClientActivity = [DateTime]::UtcNow
    Write-JsonResponse $response @{ status = "alive"; time = [DateTime]::UtcNow.ToString("o") }
}

Register-ApiRoute "POST" "/api/shutdown" {
    # reason=unload は「ブラウザを閉じた・再読み込みした」ときに自動で送られる合図
    # (「監視終了」ボタンからの明示的な終了には付かない)
    # 【監視の終了】終了の予約をするだけで、実際に止めるのは受付ループの先頭 (PendingShutdownTime を過ぎたとき)
    # 入力: ?reason=unload (ブラウザを閉じたときの合図、任意)
    # 結果: { status: "success", message, waitingForIperf } / 「画面を閉じても監視を続ける」設定で、閉じただけなら { status: "ignored" }
    $isUnloadSignal = ($request.QueryString["reason"] -eq "unload")
    if ($isUnloadSignal -and $syncHash.AutoShutdownOnDisconnect -ne $true) {
        # 画面を閉じても監視は続ける (標準)。閉じた時刻だけ残し、しばらく画面が戻らなければ、黒い画面に続いていることを出す
        # (出すのは Server.ps1 の、終わりの合図を見張るスレッド)
        $syncHash.ScreenClosedUtc = [DateTime]::UtcNow
        Write-JsonResponse $response @{ status = "ignored"; message = "Keep monitoring after the screen is closed" }
    }
    else {
        $syncHash.PendingShutdown = $true
        # ページの再読み込み (F5) でも送られてくるため、すぐには止めず 10 秒待つ (その間に画面から通信があれば取り消す)
        # 以前は 2 秒で、PC が重いときなどは再読み込みが間に合わず監視ごと終了していた
        $waitSec = if ($isUnloadSignal) { 10 } else { 2 }
        # 「監視終了」ボタンからの終了は、画面の定期通信が来ても取り消さない
        if (-not $isUnloadSignal) { $syncHash.PendingShutdownForced = $true }
        $syncHash.PendingShutdownTime = [DateTime]::UtcNow.AddSeconds($waitSec)
        # UDP の計測中なら、画面に完了を待つことを伝える (完了後にサーバー側のログをダウンロードするため)
        $waitingForIperf = [bool]($syncHash.IperfState.Running -and $syncHash.IperfState.IsUdp)
        Write-JsonResponse $response @{ status = "success"; message = "Shutdown initiated"; waitingForIperf = $waitingForIperf }
        Write-Host "Shutdown signal received from browser." -ForegroundColor Yellow
    }
}

Register-ApiRoute "GET" "/api/health" {
    # 【死活確認】Watchdog が定期的に呼び、サーバーと Ping の処理が動いているかを確かめる
    # 入力: なし  結果: 正常なら 200、Ping の処理が止まっていれば 503。どちらも本文に状態を入れる
    # 変更するときの注意: この API だけは合言葉なしで呼べるので、パスワードなどの秘密の情報を足さないこと
    $nowUtc = [DateTime]::UtcNow
    $uptimeSec = if ($syncHash.StartTime) { [int]($nowUtc - $syncHash.StartTime).TotalSeconds } else { 0 }
    $hasPingLoop = ($null -ne $syncHash.LastPingLoopUtc)
    $lastPing = if ($hasPingLoop) { $syncHash.LastPingLoopUtc } else { $nowUtc }
    $pingAgeSec = if (-not $hasPingLoop -or $uptimeSec -lt 10) { 0.0 } else { [math]::Round(($nowUtc - $lastPing).TotalSeconds, 1) }
    
    # 起動後60秒以上経過していて、かつPingループが45秒以上止まっていれば異常
    $isHealthy = $true
    $msg = "OK"
    if ($syncHash.StartTime -and ($nowUtc - $syncHash.StartTime).TotalSeconds -ge 60.0) {
        if (-not $hasPingLoop -or $pingAgeSec -gt 45.0) {
            $isHealthy = $false
            $msg = "Ping runspace loop unresponsive (last seen: ${pingAgeSec}s ago)"
        }
    }

    $healthData = @{
        status           = if ($isHealthy) { "ok" } else { "unhealthy" }
        message          = $msg
        timestamp        = $nowUtc.ToString("o")
        uptimeSec        = $uptimeSec
        monitoredDevices = if ($syncHash.Devices) { $syncHash.Devices.Count } else { 0 }
        lastPingLoopUtc  = $lastPing.ToString("o")
        pingAgeSec       = $pingAgeSec
        # 最後にログを保存できてからの秒数 (ドライブの書き込みが止まっていないかの目安)
        diskWriteAgeSec  = if ($syncHash.LastDiskWriteUtc) { [math]::Round(($nowUtc - $syncHash.LastDiskWriteUtc).TotalSeconds, 1) } else { $null }
        sessionDir       = $syncHash.SessionDir
        sessionTimestamp = $syncHash.SessionTimestamp
    }
    $statusCode = if ($isHealthy) { 200 } else { 503 }
    Write-JsonResponse $response $healthData $statusCode
}

Register-ApiRoute "GET" "/api/system/prerequisites" {
    # 【動作に必要なものの確認】入力: なし  結果: Test-SystemPrerequisites の診断結果
    $projRoot = Resolve-Path (Join-Path $ServerRoot "..")
    $diag = Test-SystemPrerequisites -projectRoot $projRoot
    Write-JsonResponse $response $diag
}

Register-ApiRoute "POST" "/api/system/install-module" {
    # 【PowerShell モジュールのインストール】入力: { module } (省略すると SNMP)  結果: { status, message } / 失敗は 500
    # 別スレッドにしていないので、インストールが終わるまで他の API は待たされる
    $payload = Read-JsonRequestBody $request
    $modName = if ($payload.module) { [string]$payload.module } else { "SNMP" }
    
    Write-Host "Installing PowerShell module '$modName' via API request..." -ForegroundColor Yellow
    $installRes = Install-PrerequisiteModule -moduleName $modName
    
    if ($installRes.success) {
        if ($modName -eq "SNMP") {
            try {
                $snmpModule = Get-Module -ListAvailable SNMP | Select-Object -First 1
                if ($snmpModule) {
                    Import-Module $snmpModule.Path -ErrorAction SilentlyContinue
                    $mDir = Split-Path $snmpModule.Path
                    $dPath = Join-Path $mDir "SharpSnmpLib.dll"
                    if (Test-Path $dPath) { Add-Type -Path $dPath -ErrorAction SilentlyContinue }
                }
            }
            catch {}
        }
        Log-Audit -action "MODULE_INSTALL" -target $modName -details "Installed PowerShell module: $modName" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
        Write-JsonResponse $response @{ status = "success"; message = "Module '$modName' successfully installed" }
    }
    else {
        Write-JsonResponse $response @{ error = $installRes.error } 500
    }
}
