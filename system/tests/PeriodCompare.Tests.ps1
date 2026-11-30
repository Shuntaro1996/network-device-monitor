# ==============================================================================
# PeriodCompare.Tests.ps1 - 期間の比較のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 1. 集計の関数を、用意した監視記録のフォルダで確かめます。
# 2. サーバーを実際に動かし、/api/reports/compare の応答の形と入力の検査を確かめます。
#
# 【実機の設定を守るしくみ】
# 一時フォルダへ system をコピーして動かします。実際の devices.json / config.json は使いません。
#
# 【変更するときの注意】
# 応答の入れ子が深いので、JSON にするときに途中で切られていないこと (a.reachRate が読めること) も確かめています。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $systemDir "modules\reports\PeriodCompare.psm1") -Force -DisableNameChecking

# サーバーの API には合言葉が必要なので、このファイルの呼び出しすべてにヘッダーを付ける
$authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
$PSDefaultParameterValues = @{ "Invoke-RestMethod:Headers" = $authHeaders; "Invoke-WebRequest:Headers" = $authHeaders }

# 監視記録のフォルダを 1 つ作る
function New-TestSession {
    param([string]$Reports, [string]$Name, [hashtable]$Stats)
    $dir = Join-Path $Reports $Name
    $null = New-Item -ItemType Directory -Path $dir -Force
    if ($null -ne $Stats) {
        [System.IO.File]::WriteAllText((Join-Path $dir "_checkpoint.json"), ($Stats | ConvertTo-Json -Depth 4), [System.Text.Encoding]::UTF8)
    }
}

Describe "Get-PeriodStats (1 つの期間の集計)" {
    $reports = Join-Path $TestDrive "Reports"
    New-TestSession $reports "20261026_090000" @{ "192.0.2.1" = @{ total = 100; success = 100; failed = 0; avgLat = 10.0; minLat = 5.0; maxLat = 20.0; avgJitter = 1.0; maxOutageSec = 0; outage600ms = 1; outage5s = 0 } }
    New-TestSession $reports "20261028_090000" @{ "192.0.2.1" = @{ total = 300; success = 200; failed = 100; avgLat = 30.0; minLat = 3.0; maxLat = 90.0; avgJitter = 3.0; maxOutageSec = 12.5; outage600ms = 4; outage5s = 2 } }
    New-TestSession $reports "20261102_090000" @{ "192.0.2.1" = @{ total = 50; success = 50; failed = 0; avgLat = 1.0; minLat = 1.0; maxLat = 1.0; avgJitter = 0; maxOutageSec = 0; outage600ms = 0; outage5s = 0 } }
    New-TestSession $reports "20261027_090000" $null
    $null = New-Item -ItemType Directory -Path (Join-Path $reports "device_logs") -Force

    $result = Get-PeriodStats -ReportsDirectory $reports -From ([datetime]"2026-10-26") -To ([datetime]"2026-11-01")
    $device = $result.devices["192.0.2.1"]

    It "期間内の記録だけを集計すること" {
        $result.sessions | Should Be 2
        $device.total | Should Be 400
    }
    It "統計のない記録を、集計できなかった数として返すこと" {
        $result.skipped | Should Be 1
    }
    It "到達率を回数の合計から計算すること" {
        $device.reachRate | Should Be 75
    }
    It "平均の遅延に、回数で重みを付けること" {
        # (10×100 + 30×200) ÷ 300。単純に平均すると 20 になる
        $device.avgLat | Should Be 23.33
    }
    It "最大・最小・合計をそれぞれ正しく集めること" {
        $device.minLat | Should Be 3
        $device.maxLat | Should Be 90
        $device.maxOutageSec | Should Be 12.5
        $device.outage600ms | Should Be 5
        $device.outage5s | Should Be 2
    }
    It "最後の日も期間に含めること" {
        (Get-PeriodStats -ReportsDirectory $reports -From ([datetime]"2026-11-02") -To ([datetime]"2026-11-02")).sessions | Should Be 1
    }
    It "読めない統計があっても、ほかの記録の集計を続けること" {
        $brokenReports = Join-Path $TestDrive "Broken"
        New-TestSession $brokenReports "20261026_090000" @{ "192.0.2.1" = @{ total = 10; success = 10; failed = 0 } }
        $badDir = Join-Path $brokenReports "20261027_090000"
        $null = New-Item -ItemType Directory -Path $badDir -Force
        [System.IO.File]::WriteAllText((Join-Path $badDir "_checkpoint.json"), "{broken", [System.Text.Encoding]::UTF8)
        $broken = Get-PeriodStats -ReportsDirectory $brokenReports -From ([datetime]"2026-10-26") -To ([datetime]"2026-10-27")
        $broken.sessions | Should Be 1
        $broken.skipped | Should Be 1
    }
}

