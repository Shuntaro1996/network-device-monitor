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
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $systemDir "modules\monitoring\RecordingHealth.psm1") -Force -DisableNameChecking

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

Describe "Get-CsvDataLossSeconds (古い記録が消え始めるまでの時間)" {
    It "空の状態からは、全世代の分を書き終えるまでの時間になること" {
        Get-CsvDataLossSeconds -CurrentBytes 0 -RotatedCount 0 -BytesPerSec 1000 -RotationBytes 1000 -MaxRotations 10 | Should Be 11
    }
    It "古いファイルが上限まであれば、今のファイルの残りだけになること" {
        Get-CsvDataLossSeconds -CurrentBytes 400 -RotatedCount 10 -BytesPerSec 100 -RotationBytes 1000 -MaxRotations 10 | Should Be 6
    }
    It "今のファイルが世代交代の大きさを超えていれば、0 になること" {
        Get-CsvDataLossSeconds -CurrentBytes 2000 -RotatedCount 10 -BytesPerSec 100 -RotationBytes 1000 -MaxRotations 10 | Should Be 0
    }
    It "増えていない機器は、時間を出さないこと" {
        Get-CsvDataLossSeconds -CurrentBytes 400 -RotatedCount 10 -BytesPerSec 0 | Should Be $null
    }
    It "0.1 秒間隔の目安 (10MB が約 3 時間) で、約 33 時間になること" {
        $hours = (Get-CsvDataLossSeconds -CurrentBytes 0 -RotatedCount 0 -BytesPerSec (10MB / (3 * 3600))) / 3600
        [math]::Round($hours) | Should Be 33
    }
}

Describe "Get-RetentionExpiries (保存日数で削除される記録)" {
    $reports = Join-Path $TestDrive "Reports"
    foreach ($name in @("20261001_090000", "20261010_090000", "device_logs", "Configs", "20261020_090000")) {
        $null = New-Item -ItemType Directory -Path (Join-Path $reports $name) -Force
    }
    $active = Join-Path $reports "20261020_090000"

    It "期限の早い順に返し、残すフォルダと今のフォルダを除くこと" {
        $items = @(Get-RetentionExpiries -ReportsDirectory $reports -RetentionDays 30 -ActiveSessionDir $active)
        @($items | ForEach-Object { $_.Name }) -join "," | Should Be "20261001_090000,20261010_090000"
        $items[0].ExpiresAt | Should Be ([datetime]"2026-10-31 09:00:00")
    }
    It "保存日数が 0 のときは何も返さないこと" {
        @(Get-RetentionExpiries -ReportsDirectory $reports -RetentionDays 0).Count | Should Be 0
    }
}

