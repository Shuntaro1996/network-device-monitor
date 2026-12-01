# ==============================================================================
# api\Settings.ps1 - アプリの設定 (config.json) の読み書き・書き出し・取り込み、通知のテスト、設定の控えからの復元
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (設定の画面) から呼ばれる API の処理です。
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

Register-ApiRoute "GET" "/api/config" {
    # 【設定の読み出し】入力: なし  結果: 今の設定の一覧
    # メールのパスワードは本物を返さず、設定済みなら "********" を返す。保存のときに "********" が届けば「変更なし」と判断する
    Write-JsonResponse $response @{ 
        pollInterval             = $syncHash.PollInterval
        pingDataSize             = $syncHash.PingDataSize
        loggingEnabled           = $syncHash.LoggingEnabled
        highFreqTargetIps        = $syncHash.HighFreqTargetIps
        outageThresh1Ms          = $syncHash.OutageThresh1Ms
        outageThresh2Ms          = $syncHash.OutageThresh2Ms
        latencyThreshMs          = $syncHash.LatencyThreshMs
        latencyWarningMs         = $syncHash.LatencyWarningMs
        consecutiveFailThresh    = $syncHash.ConsecutiveFailThresh
        lossWarningThreshPercent = $syncHash.LossWarningThreshPercent
        jitterWarningThreshMs    = $syncHash.JitterWarningThreshMs
        logRetentionDays         = $syncHash.LogRetentionDays
        webhookUrl               = $syncHash.WebhookUrl
        webhookEnabled           = $syncHash.WebhookEnabled
        webhookOfflineOnly       = $syncHash.WebhookOfflineOnly
        soundEnabled             = $syncHash.SoundEnabled
        soundVolume              = $syncHash.SoundVolume
        emailEnabled             = $syncHash.EmailEnabled
        smtpHost                 = $syncHash.SmtpHost
        smtpPort                 = $syncHash.SmtpPort
        smtpSsl                  = $syncHash.SmtpSsl
        smtpUser                 = $syncHash.SmtpUser
        smtpPass                 = if ($syncHash.SmtpPass) { "********" } else { "" }
        smtpFrom                 = $syncHash.SmtpFrom
        smtpTo                   = $syncHash.SmtpTo
        syslogEnabled            = $syncHash.SyslogEnabled
        syslogPort               = $syncHash.SyslogPort
        trapPort                 = $syncHash.TrapPort
        sslWarnDays              = $syncHash.SslWarnDays
        uiMode                   = $syncHash.UiMode
        bwThreshMbps             = $syncHash.BwThreshMbps
        enableParentSuppression  = $syncHash.EnableParentSuppression
        groupFrames              = $syncHash.GroupFrames   # 構成図のグループの枠を、手で決めた大きさ
        # 画面 (ブラウザー) を閉じたら監視も終わるか。環境変数で決められているときは、その名前も返す (画面で変えられないことを示すため)
        autoShutdownOnDisconnect = [bool]$syncHash.AutoShutdownOnDisconnect
        autoShutdownEnvName      = "$($syncHash.AutoShutdownEnvName)"
    }
}