Describe "Get-PeriodComparison (2 つの期間の比較)" {
    $reports = Join-Path $TestDrive "Reports"
    New-TestSession $reports "20261026_090000" @{ "192.0.2.1" = @{ total = 100; success = 100; failed = 0 } }
    New-TestSession $reports "20261102_090000" @{ "192.0.2.1" = @{ total = 100; success = 50; failed = 50 }; "192.0.2.2" = @{ total = 10; success = 10; failed = 0 } }

    $result = Get-PeriodComparison -ReportsDirectory $reports -FromA ([datetime]"2026-10-26") -ToA ([datetime]"2026-11-01") -FromB ([datetime]"2026-11-02") -ToB ([datetime]"2026-11-08") -DeviceNames @{ "192.0.2.1" = "Router" }

    It "両方の期間の値を、機器ごとに並べること" {
        $row = @($result.devices | Where-Object { $_.ip -eq "192.0.2.1" })[0]
        $row.name | Should Be "Router"
        $row.a.reachRate | Should Be 100
        $row.b.reachRate | Should Be 50
    }
    It "片方の期間にしかない機器も残し、ないほうは空にすること" {
        $row = @($result.devices | Where-Object { $_.ip -eq "192.0.2.2" })[0]
        $row.name | Should Be "192.0.2.2"
        $row.a | Should Be $null
        $row.b.reachRate | Should Be 100
    }
}

Describe "/api/reports/compare (サーバーを起動して確認)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_Compare_$([Guid]::NewGuid().ToString('N'))"
    $serverProcess = $null
    try {
        $copySystem = Join-Path $workDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }

        # 保存日数で消されないよう、最近の日付で過去の記録を作る
        $dayA = (Get-Date).AddDays(-10)
        $dayB = (Get-Date).AddDays(-3)
        $reports = Join-Path $workDir "Reports"
        New-TestSession $reports ($dayA.ToString("yyyyMMdd") + "_090000") @{ "192.0.2.1" = @{ total = 100; success = 100; failed = 0; avgLat = 10.0 } }
        New-TestSession $reports ($dayB.ToString("yyyyMMdd") + "_090000") @{ "192.0.2.1" = @{ total = 100; success = 90; failed = 10; avgLat = 40.0 } }

        $tcpProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $tcpProbe.Start(); $port = $tcpProbe.LocalEndpoint.Port; $tcpProbe.Stop()

        $noBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[{"ip":"192.0.2.1","name":"Router","group":"T","image":"router"}]', $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), '{"autoShutdownOnDisconnect": false}', $noBom)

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

        $getCode = {
            param([string]$query)
            try { return [int](Invoke-WebRequest -Uri "$baseUrl/api/reports/compare?$query" -UseBasicParsing -TimeoutSec 15).StatusCode }
            catch { return [int]$_.Exception.Response.StatusCode }
        }

        It "2 つの期間の値を、機器名と一緒に返すこと" {
            $ready | Should Be $true
            $query = "fromA=$($dayA.ToString('yyyy-MM-dd'))&toA=$($dayA.ToString('yyyy-MM-dd'))&fromB=$($dayB.ToString('yyyy-MM-dd'))&toB=$($dayB.ToString('yyyy-MM-dd'))"
            $result = Invoke-RestMethod -Uri "$baseUrl/api/reports/compare?$query" -TimeoutSec 15
            $result.status | Should Be "success"
            $result.periodA.sessions | Should Be 1
            $row = @($result.devices)[0]
            $row.name | Should Be "Router"
            $row.a.reachRate | Should Be 100
            $row.b.reachRate | Should Be 90
            $row.b.avgLat | Should Be 40
        }

        It "記録がない期間でも、機器の一覧を配列で返すこと" {
            $raw = (Invoke-WebRequest -Uri "$baseUrl/api/reports/compare?fromA=2000-01-01&toA=2000-01-02&fromB=2000-02-01&toB=2000-02-02" -UseBasicParsing -TimeoutSec 15).Content
            $raw | Should Match '"devices"\s*:\s*\[\s*\]'
        }

        It "点検報告書の API が、機器名の入った HTML を返すこと (報告書に渡す値の選び出しの確認)" {
            # Server.ps1 の Get-SessionReportArguments が、報告書に必要な値をそろえて渡せているかを確かめる
            # 報告書は、まだ 1 回も測っていない機器を載せない。起動の直後は最初の Ping の結果がまだ無いことがある
            # (PowerShell 7 は起動が少し遅いので起きやすい) ので、機器の状態が付くまで待ってから頼む
            $measured = $false
            for ($wait = 0; $wait -lt 30 -and -not $measured; $wait++) {
                $row = (Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 10).'192.0.2.1'
                $measured = ($null -ne $row -and $row.status)
                if (-not $measured) { Start-Sleep -Seconds 1 }
            }
            $measured | Should Be $true
            # 状態は統計を更新する直前に書かれるので、統計にも入るよう少しだけ待つ
            Start-Sleep -Seconds 2
            $reportResponse = Invoke-WebRequest -Uri "$baseUrl/api/reports/export" -UseBasicParsing -TimeoutSec 30
            $reportResponse.StatusCode | Should Be 200
            $reportResponse.Content | Should Match "Router"
        }

        It "日付の形が違うときと、不足しているときと、順番が逆のときは 400 を返すこと" {
            (& $getCode "fromA=abc&toA=2026-01-02&fromB=2026-02-01&toB=2026-02-02") | Should Be 400
            (& $getCode "fromA=2026-01-01") | Should Be 400
            (& $getCode "fromA=2026-01-05&toA=2026-01-02&fromB=2026-02-01&toB=2026-02-02") | Should Be 400
        }
    }
    finally {
        if ($serverProcess -and -not $serverProcess.HasExited) {
            try { $null = Invoke-RestMethod -Uri "http://localhost:$port/api/shutdown" -Method Post -TimeoutSec 3 } catch {}
            if (-not $serverProcess.WaitForExit(10000)) { try { $serverProcess.Kill() } catch {} }
        }
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
