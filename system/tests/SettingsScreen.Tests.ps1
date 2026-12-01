# ==============================================================================
# SettingsScreen.Tests.ps1 - 「設定」の画面と、サーバーのつながりのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面の入力欄 (index.html)・読み込みと保存をする項目の一覧 (app.js の SYSTEM_CONFIG_FIELDS)・サーバー (api\Settings.ps1) の
# 3 つがそろっているかを、実際のサーバーで確かめます。食い違うと、次のことが起きます。
#   - 画面で入力できる値をサーバーが捨て、保存できていないのに「保存しました」と出る
#   - サーバーが返さない項目が画面で空になり、保存したときに消える
# 画面の中だけで決まる動きは app-functions.check.js、実際の画面の操作は ui_verification.py で確かめています。
#
# 【しくみ】
# system フォルダを一時フォルダへコピーし、そのコピーのサーバーを実際に動かします。実際の設定や機器は使いません。
#
# 【変更するときの注意】
# - 設定の項目を足したら、サーバーの GET / POST /api/config・New-ConfigSaveObject・Import-ConfigToSyncHash と、
#   index.html・SYSTEM_CONFIG_FIELDS をそろえてください。足し忘れは、このテストが見つけます。
# - サーバーを動かす PowerShell は、環境変数 NDM_TEST_SERVER_SHELL で切り替わります (Run-Tests.ps1 -ServerShell pwsh で 7)。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking

# app.js の SYSTEM_CONFIG_FIELDS を読む (1 行に 1 項目の決まった形なので、文字として取り出す)
$appText = [System.IO.File]::ReadAllText((Join-Path $systemDir "public\app.js"), [System.Text.Encoding]::UTF8)
$htmlText = [System.IO.File]::ReadAllText((Join-Path $systemDir "public\index.html"), [System.Text.Encoding]::UTF8)
$fields = @(foreach ($m in [regex]::Matches($appText, "\{ key: '(\w+)', id: '([\w\-]+)', type: '(\w+)', label: '([^']+)' \}")) {
        $tag = [regex]::Match($htmlText, "<(?:input|select)[^>]*\bid=`"$($m.Groups[2].Value)`"[^>]*>").Value
        $min = [regex]::Match($tag, '\bmin="([^"]+)"').Groups[1].Value
        $max = [regex]::Match($tag, '\bmax="([^"]+)"').Groups[1].Value
        @{ Key = $m.Groups[1].Value; Id = $m.Groups[2].Value; Type = $m.Groups[3].Value; Tag = $tag; Min = $min; Max = $max }
    })

Describe "「設定」の画面の項目 (実際のサーバー)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_SettingsScreen_$([Guid]::NewGuid().ToString('N'))"
    $copySystem = Join-Path $workDir "system"
    $configPath = Join-Path $copySystem "config.json"
    $reportsDir = Join-Path $workDir "Reports"
    $noBom = New-Object System.Text.UTF8Encoding($false)
    $listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
    $baseUrl = "http://localhost:$port"
    $authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
    $serverShell = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
    $ctx = @{ Server = $null }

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
    # 画面と同じように、変える項目だけを送る
    $postConfig = { param($values) Invoke-RestMethod -Uri "$baseUrl/api/config" -Method Post -Headers $authHeaders -ContentType "application/json; charset=utf-8" -Body ([System.Text.Encoding]::UTF8.GetBytes(($values | ConvertTo-Json -Depth 5))) -TimeoutSec 30 }
    $readSaved = { [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json }
    $listSnapshots = { (Invoke-WebRequest -Uri "$baseUrl/api/snapshots/list" -Headers $authHeaders -UseBasicParsing -TimeoutSec 10).Content }
    # 失敗の応答 (500 など) の本文を読む。5.1 では Invoke-RestMethod が例外にして本文を返さないため
    $postRaw = {
        param($path, $values)
        $req = [System.Net.HttpWebRequest]::Create("$baseUrl$path")
        $req.Method = "POST"; $req.ContentType = "application/json; charset=utf-8"; $req.Timeout = 30000
        foreach ($name in $authHeaders.Keys) { $req.Headers[$name] = $authHeaders[$name] }
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($values | ConvertTo-Json -Depth 5))
        $stream = $req.GetRequestStream(); $stream.Write($bytes, 0, $bytes.Length); $stream.Close()
        $res = try { $req.GetResponse() } catch [System.Net.WebException] { $_.Exception.Response }
        $reader = New-Object System.IO.StreamReader($res.GetResponseStream(), [System.Text.Encoding]::UTF8)
        try { return @{ Status = [int]$res.StatusCode; Body = ($reader.ReadToEnd() | ConvertFrom-Json) } } finally { $reader.Dispose(); $res.Close() }
    }

    try {
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[{"ip":"127.0.0.1","name":"DEV1","group":"T"}]', $noBom)
        # 10 日前の記録 (保持日数の確認用)
        $oldDir = Join-Path $reportsDir ((Get-Date).AddDays(-10).ToString("yyyyMMdd_HHmmss"))
        $null = New-Item -ItemType Directory -Force $oldDir
        [System.IO.File]::WriteAllText((Join-Path $oldDir "old.csv"), "x", $noBom)
        (Get-Item -LiteralPath $oldDir).LastWriteTime = (Get-Date).AddDays(-10)

        It "app.js の項目の一覧を読み取れ、どの項目も index.html に入力欄があること" {
            ($fields.Count -ge 20) | Should Be $true
            ($fields | Where-Object { -not $_.Tag } | ForEach-Object { $_.Id }) -join "," | Should Be ""
        }

        It "サーバーが起動し、控えが 1 つも無いときの一覧が、空の配列で返ること" {
            (& $startServer) | Should Be $true
            # 以前は {"snapshots":{}} になり、画面が「スナップショット取得エラー」になっていた
            ((& $listSnapshots) -replace '\s', '') | Should Be '{"snapshots":[]}'
        }

        It "画面のすべての項目を、サーバーが返すこと (返らない項目は、画面で空になり、保存すると消える)" {
            $names = (& $getConfig).PSObject.Properties.Name
            ($fields | Where-Object { $names -notcontains $_.Key } | ForEach-Object { $_.Key }) -join "," | Should Be ""
        }

        It "画面で入力できる数の最小と最大を、サーバーがどちらも受け取ること" {
            $numbers = @($fields | Where-Object { $_.Type -in @("int", "float") -and $_.Min })
            ($numbers.Count -ge 10) | Should Be $true
            $rejected = @()
            foreach ($f in $numbers) {
                foreach ($text in @($f.Min, $f.Max | Where-Object { $_ })) {
                    $value = [double]::Parse($text, [System.Globalization.CultureInfo]::InvariantCulture)
                    $null = & $postConfig @{ $f.Key = $value }
                    $actual = [double](& $getConfig).($f.Key)
                    if ($actual -ne $value) { $rejected += "$($f.Key)=$value (actual $actual)" }
                }
                # ほかの項目の確かめに影響しないよう、無期限に戻しておく (短い日数のままだと、古い記録が消える)
                if ($f.Key -eq "logRetentionDays") { $null = & $postConfig @{ logRetentionDays = 0 } }
            }
            $rejected -join ", " | Should Be ""
        }

        It "チェックと文字の項目が、false や空文字を含めて保存されること" {
            foreach ($f in @($fields | Where-Object { $_.Type -eq "bool" })) {
                foreach ($value in $false, $true, $false) {
                    $null = & $postConfig @{ $f.Key = $value }
                    (& $getConfig).($f.Key) | Should Be $value
                    (& $readSaved).($f.Key) | Should Be $value
                }
            }
            foreach ($f in @($fields | Where-Object { $_.Type -eq "text" -and $_.Key -ne "highFreqTargetIps" })) {
                foreach ($value in "日本語 & <b> 'x'", "", "abc") {
                    $null = & $postConfig @{ $f.Key = $value }
                    (& $getConfig).($f.Key) | Should Be $value
                }
            }
        }

        It "1 項目だけを保存しても、メールの送り先とパスワードが消えないこと" {
            $null = & $postConfig @{ smtpHost = "mail.example.test"; smtpTo = "t@example.test"; smtpPass = "secret-1"; smtpUser = "u1" }
            $null = & $postConfig @{ latencyWarningMs = 95 }
            $saved = & $readSaved
            $saved.smtpHost | Should Be "mail.example.test"
            $saved.smtpTo | Should Be "t@example.test"
            $saved.smtpPass.StartsWith("enc:") | Should Be $true
            (Unprotect-SecretString $saved.smtpPass) | Should Be "secret-1"
            # 画面には伏せ字だけを返し、伏せ字が送られてきても、パスワードを上書きしないこと
            (& $getConfig).smtpPass | Should Be "********"
            $null = & $postConfig @{ smtpPass = "********" }
            (Unprotect-SecretString (& $readSaved).smtpPass) | Should Be "secret-1"
        }

        It "控えが 1 つだけのときも、一覧が配列で返ること" {
            # ここまでの保存で控えができている。1 つだけ残して確かめる
            $files = @(Get-ChildItem -LiteralPath (Join-Path $copySystem "backups") -Filter "config_*.json")
            ($files.Count -ge 1) | Should Be $true
            $files | Select-Object -Skip 1 | Remove-Item -Force
            @(Get-ChildItem -LiteralPath (Join-Path $copySystem "backups") -Filter "devices_*.json" -ErrorAction SilentlyContinue) | Remove-Item -Force
            ((& $listSnapshots) -replace '\s', '').StartsWith('{"snapshots":[{') | Should Be $true
        }

        It "無期限 (0) では古い記録を残し、日数を決めて保存すると、古い記録だけを削除すること" {
            $null = & $postConfig @{ logRetentionDays = 0 }
            (& $readSaved).logRetentionDays | Should Be 0
            (Test-Path -LiteralPath $oldDir) | Should Be $true
            $null = & $postConfig @{ logRetentionDays = 30 }
            (Test-Path -LiteralPath $oldDir) | Should Be $true
            $null = & $postConfig @{ logRetentionDays = 7 }
            (Test-Path -LiteralPath $oldDir) | Should Be $false
        }

        It "テストメールを送れないとき、理由を日本語の文と一緒に返すこと" {
            # 使われていないポートを選び、接続を断られるようにする
            $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
            $probe.Start(); $closedPort = $probe.LocalEndpoint.Port; $probe.Stop()
            $res = & $postRaw "/api/email/test" @{ smtpHost = "127.0.0.1"; smtpPort = $closedPort; smtpSsl = $false; smtpUser = ""; smtpTo = "t@example.test"; smtpFrom = "f@example.test" }
            $res.Status | Should Be 500
            $res.Body.error.StartsWith("メールを送れませんでした: ") | Should Be $true
            ($res.Body.error.Length -gt 20) | Should Be $true
        }

        It "再起動しても、設定が残っていること" {
            $null = & $postConfig @{ lossWarningThreshPercent = 12.5; soundVolume = 0; webhookUrl = "https://hooks.example.test/x" }
            $null = Invoke-RestMethod -Uri "$baseUrl/api/shutdown" -Method Post -Headers $authHeaders -TimeoutSec 15
            $ctx.Server.WaitForExit(60000) | Should Be $true
            (& $startServer) | Should Be $true
            $cfg = & $getConfig
            $cfg.lossWarningThreshPercent | Should Be 12.5
            $cfg.soundVolume | Should Be 0
            $cfg.webhookUrl | Should Be "https://hooks.example.test/x"
            $cfg.smtpTo | Should Be "t@example.test"
            $cfg.smtpPass | Should Be "********"
        }
    }
    finally {
        if ($ctx.Server -and -not $ctx.Server.HasExited) {
            try { $null = Invoke-RestMethod -Uri "$baseUrl/api/shutdown" -Method Post -Headers $authHeaders -TimeoutSec 15 } catch {}
            if (-not $ctx.Server.WaitForExit(30000)) { try { $ctx.Server.Kill() } catch {} }
        }
        for ($i = 0; $i -lt 10 -and (Test-Path -LiteralPath $workDir); $i++) {
            try { Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction Stop } catch { Start-Sleep -Milliseconds 500 }
        }
    }
}
