# ==============================================================================
# api\Iperf.ps1 - iperf3 による帯域の計測と、このPCでの iperf3 サーバーの起動・停止
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (帯域計測の画面) から呼ばれる API の処理です。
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

Register-ApiRoute "GET" "/api/iperf" {
    # 【帯域の計測 (iperf3)】相手の機器との間で実際にデータを流し、通信の速さを測る。実行は同時に 1 つだけ
    # 入力: ?action=status (経過を見る) / ?action=stop (止める) / ?ip=宛先&t=秒数 (1〜3600、標準は 5)&opts=追加オプション&bw=しきい値 Mbps (開始する)
    # 結果: status は { running, output, command }、stop は { status: "stopping" または "not_running" }、開始は { status: "started" }
    # 失敗: 入力が不正なとき 400、すでに計測中のとき 409、iperf3.exe が無いとき 404
    # 計測は別スレッドで進み、出力を $syncHash.IperfState.Output にためる。画面は action=status を繰り返し呼んで表示する
    $targetIp = $request.QueryString["ip"]
    $duration = $request.QueryString["t"]
    $customOpts = $request.QueryString["opts"]
    $bwThreshParam = $request.QueryString["bw"]   # bandwidth threshold in Mbps
    $action = $request.QueryString["action"] # "start" or "status"
    
    if ($action -eq "status") {
        # Return current output and running state
        $state = $syncHash.IperfState
        Write-JsonResponse $response @{ 
            status  = "success"
            running = $state.Running
            output  = $state.Output
            command = $state.Command
        }
        continue
    }

    if ($action -eq "stop") {
        if ($syncHash.IperfState.Running) {
            $syncHash.IperfState.StopRequested = $true
            $iperfProc = $syncHash.IperfState.Process
            if ($null -ne $iperfProc -and -not $iperfProc.HasExited) {
                # taskkill /F /T kills the cmd.exe + its iperf3.exe child together
                try { & taskkill /F /T /PID $iperfProc.Id 2>$null } catch { }
                # Fallback: direct .Kill() on the cmd.exe handle
                try { $iperfProc.Kill() } catch { }
            }
            Write-JsonResponse $response @{ status = "stopping" }
        }
        else {
            Write-JsonResponse $response @{ status = "not_running" }
        }
        continue
    }

    if (-not $duration) { $duration = 5 }
    if ($duration -and $duration -notmatch '^\d+$') {
        Write-JsonResponse $response @{ error = "Invalid duration parameter" } 400
        continue
    }
    # 計測時間は 1〜3600 秒に制限する (以前は上限がなく、0 は無期限・桁の打ち間違いで数日間計測が続き、
    # その間は他の帯域計測ができなかった)
    if ([int64]$duration -lt 1 -or [int64]$duration -gt 3600) {
        Write-JsonResponse $response @{ error = "Duration must be between 1 and 3600 seconds" } 400
        continue
    }

    if ($targetIp) {
        if ($targetIp -notmatch '^[a-zA-Z0-9][a-zA-Z0-9\.\-]*$') {   # 先頭が「-」だとコマンドのオプションとして扱われるため許可しない
            Write-JsonResponse $response @{ error = "Invalid target IP address" } 400
            continue
        }
        if ($syncHash.IperfState.Running) {
            Write-JsonResponse $response @{ error = "Another iperf measurement is already running" } 409
            continue
        }

        # iperf3.exe の場所を探す
        $iperfExe = Join-Path $syncHash.PSScriptRoot "iperf3.exe"
        if (-not (Test-Path $iperfExe)) {
            $iperfExe = Join-Path $syncHash.PSScriptRoot "iperf3.18_64\iperf3.exe"
        }
        if (-not (Test-Path $iperfExe)) {
            $iperfExe = Get-Command iperf3 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
        }
        
        if ($iperfExe -and (Test-Path $iperfExe)) {
            # 実行コマンドの構築 (リアルタイム表示のために --forceflush と -i 1 を追加)
            $cmdArgs = "-c $targetIp -t $duration -i 1 --forceflush"
            # 毎回初期化する (HTTP受付ループの変数は要求をまたいで残るため、以前はオプション未指定の計測でも
            # 前回の計測で指定した追加オプションがそのまま iperf3 に渡されていた)
            $safeOpts = ""
            if ($customOpts) {
                # 危険な記号と、PC 内のファイルを扱うオプションを取り除く (詳しくは関数の説明を参照)
                $safeOpts = ConvertTo-SafeIperfOptions -Options $customOpts
                if ($safeOpts -notmatch "-i\s+\d+") {
                    $cmdArgs += " $safeOpts"
                }
                else {
                    # If -i is already present, just append the rest
                    $cmdArgs = "-c $targetIp -t $duration --forceflush $safeOpts"
                }
            }
            
            # 非同期実行用のスクリプトブロック
            # 計測の状態を初期化してからスレッドを始める。先に Running を立てるので、直後に来た開始の要求は 409 で断られる
            $syncHash.IperfState.Running = $true
            $syncHash.IperfState.Output = ""
            $syncHash.IperfState.Command = "iperf3 $cmdArgs"
            $syncHash.IperfState.Target = $targetIp
            $syncHash.IperfState.StopRequested = $false
            $syncHash.IperfState.Process = $null
            # 計測時間に、接続とサーバー側のログの受け取りの余裕 (120 秒) を足した時刻まで、ブラウザを閉じても終了を待つ
            $syncHash.IperfState.DeadlineUtc = [DateTime]::UtcNow.AddSeconds([int]$duration + 120)
            $syncHash.IperfState.IsUdp = (Test-IperfUdpOptions -Options $safeOpts)
            # Parse bandwidth threshold (default from config or 10 Mbps)
            $bwThreshMbps = if ($null -ne $syncHash.BwThreshMbps -and $syncHash.BwThreshMbps -gt 0) { [double]$syncHash.BwThreshMbps } else { 10.0 }
            if ($bwThreshParam -match '^\d+(\.\d+)?$') { $bwThreshMbps = [double]$bwThreshParam }

            # 計測の本体 (別スレッドで動く)。流れ: iperf3 を起動 → 一時ファイルの増えた分を読み続ける → 終了後に統計をまとめてログと画面へ出す
            # 接続に失敗してデータが 1 行も取れなければ、今回の記録を消してログを計測前の内容に戻す
            $iperfTaskScript = {
                param($exe, $tIp, $dur, $opts, $sync, $sessDir, $bwThresh, $reportsDir, $iperfModulePath)
                Import-Module $iperfModulePath -DisableNameChecking -ErrorAction Stop
                $safeIp = $tIp -replace '[\\/:*?"<>|]', '_'
                $tmpLiveLog = Join-Path ([System.IO.Path]::GetTempPath()) "ndm_iperf_tmp_$([guid]::NewGuid().ToString('N')).log"
                
                # ログ保存先（機器別ログ iperf_${safeIp}.log の1つだけに一本化）
                $primaryLogFile = Join-Path $sessDir "iperf_${safeIp}.log"
                # 計測前のログの内容を控えておく。失敗したときに、この内容へ戻すために使う
                $preExecLines = if (Test-Path $primaryLogFile) {
                    try { [System.IO.File]::ReadAllLines($primaryLogFile, [System.Text.Encoding]::UTF8) } catch { @() }
                }
                else { @() }
                $logFiles = @($primaryLogFile)

                # ヘルパー: ログファイルに追記
                function Write-IperfLogs([string]$text) {
                    foreach ($lf in $logFiles) {
                        try {
                            $text | Out-File -FilePath $lf -Append -Encoding UTF8
                        }
                        catch {}
                    }
                }

                # サーバー側のログの保存先 (UDP の計測で --get-server-output を付けたときだけ作る)
                # 名前を iperf_ で始めないこと。/api/iperf/log やレポートが iperf_*.log を計測結果として読むため
                $remoteLogFile = Join-Path $sessDir "remote_iperf_${safeIp}.log"
                $remoteHeaderWritten = $false
                $lineState = @{ Carry = ""; InServerOutput = $false }

                # ヘルパー: 読み取った出力を行に分け、クライアント側は画面とログへ、サーバー側は別のログだけへ書く
                # 読み取りの区切りが行の途中になることがあるので、改行で終わらない残りは次回へ持ち越す
                function Write-IperfChunk([string]$chunk) {
                    $parts = ($lineState.Carry + $chunk) -split "`n"
                    $lineState.Carry = $parts[$parts.Count - 1]
                    foreach ($ln in ($parts | Select-Object -First ($parts.Count - 1))) {
                        $trimmed = $ln.TrimEnd("`r")
                        if (-not $trimmed) { continue }
                        $route = Get-IperfOutputRoute -Line $trimmed -InServerOutput $lineState.InServerOutput
                        $lineState.InServerOutput = $route.InServerOutput
                        if ($route.Route -eq "client") {
                            $fl = "[$(Get-Date -Format 'HH:mm:ss')] $trimmed"
                            $sync.IperfState.Output += $fl + "`n"
                            Write-IperfLogs $fl
                        }
                        elseif ($route.Route -eq "server") {
                            try {
                                if (-not $script:remoteHeaderWritten) {
                                    $script:remoteHeaderWritten = $true
                                    "=== iperf3 Server Output at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ===" | Out-File -FilePath $remoteLogFile -Append -Encoding UTF8
                                    "Target IP: $tIp" | Out-File -FilePath $remoteLogFile -Append -Encoding UTF8
                                    "Command: $($sync.IperfState.Command)" | Out-File -FilePath $remoteLogFile -Append -Encoding UTF8
                                    "-----------------------------------------------------------" | Out-File -FilePath $remoteLogFile -Append -Encoding UTF8
                                }
                                $trimmed | Out-File -FilePath $remoteLogFile -Append -Encoding UTF8
                            }
                            catch {}
                        }
                    }
                }

                try {
                    $sync.IperfState.Output = "Starting iperf3...`n"
                    
                    # iperf3 コマンド引数（--forceflush で 1s ごとに fflush を強制）
                    $iperfArgs = "-c $tIp -t $dur -i 1 --forceflush"
                    if ($opts) {
                        if ($opts -notmatch "-i\s+\d+") {
                            $iperfArgs += " $opts"
                        }
                        else {
                            $iperfArgs = "-c $tIp -t $dur --forceflush $opts"
                        }
                    }
                    # UDP の計測では、計測後にサーバー側のログも受け取る (相手の機器へ取りに行かなくて済むようにする)
                    if ((Test-IperfUdpOptions -Options $opts) -and $iperfArgs -notmatch '--get-server-output') {
                        $iperfArgs += " --get-server-output"
                    }

                    $sync.IperfState.Command = "iperf3 $iperfArgs"

                    $tsStart = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

                    Write-IperfLogs "=== iperf3 Execution at $tsStart ==="
                    Write-IperfLogs "Target IP: $tIp"
                    Write-IperfLogs "Command: iperf3 $iperfArgs"
                    Write-IperfLogs "-----------------------------------------------------------"

                    # cmd.exe /c で OS レベルの stdout ファイルリダイレクト
                    $cmdArguments = "/c `"`"$exe`" $iperfArgs > `"$tmpLiveLog`" 2>&1`""

                    $pInfo = New-Object System.Diagnostics.ProcessStartInfo
                    $pInfo.FileName = "cmd.exe"
                    $pInfo.Arguments = $cmdArguments
                    $pInfo.UseShellExecute = $false
                    $pInfo.CreateNoWindow = $true

                    $proc = New-Object System.Diagnostics.Process
                    $proc.StartInfo = $pInfo
                    $null = $proc.Start()
                    $sync.IperfState.Process = $proc

                    # ファイルが生成されるまで待機 (最大 3 秒)
                    $waited = 0
                    while (-not (Test-Path $tmpLiveLog) -and $waited -lt 3000 -and -not $proc.HasExited) {
                        Start-Sleep -Milliseconds 100
                        $waited += 100
                    }

                    # バイトオフセット追跡によるリアルタイム追尾ループ
                    # どこまで読んだかを覚えておき、ファイルが増えた分だけを読む。計測中も出力を少しずつ画面へ出すため
                    [long]$byteOffset = 0
                    $liveFs = $null
                    try {
                        if (Test-Path $tmpLiveLog) {
                            try {
                                $liveFs = [System.IO.FileStream]::new(
                                    $tmpLiveLog,
                                    [System.IO.FileMode]::Open,
                                    [System.IO.FileAccess]::Read,
                                    [System.IO.FileShare]::ReadWrite)
                            } catch {}
                        }
                        while (-not $proc.HasExited) {
                            Start-Sleep -Milliseconds 200
                            if ($null -eq $liveFs) {
                                if (Test-Path $tmpLiveLog) {
                                    try {
                                        $liveFs = [System.IO.FileStream]::new(
                                            $tmpLiveLog,
                                            [System.IO.FileMode]::Open,
                                            [System.IO.FileAccess]::Read,
                                            [System.IO.FileShare]::ReadWrite)
                                    } catch {}
                                }
                                if ($null -eq $liveFs) { continue }
                            }
                            try {
                                $fileLen = $liveFs.Length
                                if ($fileLen -gt $byteOffset) {
                                    $null = $liveFs.Seek($byteOffset, [System.IO.SeekOrigin]::Begin)
                                    $readLen = [int]($fileLen - $byteOffset)
                                    $buf = [byte[]]::new($readLen)
                                    $read = $liveFs.Read($buf, 0, $readLen)
                                    if ($read -gt 0) {
                                        $byteOffset += $read
                                        Write-IperfChunk ([System.Text.Encoding]::UTF8.GetString($buf, 0, $read))
                                    }
                                }
                            }
                            catch {}
                        }

                        # プロセス終了後の残りデータをフラッシュ
                        Start-Sleep -Milliseconds 300
                        if ($null -eq $liveFs -and (Test-Path $tmpLiveLog)) {
                            try {
                                $liveFs = [System.IO.FileStream]::new(
                                    $tmpLiveLog,
                                    [System.IO.FileMode]::Open,
                                    [System.IO.FileAccess]::Read,
                                    [System.IO.FileShare]::ReadWrite)
                            } catch {}
                        }
                        if ($null -ne $liveFs) {
                            try {
                                $fileLen = $liveFs.Length
                                if ($fileLen -gt $byteOffset) {
                                    $null = $liveFs.Seek($byteOffset, [System.IO.SeekOrigin]::Begin)
                                    $readLen = [int]($fileLen - $byteOffset)
                                    $buf = [byte[]]::new($readLen)
                                    $read = $liveFs.Read($buf, 0, $readLen)
                                    if ($read -gt 0) {
                                        Write-IperfChunk ([System.Text.Encoding]::UTF8.GetString($buf, 0, $read))
                                    }
                                }
                            }
                            catch {}
                        }
                    }
                    finally {
                        if ($null -ne $liveFs) {
                            try { $liveFs.Dispose() } catch {}
                            $liveFs = $null
                        }
                    }
                    # 最後の行が改行で終わっていなくても書き出す
                    Write-IperfChunk "`n"

                    if (-not $proc.HasExited) {
                        try { & taskkill /F /T /PID $proc.Id 2>$null } catch {}
                        try { $proc.Kill() } catch { }
                    }
                }
                catch {
                    $errMsg = "Error during execution: $($_.Exception.Message)"
                    $sync.IperfState.Output += $errMsg
                    Write-IperfLogs $errMsg
                }
                finally {
                    try { if (Test-Path $tmpLiveLog) { Remove-Item $tmpLiveLog -Force -ErrorAction SilentlyContinue } } catch {}
                    try {
                        # 残った一時ファイルを消す。名前に tmp / temp を含む .log はすべて消えるので、残したいログにこの名前を使わないこと
                        Get-ChildItem -Path $sessDir, $reportsDir -Filter "*tmp*.log" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
                        Get-ChildItem -Path $sessDir, $reportsDir -Filter "*temp*.log" -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
                    }
                    catch {}
                    $tsEnd = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
                    $endLabel = if ($sync.IperfState.StopRequested) { "STOPPED by user" } else { "Finished" }
                    Write-IperfLogs "=== iperf3 $endLabel at $tsEnd ==="
                    Write-IperfLogs "-----------------------------------------------------------"

                    # ── 統計サマリー集計 (TCP / UDP モード別最適化) ──────────────────────────────────────
                    try {
                        $primaryLogFile = Join-Path $sessDir "iperf_${safeIp}.log"
                        $logContent = Get-Content $primaryLogFile -Encoding UTF8 -ErrorAction SilentlyContinue
                        
                        # UDPモード判定: コマンドオプションに -u/--udp が含まれるか、ログに出現するか
                        $isUdpMode = ($iperfArgs -match '(\s|^)-u(\s|$)' -or $iperfArgs -match '--udp' -or ($opts -and ($opts -match '(\s|^)-u(\s|$)' -or $opts -match '--udp')))
                        
                        # ログの各行から、毎秒の値と最後の合計を集める。行の形は iperf3 の出力に合わせてあるので、版の違いで形が変わると読めなくなる
                        $bwValues = [System.Collections.Generic.List[double]]::new()
                        $transferValues = [System.Collections.Generic.List[double]]::new() # MBytes
                        $jitterValues = [System.Collections.Generic.List[double]]::new() # ms
                        $totalTimeSec = 0.0
                        $tcpRetransmits = 0
                        $hasTcpRetr = $false
                        $udpLostPackets = 0
                        $udpTotalPackets = 0
                        $udpLossPercent = 0.0
                        $hasUdpLossInfo = $false
                        $udpFinalJitter = $null

                        foreach ($logLine in $logContent) {
                            # UDP毎秒行: [  5]   0.00-1.00   sec  1.19 MBytes  10.0 Mbits/sec  0.035 ms  0/892 (0%)
                            if ($logLine -match '\[\s*\d+\]\s+([0-9.]+)-([0-9.]+)\s+sec\s+([0-9.]+)\s+([KMG]?)Bytes\s+([0-9.]+)\s+([KMG]?)bits/sec\s+([0-9.]+)\s+ms\s+(\d+)/(\d+)\s+\(([0-9.]+)%\)') {
                                $isUdpMode = $true
                                $startT = [double]$Matches[1]
                                $endT = [double]$Matches[2]
                                $tfRaw = [double]$Matches[3]
                                $tfUnit = $Matches[4]
                                $bwRaw = [double]$Matches[5]
                                $bwUnit = $Matches[6]
                                $jitMs = [double]$Matches[7]
                                $lost = [int]$Matches[8]
                                $tot = [int]$Matches[9]
                                $lossP = [double]$Matches[10]

                                $bwMbps = switch ($bwUnit) {
                                    'K' { $bwRaw / 1000.0 }
                                    'G' { $bwRaw * 1000.0 }
                                    default { $bwRaw }
                                }
                                $tfMBytes = switch ($tfUnit) {
                                    'K' { $tfRaw / 1024.0 }
                                    'G' { $tfRaw * 1024.0 }
                                    default { $tfRaw }
                                }

                                if ($logLine -match 'receiver') {
                                    $udpFinalJitter = $jitMs
                                    $udpLostPackets = $lost
                                    $udpTotalPackets = $tot
                                    $udpLossPercent = $lossP
                                    $hasUdpLossInfo = $true
                                }
                                elseif ($logLine -notmatch 'sender|SUM') {
                                    $intervalLen = $endT - $startT
                                    if ($intervalLen -gt 0.0 -and $intervalLen -le 1.5) {
                                        $bwValues.Add($bwMbps)
                                        $transferValues.Add($tfMBytes)
                                        $jitterValues.Add($jitMs)
                                        if ($endT -gt $totalTimeSec) { $totalTimeSec = $endT }
                                    }
                                }
                            }
                            # TCP毎秒行: [  5]   0.00-1.00   sec  11.2 MBytes  94.1 Mbits/sec  [0    200 KBytes]
                            elseif ($logLine -match '\[\s*\d+\]\s+([0-9.]+)-([0-9.]+)\s+sec\s+([0-9.]+)\s+([KMG]?)Bytes\s+([0-9.]+)\s+([KMG]?)bits/sec(?:\s+(\d+))?' `
                                    -and $logLine -notmatch 'sender|receiver|SUM') {
                                $startT = [double]$Matches[1]
                                $endT = [double]$Matches[2]
                                $tfRaw = [double]$Matches[3]
                                $tfUnit = $Matches[4]
                                $bwRaw = [double]$Matches[5]
                                $bwUnit = $Matches[6]
                                $retr = $Matches[7]

                                $bwMbps = switch ($bwUnit) {
                                    'K' { $bwRaw / 1000.0 }
                                    'G' { $bwRaw * 1000.0 }
                                    default { $bwRaw }
                                }
                                $tfMBytes = switch ($tfUnit) {
                                    'K' { $tfRaw / 1024.0 }
                                    'G' { $tfRaw * 1024.0 }
                                    default { $tfRaw }
                                }
                                $intervalLen = $endT - $startT
                                if ($intervalLen -gt 0.0 -and $intervalLen -le 1.5) {
                                    $bwValues.Add($bwMbps)
                                    $transferValues.Add($tfMBytes)
                                    if ($retr) {
                                        $tcpRetransmits += [int]$retr
                                        $hasTcpRetr = $true
                                    }
                                    if ($endT -gt $totalTimeSec) { $totalTimeSec = $endT }
                                }
                            }
                            # TCP最終sender行の再送数チェック
                            elseif ($logLine -match 'sender' -and $logLine -match '\[\s*\d+\]\s+([0-9.]+)-([0-9.]+)\s+sec\s+[0-9.]+\s+[KMG]?Bytes\s+[0-9.]+\s+[KMG]?bits/sec(?:\s+(\d+))') {
                                if ($Matches[3]) {
                                    $tcpRetransmits = [int]$Matches[3]
                                    $hasTcpRetr = $true
                                }
                            }
                        }

                        # 毎秒の帯域から、平均・最大・最小・中央値・ばらつき (標準偏差) と、しきい値以上だった割合を計算する
                        if ($bwValues.Count -gt 0) {
                            $n = $bwValues.Count
                            $avg = ($bwValues | Measure-Object -Average).Average
                            $maxBw = ($bwValues | Measure-Object -Maximum).Maximum
                            $minBw = ($bwValues | Measure-Object -Minimum).Minimum
                            $sorted = $bwValues | Sort-Object
                            $median = if ($n % 2 -eq 0) {
                                ([double]$sorted[$n / 2 - 1] + [double]$sorted[$n / 2]) / 2.0
                            }
                            else {
                                [double]$sorted[($n - 1) / 2]
                            }
                            $variance = ($bwValues | ForEach-Object { [math]::Pow($_ - $avg, 2) } | Measure-Object -Sum).Sum / $n
                            $stdDev = [math]::Sqrt($variance)
                            $aboveCount = ($bwValues | Where-Object { $_ -ge $bwThresh }).Count
                            $belowCount = $n - $aboveCount
                            $abovePct = [math]::Round($aboveCount / $n * 100, 1)
                            $belowPct = [math]::Round($belowCount / $n * 100, 1)

                            $totTransferMB = ($transferValues | Measure-Object -Sum).Sum
                            $totTransferStr = if ($totTransferMB -ge 1024.0) {
                                ("{0:F2} GBytes" -f ($totTransferMB / 1024.0))
                            }
                            else {
                                ("{0:F1} MBytes" -f $totTransferMB)
                            }

                            # Japanese labels via Base64 (avoids PS5 source-encoding issues)
                            $iperfB64 = "eyJtZWRpYW4iOiLkuK3lpK7lgKQiLCJ0YXJnZXQiOiLmjqXntprlhYggKElQL+ODieODoeOCpOODsykiLCJ0aHJlc2giOiLluK/ln5/plr7lgKQiLCJsb3NzUmF0ZSI6IuODkeOCseODg+ODiOaQjeWkseeOhyAoUmF0ZSkiLCJldmFsVWRwR29vZCI6IuKchSDlhKrnp4DvvIhWb0lQ44O75pig5YOP5Lya6K2w44O744Oq44Ki44Or44K/44Kk44Og6YCa5L+h44Gr5pyA6YGp77yJIiwiaml0dGVyQXZnIjoi5bmz5Z2H44K444OD44K/44O8ICjmj7rjgonjgY4pIiwiZXZhbFRjcEdvb2QiOiLinIUg5YSq56eA44O75qW144KB44Gm5a6J5a6a77yI44OR44Kx44OD44OI5YaN6YCB44Gq44GX77yJIiwiaml0dGVyTWF4Ijoi5pyA5aSn44K444OD44K/44O8ICjmj7rjgonjgY4pIiwiYmVsb3ciOiLplr7lgKTmnKrmuoAiLCJtYXhNaW5CdyI6IuacgOWkp+W4r+WfnyAvIOacgOWwj+W4r+WfnyIsImV2YWxUaXRsZSI6IuWTgeizquipleS+oSIsImR1cmF0aW9uIjoi5ZCI6KiI6KiI5ris5pmC6ZaTIiwiZXZhbFRjcFdhcm4iOiLimqDvuI8g5rOo5oSP77yI44OR44Kx44OD44OI5YaN6YCB44GM55m655Sf77yJIiwiZXZhbFVkcEZhaXIiOiLwn5+iIOiJr+Wlve+8iOS4gOiIrOeahOOBqumAmuS/oeOBq+aUr+manOOBquOBl++8iSIsImhlYWRlclVkcCI6Ij09PT09PT09PT09PT09PT09PT09IGlwZXJmMyDntbHoqIjjgrXjg57jg6rjg7wgKFVEUCkgPT09PT09PT09PT09PT09PT09PT0iLCJhYm92ZSI6IumWvuWApOS7peS4iiIsInRyYW5zZmVyIjoi5ZCI6KiI44OH44O844K/6Lui6YCB6YePIiwiZXZhbFVkcFdhcm4iOiLimqDvuI8g6KaB6Kq/5p+777yI44OR44Kx44OD44OI56C05qOE44G+44Gf44Gv44K444OD44K/44O86YGO5aSn77yJIiwidGNwUmV0ciI6IlRDUOWGjemAgeODkeOCseODg+ODiOaVsCIsImZvb3RlciI6Ij09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PSIsImxvc3RQYWNrZXRzIjoi44OR44Kx44OD44OI5pCN5aSx5pWwIChMb3NzKSIsImF2Z0J3Ijoi5bmz5Z2H5biv5Z+fICjjgrnjg6vjg7zjg5fjg4Pjg4gpIiwiaGVhZGVyVGNwIjoiPT09PT09PT09PT09PT09PT09PT0gaXBlcmYzIOe1seioiOOCteODnuODquODvCAoVENQKSA9PT09PT09PT09PT09PT09PT09PSIsIm1pbkJ3Ijoi5pyA5bCP5biv5Z+fIiwicHJvdG9jb2wiOiLpgJrkv6Hjg5fjg63jg4jjgrPjg6siLCJzdGREZXYiOiLmqJnmupblgY/lt64iLCJtYXhCdyI6IuacgOWkp+W4r+WfnyJ9"
                            $iL = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($iperfB64)) | ConvertFrom-Json

                            $targetDisplay = if ($sync.DeviceName -and $sync.DeviceName.ContainsKey($tIp) -and $sync.DeviceName[$tIp] -ne $tIp) { "$tIp ($($sync.DeviceName[$tIp]))" } else { $tIp }

                            $iLines = [System.Collections.Generic.List[string]]::new()
                            $iLines.Add("")

                            if ($isUdpMode) {
                                # ─── UDP モード専用サマリー ───
                                $avgJit = if ($jitterValues.Count -gt 0) { ($jitterValues | Measure-Object -Average).Average } else { 0.0 }
                                $maxJit = if ($jitterValues.Count -gt 0) { ($jitterValues | Measure-Object -Maximum).Maximum } else { 0.0 }
                                if ($null -ne $udpFinalJitter -and $udpFinalJitter -gt 0) { $avgJit = $udpFinalJitter }

                                # UDP の評価: 損失 0% かつ揺らぎ 5ms 未満なら優秀、損失 1% 未満かつ揺らぎ 20ms 未満なら良好、それ以外は要調査
                                $evalUdp = if ($hasUdpLossInfo -and $udpLossPercent -eq 0.0 -and $avgJit -lt 5.0) {
                                    $iL.evalUdpGood
                                }
                                elseif ($hasUdpLossInfo -and $udpLossPercent -lt 1.0 -and $avgJit -lt 20.0) {
                                    $iL.evalUdpFair
                                }
                                else {
                                    $iL.evalUdpWarn
                                }

                                $iLines.Add($iL.headerUdp)
                                $iLines.Add($iL.target + "         : " + $targetDisplay)
                                $iLines.Add($iL.protocol + "       : UDP")
                                $iLines.Add($iL.duration + "       : " + ("{0:F1}" -f $totalTimeSec) + " sec")
                                $iLines.Add($iL.transfer + "   : " + $totTransferStr)
                                $iLines.Add($iL.avgBw + " : " + ("{0:F2}" -f $avg) + " Mbps")
                                $iLines.Add($iL.maxMinBw + "   : " + ("{0:F2}" -f $maxBw) + " Mbps / " + ("{0:F2}" -f $minBw) + " Mbps")
                                $iLines.Add($iL.jitterAvg + "   : " + ("{0:F3}" -f $avgJit) + " ms")
                                $iLines.Add($iL.jitterMax + "   : " + ("{0:F3}" -f $maxJit) + " ms")
                                if ($hasUdpLossInfo) {
                                    $iLines.Add($iL.lostPackets + "     : " + $udpLostPackets + " / " + $udpTotalPackets + " パケット")
                                    $iLines.Add($iL.lossRate + "     : " + ("{0:F2}" -f $udpLossPercent) + " %")
                                }
                                $iLines.Add($iL.thresh + "           : " + $bwThresh + " Mbps")
                                $iLines.Add($iL.above + " (" + $bwThresh + " Mbps~) : " + $aboveCount + " / " + $abovePct + " %")
                                $iLines.Add($iL.below + " (~" + $bwThresh + " Mbps) : " + $belowCount + " / " + $belowPct + " %")
                                $iLines.Add($iL.evalTitle + "           : " + $evalUdp)
                                $iLines.Add($iL.footer)
                            }
                            else {
                                # ─── TCP モード専用サマリー ───
                                # TCP の評価: 再送が 1 回でもあれば注意、無ければ優秀
                                $evalTcp = if ($hasTcpRetr -and $tcpRetransmits -gt 0) {
                                    $iL.evalTcpWarn + " ($tcpRetransmits 回)"
                                }
                                else {
                                    $iL.evalTcpGood
                                }

                                $iLines.Add($iL.headerTcp)
                                $iLines.Add($iL.target + "         : " + $targetDisplay)
                                $iLines.Add($iL.protocol + "       : TCP")
                                $iLines.Add($iL.duration + "       : " + ("{0:F1}" -f $totalTimeSec) + " sec")
                                $iLines.Add($iL.transfer + "   : " + $totTransferStr)
                                $iLines.Add($iL.avgBw + " : " + ("{0:F2}" -f $avg) + " Mbps")
                                $iLines.Add($iL.median + "             : " + ("{0:F2}" -f $median) + " Mbps")
                                $iLines.Add($iL.maxBw + "             : " + ("{0:F2}" -f $maxBw) + " Mbps")
                                $iLines.Add($iL.minBw + "             : " + ("{0:F2}" -f $minBw) + " Mbps")
                                $iLines.Add($iL.stdDev + "           : " + ("{0:F2}" -f $stdDev) + " Mbps")
                                if ($hasTcpRetr) {
                                    $iLines.Add($iL.tcpRetr + "      : " + $tcpRetransmits + " 回")
                                }
                                $iLines.Add($iL.thresh + "           : " + $bwThresh + " Mbps")
                                $iLines.Add($iL.above + " (" + $bwThresh + " Mbps~) : " + $aboveCount + " / " + $abovePct + " %")
                                $iLines.Add($iL.below + " (~" + $bwThresh + " Mbps) : " + $belowCount + " / " + $belowPct + " %")
                                $iLines.Add($iL.evalTitle + "           : " + $evalTcp)
                                $iLines.Add($iL.footer)
                            }

                            $summaryText = ($iLines -join "`r`n")
                            Write-IperfLogs $summaryText
                            $sync.IperfState.Output += "`r`n" + $summaryText + "`r`n"
                        }
                        else {
                            # 有効なデータ転送行が1件も得られなかった（コネクションエラー・相手停止・タイムアウト等）
                            $isConnError = $false
                            if ($logContent) {
                                foreach ($l in $logContent) {
                                    if ($l -match 'error\s*-\s*unable to connect|Connection refused|Connection reset|Timed out|No route to host|unable to receive control message|unable to resolve|interrupt\s*-') {
                                        $isConnError = $true
                                        break
                                    }
                                }
                            }

                            # コネクションエラーまたは完全失敗の場合、今回の実行ブロックをファイルから自動ロールバック
                            # ここはデータの行が 0 件のときだけ通るので、最後の条件により必ず実行される。今回の記録を消して計測前の内容に戻す
                            # 接続の失敗以外でデータが無かったとき (利用者が止めたときなど) も、同じ「コネクションエラー」の表示になる
                            if ($isConnError -or $sync.IperfState.StopRequested -or ($bwValues.Count -eq 0)) {
                                try {
                                    if ($preExecLines -and $preExecLines.Count -gt 0) {
                                        # 過去の正常ログが存在する場合は、今回の失敗分を除去して過去ログのみで上書き再保存
                                        [System.IO.File]::WriteAllLines($primaryLogFile, $preExecLines, [System.Text.Encoding]::UTF8)
                                    }
                                    else {
                                        # 過去ログが元々存在しなかった（初回実行でエラー）場合はファイルごと安全に削除
                                        if (Test-Path $primaryLogFile) { Remove-Item $primaryLogFile -Force -ErrorAction SilentlyContinue }
                                    }
                                    $nowTs = Get-Date -Format "HH:mm:ss"
                                    $cleanMsg = "`r`n[$nowTs] ⚠️ コネクションエラー（接続失敗）が検知されたため、この失敗試行のログは自動削除されました。`r`n"
                                    $sync.IperfState.Output += $cleanMsg
                                }
                                catch {}
                            }
                        }
                    }
                    catch {
                        $summaryErr = "Summary calculation error: $($_.Exception.Message)"
                        Write-IperfLogs $summaryErr
                    }
                    Write-IperfLogs "`r`n"
                    $sync.IperfState.Running = $false
                    $sync.IperfState.Process = $null
                    $sync.IperfState.StopRequested = $false
                }
            }
            
            # 新しいスレッドで実行
            $reportsDir = Join-Path $syncHash.PSScriptRoot "..\Reports"
            if (-not (Test-Path $reportsDir)) { New-Item -ItemType Directory -Path $reportsDir -Force | Out-Null }
            $ps = [powershell]::Create().AddScript($iperfTaskScript).AddArgument($iperfExe).AddArgument($targetIp).AddArgument($duration).AddArgument($safeOpts).AddArgument($syncHash).AddArgument($syncHash.SessionDir).AddArgument($bwThreshMbps).AddArgument($reportsDir).AddArgument((Join-Path $modulesDir "operations\IperfRunner.psm1"))
            # 終わったら Start-BackgroundScript 側で片付けられるよう一覧に登録する (以前は作りっぱなしで実行のたびにメモリが残った)
            $null = $script:AsyncHttpJobs.Add(@{ PS = $ps; Handle = $ps.BeginInvoke() })
            
            # Initial response
            Write-JsonResponse $response @{ status = "started"; command = "iperf3 (Starting)" }
        }
        else {
            Write-JsonResponse $response @{ error = "iperf3.exe not found on server" } 404
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
    }
}

Register-ApiRoute "GET" "/api/iperf/log" {
    # Latest device-specific iperf log download endpoint
    # 入力: ?ip=機器の IP (省略すると一番新しいログ)  結果: ログの中身 / 無いとき 404
    $targetIp = $request.QueryString["ip"]
    $targetSafeIp = if ($targetIp) { $targetIp -replace '[\\/:*?"<>|]', '_' } else { "" }
    $primaryLog = if ($targetSafeIp) {
        Join-Path $syncHash.SessionDir "iperf_${targetSafeIp}.log"
    }
    else {
        Get-ChildItem -Path $syncHash.SessionDir -Filter "iperf_*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
    if ($primaryLog -and (Test-Path $primaryLog)) {
        try {
            # 渡す前に Clean-IperfLogLines で不要な行を取り除く。行が減ったらファイルも書き直す
            $rawL = [System.IO.File]::ReadAllLines($primaryLog, [System.Text.Encoding]::UTF8)
            $cleanL = Clean-IperfLogLines $rawL
            if ($cleanL.Count -gt 0) {
                if ($cleanL.Count -lt $rawL.Count) {
                    [System.IO.File]::WriteAllLines($primaryLog, $cleanL, [System.Text.Encoding]::UTF8)
                }
            }
        }
        catch {}

        $logBytes = [System.IO.File]::ReadAllBytes($primaryLog)
        $filename = [System.IO.Path]::GetFileName($primaryLog)
        $response.ContentType = "text/plain; charset=utf-8"
        $response.AddHeader("Content-Disposition", "attachment; filename=`"$filename`"")
        $response.ContentLength64 = $logBytes.Length
        $response.OutputStream.Write($logBytes, 0, $logBytes.Length)
        $response.Close()
    }
    else {
        Write-JsonResponse $response @{ error = "No iperf log found" } 404
    }
}

Register-ApiRoute "GET" "/api/iperf/remote-log" {
    # UDP 計測で受け取ったサーバー側のログのダウンロード。ip がなければ最新のものを返す
    # 機器の IP はファイル名に使うので、パスの区切りなどの文字を置き換えてから使う
    # 入力: ?ip=機器の IP  結果: ログの中身 / 無いとき 404
    $targetIp = $request.QueryString["ip"]
    $remoteLog = if ($targetIp) {
        Join-Path $syncHash.SessionDir ("remote_iperf_" + ($targetIp -replace '[\\/:*?"<>|]', '_') + ".log")
    }
    else {
        Get-ChildItem -Path $syncHash.SessionDir -Filter "remote_iperf_*.log" -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName
    }
    if ($remoteLog -and (Test-Path -LiteralPath $remoteLog)) {
        $logBytes = [System.IO.File]::ReadAllBytes($remoteLog)
        $response.ContentType = "text/plain; charset=utf-8"
        $response.AddHeader("Content-Disposition", "attachment; filename=`"$([System.IO.Path]::GetFileName($remoteLog))`"")
        $response.ContentLength64 = $logBytes.Length
        $response.OutputStream.Write($logBytes, 0, $logBytes.Length)
        $response.Close()
    }
    else {
        Write-JsonResponse $response @{ error = "No iperf server-side log found" } 404
    }
}

Register-ApiRoute "GET" "/api/iperf/server/status" {
    # 【iperf3 サーバーの状態】入力: なし  結果: { status, running, port, startTime, output, logFile }
    $st = $syncHash.IperfServerState
    Write-JsonResponse $response @{
        status    = "success"
        running   = $st.Running
        port      = $st.Port
        startTime = $st.StartTime
        output    = $st.Output
        logFile   = $st.LogFile
    }
}

Register-ApiRoute "POST" "/api/iperf/server/start" {
    # 【iperf3 サーバーの開始】このPCを計測の相手にする。他の機器からの計測を受け付ける
    # 入力: { port } (省略すると 5201)  結果: { status, port, message } / すでに動作中なら 409、iperf3.exe が無いとき 404
    # 止めるまで別スレッドで動き続け、出力を $syncHash.IperfServerState.Output と iperf_server.log に書く
    if ($syncHash.IperfServerState.Running) {
        Write-JsonResponse $response @{ error = "iperf3 server is already running" } 409
        continue
    }

    $bodyStr = ""
    if ($null -ne $request.InputStream) {
        $reader = $null
        try {
            $reader = [System.IO.StreamReader]::new($request.InputStream, $request.ContentEncoding)
            $bodyStr = $reader.ReadToEnd()
        }
        catch {}
        finally {
            if ($null -ne $reader) { $reader.Dispose() }
        }
    }

    # 注意: $port は監視画面のHTTPポート (8081) を保持するスクリプト全体の変数のため別名にする
    # (以前は $port = 5201 で上書きし、iperf3 サーバー起動後は画面からの操作が「外部サイトからの要求」として拒否されていた)
    $iperfSrvPort = 5201
    if ($bodyStr) {
        try {
            $json = $bodyStr | ConvertFrom-Json
            if ($json.port -and [int]$json.port -ge 1 -and [int]$json.port -le 65535) { $iperfSrvPort = [int]$json.port }
        }
        catch {}
    }

    # iperf3.exe の場所を探す
    $iperfExe = Join-Path $syncHash.PSScriptRoot "iperf3.exe"
    if (-not (Test-Path $iperfExe)) {
        $iperfExe = Join-Path $syncHash.PSScriptRoot "iperf3.18_64\iperf3.exe"
    }
    if (-not (Test-Path $iperfExe)) {
        $iperfExe = Get-Command iperf3 -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
    }

    if ($iperfExe -and (Test-Path $iperfExe)) {
        $serverLogFile = Join-Path $syncHash.SessionDir "iperf_server.log"
        $tsStart = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        
        $syncHash.IperfServerState.Running = $true
        $syncHash.IperfServerState.Port = $iperfSrvPort
        $syncHash.IperfServerState.StartTime = $tsStart
        $syncHash.IperfServerState.LogFile = $serverLogFile
        $syncHash.IperfServerState.Output = "=== iperf3 Server Started at $tsStart on Port $iperfSrvPort ===`n"

        # Audit Log
        Log-Audit -action "IPERF_SERVER_START" -target "Port $iperfSrvPort" -details "iperf3 server started" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir

        # バックグラウンド実行
        $serverTaskScript = {
            param($exe, $srvPort, $sync, $sessDir, $logPath)
            $tmpLiveLog = Join-Path ([System.IO.Path]::GetTempPath()) "ndm_iperf_srv_tmp_$([guid]::NewGuid().ToString('N')).log"

            # この中だけの、iperf3 サーバーの記録を書く部品 (Common.psm1 の同じ名前の関数とは別物で、スレッドの外からは見えない)。
            # 記録に書けなくても測定は止めないので、失敗は無視する。
            function Write-ServerLog([string]$text) {
                try {
                    $text | Out-File -FilePath $logPath -Append -Encoding UTF8
                }
                catch {}
            }

            try {
                Write-ServerLog "-----------------------------------------------------------"
                Write-ServerLog "=== iperf3 Server Session Started at $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss')) ==="
                Write-ServerLog "Port: $srvPort"
                Write-ServerLog "Command: iperf3 -s -p $srvPort -i 1 --forceflush"
                Write-ServerLog "-----------------------------------------------------------"

                $cmdArgs = "-s -p $srvPort -i 1 --forceflush"
                $cmdArguments = "/c `"`"$exe`" $cmdArgs > `"$tmpLiveLog`" 2>&1`""

                $pInfo = New-Object System.Diagnostics.ProcessStartInfo
                $pInfo.FileName = "cmd.exe"
                $pInfo.Arguments = $cmdArguments
                $pInfo.UseShellExecute = $false
                $pInfo.CreateNoWindow = $true

                $proc = New-Object System.Diagnostics.Process
                $proc.StartInfo = $pInfo
                $null = $proc.Start()
                $sync.IperfServerState.Process = $proc

                # ファイル生成待機
                $waited = 0
                while (-not (Test-Path $tmpLiveLog) -and $waited -lt 3000 -and -not $proc.HasExited) {
                    Start-Sleep -Milliseconds 100
                    $waited += 100
                }

                [long]$byteOffset = 0
                $liveFs = $null
                try {
                    if (Test-Path $tmpLiveLog) {
                        try {
                            $liveFs = [System.IO.FileStream]::new(
                                $tmpLiveLog,
                                [System.IO.FileMode]::Open,
                                [System.IO.FileAccess]::Read,
                                [System.IO.FileShare]::ReadWrite)
                        } catch {}
                    }
                    # /api/iperf/server/stop が Running を false にするか、iperf3 が終わるまで、増えた出力を読み続ける
                    while (-not $proc.HasExited -and $sync.IperfServerState.Running) {
                        Start-Sleep -Milliseconds 300
                        if ($null -eq $liveFs) {
                            if (Test-Path $tmpLiveLog) {
                                try {
                                    $liveFs = [System.IO.FileStream]::new(
                                        $tmpLiveLog,
                                        [System.IO.FileMode]::Open,
                                        [System.IO.FileAccess]::Read,
                                        [System.IO.FileShare]::ReadWrite)
                                } catch {}
                            }
                            if ($null -eq $liveFs) { continue }
                        }
                        try {
                            $fileLen = $liveFs.Length
                            if ($fileLen -gt $byteOffset) {
                                $null = $liveFs.Seek($byteOffset, [System.IO.SeekOrigin]::Begin)
                                $readLen = [int]($fileLen - $byteOffset)
                                $buf = [byte[]]::new($readLen)
                                $read = $liveFs.Read($buf, 0, $readLen)
                                if ($read -gt 0) {
                                    $byteOffset += $read
                                    $chunk = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
                                    foreach ($ln in ($chunk -split "`n")) {
                                        $trimmed = $ln.TrimEnd("`r")
                                        if ($trimmed) {
                                            $nowTs = Get-Date -Format "HH:mm:ss"
                                            $fl = "[$nowTs] $trimmed"
                                            $sync.IperfServerState.Output += $fl + "`n"
                                            Write-ServerLog $fl
                                        }
                                    }
                                }
                            }
                        }
                        catch {}
                    }

                    # 残りデータの吸い出し
                    Start-Sleep -Milliseconds 200
                    if ($null -eq $liveFs -and (Test-Path $tmpLiveLog)) {
                        try {
                            $liveFs = [System.IO.FileStream]::new(
                                $tmpLiveLog,
                                [System.IO.FileMode]::Open,
                                [System.IO.FileAccess]::Read,
                                [System.IO.FileShare]::ReadWrite)
                        } catch {}
                    }
                    if ($null -ne $liveFs) {
                        try {
                            $fileLen = $liveFs.Length
                            if ($fileLen -gt $byteOffset) {
                                $null = $liveFs.Seek($byteOffset, [System.IO.SeekOrigin]::Begin)
                                $readLen = [int]($fileLen - $byteOffset)
                                $buf = [byte[]]::new($readLen)
                                $read = $liveFs.Read($buf, 0, $readLen)
                                if ($read -gt 0) {
                                    $chunk = [System.Text.Encoding]::UTF8.GetString($buf, 0, $read)
                                    foreach ($ln in ($chunk -split "`n")) {
                                        $trimmed = $ln.TrimEnd("`r")
                                        if ($trimmed) {
                                            $nowTs = Get-Date -Format "HH:mm:ss"
                                            $fl = "[$nowTs] $trimmed"
                                            $sync.IperfServerState.Output += $fl + "`n"
                                            Write-ServerLog $fl
                                        }
                                    }
                                }
                            }
                        }
                        catch {}
                    }
                }
                finally {
                    if ($null -ne $liveFs) {
                        try { $liveFs.Dispose() } catch {}
                        $liveFs = $null
                    }
                }

                if (-not $proc.HasExited) {
                    try { & taskkill /F /T /PID $proc.Id 2>$null } catch {}
                    try { $proc.Kill() } catch {}
                }
            }
            catch {
                $errMsg = "Error during server execution: $($_.Exception.Message)"
                $sync.IperfServerState.Output += $errMsg + "`n"
                Write-ServerLog $errMsg
            }
            finally {
                try { if (Test-Path $tmpLiveLog) { Remove-Item $tmpLiveLog -Force -ErrorAction SilentlyContinue } } catch {}
                $sync.IperfServerState.Running = $false
                $sync.IperfServerState.Process = $null
                $tsEnd = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
                Write-ServerLog "=== iperf3 Server Stopped at $tsEnd ==="
                Write-ServerLog "-----------------------------------------------------------"
            }
        }

        $serverPowerShell = [PowerShell]::Create().AddScript($serverTaskScript)
        $null = $serverPowerShell.AddArgument($iperfExe)
        $null = $serverPowerShell.AddArgument($iperfSrvPort)
        $null = $serverPowerShell.AddArgument($syncHash)
        $null = $serverPowerShell.AddArgument($syncHash.SessionDir)
        $null = $serverPowerShell.AddArgument($serverLogFile)
        $null = $serverPowerShell.BeginInvoke()

        Write-JsonResponse $response @{ status = "success"; port = $iperfSrvPort; message = "iperf3 server started" }
    }
    else {
        Write-JsonResponse $response @{ error = "iperf3.exe not found on server" } 404
    }
}

Register-ApiRoute "POST" "/api/iperf/server/stop" {
    # 【iperf3 サーバーの停止】入力: なし  結果: { status: "stopped" または "not_running" }
    if ($syncHash.IperfServerState.Running) {
        $syncHash.IperfServerState.Running = $false
        $srvProc = $syncHash.IperfServerState.Process
        if ($null -ne $srvProc -and -not $srvProc.HasExited) {
            try { & taskkill /F /T /PID $srvProc.Id 2>$null } catch {}
            try { $srvProc.Kill() } catch {}
        }
        $nowTs = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $syncHash.IperfServerState.Output += "=== iperf3 Server Stopped by user at $nowTs ===`n"
        Log-Audit -action "IPERF_SERVER_STOP" -target "Server" -details "iperf3 server stopped" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
        Write-JsonResponse $response @{ status = "stopped" }
    }
    else {
        Write-JsonResponse $response @{ status = "not_running" }
    }
}

Register-ApiRoute "GET" "/api/iperf/server/log" {
    # 【iperf3 サーバーのログのダウンロード】入力: なし  結果: ログの中身 / 無いとき 404
    $serverLog = Join-Path $syncHash.SessionDir "iperf_server.log"
    if ($serverLog -and (Test-Path $serverLog)) {
        $logBytes = [System.IO.File]::ReadAllBytes($serverLog)
        $filename = [System.IO.Path]::GetFileName($serverLog)
        $response.ContentType = "text/plain; charset=utf-8"
        $response.AddHeader("Content-Disposition", "attachment; filename=`"$filename`"")
        $response.ContentLength64 = $logBytes.Length
        $response.OutputStream.Write($logBytes, 0, $logBytes.Length)
        $response.Close()
    }
    else {
        Write-JsonResponse $response @{ error = "No iperf server log found" } 404
    }
}

Register-ApiRoute "POST" "/api/iperf/server/clear-log" {
    # 【iperf3 サーバーの表示の消去】画面用にためた出力だけを消す。iperf_server.log は消さない
    $syncHash.IperfServerState.Output = ""
    Write-JsonResponse $response @{ status = "cleared" }
}
