# ==============================================================================
# ScreenClose.Tests.ps1 - 画面 (ブラウザー) や黒い画面を閉じたときの動きのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 1. 画面を閉じても、監視が続くこと (標準)。「閉じたら終わる」に切り替えたときは、記録を残して終わること
# 2. 黒い画面を × で閉じても、残りの記録・統計・点検報告書を保存してから終わること
# 以前は、画面を閉じる・ブラウザーが落ちる・PC がスリープすると、誰も気づかないうちに監視が終わっていました (2026-12-01 修正)。
#
# 【しくみ】
# system フォルダを一時フォルダへコピーし、そのコピーのサーバーを実際に動かします。実際の設定や機器は使いません。
# ブラウザーを閉じる操作は、ブラウザーが送るのと同じ POST /api/shutdown?reason=unload で再現します。
# 通信が途絶えたときの待ち時間は、本物は 600 秒ですが、コピーの中だけ 14 秒に縮めます
# (画面を閉じた合図から終わるまでの 10 秒より長くして、どちらの理由で終わったかを区別できるようにしています)。
#
# 【変更するときの注意】
# - /api/health だけは「画面からの通信」と数えません。終わるのを待つ間は、/api/health 以外の API を呼ばないでください。
# - サーバーを動かす PowerShell は、環境変数 NDM_TEST_SERVER_SHELL で切り替わります (Run-Tests.ps1 -ServerShell pwsh で 7)。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
. (Join-Path $here "ServerSource.ps1")
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $systemDir "modules\core\ConsoleGuard.psm1") -Force -DisableNameChecking

Describe "「画面を閉じたとき」の設定の決まり" {
    # Server.ps1 から関数だけを取り出して動かす (Server.ps1 を読み込むとサーバーが起動してしまうため)
    $serverPath = Join-Path $systemDir "Server.ps1"
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($serverPath, [ref]$null, [ref]$null)
    $funcAst = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq "Set-AutoShutdownSetting" }, $true)

    It "Server.ps1 に Set-AutoShutdownSetting があること" {
        ($null -ne $funcAst) | Should Be $true
    }

    . ([scriptblock]::Create($funcAst.Extent.Text))

    It "はっきり true と読める値だけを「終わる」とし、それ以外は監視を続けること" {
        foreach ($value in $true, "true", "True", " true ", 1, "1", "yes") {
            $syncHash = @{}
            Set-AutoShutdownSetting $value
            $syncHash.AutoShutdownOnDisconnect | Should Be $true
            $syncHash.AutoShutdownInConfig | Should Be $true
        }
        # [bool]"false" は PowerShell では true になる。手で書いた "false" が「終わる」にならないこと
        foreach ($value in $false, "false", "False", 0, "0", "no", "", "abc") {
            $syncHash = @{}
            Set-AutoShutdownSetting $value
            $syncHash.AutoShutdownOnDisconnect | Should Be $false
            $syncHash.AutoShutdownInConfig | Should Be $false
        }
    }

    It "環境変数で決められているときは、設定ファイルに書く値だけを変え、今の動きは変えないこと" {
        $syncHash = @{ AutoShutdownOnDisconnect = $true; AutoShutdownEnvName = "NETWORK_MONITOR_AUTOSHUTDOWN" }
        Set-AutoShutdownSetting $false
        $syncHash.AutoShutdownOnDisconnect | Should Be $true
        $syncHash.AutoShutdownInConfig | Should Be $false
    }
}