Describe "Get-DataLossIssues (消える前の知らせ)" {
    $now = [datetime]"2026-11-03 12:00:00"

    It "12 時間以内の機器だけを知らせ、一番早い時間を文章に入れること" {
        $limits = @(
            [pscustomobject]@{ Ip = "192.0.2.1"; Seconds = 20 * 3600 },
            [pscustomobject]@{ Ip = "192.0.2.2"; Seconds = 5.2 * 3600 },
            [pscustomobject]@{ Ip = "192.0.2.3"; Seconds = 8 * 3600 }
        )
        $issues = Get-DataLossIssues -CsvLimits $limits -Now $now
        $issues.Count | Should Be 1
        $issues[0].kind | Should Be "data-limit"
        $issues[0].hoursLeft | Should Be 5.2
        $issues[0].message | Should Match "あと約 5\.2 時間"
        $issues[0].message | Should Match "192\.0\.2\.2 ほか 1 台"
    }
    It "余裕があれば知らせないこと" {
        (Get-DataLossIssues -CsvLimits @([pscustomobject]@{ Ip = "192.0.2.1"; Seconds = 13 * 3600 }) -Now $now).Count | Should Be 0
    }
    It "1 時間未満は「1 時間以内」と書くこと" {
        (Get-DataLossIssues -CsvLimits @([pscustomobject]@{ Ip = "192.0.2.1"; Seconds = 600 }) -Now $now)[0].message | Should Match "あと1 時間以内"
    }
    It "消え始めた機器は、残り時間ではなく消えていることを知らせること" {
        $issues = Get-DataLossIssues -CsvLimits @([pscustomobject]@{ Ip = "192.0.2.1"; Seconds = 0 }) -LosingIps @("192.0.2.1") -Now $now
        $issues.Count | Should Be 1
        $issues[0].kind | Should Be "data-losing"
        $issues[0].severity | Should Be "critical"
    }
    It "保存期間は 72 時間前から知らせ、件数を文章に入れること" {
        $items = @(
            [pscustomobject]@{ Name = "20261006_120000"; ExpiresAt = $now.AddHours(48) },
            [pscustomobject]@{ Name = "20261007_120000"; ExpiresAt = $now.AddHours(70) },
            [pscustomobject]@{ Name = "20261020_120000"; ExpiresAt = $now.AddHours(400) }
        )
        $issues = Get-DataLossIssues -RetentionItems $items -RetentionDays 30 -Now $now
        $issues[0].kind | Should Be "retention"
        $issues[0].hoursLeft | Should Be 48
        $issues[0].message | Should Match "20261006_120000 ほか 1 件"
        $issues[0].message | Should Match "30 日"
    }
    It "消える予定がなくなっても、回復の通知は送らないこと" {
        @((Get-IssueNotificationChanges -Notified @{ "retention" = "warning"; "data-limit" = "warning"; "data-losing" = "critical" } -Issues @()).Recovered).Count | Should Be 0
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

        # 保存期間があと約 24 時間で切れる、過去の記録のフォルダを置く
        $oldSessionName = (Get-Date).AddDays(-29).ToString("yyyyMMdd_HHmmss")
        $null = New-Item -ItemType Directory -Path (Join-Path $workDir "Reports\$oldSessionName") -Force

        $noBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[{"ip":"127.0.0.1","name":"Self","group":"T","image":"router"}]', $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), "{`"autoShutdownOnDisconnect`": false, `"pollInterval`": 500, `"webhookEnabled`": true, `"webhookUrl`": `"http://127.0.0.1:$receiverPort/hook`"}", $noBom)

        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        # サーバーを動かす PowerShell。環境変数 NDM_TEST_SERVER_SHELL があればそれ (Run-Tests.ps1 -ServerShell pwsh で 7)、無ければ 5.1
        $startInfo.FileName = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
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
            @($received | Where-Object { $_ -match '書き込めません' }).Count | Should Be 0
        }

        It "保存期間が近い記録を、残り時間と一緒に知らせること" {
            # 一覧のどの要素も、種類と文章を持っていること (配列が混ざると、画面に中身のない行が出る)
            $raw = (Invoke-WebRequest -Uri "$baseUrl/api/status" -UseBasicParsing -TimeoutSec 5).Content
            $all = @(($raw | ConvertFrom-Json)._recording)
            $all.Count | Should BeGreaterThan 0
            @($all | Where-Object { $_ -is [array] -or -not $_.kind -or -not $_.message }).Count | Should Be 0
            $retention = @($all | Where-Object { $_.kind -eq "retention" })
            $retention.Count | Should Be 1
            [math]::Round($retention[0].hoursLeft) | Should Be 24
            $retention[0].message | Should Match $oldSessionName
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
            (& $waitUntil { @($received | Where-Object { $_ -match '書き込めません' }).Count -gt 0 } 20) | Should Be $true
        }

        It "同じ異常が続いている間は、通知を繰り返さないこと" {
            Start-Sleep -Seconds 20
            & $pumpReceiver
            @($received | Where-Object { $_ -match '書き込めません' }).Count | Should Be 1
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
