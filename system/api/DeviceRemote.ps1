# ==============================================================================
# api\DeviceRemote.ps1 - 機器へのリモート操作 (コマンドの実行・ログの取得) と、機器の設定のバックアップ
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (機器の詳細の「リモート管理」と「設定バックアップ」) から呼ばれる API の処理です。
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

Register-ApiRoute "POST" "/api/device/remote-exec" {
    # 【機器でのコマンド実行・再起動】登録済みの機器に接続して、コマンドの実行か再起動を行う
    # 入力: { ip, action: "reboot" または "command", commandId, customCommand, timeoutSec (1〜300 秒、標準は 15) }
    # 結果: RemoteExec.psm1 の実行結果。入力や設定に問題があれば、status に理由を入れて 400 / 404 を返す
    # 手順: 入力の確認 → 登録済みの機器か → リモート設定があるか → 有効か → パスワードの復号 → 別スレッドで実行して応答
    # 変更するときの注意: 確認の手順は /api/device/fetch-log と同じ形なので、片方を直したらもう片方も確かめること
    # 本文が JSON として壊れていると Read-JsonRequestBody は例外を投げる。
    # そのままだと 500 (サーバーの内部エラー) になるので、$null にして下の「400 INVALID_REQUEST」の返答に回す
    $payload = try { Read-JsonRequestBody $request } catch { $null }
    $remoteCopy = $null
    $deviceArg = $null

    try {
        if ($null -eq $payload) {
            Write-JsonResponse $response @{ error = "Invalid JSON body"; success = $false; status = "INVALID_REQUEST" } 400
            continue
        }

        $ip = if ($payload.ip) { [string]$payload.ip.Trim() } else { "" }
        $action = if ($payload.action) { [string]$payload.action.Trim().ToLower() } else { "" }
        $commandId = if ($payload.commandId) { [string]$payload.commandId.Trim() } else { $null }
        $customCommand = if ($payload.customCommand) { [string]$payload.customCommand.Trim() } else { $null }
        # 数値でない値 ("abc" など) は [int] 変換で例外になるため TryParse で既定値に戻す
        $timeoutSec = 15
        $parsedTimeout = 0
        if ($null -ne $payload.timeoutSec -and [int]::TryParse([string]$payload.timeoutSec, [ref]$parsedTimeout) -and $parsedTimeout -gt 0 -and $parsedTimeout -le 300) { $timeoutSec = $parsedTimeout }

        if ([string]::IsNullOrWhiteSpace($ip)) {
            Write-JsonResponse $response @{ error = "Target IP address is required"; success = $false; status = "MISSING_IP" } 400
            continue
        }

        if ($action -ne "reboot" -and $action -ne "command") {
            Write-JsonResponse $response @{ error = "Invalid action: must be 'reboot' or 'command'"; success = $false; status = "INVALID_ACTION" } 400
            continue
        }

        # Verify device exists in monitoring list
        $deviceFound = $false
        if ($syncHash.Devices) {
            foreach ($d in $syncHash.Devices) {
                if ($d -eq $ip) { $deviceFound = $true; break }
            }
        }

        if (-not $deviceFound) {
            Write-JsonResponse $response @{ error = "Device '$ip' not found"; success = $false; status = "DEVICE_NOT_FOUND" } 404
            continue
        }

        # Check remote configuration
        $remoteCfg = if ($syncHash.Remote -and $syncHash.Remote.ContainsKey($ip)) { $syncHash.Remote[$ip] } else { $null }
        if ($null -eq $remoteCfg) {
            Write-JsonResponse $response @{ error = "Remote execution not configured for device '$ip'"; success = $false; status = "NOT_CONFIGURED" } 400
            continue
        }

        # Normalize to Hashtable immediately to support both PSCustomObject and Hashtable
        $remoteCopy = @{}
        if ($remoteCfg -is [System.Collections.IDictionary]) {
            foreach ($k in $remoteCfg.Keys) {
                $remoteCopy[$k] = $remoteCfg[$k]
            }
        }
        elseif ($null -ne $remoteCfg.PSObject) {
            foreach ($prop in $remoteCfg.PSObject.Properties) {
                $remoteCopy[$prop.Name] = $prop.Value
            }
        }

        $isEnabled = [bool]$(if ($remoteCopy.ContainsKey('enabled')) { $remoteCopy['enabled'] } else { $false })
        if (-not $isEnabled) {
            Write-JsonResponse $response @{ error = "Remote management is disabled for device '$ip'"; success = $false; status = "REMOTE_DISABLED" } 400
            continue
        }

        $deviceName = if ($syncHash.DeviceName -and $syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }

        # 復号するのは写しの $remoteCopy だけ。元の設定 ($syncHash.Remote) は暗号化したままにしておく
        if ($remoteCopy.ContainsKey('password') -and -not [string]::IsNullOrWhiteSpace($remoteCopy['password'])) {
            $remoteCopy['password'] = Unprotect-SecretString ([string]$remoteCopy['password'])
        }

        $deviceArg = @{
            ip     = $ip
            name   = $deviceName
            remote = $remoteCopy
        }

        # 時間のかかるリモート実行は別スレッドで行い、HTTP受付ループ（画面更新・Watchdog の死活確認）を止めない
        $clientIp = if ($request.RemoteEndPoint) { $request.RemoteEndPoint.Address.ToString() } else { "127.0.0.1" }
        $remoteExecModule = Join-Path $ServerRoot "modules\operations\RemoteExec.psm1"
        Start-BackgroundScript -ArgumentList @($response, $remoteExecModule, $deviceArg, $action, $commandId, $customCommand, $timeoutSec, $deviceName, $ip, $clientIp, $remoteCopy) -ScriptBlock {
            param($response, $remoteExecModule, $deviceArg, $action, $commandId, $customCommand, $timeoutSec, $deviceName, $ip, $clientIp, $remoteCopy)
            Import-Module $remoteExecModule -DisableNameChecking -ErrorAction SilentlyContinue
            try {
                $execResult = Invoke-RemoteDeviceCommand -Device $deviceArg -Action $action -CommandId $commandId -CustomCommand $customCommand -TimeoutSec $timeoutSec

                # 操作履歴 (Audit Log) 記録
                $auditAction = if ($action -eq "reboot") { "REMOTE_REBOOT" } else { "REMOTE_EXEC" }
                $auditDetails = "Device: $deviceName ($ip) | Action: $action | Command: $($execResult.command) | Status: $($execResult.status) | ExitCode: $($execResult.exitCode) | Duration: $($execResult.executionTimeMs)ms"
                Log-Audit -action $auditAction -target $ip -details $auditDetails -clientIp $clientIp -reportsDirectory $ReportsDir

                Write-JsonResponse $response $execResult 200
            }
            catch {
                $errDetails = $_.Exception.Message
                Log-Audit -action "REMOTE_ERROR" -target $ip -details "Error executing remote $action on $deviceName ($ip): $errDetails" -clientIp $clientIp -reportsDirectory $ReportsDir
                Write-JsonResponse $response @{
                    success         = $false
                    status          = "ERROR"
                    exitCode        = -1
                    target          = $ip
                    deviceName      = $deviceName
                    remoteType      = if ($remoteCopy -and $remoteCopy.ContainsKey('protocol')) { [string]$remoteCopy['protocol'] } else { "unknown" }
                    action          = $action
                    command         = ""
                    stdout          = ""
                    stderr          = "Server error during remote execution: $errDetails"
                    executionTimeMs = 0
                    timestamp       = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                } 500
            }
        }
        # 応答は別スレッドが返すので、ここでは閉じずに次の要求の受付へ進む
        continue
    }
    finally {
        # 【注意】ここでは $remoteCopy の中身（パスワードなど）を消さないこと。
        # $remoteCopy は「同じ入れ物」のまま別スレッド（Start-BackgroundScript）へ渡しており、
        # 上の continue でこの finally はすぐ動く。ここで中身を $null にすると、
        # 別スレッドが機器へつなぐ前にパスワードが消え、パスワードで入る機器では必ず失敗する。
        # 変数に $null を入れるだけなら入れ物は消えないので安全（このスレッドの参照を手放すだけ）。
        $remoteCopy = $null
        $deviceArg = $null
        $payload = $null
    }
}