Describe "ConsoleGuard (黒い画面を閉じられたときの部品)" {
    It "用意していないときに呼んでも、例外にならず、閉じられていないと答えること" {
        { Complete-ConsoleClose } | Should Not Throw
        (Test-ConsoleClosing) | Should Be $false
    }

    It "終わりの処理が、記録と報告書を保存したあとで Windows に返事を返し、待つ処理を飛ばすこと" {
        $text = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"), [System.Text.Encoding]::UTF8)
        $finish = $text.IndexOf("Complete-ConsoleClose }")
        ($finish -gt $text.IndexOf("Write summary block")) | Should Be $true
        ($finish -gt $text.IndexOf('Generate-SessionReportHtml @reportArgs -period "Session" -savePath')) | Should Be $true
        $text.Contains('if ($null -ne $alertPipeline -and -not $isConsoleClosing)') | Should Be $true
        $text.Contains('if ($syncHash.LogRetentionDays -gt 0 -and -not $isConsoleClosing)') | Should Be $true
    }
}

Describe "画面・黒い画面を閉じたときの通しテスト (実際のサーバー)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ScreenClose_$([Guid]::NewGuid().ToString('N'))"
    $copySystem = Join-Path $workDir "system"
    $configPath = Join-Path $copySystem "config.json"
    $noBom = New-Object System.Text.UTF8Encoding($false)
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
    $baseUrl = "http://localhost:$port"
    $authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
    $serverShell = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
    $ctx = @{ Server = $null }
    # この PC に環境変数が設定されていても、テストの結果が変わらないようにする (最後に元へ戻す)
    $envNames = @("NETWORK_MONITOR_AUTOSHUTDOWN", "AUTOSHUTDOWN_ON_DISCONNECT")
    $savedEnv = @{}
    foreach ($name in $envNames) { $savedEnv[$name] = [Environment]::GetEnvironmentVariable($name); [Environment]::SetEnvironmentVariable($name, $null) }

    $isAlive = { try { (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).status -eq "ok" } catch { $false } }
    $startServer = {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $serverShell
        $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $copySystem 'Server.ps1')`" -Port $port"
        $psi.WorkingDirectory = $copySystem
        $psi.UseShellExecute = $true
        $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $ctx.Server = [System.Diagnostics.Process]::Start($psi)
        for ($i = 0; $i -lt 60; $i++) {
            if (& $isAlive) { return $true }
            Start-Sleep -Seconds 1
        }
        return $false
    }
    $getConfig = { Invoke-RestMethod -Uri "$baseUrl/api/config" -Headers $authHeaders -TimeoutSec 10 }
    $postConfig = { param($json) Invoke-RestMethod -Uri "$baseUrl/api/config" -Method Post -Headers $authHeaders -ContentType "application/json" -Body $json -TimeoutSec 15 }
    $closeScreen = { Invoke-RestMethod -Uri "$baseUrl/api/shutdown?reason=unload" -Method Post -Headers $authHeaders -TimeoutSec 15 }
    $debugText = { [System.IO.File]::ReadAllText((Join-Path $copySystem "debug.log"), [System.Text.Encoding]::UTF8) }

    try {
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[{"ip":"127.0.0.1","name":"DEV1","group":"T"}]', $noBom)
        $serverCopy = Join-Path $copySystem "Server.ps1"
        $serverText = [System.IO.File]::ReadAllText($serverCopy, [System.Text.Encoding]::UTF8)
        $shortText = $serverText.Replace('$syncHash.HeartbeatTimeoutSec = 600', '$syncHash.HeartbeatTimeoutSec = 14')
        [System.IO.File]::WriteAllText($serverCopy, $shortText, (New-Object System.Text.UTF8Encoding($true)))

        It "設定がないとき、画面を閉じても、通信が途絶えても、監視が続くこと" {
            # 待ち時間を縮める書き換えができていること (できていないと、600 秒待たないと終わらないので、確かめたことにならない)
            ($shortText -cne $serverText) | Should Be $true
            (& $startServer) | Should Be $true
            $cfg = & $getConfig
            $cfg.autoShutdownOnDisconnect | Should Be $false
            $cfg.autoShutdownEnvName | Should Be ""
            (& $closeScreen).status | Should Be "ignored"
            # 閉じた合図の待ち時間 (10 秒) と、通信が途絶えたときの待ち時間 (14 秒) の、どちらも過ぎるまで待つ
            Start-Sleep -Seconds 20
            $ctx.Server.HasExited | Should Be $false
            (& $isAlive) | Should Be $true
        }

        It "「閉じたら終わる」に切り替えると保存され、画面を閉じると、記録と理由を残して正しく終わること" {
            (& $postConfig '{"autoShutdownOnDisconnect": true}').autoShutdownOnDisconnect | Should Be $true
            ([System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).autoShutdownOnDisconnect | Should Be $true
            $sessionDir = (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).sessionDir
            # ほかの設定を保存しても、この設定は変わらない
            $null = & $postConfig '{"latencyThreshMs": 123}'
            (& $getConfig).autoShutdownOnDisconnect | Should Be $true
            (& $closeScreen).status | Should Be "success"
            $ctx.Server.WaitForExit(45000) | Should Be $true
            $ctx.Server.ExitCode | Should Be 0
            (& $debugText) | Should Match "\[SHUTDOWN\] 監視画面 \(ブラウザー\) が閉じられた"
            (Test-Path -LiteralPath (Join-Path $sessionDir "report.html")) | Should Be $true
        }

        It "「閉じたら終わる」は起動し直しても残り、通信が途絶えたときも、理由を残して終わること" {
            (& $startServer) | Should Be $true
            (& $getConfig).autoShutdownOnDisconnect | Should Be $true
            # 以後は /api/health も呼ばずに待つ
            $ctx.Server.WaitForExit(45000) | Should Be $true
            $ctx.Server.ExitCode | Should Be 0
            (& $debugText) | Should Match "からの通信が \d+ 秒間ないので"
        }

        It "環境変数で決められているときは、その名前を返し、設定を送っても今の動きは変わらないこと" {
            [System.IO.File]::WriteAllText($configPath, '{"autoShutdownOnDisconnect": "false"}', $noBom)
            [Environment]::SetEnvironmentVariable("AUTOSHUTDOWN_ON_DISCONNECT", "true")
            try { (& $startServer) | Should Be $true }
            finally { [Environment]::SetEnvironmentVariable("AUTOSHUTDOWN_ON_DISCONNECT", $null) }
            $cfg = & $getConfig
            $cfg.autoShutdownOnDisconnect | Should Be $true
            $cfg.autoShutdownEnvName | Should Be "AUTOSHUTDOWN_ON_DISCONNECT"
            (& $postConfig '{"autoShutdownOnDisconnect": false}').autoShutdownOnDisconnect | Should Be $true
            # 環境変数の値 (true) を、設定ファイルに書かないこと
            ([System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).autoShutdownOnDisconnect | Should Be $false
            $null = Invoke-RestMethod -Uri "$baseUrl/api/shutdown" -Method Post -Headers $authHeaders -TimeoutSec 15
            $ctx.Server.WaitForExit(45000) | Should Be $true
            (& $debugText) | Should Match "\[SHUTDOWN\] 画面の「監視終了＆報告書」"
        }

        It "黒い画面を × で閉じても、最後の記録・統計・点検報告書を保存してから終わること" {
            # 別の PowerShell に任せる理由: 閉じる合図を送るには、相手の黒い画面につなぎ替える (AttachConsole) 必要があり、
            # テスト自身で行うと、テストの結果の表示先が失われるため
            # conhost.exe で起動する理由: Windows Terminal が標準の PC では、閉じる合図を送る窓が作られないため
            $helper = @"
Add-Type -Namespace W -Name U -MemberDefinition '[DllImport("user32.dll")] public static extern bool PostMessage(System.IntPtr h, uint m, System.IntPtr w, System.IntPtr l); [DllImport("kernel32.dll")] public static extern bool FreeConsole(); [DllImport("kernel32.dll")] public static extern bool AttachConsole(uint pid); [DllImport("kernel32.dll")] public static extern System.IntPtr GetConsoleWindow();'
`$psi = New-Object System.Diagnostics.ProcessStartInfo
`$psi.FileName = 'conhost.exe'
`$psi.Arguments = '$serverShell -NoProfile -ExecutionPolicy Bypass -File "$serverCopy" -Port $port'
`$psi.UseShellExecute = `$true
`$psi.WindowStyle = 'Hidden'
`$null = [System.Diagnostics.Process]::Start(`$psi)
`$sessionDir = ''
for (`$i = 0; `$i -lt 60 -and -not `$sessionDir; `$i++) { Start-Sleep -Seconds 1; try { `$sessionDir = (Invoke-RestMethod '$baseUrl/api/health' -TimeoutSec 3).sessionDir } catch {} }
Start-Sleep -Seconds 14
`$server = Get-CimInstance Win32_Process | Where-Object { `$_.Name -match '^(powershell|pwsh)' -and `$_.CommandLine -match 'Server\.ps1' -and `$_.CommandLine -match 'Port $port' } | Select-Object -First 1
`$null = [W.U]::FreeConsole()
`$attached = [W.U]::AttachConsole([uint32]`$server.ProcessId)
`$window = [W.U]::GetConsoleWindow()
`$null = [W.U]::FreeConsole()
`$closedAt = Get-Date
`$null = [W.U]::PostMessage(`$window, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
`$ended = `$false
for (`$i = 0; `$i -lt 100 -and -not `$ended; `$i++) { Start-Sleep -Milliseconds 200; `$ended = -not (Get-Process -Id `$server.ProcessId -ErrorAction SilentlyContinue) }
if (-not `$ended) { Stop-Process -Id `$server.ProcessId -Force -ErrorAction SilentlyContinue }
[System.IO.File]::WriteAllText('$workDir\close.json', (@{ attached = `$attached; sessionDir = `$sessionDir; ended = `$ended; closedAt = `$closedAt.ToString('yyyy-MM-dd HH:mm:ss') } | ConvertTo-Json))
"@
            $helperPath = Join-Path $workDir "close-console.ps1"
            [System.IO.File]::WriteAllText($helperPath, $helper, (New-Object System.Text.UTF8Encoding($true)))
            [System.IO.File]::WriteAllText($configPath, '{"pollInterval": 1000}', $noBom)
            $proc = Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$helperPath`"" -WindowStyle Hidden -PassThru
            $proc.WaitForExit(120000) | Should Be $true
            $result = [System.IO.File]::ReadAllText((Join-Path $workDir "close.json")) | ConvertFrom-Json
            $result.attached | Should Be $true
            $result.ended | Should Be $true
            (Test-Path -LiteralPath (Join-Path $result.sessionDir "report.html")) | Should Be $true
            $lines = [System.IO.File]::ReadAllLines((Join-Path $result.sessionDir "127.0.0.1.csv"), [System.Text.Encoding]::GetEncoding(932))
            @($lines | Where-Object { $_ -match "平均遅延" }).Count | Should Be 1
            # 書き込みは 10 秒ごとなので、何もしないと最後の数秒が失われる。閉じる直前 (3 秒以内) の記録まで残っていること
            $lastRow = @($lines | Where-Object { $_ -match '^"?20\d\d-' })[-1]
            $lastTime = [datetime](($lastRow -split ',')[0].Trim('"'))
            ([math]::Abs((([datetime]$result.closedAt) - $lastTime).TotalSeconds) -le 3) | Should Be $true
            (& $debugText) | Should Match "\[SHUTDOWN\] 黒い画面が閉じられた"
        }
    }
    finally {
        foreach ($name in $envNames) { [Environment]::SetEnvironmentVariable($name, $savedEnv[$name]) }
        if ($ctx.Server -and -not $ctx.Server.HasExited) { try { $ctx.Server.Kill(); $null = $ctx.Server.WaitForExit(5000) } catch {} }
        # 別のフォルダを消さないよう、このテストが付けた名前のときだけ消す
        if ((Split-Path -Leaf $workDir).StartsWith("NDM_ScreenClose_") -and (Test-Path -LiteralPath $workDir)) {
            Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
