# ==============================================================================
# RecordingHealth.Tests.ps1 - 記録の見守りのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 1. 判定の関数を、さまざまな状態で確かめます (空き容量が少ない状態などを実際に作らずに済みます)。
# 2. サーバーを実際に動かし、CSV を開けないようにして、画面用の知らせと Webhook の通知を確かめます。
#
# 【実機の設定を守るしくみ】
# 一時フォルダへ system をコピーして動かします。実際の devices.json / config.json は使いません。
# 通知の送り先は、このテストの中で開く模擬の受信口です。外部へは通信しません。
#
# 【変更するときの注意】
# - 見守りは 15 秒ごと、書き込みは 10 秒ごとなので、結果は最大 60 秒待ちます。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\Common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $systemDir "modules\RecordingHealth.psm1") -Force -DisableNameChecking

# サーバーの API には合言葉が必要なので、このファイルの呼び出しすべてにヘッダーを付ける
$authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
$PSDefaultParameterValues = @{ "Invoke-RestMethod:Headers" = $authHeaders; "Invoke-WebRequest:Headers" = $authHeaders }

Describe "Get-RecordingIssues (知らせの判定)" {
    It "問題がなければ知らせが 0 件で、配列のまま返ること" {
        $issues = Get-RecordingIssues -LoggingEnabled $true -FreeBytes 50GB -DriveName "C:\"
        $issues.GetType().IsArray | Should Be $true
        $issues.Count | Should Be 0
    }

    It "書き込めない機器を、重大な知らせにすること" {
        $issues = Get-RecordingIssues -WriteFailedIps @("192.0.2.1", "192.0.2.2", "192.0.2.3")
        $issues.Count | Should Be 1
        $issues[0].kind | Should Be "write-failed"
        $issues[0].severity | Should Be "critical"
        $issues[0].notify | Should Be $true
        $issues[0].message | Should Match "192\.0\.2\.1 ほか 2 台"
    }

    It "更新されていない機器を知らせること" {
        $issues = Get-RecordingIssues -StaleIps @("192.0.2.9")
        $issues[0].kind | Should Be "not-updating"
        $issues[0].message | Should Match "192\.0\.2\.9"
    }

    It "空き容量に応じて、警告と重大を分けること" {
        (Get-RecordingIssues -FreeBytes 2GB).Count | Should Be 0
        (Get-RecordingIssues -FreeBytes 900MB -DriveName "C:\")[0].severity | Should Be "warning"
        (Get-RecordingIssues -FreeBytes 100MB -DriveName "C:\")[0].severity | Should Be "critical"
        (Get-RecordingIssues -FreeBytes 100MB -DriveName "C:\")[0].message | Should Match "100 MB"
    }

    It "空き容量を調べられないときは知らせないこと" {
        (Get-RecordingIssues -FreeBytes $null).Count | Should Be 0
    }

    It "記録をオフにしているときは、画面に出すだけで通知しないこと" {
        $issues = Get-RecordingIssues -LoggingEnabled $false
        $issues[0].kind | Should Be "logging-off"
        $issues[0].notify | Should Be $false
    }
}

Describe "Get-RecordingStaleSeconds (止まっていると判断するまでの時間)" {
    It "短い間隔では下限の 120 秒になること" {
        Get-RecordingStaleSeconds -PollIntervalMs 100 | Should Be 120
    }
    It "長い間隔では間隔に合わせて延びること" {
        Get-RecordingStaleSeconds -PollIntervalMs 60000 | Should Be 210
    }
}

Describe "Get-IssueNotificationChanges (通知するかどうか)" {
    $failed = @{ kind = "write-failed"; severity = "critical"; message = "m"; notify = $true }
    $diskWarn = @{ kind = "disk-low"; severity = "warning"; message = "m"; notify = $true }
    $diskCritical = @{ kind = "disk-low"; severity = "critical"; message = "m"; notify = $true }
    $off = @{ kind = "logging-off"; severity = "info"; message = "m"; notify = $false }

    It "新しい異常を通知し、続いている間は再び通知しないこと" {
        $first = Get-IssueNotificationChanges -Notified @{} -Issues @($failed)
        @($first.New).Count | Should Be 1
        $second = Get-IssueNotificationChanges -Notified $first.Notified -Issues @($failed)
        @($second.New).Count | Should Be 0
        @($second.Recovered).Count | Should Be 0
    }

    It "消えた異常を、回復として返すこと" {
        $changes = Get-IssueNotificationChanges -Notified @{ "write-failed" = "critical" } -Issues @()
        @($changes.Recovered)[0] | Should Be "write-failed"
        $changes.Notified.Count | Should Be 0
    }

    It "警告から重大に悪化したら通知し直すが、良くなったときは通知しないこと" {
        @((Get-IssueNotificationChanges -Notified @{ "disk-low" = "warning" } -Issues @($diskCritical)).New).Count | Should Be 1
        @((Get-IssueNotificationChanges -Notified @{ "disk-low" = "critical" } -Issues @($diskWarn)).New).Count | Should Be 0
    }

    It "通知しない知らせは対象にしないこと" {
        $changes = Get-IssueNotificationChanges -Notified @{} -Issues @($off)
        @($changes.New).Count | Should Be 0
        $changes.Notified.Count | Should Be 0
    }
}

Describe "記録の見守り (サーバーを起動して確認)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_Recording_$([Guid]::NewGuid().ToString('N'))"
    $serverProcess = $null
    $receiver = $null
    try {
        $copySystem = Join-Path $workDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }

        $tcpProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $tcpProbe.Start(); $port = $tcpProbe.LocalEndpoint.Port; $tcpProbe.Stop()

        # 通知を受ける模擬の受信口。受け取った内容を $received にためる
        $receiver = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $receiver.Start()
        $receiverPort = $receiver.LocalEndpoint.Port
        $received = New-Object System.Collections.ArrayList
        $pumpReceiver = {
            while ($receiver.Pending()) {
                $client = $receiver.AcceptTcpClient()
                try {
                    $stream = $client.GetStream()
                    $buffer = New-Object byte[] 65536
                    $text = ""
                    $quietSince = [DateTime]::Now
                    # 本文が遅れて届くことがあるので、0.7 秒届かなくなるまで読む
                    while (([DateTime]::Now - $quietSince).TotalMilliseconds -lt 700) {
                        if ($stream.DataAvailable) {
                            $count = $stream.Read($buffer, 0, $buffer.Length)
                            $text += [System.Text.Encoding]::UTF8.GetString($buffer, 0, $count)
                            $quietSince = [DateTime]::Now
                        }
                        else { Start-Sleep -Milliseconds 50 }
                    }
                    $reply = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
                    $stream.Write($reply, 0, $reply.Length)
                    $null = $received.Add($text)
                }
                finally { $client.Close() }
            }
        }

        $noBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[{"ip":"127.0.0.1","name":"Self","group":"T","image":"router"}]', $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), "{`"autoShutdownOnDisconnect`": false, `"pollInterval`": 500, `"webhookEnabled`": true, `"webhookUrl`": `"http://127.0.0.1:$receiverPort/hook`"}", $noBom)

        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = "powershell.exe"
        $startInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $copySystem 'Server.ps1')`" -Port $port"
        $startInfo.WorkingDirectory = $copySystem
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $serverProcess = [System.Diagnostics.Process]::Start($startInfo)
        $baseUrl = "http://localhost:$port"

        $ready = $false
        for ($attempt = 0; $attempt -lt 60 -and -not $ready; $attempt++) {
            try { $ready = (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 2).status -eq "ok" } catch {}
            if (-not $ready) { Start-Sleep -Seconds 1 }
        }

        # 条件を満たすまで、受信口の処理を動かしながら待つ。満たせば $true
        $waitUntil = {
            param([scriptblock]$condition, [int]$seconds = 60)
            $deadline = [DateTime]::Now.AddSeconds($seconds)
            while ([DateTime]::Now -lt $deadline) {
                & $pumpReceiver
                if (& $condition) { return $true }
                Start-Sleep -Milliseconds 500
            }
            return $false
        }
        $getKinds = { @((Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 5)._recording | ForEach-Object { $_.kind }) }

        It "正常な間は、記録の異常の知らせが出ないこと" {
            $ready | Should Be $true
            Start-Sleep -Seconds 20
            & $pumpReceiver
            $kinds = & $getKinds
            ($kinds -contains "write-failed") | Should Be $false
            ($kinds -contains "not-updating") | Should Be $false
            @($received | Where-Object { $_ -match "recording" }).Count | Should Be 0
        }

        $reportsDir = Join-Path $workDir "Reports"
        $csvPath = Get-ChildItem -LiteralPath $reportsDir -Recurse -Filter "127.0.0.1.csv" | Select-Object -First 1 -ExpandProperty FullName

        It "CSV に書き込めなくなると、画面用の知らせと Webhook の通知が出ること" {
            $csvPath | Should Not BeNullOrEmpty
            # ほかのソフトがファイルを独占して開いている状態を作る
            $script:heldLock = [System.IO.File]::Open($csvPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
            (& $waitUntil { (& $getKinds) -contains "write-failed" }) | Should Be $true
            # 画面は一覧の各要素から message を読むので、二重の配列になっていないこと
            $raw = (Invoke-WebRequest -Uri "$baseUrl/api/status" -UseBasicParsing -TimeoutSec 5).Content
            $raw | Should Not Match '"_recording"\s*:\s*\[\s*\['
            (& $waitUntil { @($received | Where-Object { $_ -match '"eventType"\s*:\s*"recording"' }).Count -gt 0 } 20) | Should Be $true
        }

        It "同じ異常が続いている間は、通知を繰り返さないこと" {
            Start-Sleep -Seconds 20
            & $pumpReceiver
            @($received | Where-Object { $_ -match '"eventType"\s*:\s*"recording"' }).Count | Should Be 1
        }

        It "書き込めるようになると知らせが消え、回復の通知が出ること" {
            if ($script:heldLock) { $script:heldLock.Close(); $script:heldLock = $null }
            (& $waitUntil { (& $getKinds) -notcontains "write-failed" }) | Should Be $true
            (& $waitUntil { @($received | Where-Object { $_ -match '"eventType"\s*:\s*"recording-ok"' }).Count -eq 1 } 20) | Should Be $true
        }
    }
    finally {
        if ($script:heldLock) { $script:heldLock.Close(); $script:heldLock = $null }
        if ($serverProcess -and -not $serverProcess.HasExited) {
            try { $null = Invoke-RestMethod -Uri "http://localhost:$port/api/shutdown" -Method Post -TimeoutSec 3 } catch {}
            if (-not $serverProcess.WaitForExit(10000)) { try { $serverProcess.Kill() } catch {} }
        }
        if ($receiver) { try { $receiver.Stop() } catch {} }
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
