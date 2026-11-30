# ==============================================================================
# Watchdog.ps1 - 監視サーバー外形死活監視（Health Check）＆自動復旧常駐スクリプト
# ==============================================================================
# 【役割】
# 1. system/Server.ps1 を子プロセスとして起動・監視します。
# 2. 起動直後は 200ms 間隔で http://localhost:8081/api/health の応答開始を検知し、
#    サーバーの準備が完全に整った瞬間にブラウザを自動起動します（「接続できませんでした」を防止）。
# 3. 稼働中は 15秒ごとに http://localhost:8081/api/health を叩き、プロセスが生きているだけでなく
#    「内部のPing監視ループやWebサーバーが正常に応答しているか（ハングアップしていないか）」を検証します。
# 4. 連続3回タイムアウトまたは応答停止を検知した場合、ハングアップとみなしてプロセスを強制終了（Kill）し、
#    3秒後に自動再起動（自己治癒・自動復旧）します。
# 5. 正常終了（ExitCode = 0）時は、自身も安全に終了します。
# ==============================================================================

param(
    [int]$Port = 8081,
    [int]$CheckIntervalSec = 15,
    [int]$HealthTimeoutSec = 5,
    [int]$MaxConsecutiveFails = 3,
    [int]$CircuitBreakerLimit = 5,
    [switch]$LaunchBrowser,
    [switch]$RunPreflight
)

# 同じ相手 (このサーバー) へ同時に開ける接続の数の上限を広げる。
# なぜ: .NET の標準では 2 本までで、前の確認の接続がまだ閉じ切っていないと、次の死活確認が順番待ちになり、
#   サーバーが元気でも「応答なし」と判断して再起動してしまうことがあるため。
# 変更するときの注意: この見張りのプロセスの中だけの設定で、サーバーや PC 全体の設定は変えない。
[System.Net.ServicePointManager]::DefaultConnectionLimit = 32

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$serverScript = Join-Path $scriptDir "Server.ps1"
$debugLog = Join-Path $scriptDir "debug.log"

# 【サーバーを起動する PowerShell】
# 目的: この見張り (Watchdog) と同じ PowerShell でサーバーを起動する。
#   Start-Monitor.bat が Windows PowerShell 5.1 で起動したら 5.1、PowerShell 7 (pwsh) で起動したら 7 でサーバーも動く。
# 結果: 起動するプログラムの場所。7 のときは、今動いている 7 と同じフォルダ ($PSHOME) の pwsh.exe。
#   見つからないとき (普通は起きない) は、名前で pwsh を探し、それも無ければ 5.1 (powershell.exe) を使う。
# なぜか: 以前は 5.1 の powershell.exe を名前で指定していたので、7 で起動しても、サーバーだけは 5.1 で動いていた。
# 変更するときの注意: 5.1 には PSEdition が "Desktop"、7 には "Core" と入っている。5.1 のときは今までどおり powershell.exe を使う
function Get-ServerShellPath {
    if ($PSVersionTable.PSEdition -eq 'Core') {
        $sameShell = Join-Path $PSHOME 'pwsh.exe'
        if ([System.IO.File]::Exists($sameShell)) { return $sameShell }
        $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
        if ($pwshCmd) { return $pwshCmd.Source }
    }
    return 'powershell.exe'
}
$serverShell = Get-ServerShellPath

# If invoked from Start-Monitor.bat with -RunPreflight, execute BOM check and Prerequisite check in-process
# to avoid spawning multiple separate powershell.exe processes (saves ~1.5s startup time).
if ($RunPreflight) {
    $bomScript = Join-Path $scriptDir "tools\Ensure-Utf8Bom.ps1"
    if ([System.IO.File]::Exists($bomScript)) {
        try { & $bomScript -Quiet } catch {}
    }
    $prereqScript = Join-Path $scriptDir "tools\Check-Prerequisites.ps1"
    if ([System.IO.File]::Exists($prereqScript)) {
        try { & $prereqScript } catch {}
    }
}

function Write-WatchdogLog([string]$msg, [string]$color = "Cyan") {
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] [WATCHDOG] $msg"
    Write-Host $line -ForegroundColor $color
    try {
        [System.IO.File]::AppendAllText($debugLog, "$line`r`n", [System.Text.Encoding]::UTF8)
    } catch {}
}

