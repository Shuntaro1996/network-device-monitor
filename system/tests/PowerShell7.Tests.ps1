# ==============================================================================
# PowerShell7.Tests.ps1 - PowerShell 7 で起動したときに動くことのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# このツールは Windows PowerShell 5.1 と PowerShell 7 の両方で動くようにしています。
# 5.1 と 7 は中で使っている .NET の版が違い、同じ書き方でも結果が変わることがあります
# (例: 証明書の読み方、ファイルの文字コード、モジュールの置き場所)。
# ここでは見張り (Watchdog.ps1) を 7 で起動し、サーバーも 7 で動くこと、主な機能が動くことを確かめます。
# 7 で書いたファイル (機器の一覧・設定) を、このテスト (5.1 で動く) が読めることも確かめます。
# 5.1 と 7 を行き来しても、パスワードや日本語の名前が壊れないようにするためです。
#
# 【実機の設定を守るしくみ】
# 一時フォルダへ system をコピーして動かします。実際の devices.json / config.json は使いません。
# 機器は、この PC 自身 (127.0.0.1) と、どこにも届かない番号 (192.0.2.x) だけを登録します。
#
# 【変更するときの注意】
# - PowerShell 7 (pwsh) が入っていない PC では、7 で動かす確認は飛ばします (ソースの確認だけ行います)。
# - ほかのテストのサーバーも 7 で動かしたいときは、Run-Tests.ps1 / Run-InCopy.ps1 に -ServerShell pwsh を付けます。
#   そのためには、サーバーを起動するテストが環境変数 NDM_TEST_SERVER_SHELL を見る必要があります (下の確認で調べます)。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
$projectRoot = Split-Path -Parent $systemDir
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking
. (Join-Path $here "TlsTestServer.ps1")

$authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
$PSDefaultParameterValues = @{ "Invoke-RestMethod:Headers" = $authHeaders; "Invoke-WebRequest:Headers" = $authHeaders }

Describe "PowerShell 7 への対応 (ソースの確認)" {
    # -ServerShell pwsh で、サーバーを起動するテストをまとめて 7 で動かせるようにするため
    It "サーバーを起動するテストが、どれも NDM_TEST_SERVER_SHELL で起動する PowerShell を切り替えられること" {
        # サーバーを起動するテスト = 起動するプログラムの引数 (Arguments) に Server.ps1 を書いているテスト
        # (説明の文に Server.ps1 と書いてあるだけのテストは数えない)
        $launchers = @(Get-ChildItem -LiteralPath $here -Filter "*.Tests.ps1" -File | Where-Object {
                $text = [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8)
                $text -match '(?m)^[^#\r\n]*\.Arguments\s*=[^\r\n]*(Server\.ps1|\$serverScript)'
            })
        $launchers.Count | Should BeGreaterThan 5
        $missing = @($launchers | Where-Object { [System.IO.File]::ReadAllText($_.FullName, [System.Text.Encoding]::UTF8) -notmatch 'NDM_TEST_SERVER_SHELL' } | ForEach-Object { $_.Name })
        ($missing -join ',') | Should Be ''
    }

    # 以前は見張りが 5.1 (powershell.exe) を名前で指定していて、7 で起動してもサーバーだけは 5.1 で動いていた
    It "見張り (Watchdog.ps1) が、自分と同じ PowerShell でサーバーを起動すること" {
        $watchdog = [System.IO.File]::ReadAllText((Join-Path $systemDir "Watchdog.ps1"), [System.Text.Encoding]::UTF8)
        $watchdog | Should Match 'function Get-ServerShellPath'
        $watchdog | Should Match '\$psi\.FileName = \$serverShell'
        $watchdog | Should Not Match '\$psi\.FileName = "powershell\.exe"'
    }

    It "Start-Monitor.bat が、5.1 が無いときは PowerShell 7 (pwsh) で起動すること" {
        $bat = [System.Text.Encoding]::GetEncoding(932).GetString([System.IO.File]::ReadAllBytes((Join-Path $projectRoot "Start-Monitor.bat")))
        $bat | Should Match 'where powershell'
        $bat | Should Match 'where pwsh'
        $bat | Should Match '%NDM_PS% -NoProfile -ExecutionPolicy Bypass -File "system\\Watchdog\.ps1"'
    }
}

