# ==============================================================================
# ConfigSave.Tests.ps1 - 設定 (config.json) の保存のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 設定をファイルに保存できなかったのに、画面に「保存しました」と出ないことを確かめます。
# 保存できないと、サーバーを再起動したときに変更が消えてしまうからです。
#
# 【実機の設定を守るしくみ】
# 一時フォルダへ system をコピーしてサーバーを動かします。実際の devices.json / config.json は使いません。
#
# 【変更するときの注意】
# - 保存の失敗は、config.json を他から開いたままにして起こします。暗号化の失敗は、普通には起こせません。
# - サーバーの起動に時間がかかるので、1 回の起動でまとめて確かめています。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking

Describe "設定の保存 (サーバーを起動して確認)" {
    # 状態コードと応答の本文を返す。エラーの応答でも例外にせず、中身を確かめられるようにする
    function Send-ConfigRequest {
        param([string]$Url, [string]$Token, [string]$Body = "")
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Proxy = $null
        $req.Timeout = 30000
        $req.Headers["X-NDM-Auth"] = $Token
        if ($Body) {
            $req.Method = "POST"
            $req.ContentType = "application/json"
            $bytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
            $req.ContentLength = $bytes.Length
            $stream = $req.GetRequestStream()
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Close()
        }
        try { $resp = $req.GetResponse() }
        catch [System.Net.WebException] {
            $resp = $_.Exception.Response
            if ($null -eq $resp) { throw }
        }
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $result = @{ Code = [int]$resp.StatusCode; Body = $reader.ReadToEnd() }
        $resp.Close()
        return $result
    }

    # system を一時フォルダへコピーし、指定した config.json でサーバーを起動する
    function Start-ConfigTestServer {
        param([string]$WorkDir, [string]$ConfigText, [switch]$LockDuringStartup)
        $copySystem = Join-Path $WorkDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }
        $noBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[{"ip":"127.0.0.2","name":"Sample","group":"T","image":"router"}]', $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), $ConfigText, $noBom)

        # 起動の間だけ config.json を開いたままにして、「起動時に読めなかった」状態を作る
        $configPath = Join-Path $copySystem "config.json"
        $startupLock = $null
        if ($LockDuringStartup) {
            $startupLock = [System.IO.File]::Open($configPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
        }

        $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        # サーバーを動かす PowerShell。環境変数 NDM_TEST_SERVER_SHELL があればそれ (Run-Tests.ps1 -ServerShell pwsh で 7)、無ければ 5.1
        $startInfo.FileName = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
        $startInfo.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $copySystem 'Server.ps1')`" -Port $port"
        $startInfo.WorkingDirectory = $copySystem
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $process = [System.Diagnostics.Process]::Start($startInfo)

        $baseUrl = "http://localhost:$port"
        for ($attempt = 0; $attempt -lt 60; $attempt++) {
            try {
                if ((Send-ConfigRequest "$baseUrl/api/health" $token).Code -eq 200) { break }
            } catch { Start-Sleep -Seconds 1 }
        }
        if ($startupLock) { $startupLock.Close() }
        return @{ Process = $process; BaseUrl = $baseUrl; ConfigPath = $configPath }
    }

    function Stop-ConfigTestServer($server, [string]$WorkDir) {
        if ($server -and -not $server.Process.HasExited) {
            try { $server.Process.Kill(); $null = $server.Process.WaitForExit(5000) } catch {}
        }
        Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    $token = Get-AppAuthToken

    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ConfigSave_$([Guid]::NewGuid().ToString('N'))"
    $server = $null
    try {
        $server = Start-ConfigTestServer -WorkDir $workDir -ConfigText '{"autoShutdownOnDisconnect": false, "latencyThreshMs": 111}'

        It "保存できたときは 200 を返し、ファイルに書かれること" {
            $result = Send-ConfigRequest "$($server.BaseUrl)/api/config" $token '{"latencyThreshMs": 222}'
            $result.Code | Should Be 200
            ([System.IO.File]::ReadAllText($server.ConfigPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).latencyThreshMs | Should Be 222
        }

        It "保存できないときは 500 を返して、画面に理由を伝えること" {
            # 他のソフトが開いたままの状態を作り、ファイルの置き換えを失敗させる
            $lock = [System.IO.File]::Open($server.ConfigPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            try {
                $result = Send-ConfigRequest "$($server.BaseUrl)/api/config" $token '{"latencyThreshMs": 333}'
            } finally {
                $lock.Close()
            }
            $result.Code | Should Be 500
            ($result.Body | ConvertFrom-Json).error | Should Match "config\.json"
            ([System.IO.File]::ReadAllText($server.ConfigPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).latencyThreshMs | Should Be 222
        }

        It "開放されたあとは、また保存できること" {
            (Send-ConfigRequest "$($server.BaseUrl)/api/config" $token '{"latencyThreshMs": 444}').Code | Should Be 200
            ([System.IO.File]::ReadAllText($server.ConfigPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).latencyThreshMs | Should Be 444
        }

        It "復元するバックアップのパスワードが平文でも、暗号化して保存すること" {
            $plain = "PlainSmtpSecret123"
            $body = '{"version":"2.0","systemConfig":{"autoShutdownOnDisconnect":false,"smtpPass":"' + $plain + '"}}'
            (Send-ConfigRequest "$($server.BaseUrl)/api/config/import" $token $body).Code | Should Be 200
            $saved = [System.IO.File]::ReadAllText($server.ConfigPath, [System.Text.Encoding]::UTF8)
            $saved | Should Not Match $plain
            ($saved | ConvertFrom-Json).smtpPass | Should Match '^enc:'
        }

        It "復元で保存できないときも 500 を返すこと" {
            $lock = [System.IO.File]::Open($server.ConfigPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::None)
            try {
                $result = Send-ConfigRequest "$($server.BaseUrl)/api/config/import" $token '{"version":"2.0","systemConfig":{"autoShutdownOnDisconnect":false}}'
            } finally {
                $lock.Close()
            }
            $result.Code | Should Be 500
        }
    } finally {
        Stop-ConfigTestServer $server $workDir
    }

    $brokenDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ConfigSave_$([Guid]::NewGuid().ToString('N'))"
    $broken = $null
    try {
        # 起動時に開けなかったファイルは、正しい内容かもしれないので上書きしない決まり
        # (中身が壊れているファイルは別の扱いで、控えを残したうえで上書きできる)
        $brokenText = '{"autoShutdownOnDisconnect": false, "latencyThreshMs": 111}'
        $broken = Start-ConfigTestServer -WorkDir $brokenDir -ConfigText $brokenText -LockDuringStartup

        It "起動時に読めなかった config.json は上書きせず、保存していないと画面に伝えること" {
            $result = Send-ConfigRequest "$($broken.BaseUrl)/api/config" $token '{"latencyThreshMs": 555}'
            $result.Code | Should Be 500
            [System.IO.File]::ReadAllText($broken.ConfigPath, [System.Text.Encoding]::UTF8) | Should Be $brokenText
        }
    } finally {
        Stop-ConfigTestServer $broken $brokenDir
    }
}