Register-ApiRoute "POST" "/api/device/fetch-log" {
    # 【機器のログ取得】機器でログを見るコマンドを実行し、結果を画面に返して Reports\device_logs にも保存する
    # 入力: { ip, presetId または customCommand (command でも可), timeoutSec (1〜300 秒、標準は 20) }
    # 結果: { success, status, stdout, stderr, exitCode, truncated, lineCount, sizeBytes, logFileName など }
    # 失敗 (TIMEOUT / EXECUTION_FAILED) は 500 で返す。その場合も、そこまでの出力はファイルに保存している
    # 変更するときの注意: 確認の手順は /api/device/remote-exec と同じ形なので、片方を直したらもう片方も確かめること
    # 壊れた JSON は例外になるので、$null にして下の「400 INVALID_REQUEST」の返答に回す (remote-exec と同じ)
    $payload = try { Read-JsonRequestBody $request } catch { $null }
    $remoteCopy = $null
    $deviceArg = $null

    try {
        if ($null -eq $payload) {
            Write-JsonResponse $response @{ error = "Invalid JSON body"; success = $false; status = "INVALID_REQUEST" } 400
            continue
        }

        $ip = if ($payload.ip) { [string]$payload.ip.Trim() } else { "" }
        $presetId = if ($payload.presetId) { [string]$payload.presetId.Trim() } else { "" }
        $customCommand = if ($payload.customCommand) { [string]$payload.customCommand.Trim() } else { "" }
        if ([string]::IsNullOrWhiteSpace($customCommand) -and $payload.command) {
            $customCommand = [string]$payload.command.Trim()
        }
        # 数値でない値 ("abc" など) は [int] 変換で例外になるため TryParse で既定値に戻す
        $timeoutSec = 20
        $parsedTimeout = 0
        if ($null -ne $payload.timeoutSec -and [int]::TryParse([string]$payload.timeoutSec, [ref]$parsedTimeout) -and $parsedTimeout -gt 0 -and $parsedTimeout -le 300) { $timeoutSec = $parsedTimeout }

        if ([string]::IsNullOrWhiteSpace($ip)) {
            Write-JsonResponse $response @{ error = "Target IP address is required"; success = $false; status = "MISSING_IP" } 400
            continue
        }

        # Verify device exists in monitoring list
        $deviceFound = $false
        if ($syncHash.Devices) {
            foreach ($d in $syncHash.Devices) {
                if ($d -eq $ip) { $deviceFound = $true; break }
            }
        }

        if (-not $deviceFound) {
            Write-JsonResponse $response @{ error = "Device '$ip' not found"; success = $false; status = "DEVICE_NOT_FOUND" } 404
            continue
        }

        # Check remote configuration
        $remoteCfg = if ($syncHash.Remote -and $syncHash.Remote.ContainsKey($ip)) { $syncHash.Remote[$ip] } else { $null }
        if ($null -eq $remoteCfg) {
            Write-JsonResponse $response @{ error = "Remote execution not configured for device '$ip'"; success = $false; status = "NOT_CONFIGURED" } 400
            continue
        }

        # Normalize to Hashtable immediately to support both PSCustomObject and Hashtable
        $remoteCopy = @{}
        if ($remoteCfg -is [System.Collections.IDictionary]) {
            foreach ($k in $remoteCfg.Keys) {
                $remoteCopy[$k] = $remoteCfg[$k]
            }
        }
        elseif ($null -ne $remoteCfg.PSObject) {
            foreach ($prop in $remoteCfg.PSObject.Properties) {
                $remoteCopy[$prop.Name] = $prop.Value
            }
        }

        $isEnabled = [bool]$(if ($remoteCopy.ContainsKey('enabled')) { $remoteCopy['enabled'] } else { $false })
        if (-not $isEnabled) {
            Write-JsonResponse $response @{ error = "Remote management is disabled for device '$ip'"; success = $false; status = "REMOTE_DISABLED" } 400
            continue
        }

        $deviceName = if ($syncHash.DeviceName -and $syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
        $protocol = if ($remoteCopy.ContainsKey('protocol')) { [string]$remoteCopy['protocol'] } else { "ssh" }

        # Resolve command: if customCommand is non-empty use it; else find matching preset command
        # 実行するコマンドを決める。手入力を優先し、次に定型の一覧、最後にその機器に登録したコマンドの順に探す
        $resolvedCommand = ""
        if (-not [string]::IsNullOrWhiteSpace($customCommand)) {
            $resolvedCommand = $customCommand
        }
        elseif (-not [string]::IsNullOrWhiteSpace($presetId)) {
            $allPresets = Get-DeviceLogPresets
            foreach ($p in $allPresets) {
                if ($p.id -eq $presetId) {
                    $resolvedCommand = [string]$p.command
                    break
                }
            }
            # Fallback to device-registered commands if not found in standard presets
            if ([string]::IsNullOrWhiteSpace($resolvedCommand) -and $remoteCopy.ContainsKey('commands') -and $null -ne $remoteCopy['commands']) {
                foreach ($cmdItem in $remoteCopy['commands']) {
                    $cId = if ($cmdItem.id) { [string]$cmdItem.id } else { "" }
                    if ($cId -eq $presetId) {
                        $resolvedCommand = if ($cmdItem.command) { [string]$cmdItem.command } else { "" }
                        break
                    }
                }
            }
        }

        if ([string]::IsNullOrWhiteSpace($resolvedCommand)) {
            Write-JsonResponse $response @{ error = "No command specified or preset not found"; success = $false; status = "NO_COMMAND_SPECIFIED" } 400
            continue
        }

        # Prepare device configuration object (ensuring password is decrypted for execution)
        if ($remoteCopy.ContainsKey('password') -and -not [string]::IsNullOrWhiteSpace($remoteCopy['password'])) {
            $remoteCopy['password'] = Unprotect-SecretString ([string]$remoteCopy['password'])
        }

        $deviceArg = @{
            ip     = $ip
            name   = $deviceName
            remote = $remoteCopy
        }

        # 時間のかかるリモート実行は別スレッドで行い、HTTP受付ループ（画面更新・Watchdog の死活確認）を止めない
        $clientIp = if ($request.RemoteEndPoint) { $request.RemoteEndPoint.Address.ToString() } else { "127.0.0.1" }
        $remoteExecModule = Join-Path $ServerRoot "modules\operations\RemoteExec.psm1"
        Start-BackgroundScript -ArgumentList @($response, $remoteExecModule, $deviceArg, $resolvedCommand, $timeoutSec, $deviceName, $ip, $clientIp, $protocol) -ScriptBlock {
            param($response, $remoteExecModule, $deviceArg, $resolvedCommand, $timeoutSec, $deviceName, $ip, $clientIp, $protocol)
            Import-Module $remoteExecModule -DisableNameChecking -ErrorAction SilentlyContinue
            try {
                $execResult = Invoke-RemoteDeviceCommand -Device $deviceArg -Action "command" -CustomCommand $resolvedCommand -TimeoutSec $timeoutSec

                # 実行結果を、値が無い場合も含めて扱いやすい形にそろえる
                $stdout = if ($null -ne $execResult.stdout) { [string]$execResult.stdout } else { "" }
                $stderr = if ($null -ne $execResult.stderr) { [string]$execResult.stderr } else { "" }
                $exitCode = if ($null -ne $execResult.exitCode) { [int]$execResult.exitCode } else { -1 }
                $execStatus = if ($null -ne $execResult.status) { [string]$execResult.status } else { "UNKNOWN" }
                $durationMs = if ($null -ne $execResult.executionTimeMs) { [int]$execResult.executionTimeMs } else { 0 }
                $rawSizeBytes = [System.Text.Encoding]::UTF8.GetByteCount($stdout)
                $lineCount = if ([string]::IsNullOrEmpty($stdout)) { 0 } else { ($stdout -split "`r?`n").Count }

                $nowUtc = [DateTime]::UtcNow
                $timestampIso = $nowUtc.ToString("yyyy-MM-ddTHH:mm:ssZ")
                $fileTimestamp = (Get-Date).ToString("yyyyMMdd_HHmmss")

                # Save full untruncated output to Reports/device_logs/{IP}_{timestamp}.log
                $saveResult = Save-DeviceLogFile -ReportsDirectory $ReportsDir -Ip $ip -DeviceName $deviceName -Protocol $protocol -Command $resolvedCommand -LogContent $stdout -Status $execStatus -ExitCode $exitCode -DurationMs $durationMs -Timestamp $fileTimestamp

                $logFileName = if ($saveResult.success) { $saveResult.fileName } else { "${ip}_${fileTimestamp}.log" }
                $logFilePath = if ($saveResult.success) { $saveResult.filePath } else { "Reports/device_logs/$logFileName" }

                # Buffer guard: if stdout length exceeds 1,000,000 chars (~1MB), truncate stdout in HTTP response
                $truncated = $false
                $responseStdout = $stdout
                if ($stdout.Length -gt 1000000) {
                    $truncated = $true
                    $truncationMsg = "`r`n`r`n--- [TRUNCATED: 出力サイズが1MBを超過したため画面表示を切り詰めました。全ログはダウンロード機能または $logFilePath をご参照ください] ---"
                    $responseStdout = $stdout.Substring(0, 1000000) + $truncationMsg
                }

                # Write audit record via Log-Audit
                $auditDetails = "Device: $deviceName ($ip) | Command: $resolvedCommand | Status: $execStatus | ExitCode: $exitCode | Lines: $lineCount | Size: $($stdout.Length)B | File: $logFileName | Duration: ${durationMs}ms"
                Log-Audit -action "LOG_RETRIEVAL" -target $ip -details $auditDetails -clientIp $clientIp -reportsDirectory $ReportsDir

                # 成功・時間切れ・失敗で、status と HTTP の番号を分けて返す。ほかの項目は同じ形なので、画面は同じ処理で表示できる
                if ($execStatus -eq "COMPLETED" -or $execResult.success -eq $true) {
                    Write-JsonResponse $response @{
                        success     = $true
                        status      = "COMPLETED"
                        ip          = $ip
                        deviceName  = $deviceName
                        command     = $resolvedCommand
                        stdout      = $responseStdout
                        stderr      = $stderr
                        exitCode    = $exitCode
                        truncated   = $truncated
                        lineCount   = $lineCount
                        sizeBytes   = $rawSizeBytes
                        logFilePath = $logFilePath
                        logFileName = $logFileName
                        timestamp   = $timestampIso
                        durationMs  = $durationMs
                    } 200
                }
                elseif ($execStatus -eq "TIMEOUT") {
                    Write-JsonResponse $response @{
                        success     = $false
                        status      = "TIMEOUT"
                        error       = "Execution timed out after $timeoutSec seconds"
                        ip          = $ip
                        deviceName  = $deviceName
                        command     = $resolvedCommand
                        stdout      = $responseStdout
                        stderr      = $stderr
                        exitCode    = $exitCode
                        truncated   = $truncated
                        lineCount   = $lineCount
                        sizeBytes   = $rawSizeBytes
                        logFilePath = $logFilePath
                        logFileName = $logFileName
                        timestamp   = $timestampIso
                        durationMs  = $durationMs
                    } 500
                }
                else {
                    Write-JsonResponse $response @{
                        success     = $false
                        status      = "EXECUTION_FAILED"
                        error       = if (-not [string]::IsNullOrWhiteSpace($stderr)) { $stderr } else { "Execution failed with status: $execStatus" }
                        ip          = $ip
                        deviceName  = $deviceName
                        command     = $resolvedCommand
                        stdout      = $responseStdout
                        stderr      = $stderr
                        exitCode    = $exitCode
                        truncated   = $truncated
                        lineCount   = $lineCount
                        sizeBytes   = $rawSizeBytes
                        logFilePath = $logFilePath
                        logFileName = $logFileName
                        timestamp   = $timestampIso
                        durationMs  = $durationMs
                    } 500
                }
            }
            catch {
                $errDetails = $_.Exception.Message
                Log-Audit -action "LOG_ERROR" -target $ip -details "Error retrieving log from $deviceName ($ip): $errDetails" -clientIp $clientIp -reportsDirectory $ReportsDir
                Write-JsonResponse $response @{
                    success     = $false
                    status      = "EXECUTION_FAILED"
                    error       = "Server error during log retrieval: $errDetails"
                    ip          = $ip
                    deviceName  = $deviceName
                    command     = $resolvedCommand
                    stdout      = ""
                    stderr      = $errDetails
                    exitCode    = -1
                    truncated   = $false
                    lineCount   = 0
                    sizeBytes   = 0
                    logFilePath = ""
                    logFileName = ""
                    timestamp   = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
                    durationMs  = 0
                } 500
            }
        }
        continue
    }
    finally {
        # 【注意】ここでは $remoteCopy の中身（パスワードなど）を消さないこと。
        # $remoteCopy は「同じ入れ物」のまま別スレッド（Start-BackgroundScript）へ渡しており、
        # 上の continue でこの finally はすぐ動く。ここで中身を $null にすると、
        # 別スレッドが機器へつなぐ前にパスワードが消え、パスワードで入る機器では必ず失敗する。
        # 変数に $null を入れるだけなら入れ物は消えないので安全（このスレッドの参照を手放すだけ）。
        $remoteCopy = $null
        $deviceArg = $null
        $payload = $null
    }
}

Register-ApiRoute "GET" "/api/device/logs" {
    # 【取得済みログの一覧】Reports\device_logs にあるログファイルを新しい順に返す
    # 入力: ?ip=機器の IP (省略すると全機器)  結果: { success, ip, logs: [{ fileName, ip, timestamp, sizeFormatted, lineCount など }] }
    # ファイル名の形 (IP_日付_時刻.log) から機器を判断するので、保存側のファイル名を変えるときはここも合わせること
    $targetIp = if ($request.QueryString["ip"]) { [string]$request.QueryString["ip"].Trim() } else { "" }
    if ([string]::IsNullOrWhiteSpace($targetIp) -and $request.Url -and $request.Url.Query) {
        if ($request.Url.Query -match 'ip=([^&]+)') {
            $targetIp = [System.Uri]::UnescapeDataString($matches[1]).Trim()
        }
    }
    $deviceLogsDir = Join-Path $ReportsDir "device_logs"
    $logList = [System.Collections.Generic.List[hashtable]]::new()

    if (Test-Path $deviceLogsDir) {
        $filterPattern = if (-not [string]::IsNullOrWhiteSpace($targetIp)) {
            $safeIp = $targetIp -replace '[\\/:*?"<>|]', '_'
            "${safeIp}_*.log"
        }
        else {
            "*.log"
        }

        $files = Get-ChildItem -Path $deviceLogsDir -Filter $filterPattern -File -ErrorAction SilentlyContinue |
        Sort-Object -Property LastWriteTime -Descending

        foreach ($f in $files) {
            $fName = $f.Name
            $fPath = "Reports/device_logs/$fName"
            $fSize = $f.Length
            $sizeKb = [math]::Round($fSize / 1KB, 1)
            $sizeFormatted = if ($fSize -ge 1MB) { "$([math]::Round($fSize / 1MB, 2)) MB" } else { "$sizeKb KB" }

            # Extract IP from filename (format: {ip}_{yyyyMMdd_HHmmss}.log)
            $fileIp = ""
            if ($fName -match '^(.*)_(\d{8}_\d{6})\.log$') {
                $fileIp = $matches[1]
            }
            else {
                $fileIp = $targetIp
            }

            # Parse metadata from structured header
            # 時刻と行数はファイル先頭の見出しから読む。見出しに行数が無い古いファイルだけ、残りの行を数える
            $fileLines = 0
            $headerTimestamp = $f.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
            $reader = $null
            try {
                $reader = [System.IO.File]::OpenText($f.FullName)
                $headerCount = 0
                $outputLineCount = 0
                while (-not $reader.EndOfStream -and $headerCount -lt 15) {
                    $line = $reader.ReadLine()
                    $headerCount++
                    if ($line -match '^\s*Timestamp:\s*(.+)$') {
                        $headerTimestamp = $matches[1].Trim()
                    }
                    if ($line -match '^\s*Lines:\s*(\d+)') {
                        $fileLines = [int]$matches[1]
                    }
                    if ($line -eq "[OUTPUT]") {
                        break
                    }
                }
                if ($fileLines -eq 0) {
                    while (-not $reader.EndOfStream) {
                        $null = $reader.ReadLine()
                        $outputLineCount++
                    }
                    $fileLines = $outputLineCount
                }
            }
            catch {
                $fileLines = 0
            }
            finally {
                if ($null -ne $reader) {
                    $reader.Close()
                    $reader.Dispose()
                }
            }

            $logList.Add(@{
                fileName      = $fName
                filePath      = $fPath
                ip            = $fileIp
                timestamp     = $headerTimestamp
                sizeBytes     = $fSize
                sizeFormatted = $sizeFormatted
                lineCount     = $fileLines
            })
        }
    }

    Write-JsonResponse $response @{
        success = $true
        ip      = $targetIp
        logs    = $logList.ToArray()
    } 200
}

Register-ApiRoute "GET" "/api/device/log-download" {
    # 【ログファイルのダウンロード】Reports\device_logs にある 1 ファイルをそのまま送る
    # 入力: ?file=ファイル名 (fileName でも可)  結果: ファイルの中身 / 指定が不正なとき 400、無いとき 404
    # 安全のための確認: フォルダ部分を捨てる → 拡張子を .log / .txt に限る → 実際の場所が device_logs の中か確かめる。
    # 「..\..\config.json」のような指定で別のファイルを読まれないようにするためなので、どれも省かないこと
    $requestedFile = if ($request.QueryString["file"]) { [string]$request.QueryString["file"] } else { [string]$request.QueryString["fileName"] }
    if ([string]::IsNullOrWhiteSpace($requestedFile) -and $request.Url -and $request.Url.Query) {
        if ($request.Url.Query -match '(?:file|fileName)=([^&]+)') {
            $requestedFile = [System.Uri]::UnescapeDataString($matches[1]).Trim()
        }
    }
    if ([string]::IsNullOrWhiteSpace($requestedFile)) {
        Write-JsonResponse $response @{ error = "Parameter 'file' is required"; success = $false } 400
        continue
    }

    $cleanFileName = [System.IO.Path]::GetFileName($requestedFile)
    if ([string]::IsNullOrWhiteSpace($cleanFileName)) {
        Write-JsonResponse $response @{ error = "Invalid file name"; success = $false } 400
        continue
    }

    $ext = [System.IO.Path]::GetExtension($cleanFileName).ToLower()
    if ($ext -ne ".log" -and $ext -ne ".txt") {
        Write-JsonResponse $response @{ error = "Invalid file extension: only .log or .txt allowed"; success = $false } 400
        continue
    }

    $deviceLogsDir = Join-Path $ReportsDir "device_logs"
    $targetFilePath = Join-Path $deviceLogsDir $cleanFileName
    $fullLogsDir = [System.IO.Path]::GetFullPath($deviceLogsDir)
    if (-not $fullLogsDir.EndsWith([System.IO.Path]::DirectorySeparatorChar.ToString())) {
        $fullLogsDir += [System.IO.Path]::DirectorySeparatorChar
    }
    $fullTargetPath = [System.IO.Path]::GetFullPath($targetFilePath)

    if (-not $fullTargetPath.StartsWith($fullLogsDir, [System.StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path $fullTargetPath -PathType Leaf)) {
        Write-JsonResponse $response @{ error = "Log file not found: $cleanFileName"; success = $false } 404
        continue
    }

    try {
        $response.StatusCode = 200
        $response.ContentType = "text/plain; charset=utf-8"
        $response.Headers.Add("Content-Disposition", "attachment; filename=`"$cleanFileName`"")
        $fileBytes = [System.IO.File]::ReadAllBytes($fullTargetPath)
        $response.ContentLength64 = $fileBytes.Length
        $response.OutputStream.Write($fileBytes, 0, $fileBytes.Length)
        $response.Close()
    }
    catch {
        try { $response.Close() } catch {}
    }
    # 応答は閉じ終えたので、次の要求の受付へ進む
    continue
}

Register-ApiRoute "GET" "/api/device/log-presets" {
    # 【ログ取得の定型コマンド一覧】入力: なし  結果: { success, presets: [...] }
    $presets = Get-DeviceLogPresets
    Write-JsonResponse $response @{
        success = $true
        presets = $presets
    } 200
}

Register-ApiRoute "POST" "/api/config-backup/run" {
    # 【機器情報の控えの保存】監視ツールが持っている機器の情報を Reports\Configs\IP_日時.txt に書く
    # 入力: { ip }  結果: { status, filename } / ip が無いとき 400
    # 注意: 機器に接続して設定を取り出すのではなく、ツールが今持っている情報を書き出すだけ
    # 注意: コミュニティ名 (SNMP の合言葉) が平文で入る。このファイルを外へ渡すときは気を付けること
    $payload = Read-JsonRequestBody $request
    $ip = $payload.ip
    
    if ($ip) {
        $configsDir = Join-Path $ReportsDir "Configs"
        if (-not (Test-Path $configsDir)) { [System.IO.Directory]::CreateDirectory($configsDir) | Out-Null }
        $tsStr = (Get-Date).ToString("yyyyMMdd_HHmmss")
        $safeIp = $ip -replace '[\\/:*?"<>|]', '_'
        $outFile = Join-Path $configsDir "${safeIp}_${tsStr}.txt"
        
        # Generate config snapshot (SNMP system metadata, interface details, and running parameters)
        $devName = if ($syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
        $vendor = if ($syncHash.VendorContact.ContainsKey($ip)) { $syncHash.VendorContact[$ip] } else { "N/A" }
        $snmpD = if ($syncHash.SnmpDetail.ContainsKey($ip)) { $syncHash.SnmpDetail[$ip] } else { @{} }
        
        $cfgText = @"
================================================================================
 Network Device Configuration & Inventory Snapshot
 Device: $devName ($ip)
 Timestamp: $((Get-Date).ToString("yyyy-MM-dd HH:mm:ss"))
 Vendor Contact: $vendor
================================================================================
[SYSTEM_INFORMATION]
Hostname: $devName
IP Address: $ip
MAC Address: $(if ($syncHash.Mac.ContainsKey($ip)) { $syncHash.Mac[$ip] } else { "Unknown" })
Device Type: $(if ($syncHash.DeviceType.ContainsKey($ip)) { $syncHash.DeviceType[$ip] } else { "network" })
Vendor Contact: $vendor

[SNMP_CONFIGURATION]
SNMP Version: $(if ($syncHash.SnmpVersion.ContainsKey($ip)) { $syncHash.SnmpVersion[$ip] } else { "v2c" })
Community: $(if ($syncHash.Community.ContainsKey($ip)) { $syncHash.Community[$ip] } else { "public" })
Link Speed: $(if ($snmpD.speed) { $snmpD.speed } else { "N/A" })
WiFi Band: $(if ($snmpD.wifiBand) { $snmpD.wifiBand } else { "N/A" })

[INTERFACES & NEIGHBORS]
$(if ($snmpD.neighbors) { "Neighbors: " + ($snmpD.neighbors -join ", ") } else { "No LLDP/CDP neighbors detected." })
"@
        [System.IO.File]::WriteAllText($outFile, $cfgText, [System.Text.Encoding]::UTF8)
        Log-Audit -action "CONFIG_BACKUP" -target $ip -details "Configuration snapshot saved: $([System.IO.Path]::GetFileName($outFile))" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
        Write-JsonResponse $response @{ status = "success"; filename = [System.IO.Path]::GetFileName($outFile) }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
    }
}

Register-ApiRoute "GET" "/api/config-backup/list" {
    # 【機器情報の控えの一覧】新しい順に返す。入力: なし  結果: { backups: [{ filename, ip, timestamp, size }] }
    $configsDir = Join-Path $ReportsDir "Configs"
    $list = [System.Collections.Generic.List[hashtable]]::new()
    if (Test-Path $configsDir) {
        $files = Get-ChildItem -Path $configsDir -Filter "*.txt" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending
        foreach ($item in $files) {
            $parts = $item.BaseName -split '_'
            $ipPart = if ($parts.Length -ge 3) { ($parts[0..($parts.Length - 3)]) -join '.' } else { $parts[0] }
            $list.Add(@{
                filename  = $item.Name
                ip        = $ipPart
                timestamp = $item.LastWriteTime.ToString("yyyy-MM-dd HH:mm:ss")
                size      = "$([math]::Round($item.Length / 1024, 1)) KB"
            })
        }
    }
    Write-JsonResponse $response @{ backups = $list.ToArray() }
}

Register-ApiRoute "GET" "/api/config-backup/diff" {
    # 【機器情報の控えの比較】入力: ?f1=ファイル名&f2=ファイル名  結果: { diff: [{ line, file1, file2, changed }] } / 無いとき 404
    # 同じ行番号どうしを比べるだけなので、途中に 1 行増えると、それより後ろはすべて「変更あり」になる
    # GetFileName でフォルダ部分を捨て、Configs の外のファイルを読めないようにしている
    $file1 = $request.QueryString["f1"]
    $file2 = $request.QueryString["f2"]
    $configsDir = Join-Path $ReportsDir "Configs"
    $p1 = Join-Path $configsDir ([System.IO.Path]::GetFileName($file1))
    $p2 = Join-Path $configsDir ([System.IO.Path]::GetFileName($file2))
    
    # f1/f2 が空だと Configs フォルダ自体を指してしまい、読み込みで例外になるためファイルであることも確認する
    if ($file1 -and $file2 -and (Test-Path -LiteralPath $p1 -PathType Leaf) -and (Test-Path -LiteralPath $p2 -PathType Leaf)) {
        $lines1 = [System.IO.File]::ReadAllLines($p1, [System.Text.Encoding]::UTF8)
        $lines2 = [System.IO.File]::ReadAllLines($p2, [System.Text.Encoding]::UTF8)

        # 同じ行番号どうしを比べる。行数の違う分は、短いほうを空の行として扱う
        $maxL = [math]::Max($lines1.Length, $lines2.Length)
        $diffResult = [System.Collections.Generic.List[hashtable]]::new($maxL)
        for ($i = 0; $i -lt $maxL; $i++) {
            $l1 = if ($i -lt $lines1.Length) { $lines1[$i] } else { "" }
            $l2 = if ($i -lt $lines2.Length) { $lines2[$i] } else { "" }
            $diffResult.Add(@{ line = ($i + 1); file1 = $l1; file2 = $l2; changed = ($l1 -ne $l2) })
        }
        Write-JsonResponse $response @{ diff = $diffResult.ToArray() }
    }
    else {
        Write-JsonResponse $response @{ error = "Backup files not found" } 404
    }
}