Register-ApiRoute "POST" "/api/topology/group-frames" {
    # 【構成図のグループの枠の大きさの保存】
    # 入力: { frames: [{ name: "グループ名", x, y, w, h }, ...] }  (手で大きさを決めた枠の全部。送らなかったグループは自動の大きさに戻る)
    #        空の [] を送ると、すべての枠が自動の大きさに戻る (「階層ツリー整列」のとき)
    #        前の版の形 ({ frames: { "グループ名": {...} } }) も受け取れる
    # 結果: 成功なら { status: "success", groupFrames } / 本文の形が違うとき 400 / 保存に失敗したら 500
    # なぜ全部を送る形か: 1 つずつ足す形だと、グループの名前を変えたあとの古い枠が残り続けるため。
    #   画面が今のグループの枠だけを送り直すので、古い枠は自然に消える。
    # なぜ配列か: 大文字と小文字だけが違うグループ名 ("Office" と "office") があると、グループ名をキーにした JSON は
    #   PowerShell 5.1 で読めず (同じ名前が 2 つあるとみなされる)、それからはどの枠の保存も 400 で失敗していた。
    # 変更するときの注意: 値の確かめは ConvertTo-GroupFrameList (Server.ps1) で行う。ここで値をそのまま使わないこと
    $payload = try { Read-JsonRequestBody $request } catch { $null }
    if ($null -eq $payload -or $null -eq $payload.PSObject.Properties['frames'] -or $null -eq $payload.frames) {
        Write-JsonResponse $response @{ status = "error"; error = "frames がありません" } 400
        continue
    }
    $syncHash.GroupFrames = ConvertTo-GroupFrameList $payload.frames
    try {
        Save-ConfigJsonSafely (New-ConfigSaveObject)
        Write-JsonResponse $response @{ status = "success"; groupFrames = $syncHash.GroupFrames }
    }
    catch {
        Write-Host "Failed to save group frames to config.json: $_" -ForegroundColor Red
        # 動いているサーバーには反映済み。元に戻るのは再起動のあと
        Write-JsonResponse $response @{ status = "error"; error = "枠の大きさを config.json に保存できませんでした。再起動すると元に戻ります。" } 500
    }
}