# ブラウザで開く URL。合言葉を付けて開くと、サーバーがブラウザに記憶させてから「/」へ移動させる
# 合言葉を読めないときは合言葉なしで開く (「開けません」の案内が表示されるので、原因に気づける)
function Get-MonitorUrl {
    try {
        Import-Module (Join-Path $scriptDir "modules\core\Common.psm1") -DisableNameChecking -ErrorAction Stop
        return "http://localhost:$Port/?auth=$(Get-AppAuthToken)"
    } catch {
        Write-WatchdogLog "[WARNING] Could not read the access token: $($_.Exception.Message)" "Yellow"
        return "http://localhost:$Port/"
    }
}

# すでに起動中なら、2 つ目のサーバーを起動せず、画面だけ開いて終わる
# (別のブラウザで「開けません」と出たときに Start-Monitor.bat で開き直すための動作)
$probeResponse = $null
try {
    $probe = [System.Net.HttpWebRequest]::Create("http://localhost:$Port/api/health")
    $probe.Proxy = $null
    $probe.Timeout = 2000
    $probe.Method = "GET"
    $probeResponse = $probe.GetResponse()
    $probeCode = [int]$probeResponse.StatusCode
    if ($probeCode -eq 200) {
        Write-WatchdogLog "Server is already running on port $Port." "Green"
        if ($LaunchBrowser) { Start-Process (Get-MonitorUrl) }
        exit 0
    }
} catch [System.Net.WebException] {
    if ($_.Exception.Response) {
        try { $_.Exception.Response.Dispose() } catch {}
    }
} catch {}
finally {
    if ($null -ne $probeResponse) {
        try { $probeResponse.Dispose() } catch {}
    }
}

Write-WatchdogLog "Watchdog started (Target: http://localhost:$Port/api/health, Interval: ${CheckIntervalSec}s, PowerShell $($PSVersionTable.PSVersion))" "Green"

$crashCount = 0
$browserLaunched = $false