Describe "PowerShell 7 で起動したサーバー (見張りから起動して確認)" {
    $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($null -eq $pwshCmd) {
        It "PowerShell 7 (pwsh) が入っていないので、7 で動かす確認は飛ばす" -Skip { }
        return
    }

    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_Pwsh7_$([Guid]::NewGuid().ToString('N'))"
    $watchdogProcess = $null
    $serverPid = $null
    $tls = $null
    try {
        $copySystem = Join-Path $workDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }

        $tcpProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $tcpProbe.Start(); $port = $tcpProbe.LocalEndpoint.Port; $tcpProbe.Stop()

        $utf8Bom = New-Object System.Text.UTF8Encoding($true)
        $devicesPath = Join-Path $copySystem "devices.json"
        $configPath = Join-Path $copySystem "config.json"
        [System.IO.File]::WriteAllText($devicesPath, '[{"ip":"127.0.0.1","name":"ローカル","group":"本社","image":"pc"}]', $utf8Bom)
        [System.IO.File]::WriteAllText($configPath, '{"autoShutdownOnDisconnect": false}', $utf8Bom)

        # 見張りを PowerShell 7 で起動する (Start-Monitor.bat が 7 を選んだときと同じ形。画面の起動と事前の確認は省く)
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $pwshCmd.Source
        $startInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $copySystem 'Watchdog.ps1')`" -Port $port"
        $startInfo.WorkingDirectory = $copySystem
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $watchdogProcess = [System.Diagnostics.Process]::Start($startInfo)
        $baseUrl = "http://localhost:$port"

        $health = $null
        for ($attempt = 0; $attempt -lt 60 -and -not $health; $attempt++) {
            try { $h = Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 2; if ($h.status -eq "ok") { $health = $h } } catch {}
            if (-not $health) { Start-Sleep -Seconds 1 }
        }
        # 見張りが起動したサーバーのプロセス (見張りの子) を探す
        $child = @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($watchdogProcess.Id)" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -match 'Server\.ps1' })[0]
        if ($child) { $serverPid = $child.ProcessId }

        # Web の確認に使う HTTPS のサーバー。It の中で起動すると、下の finally から見えず (It は別の場所で動く) 止められないので、ここで起動する。
        # 止め忘れると、待ち受けのスレッドが残ってテストのプロセスが終われなくなる
        $tls = Start-TestTlsServer -ValidDays 30

        It "見張りとサーバーが PowerShell 7 で起動し、死活確認 (/api/health) が正常と答えること" {
            $health | Should Not BeNullOrEmpty
            $child | Should Not BeNullOrEmpty
            [System.IO.Path]::GetFileName($child.ExecutablePath) | Should Be "pwsh.exe"
        }

        It "Ping の監視が回り続け、この PC (127.0.0.1) に応答ありと出ること" {
            $okStatus = $null
            for ($wait = 0; $wait -lt 20 -and $okStatus -ne "Success"; $wait++) {
                $row = (Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 10).'127.0.0.1'
                if ($row) { $okStatus = [string]$row.rawStatus }
                if ($okStatus -ne "Success") { Start-Sleep -Seconds 1 }
            }
            $okStatus | Should Be "Success"
            $first = (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).lastPingLoopUtc
            Start-Sleep -Seconds 3
            (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).lastPingLoopUtc | Should Not Be $first
        }

        # 7 で暗号化したパスワードを、5.1 (このテスト) で戻せること。5.1 と 7 を行き来しても、パスワードを入れ直さずに済む
        It "7 で保存した機器のパスワードが暗号化されていて、5.1 でも元に戻せること" {
            $body = ConvertTo-Json -InputObject @(@{ ip = "192.0.2.20"; name = "V3 機器"; snmpVersion = "v3"; snmpUser = "u1"; snmpAuthProto = "SHA"; snmpAuthPass = "認証パス123" }) -Depth 4
            $res = Invoke-RestMethod -Uri "$baseUrl/api/devices/bulk" -Method Post -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType "application/json" -TimeoutSec 15
            $res.skipped | Should Be 0
            # @( ) で包まずに受け取る。5.1 の ConvertFrom-Json は配列を 1 つのまとまりで返すので、包むと配列がもう 1 段包まれ、
            # 下の Where-Object が機器を 1 台ずつ見られなくなる (変数に入れてからパイプに流すと、1 台ずつ流れる)
            $saved = [System.IO.File]::ReadAllText($devicesPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $v3 = @($saved | Where-Object { $_.ip -eq "192.0.2.20" })[0]
            $v3.name | Should Be "V3 機器"
            $v3.snmpAuthPass | Should Match '^enc:'
            (Unprotect-SecretString ([string]$v3.snmpAuthPass)) | Should Be "認証パス123"
        }

        # 以前の Out-File -Encoding UTF8 は、7 では目印 (BOM) を付けなかった。5.1 と同じ形で書くことを確かめる
        It "7 で保存した設定 (config.json) が、目印 (BOM) 付きの UTF-8 で、日本語のグループ名が 5.1 でも読めること" {
            $body = ConvertTo-Json -InputObject @{ frames = @(@{ name = "本社"; x = 1; y = 2; w = 300; h = 200 }) } -Depth 4
            $null = Invoke-RestMethod -Uri "$baseUrl/api/topology/group-frames" -Method Post -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType "application/json" -TimeoutSec 15
            $bytes = [System.IO.File]::ReadAllBytes($configPath)
            ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should Be $true
            $cfg = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            @($cfg.groupFrames)[0].name | Should Be "本社"
            $cfg.autoShutdownOnDisconnect | Should Be $false
        }

        It "7 で書いた監視の記録 (CSV) が、日本の Windows の文字コード (Shift_JIS) で書かれていること" {
            $sessionDir = (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).sessionDir
            $csvPath = Join-Path $sessionDir "127.0.0.1.csv"
            # 記録は 10 秒ごとにファイルへ書かれるので、書かれるまで待つ
            for ($wait = 0; $wait -lt 30 -and -not ((Test-Path -LiteralPath $csvPath) -and (Get-Item -LiteralPath $csvPath).Length -gt 120); $wait++) { Start-Sleep -Seconds 1 }
            $lines = [System.Text.Encoding]::GetEncoding(932).GetString([System.IO.File]::ReadAllBytes($csvPath)) -split "`r?`n"
            $lines[0] | Should Match '^タイムスタンプ,IPアドレス,ステータス'
            ($lines | Where-Object { $_ -match '"127\.0\.0\.1"' }).Count | Should BeGreaterThan 0
        }

        # 以前は 7 だと、接続のあとに証明書を読む書き方 ($req.ServicePoint.Certificate) のため、期限が常に空だった
        It "7 のサーバーの Web の確認 (/api/web-check) が、SSL 証明書の期限の日数を返すこと" {
            $target = [uri]::EscapeDataString("https://127.0.0.1:$($tls.Port)/")
            $res = Invoke-RestMethod -Uri "$baseUrl/api/web-check?url=$target" -TimeoutSec 20
            $res.Success | Should Be $true
            @(29, 30) -contains [int]$res.SslDaysRemaining | Should Be $true
        }

        It "画面の終了の操作 (/api/shutdown) で、サーバーと見張りが終わること" {
            $null = Invoke-RestMethod -Uri "$baseUrl/api/shutdown" -Method Post -TimeoutSec 5
            $watchdogProcess.WaitForExit(30000) | Should Be $true
        }
    }
    finally {
        Stop-TestTlsServer $tls
        if ($watchdogProcess -and -not $watchdogProcess.HasExited) { try { $watchdogProcess.Kill() } catch {} }
        if ($serverPid) {
            $serverProcess = Get-Process -Id $serverPid -ErrorAction SilentlyContinue
            if ($serverProcess) {
                if (-not $serverProcess.WaitForExit(10000)) { try { $serverProcess.Kill() } catch {} }
            }
        }
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