Register-ApiRoute "POST" "/api/config" {
    # 【設定の保存】届いた項目だけを動作中の設定に反映し、config.json に保存する
    # 入力: 変更する設定の項目 (送らなかった項目は今の値のまま)
    # 結果: 成功なら status = "success" と今の設定 / 保存に失敗したら 500 と理由。その場合も動作中の設定は新しいまま
    # 数値は範囲を確かめ、範囲外の値は捨てる項目と、範囲内に丸める項目がある。どちらかは項目ごとのコードを見ること
    # 変更するときの注意: 項目を増やすときは、GET の応答・下の $configObj・起動時の読み込み (Import-ConfigToSyncHash) も合わせて直す
    $payload = Read-JsonRequestBody $request

    if ($null -ne $payload.pollInterval) {
        # マイナスは「監視一時停止」の意味なのでそのまま。0.1秒未満・1時間超は範囲内に丸める
        $v = [int]$payload.pollInterval
        if ($v -gt 0) { $v = [math]::Min(3600000, [math]::Max(100, $v)) }
        $syncHash.PollInterval = $v
    }
    if ($null -ne $payload.pingDataSize) {
        # Ping で送れるデータは最大 65,500 バイト。超えると全機器の Ping が失敗し「全台オフライン」になる
        $syncHash.PingDataSize = [math]::Min(65500, [math]::Max(0, [int]$payload.pingDataSize))
    }
    if ($null -ne $payload.loggingEnabled) {
        $syncHash.LoggingEnabled = [bool]$payload.loggingEnabled
    }
    if ($null -ne $payload.highFreqTargetIps) {
        $rawIps = [string]$payload.highFreqTargetIps
        $parts = $rawIps.Split(',')
        $safeList = [System.Collections.Generic.List[string]]::new(2)
        foreach ($p in $parts) {
            $trimmed = $p.Trim()
            if ($trimmed -match '^\d{1,3}(\.\d{1,3}){3}$') {
                $safeList.Add($trimmed)
                if ($safeList.Count -ge 2) { break }
            }
        }
        $syncHash.HighFreqTargetIps = [string]::Join(',', $safeList.ToArray())
    }
    if ($null -ne $payload.outageThresh1Ms) {
        $v = [int]$payload.outageThresh1Ms
        if ($v -ge 100 -and $v -le 60000) { $syncHash.OutageThresh1Ms = $v }
    }
    if ($null -ne $payload.outageThresh2Ms) {
        $v = [int]$payload.outageThresh2Ms
        if ($v -ge 100 -and $v -le 600000) { $syncHash.OutageThresh2Ms = $v }
    }
    if ($null -ne $payload.latencyThreshMs) {
        $v = [int]$payload.latencyThreshMs
        if ($v -ge 1 -and $v -le 10000) { $syncHash.LatencyThreshMs = $v }
    }
    if ($null -ne $payload.latencyWarningMs) {
        $v = [int]$payload.latencyWarningMs
        if ($v -ge 1 -and $v -le 10000) { $syncHash.LatencyWarningMs = $v }
    }
    if ($null -ne $payload.consecutiveFailThresh) {
        $v = [int]$payload.consecutiveFailThresh
        if ($v -ge 1 -and $v -le 20) { $syncHash.ConsecutiveFailThresh = $v }
    }
    if ($null -ne $payload.lossWarningThreshPercent) {
        $v = [double]$payload.lossWarningThreshPercent
        if ($v -ge 0.1 -and $v -le 100.0) { $syncHash.LossWarningThreshPercent = $v }
    }
    if ($null -ne $payload.jitterWarningThreshMs) {
        $v = [double]$payload.jitterWarningThreshMs
        if ($v -ge 0.1 -and $v -le 1000.0) { $syncHash.JitterWarningThreshMs = $v }
    }
    if ($null -ne $payload.logRetentionDays) {
        $v = [int]$payload.logRetentionDays
        if ($v -ge 0 -and $v -le 365) {
            $retentionChanged = ($syncHash.LogRetentionDays -ne $v)
            $syncHash.LogRetentionDays = $v
            # 古いレポートの削除はフォルダ全体を調べるので時間がかかる。設定を保存するたび (画面の操作ごと) に
            # 実行すると画面全体が止まるため、保存期間が変わったときだけ実行する (普段の削除は 6 時間ごとの定期メンテナンスで行う)
            if ($v -gt 0 -and $retentionChanged) {
                try { Invoke-PurgeOldReports -reportsDirectory $ReportsDir -retentionDays $v -activeSessionDir $syncHash.SessionDir | Out-Null } catch {}
            }
        }
    }
    if ($null -ne $payload.webhookUrl) {
        $syncHash.WebhookUrl = [string]$payload.webhookUrl
    }
    if ($null -ne $payload.webhookEnabled) {
        $syncHash.WebhookEnabled = [bool]$payload.webhookEnabled
    }
    if ($null -ne $payload.webhookOfflineOnly) {
        $syncHash.WebhookOfflineOnly = [bool]$payload.webhookOfflineOnly
    }
    if ($null -ne $payload.soundEnabled) {
        $syncHash.SoundEnabled = [bool]$payload.soundEnabled
    }
    if ($null -ne $payload.soundVolume) {
        $syncHash.SoundVolume = [math]::Min(1.0, [math]::Max(0.0, [double]$payload.soundVolume))
    }

    if ($null -ne $payload.emailEnabled) { $syncHash.EmailEnabled = [bool]$payload.emailEnabled }
    if ($null -ne $payload.smtpHost) { $syncHash.SmtpHost = [string]$payload.smtpHost }
    if ($null -ne $payload.smtpPort) {
        $v = [int]$payload.smtpPort
        if ($v -ge 1 -and $v -le 65535) { $syncHash.SmtpPort = $v }
    }
    if ($null -ne $payload.smtpSsl) { $syncHash.SmtpSsl = [bool]$payload.smtpSsl }
    if ($null -ne $payload.smtpUser) { $syncHash.SmtpUser = [string]$payload.smtpUser }
    if ($null -ne $payload.smtpPass -and [string]$payload.smtpPass -ne "********") { $syncHash.SmtpPass = [string]$payload.smtpPass }
    if ($null -ne $payload.smtpFrom) { $syncHash.SmtpFrom = [string]$payload.smtpFrom }
    if ($null -ne $payload.smtpTo) { $syncHash.SmtpTo = [string]$payload.smtpTo }

    if ($null -ne $payload.syslogEnabled) { $syncHash.SyslogEnabled = [bool]$payload.syslogEnabled }
    if ($null -ne $payload.syslogPort) {
        # 範囲外のポート番号だと Syslog の受信が始められなくなるため、1〜65535 のときだけ反映する
        $v = [int]$payload.syslogPort
        if ($v -ge 1 -and $v -le 65535) { $syncHash.SyslogPort = $v }
    }
    if ($null -ne $payload.trapPort) {
        $v = [int]$payload.trapPort
        if ($v -ge 1 -and $v -le 65535) { $syncHash.TrapPort = $v }
    }
    if ($null -ne $payload.sslWarnDays) {
        $v = [int]$payload.sslWarnDays
        if ($v -ge 1 -and $v -le 3650) { $syncHash.SslWarnDays = $v }
    }
    if ($null -ne $payload.uiMode) { $syncHash.UiMode = [string]$payload.uiMode }
    if ($null -ne $payload.bwThreshMbps) {
        $v = [double]$payload.bwThreshMbps
        if ($v -gt 0) { $syncHash.BwThreshMbps = $v }
    }
    if ($null -ne $payload.enableParentSuppression) {
        $syncHash.EnableParentSuppression = [bool]$payload.enableParentSuppression
    }
    # 画面を閉じたときの動き。すぐに反映される (環境変数で決められているときは、config.json に書くだけで、今の動きは変えない)
    if ($null -ne $payload.autoShutdownOnDisconnect) { Set-AutoShutdownSetting $payload.autoShutdownOnDisconnect }

    Log-Audit -action "CONFIG_UPDATE" -target "System" -details "System configuration updated" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
    
    # ファイルへ保存してから応答する。保存の結果を画面に伝えるため
    # (以前は保存の前に成功を返していたので、保存に失敗しても画面は「保存しました」のままだった)
    $configSaved = $true
    # Save to file for persistence (DPAPI暗号化適用)
    try {
        # config.json に書く内容は、動作中の設定から作り直す (New-ConfigSaveObject は Server.ps1 にある)。
        # 構成図の枠の大きさの保存と同じ関数を使うので、どちらで保存しても項目が消えない
        # 変更前の config.json をスナップショットに退避してから、一時ファイル経由で安全に置き換える
        Save-ConfigJsonSafely (New-ConfigSaveObject)
    }
    catch {
        $configSaved = $false
        Write-Host "Failed to save config.json: $_" -ForegroundColor Red
        try { [System.IO.File]::AppendAllText((Join-Path $ServerRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Failed to save config.json: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
    }
    if ($configSaved) {
        # 保存後の設定を返す (メールの設定など、一部の項目は含まない)
        Write-JsonResponse $response @{ 
            status                  = "success"
            pollInterval            = $syncHash.PollInterval
            pingDataSize            = $syncHash.PingDataSize
            loggingEnabled          = $syncHash.LoggingEnabled
            highFreqTargetIps       = $syncHash.HighFreqTargetIps
            outageThresh1Ms         = $syncHash.OutageThresh1Ms
            outageThresh2Ms         = $syncHash.OutageThresh2Ms
            latencyThreshMs         = $syncHash.LatencyThreshMs
            latencyWarningMs        = $syncHash.LatencyWarningMs
            consecutiveFailThresh   = $syncHash.ConsecutiveFailThresh
            logRetentionDays        = $syncHash.LogRetentionDays
            webhookUrl              = $syncHash.WebhookUrl
            webhookEnabled          = $syncHash.WebhookEnabled
            webhookOfflineOnly      = $syncHash.WebhookOfflineOnly
            soundEnabled            = $syncHash.SoundEnabled
            soundVolume             = $syncHash.SoundVolume
            emailEnabled            = $syncHash.EmailEnabled
            syslogEnabled           = $syncHash.SyslogEnabled
            uiMode                  = $syncHash.UiMode
            bwThreshMbps            = $syncHash.BwThreshMbps
            enableParentSuppression = $syncHash.EnableParentSuppression
            autoShutdownOnDisconnect = [bool]$syncHash.AutoShutdownOnDisconnect
        }
    }
    else {
        # 動いているサーバーには反映済みなので、そのことも伝える (元に戻るのは再起動のあと)
        Write-JsonResponse $response @{ status = "error"; error = "設定をファイル (config.json) に保存できませんでした。今は新しい設定で動いていますが、再起動すると元に戻ります。詳しくは system\debug.log を確認してください。" } 500
    }
}

Register-ApiRoute "GET" "/api/config/export" {
    # One-click full backup JSON (devices + config + positions)
    # 【設定と機器一覧のバックアップの書き出し】config.json と devices.json を 1 つのファイルにまとめてダウンロードさせる
    # 入力: なし  結果: { version, exportDate, systemConfig, devices } のファイル
    # パスワードは保存されている暗号化された形のまま入る。暗号化はこの PC のこのユーザーに結び付くので、別の PC では復号できない
    if (Test-Path -LiteralPath $devicesFileJson) {
        $rawDev = [System.IO.File]::ReadAllText($devicesFileJson, [System.Text.Encoding]::UTF8)
        $devicesJsonContent = if (-not [string]::IsNullOrWhiteSpace($rawDev)) { $rawDev | ConvertFrom-Json } else { @() }
    }
    else {
        $devicesJsonContent = @()
    }

    if (Test-Path -LiteralPath $configFileJson) {
        $rawCfg = [System.IO.File]::ReadAllText($configFileJson, [System.Text.Encoding]::UTF8)
        $configJsonContent = if (-not [string]::IsNullOrWhiteSpace($rawCfg)) { $rawCfg | ConvertFrom-Json } else { @{} }
    }
    else {
        $configJsonContent = @{}
    }
    
    # 読み込んだ配列をそのまま ConvertTo-Json すると、PowerShell 5.1 では機器一覧が
    # {"value":[...],"Count":N} という形で書き出され、復元時に機器が1台も戻らなかった。
    # そのため、機器一覧と設定は元のJSONをそのまま組み立てて出力する
    $devText = if ($null -ne $devicesJsonContent) { ConvertTo-Json -InputObject @($devicesJsonContent | ForEach-Object { $_ }) -Depth 10 } else { "[]" }
    if (@($devicesJsonContent).Count -eq 0) { $devText = "[]" }
    $cfgText = if ($null -ne $configJsonContent) { ConvertTo-Json -InputObject $configJsonContent -Depth 10 } else { "{}" }
    $exportJson = "{`r`n  `"version`": `"2.0`",`r`n  `"exportDate`": `"$((Get-Date).ToString("yyyy-MM-dd HH:mm:ss"))`",`r`n  `"systemConfig`": $cfgText,`r`n  `"devices`": $devText`r`n}"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($exportJson)
    $fileName = "NetworkMonitor_Backup_" + (Get-Date -Format "yyyyMMdd_HHmmss") + ".json"
    
    $response.ContentType = "application/json; charset=utf-8"
    $response.Headers.Add("Content-Disposition", "attachment; filename=`"$fileName`"")
    $response.ContentLength64 = $bytes.Length
    $response.OutputStream.Write($bytes, 0, $bytes.Length)
    $response.OutputStream.Close()
    # 応答は閉じ終えたので、次の要求の受付へ進む
    continue
}

Register-ApiRoute "POST" "/api/config/import" {
    # Restore from full backup JSON
    # 【バックアップからの復元】書き出したファイルから、設定と機器一覧を戻す
    # 入力: { systemConfig, devices } のどちらか、または両方
    # 結果: 成功時は message 付き / どちらも無いとき 400
    #       / 機器の一覧に登録できない行が 1 行でもあるとき 400 { error: 理由の文, invalidRows: [...] }。このときは設定も機器も何も変えない
    # 機器一覧は入れ替えになる。ただし機器が 1 台も無ければ、今の機器一覧はそのまま残す
    # 日本語のメッセージが Base64 になっているのは、文字コードの問題を避けるための以前からの書き方
    $payload = Read-JsonRequestBody $request

    if ($null -ne $payload -and ($null -ne $payload.devices -or $null -ne $payload.systemConfig)) {
        # 以前のバージョンで書き出したバックアップは機器一覧が {"value":[...]} で包まれているので取り出す
        $importDevices = $payload.devices
        if ($null -ne $importDevices -and $null -ne $importDevices.PSObject.Properties['value']) { $importDevices = $importDevices.value }
        $importDevices = @($importDevices | Where-Object { $null -ne $_ })

        # 0. 機器の一覧を先に確かめる。1 行でも登録できない行があれば、設定も含めて何も変えずに断る
        #    (設定だけ戻って機器は戻らない、という半端な状態にしないため)
        $deviceProblems = Get-DeviceListProblems $importDevices
        if ($deviceProblems.Count -gt 0) {
            Write-JsonResponse $response @{ error = (New-DeviceListProblemMessage $deviceProblems); invalidRows = $deviceProblems } 400
            continue
        }

        # 1. Restore config.json if present
        #    設定には IP のない機器 (ハブ、systemConfig.hubs) も入っている。Import-ConfigToSyncHash が読み込み、
        #    下の Save-ConfigJsonSafely で config.json に書く。ハブの項目が無い古いバックアップなら、今のハブをそのまま残す
        if ($null -ne $payload.systemConfig) {
            $cfg = $payload.systemConfig
            # 起動時と同じ全項目を反映する (以前はメール・Syslog・警告しきい値・親機器抑制などが反映されず、
            # ファイルにだけ書かれて次の設定保存で失われていた)
            Import-ConfigToSyncHash $cfg

            # ファイルには、届いた内容そのものではなく、反映したあとの動作中の設定 (New-ConfigSaveObject) を書く。
            # なぜか: 古いバックアップには、あとから増えた項目 (構成図の枠の大きさ groupFrames など) が無い。
            #   Import-ConfigToSyncHash は無い項目を今の値のまま残すので、届いた内容をそのまま書くと、
            #   画面には今の枠が出ているのに、ファイルには枠が無い状態になり、再起動すると枠が消えていた。
            #   動作中の設定から書けば、画面とファイルの中身がそろう (通常の設定の保存と同じ書き方)
            Save-ConfigJsonSafely (New-ConfigSaveObject) -AlwaysSnapshot
        }

        # 2. Restore devices.json if present
        # 入れ替えの処理 (途中で失敗したときの巻き戻し・統計を引き継ぐかどうか) は Server.ps1 の Import-DeviceListToSyncHash にある
        if ($importDevices.Count -gt 0) {
            $importResult = Import-DeviceListToSyncHash -Items $importDevices
            if ($importResult.ok) { Save-DevicesJson }
        }
        Write-JsonResponse $response @{ status = "success"; message = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String("6Kit5a6a44Go5qmf5Zmo5oOF5aCx44KS5q2j5bi444Gr5b6p5YWD44GX44G+44GX44Gf44CC")) }
    }
    else {
        Write-JsonResponse $response @{ error = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String("54Sh5Yq544Gq44OQ44OD44Kv44Ki44OD44OX44OV44Kh44Kk44Or5b2i5byP44Gn44GZ44CC")) } 400
    }
}

Register-ApiRoute "POST" "/api/webhook/test" {
    # Test Webhook endpoint (Async ThreadPool execution)
    # 【Webhook のテスト送信】入力: { url } (省略すると保存済みの URL)  結果: 成功 / URL が無いとき 400 / 送信に失敗したら 500
    # 外部のサービスの応答を待つので、別スレッドで送る
    $payload = Read-JsonRequestBody $request
    $targetUrl = if ($payload.url) { [string]$payload.url } else { $syncHash.WebhookUrl }
    
    if ([string]::IsNullOrWhiteSpace($targetUrl)) {
        Write-JsonResponse $response @{ error = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String("V2ViaG9vayBVUkwg44GM6Kit5a6a44GV44KM44Gm44GE44G+44Gb44KT44CC")) } 400
    }
    else {
        $respRef = $response
        $urlRef = $targetUrl
        Start-BackgroundScript -ArgumentList @($respRef, $urlRef) -ScriptBlock {
            param($respRef, $urlRef)
            try {
                Send-WebhookNotification -url $urlRef -deviceName "システム監視マネージャー" -ip "127.0.0.1" -eventType "test" -details ([System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String("44OG44K544OI6YCa55+l44GM5q2j5bi444Gr5Y+X5L+h44GV44KM44G+44GX44Gf44CC"))) -ThrowOnError   # 失敗したら catch へ (以前は失敗しても「送信しました」と表示されていた)
                Write-JsonResponse $respRef @{ status = "success"; message = "Webhook テスト通知を送信しました。" }
            }
            catch {
                Write-JsonResponse $respRef @{ error = "送信失敗: $($_.Exception.Message)" } 500
            }
        }
        continue
    }
}

Register-ApiRoute "POST" "/api/email/test" {
    # 【テストメールの送信】画面に入力中の値で試せるようにする。送らなかった項目は保存済みの値を使う
    # パスワードが "********" のときは、画面が本物を持っていないので保存済みの値を使う
    # 結果: 成功 { status, message } / 失敗は 500。外部のメールサーバーの応答を待つので別スレッドで送る
    $payload = Read-JsonRequestBody $request
    
    $sHost = if ($payload.smtpHost) { [string]$payload.smtpHost } else { $syncHash.SmtpHost }
    $sPort = if ($null -ne $payload.smtpPort) { [int]$payload.smtpPort } else { $syncHash.SmtpPort }
    $sSsl = if ($null -ne $payload.smtpSsl) { [bool]$payload.smtpSsl } else { $syncHash.SmtpSsl }
    $sUser = if ($payload.smtpUser) { [string]$payload.smtpUser } else { $syncHash.SmtpUser }
    $sPass = if ($payload.smtpPass -and [string]$payload.smtpPass -ne "********") { [string]$payload.smtpPass } else { $syncHash.SmtpPass }
    $sFrom = if ($payload.smtpFrom) { [string]$payload.smtpFrom } else { $syncHash.SmtpFrom }
    $sTo = if ($payload.smtpTo) { [string]$payload.smtpTo } else { $syncHash.SmtpTo }
    $clientIp = $request.RemoteEndPoint.Address.ToString()
    $repDir = $ReportsDir
    $respRef = $response

    try {
        Start-BackgroundScript -ArgumentList @($respRef, $sHost, $sPort, $sSsl, $sUser, $sPass, $sFrom, $sTo, $clientIp, $repDir) -ScriptBlock {
            param($respRef, $sHost, $sPort, $sSsl, $sUser, $sPass, $sFrom, $sTo, $clientIp, $repDir)
            try {
                $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                $subj = "【テスト通知】ネットワーク機器監視システム (SMTPテスト)"
                $body = "これはネットワーク機器監視システムからのテスト通知メールです。`n送信日時: $ts`n正常にSMTPメールサーバーと通信できています。"
                
                # -Detailed で失敗の理由も受け取り、画面に出す (何を直せばよいかがわかるように)
                $sent = Send-EmailNotification -smtpHost $sHost -smtpPort $sPort -useSsl $sSsl -smtpUser $sUser -smtpPass $sPass -from $sFrom -to $sTo -subject $subj -body $body -Detailed
                if ($sent.Ok) {
                    Log-Audit -action "EMAIL_TEST" -target $sTo -details "Test email sent successfully via $sHost" -clientIp $clientIp -reportsDirectory $repDir
                    Write-JsonResponse $respRef @{ status = "success"; message = "Test email sent successfully" }
                }
                else {
                    Write-JsonResponse $respRef @{ error = "メールを送れませんでした: $($sent.Error)" } 500
                }
            }
            catch {
                Write-JsonResponse $respRef @{ error = "Email test error: $($_.Exception.Message)" } 500
            }
            finally {
                $sPass = $null
            }
        }
        continue
    }
    finally {
        $sPass = $null
        $payload = $null
    }
}

Register-ApiRoute "GET" "/api/snapshots/list" {
    # 【設定の控えの一覧】自動で残した config.json / devices.json の控えを返す。入力: なし  結果: { snapshots: [...] }
    # @() で囲むのは、0 件・1 件のときも配列として返すため。囲まないと、PowerShell は 0 件を空、1 件を中身だけにするので、
    # 画面が一覧として読めず「スナップショット取得エラー」になっていた
    $snapshots = @(Get-ConfigSnapshots -backupDir $syncHash.BackupDir)
    Write-JsonResponse $response @{ snapshots = $snapshots }
}

Register-ApiRoute "POST" "/api/snapshots/restore" {
    # 【設定の控えからの復元】ファイルを控えの内容に戻し、動作中の設定にも読み込み直す
    # 入力: { fileName }
    # 結果: { status, message, restoredFile }
    #       / fileName が無いとき 400
    #       / 機器一覧の控えに登録できない行があるとき 400 { error: 理由の文, invalidRows }。このときはファイルも何も変えない
    #       / 復元に失敗したら 500
    # 機器一覧の控え: 書き戻す前に中身を確かめ (Read-ConfigSnapshot → Get-DeviceListProblems)、
    #   問題が無ければ書き戻して、一覧の取り込みと同じ処理 (Import-DeviceListToSyncHash) で入れ替える。
    #   入れ替えの途中で失敗したら、動作中の一覧は元に戻るので、ファイルも動作中の一覧で書き直してそろえる。
    # 設定の控え: 書き戻して読み込み直したあと、動作中の設定 (New-ConfigSaveObject) でファイルを書き直す。
    #   古い控えに無い項目 (構成図の枠の大きさなど) は今の値のまま残るので、それもファイルに書いて、画面とファイルをそろえる
    #   (以前は控えの内容のままで、再起動すると枠が消えていた)
    # 注意: 設定の読み込み直しに失敗しても、成功を返す。その場合は再起動で反映される
    $payload = Read-JsonRequestBody $request
    if ($null -eq $payload.fileName) {
        Write-JsonResponse $response @{ error = "fileName is required" } 400
    }
    else {
        # 機器一覧の控えなら、書き戻す前に中身を確かめる (読めない控えは、下の Restore-ConfigSnapshot がエラーを返す)
        $snap = Read-ConfigSnapshot -snapshotFileName $payload.fileName -backupDir $syncHash.BackupDir
        $snapDevices = $null
        if ($snap.success -and $snap.targetFileName -eq "devices.json") {
            $snapDevices = @($snap.data | Where-Object { $null -ne $_ })
            $snapProblems = Get-DeviceListProblems $snapDevices
            if ($snapProblems.Count -gt 0) {
                Write-JsonResponse $response @{ error = (New-DeviceListProblemMessage $snapProblems); invalidRows = $snapProblems } 400
                continue
            }
        }

        $res = Restore-ConfigSnapshot -snapshotFileName $payload.fileName -backupDir $syncHash.BackupDir -targetDir $ServerRoot
        $reloadError = $null
        if ($res.success) {
            if ($res.restoredFile -eq "devices.json" -and $null -ne $snapDevices) {
                try {
                    $null = Import-DeviceListToSyncHash -Items $snapDevices
                }
                catch {
                    # 動作中の一覧は取り込む前に戻っている。ファイルだけ控えの内容だと食い違うので、動作中の一覧で書き直す
                    $reloadError = $_.Exception.Message
                    try { Save-DevicesJson } catch {}
                }
            }
            if ($res.restoredFile -eq "config.json") {
                try {
                    $cfgJsonPath = Join-Path $ServerRoot "config.json"
                    if (Test-Path -LiteralPath $cfgJsonPath) {
                        $rawCfg = [System.IO.File]::ReadAllText($cfgJsonPath, [System.Text.Encoding]::UTF8)
                        if (-not [string]::IsNullOrWhiteSpace($rawCfg)) {
                            Import-ConfigToSyncHash ($rawCfg | ConvertFrom-Json)
                            Save-ConfigJsonSafely (New-ConfigSaveObject)
                        }
                    }
                }
                catch {}
            }
            Log-Audit -action "CONFIG_ROLLBACK" -target $payload.fileName -details "Restored configuration from snapshot: $($payload.fileName)" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
            if ($reloadError) {
                Write-JsonResponse $response @{ error = $reloadError } 500
            }
            else {
                Write-JsonResponse $response @{ status = "success"; message = "Restored from $($payload.fileName)"; restoredFile = $res.restoredFile }
            }
        }
        else {
            Write-JsonResponse $response @{ error = $res.error } 500
        }
    }
}