while ($true) {
    Write-WatchdogLog "Launching Server.ps1 process..." "Gray"
    
    # Launch Server.ps1 as child process
    # 見張る番号とサーバーの番号を必ずそろえるため、-Port を渡す
    # (渡さないとサーバーは 8081 で動き、指定した番号を見張り続けて「応答なし」と判断し、再起動を繰り返す)
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    # この見張りと同じ PowerShell (5.1 か 7) で起動する (上の Get-ServerShellPath を参照)
    $psi.FileName = $serverShell
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$serverScript`" -Port $Port"
    $psi.WorkingDirectory = $scriptDir
    $psi.UseShellExecute = $false
    
    $proc = [System.Diagnostics.Process]::Start($psi)
    if ($null -eq $proc) {
        Write-WatchdogLog "[ERROR] Failed to start Server.ps1 process." "Red"
        Start-Sleep -Seconds 3
        continue
    }

    $pidVal = $proc.Id
    Write-WatchdogLog "Server.ps1 started (PID: $pidVal). Waiting for HTTP listener readiness..." "Green"

    # Fast readiness probe (poll every 200ms up to 20s until HTTP listener responds)
    $healthUrl = "http://localhost:$Port/api/health"
    $readySw = [System.Diagnostics.Stopwatch]::StartNew()
    $serverReady = $false
    while (-not $proc.HasExited -and $readySw.Elapsed.TotalSeconds -lt 20) {
        $resp = $null
        try {
            $req = [System.Net.HttpWebRequest]::Create($healthUrl)
            $req.Proxy = $null
            $req.Timeout = 1000
            $req.Method = "GET"
            $resp = $req.GetResponse()
            $statusCode = [int]$resp.StatusCode
            if ($statusCode -eq 200) {
                $serverReady = $true
                break
            }
        } catch [System.Net.WebException] {
            if ($_.Exception.Response) {
                try { $_.Exception.Response.Dispose() } catch {}
            }
        } catch {}
        finally {
            if ($null -ne $resp) {
                try { $resp.Dispose() } catch {}
            }
        }
        Start-Sleep -Milliseconds 200
    }

    if ($serverReady) {
        $elapsedMs = [int]$readySw.Elapsed.TotalMilliseconds
        Write-WatchdogLog "Server HTTP listener ready in ${elapsedMs}ms (http://localhost:$Port/)" "Green"
        if ($LaunchBrowser -and -not $browserLaunched) {
            Write-WatchdogLog "Opening Web UI in browser (http://localhost:$Port)..." "Cyan"
            try {
                Start-Process (Get-MonitorUrl)
                $browserLaunched = $true
            } catch {}
        }
    }

    # Wait before first periodic health check
    for ($i = 0; $i -lt $CheckIntervalSec; $i++) {
        if ($proc.HasExited) { break }
        Start-Sleep -Seconds 1
    }

    $consecutiveHangFails = 0
    # 一定時間 (10分) 安定稼働したらクラッシュ回数をリセットする
    # (リセットしないと、長期運用で散発的に起きた再起動が積算され「短時間に連続5回」の判定が誤発動する)
    $stableResetSec = 600
    $instanceSw = [System.Diagnostics.Stopwatch]::StartNew()

    # Monitoring loop for this process instance
    while (-not $proc.HasExited) {
        $isHealthy = $false

        $resp = $null
        try {
            $req = [System.Net.HttpWebRequest]::Create($healthUrl)
            $req.Proxy = $null
            $req.Timeout = $HealthTimeoutSec * 1000
            $req.Method = "GET"
            
            $resp = $req.GetResponse()
            $statusCode = [int]$resp.StatusCode
            if ($statusCode -eq 200) {
                $isHealthy = $true
            }
        } catch [System.Net.WebException] {
            $webEx = $_.Exception
            if ($webEx.Response) {
                $statusCode = [int]$webEx.Response.StatusCode
                try { $webEx.Response.Dispose() } catch {}
                # 503 = loop unresponsive
            }
        } catch {}
        finally {
            if ($null -ne $resp) {
                try { $resp.Dispose() } catch {}
            }
        }

        if ($proc.HasExited) { break }

        if ($isHealthy) {
            $consecutiveHangFails = 0
            if ($crashCount -gt 0 -and $instanceSw.Elapsed.TotalSeconds -ge $stableResetSec) {
                Write-WatchdogLog "Server stable for $stableResetSec s. Resetting crash counter ($crashCount -> 0)." "Green"
                $crashCount = 0
            }
        } else {
            $consecutiveHangFails++
            Write-WatchdogLog "[WARNING] Health check probe failed ($consecutiveHangFails/$MaxConsecutiveFails) on PID $pidVal" "Yellow"

            if ($consecutiveHangFails -ge $MaxConsecutiveFails) {
                Write-WatchdogLog "[CRITICAL] Server hang/unresponsive detected (3 consecutive health timeouts). Killing PID $pidVal..." "Red"
                try {
                    $proc.Kill()
                } catch {}
                # クラッシュ回数は下の「Abnormal termination」処理で1回だけ数える (ここで数えると二重カウントになる)
                break
            }
        }

        # Wait for next health probe, checking if process exited every 1 second
        for ($i = 0; $i -lt $CheckIntervalSec; $i++) {
            if ($proc.HasExited) { break }
            Start-Sleep -Seconds 1
        }
    }

    # Process terminated
    $exitCode = 0
    try {
        $null = $proc.WaitForExit(3000)
        $exitCode = $proc.ExitCode
    } catch {}

    if ($exitCode -eq 0 -and $consecutiveHangFails -lt $MaxConsecutiveFails) {
        Write-WatchdogLog "Server exited gracefully (ExitCode 0). Watchdog stopping." "Green"
        if ($null -ne $proc) { try { $proc.Dispose() } catch {} }
        break
    }

    # Abnormal termination or hang recovery
    $crashCount++
    Write-WatchdogLog "Abnormal termination detected (ExitCode: $exitCode, CrashCount: $crashCount)" "Red"

    if ($crashCount -ge $CircuitBreakerLimit) {
        Write-WatchdogLog "[CRITICAL] Circuit breaker triggered! Server crashed $crashCount consecutive times. Auto-restart aborted." "Red"
        Write-Host "`r`n[CRITICAL ERROR] サーバーが短時間に連続 $crashCount 回クラッシュしたため自動再起動を停止しました。" -ForegroundColor Red
        Write-Host "エラー内容は system\debug.log をご確認ください。キーを押すと終了します..." -ForegroundColor Yellow
        if ($null -ne $proc) { try { $proc.Dispose() } catch {} }
        $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        break
    }

    if ($null -ne $proc) { try { $proc.Dispose() } catch {} }

    Write-WatchdogLog "Auto-recovering: restarting Server.ps1 in 3 seconds..." "Yellow"
    Start-Sleep -Seconds 3
}
