# ==============================================================================
# Watchdog.Tests.ps1 - Watchdog がサーバーへポート番号を渡すことのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# Watchdog は「指定されたポート番号でサーバーが応答するか」を見張っています。
# サーバーに同じ番号を渡さないと、サーバーは別の番号で動き、Watchdog は応答なしと判断して
# 再起動を繰り返します。ここでは、実際に別の番号で起動して応答することを確かめます。
#
# 【変更するときの注意】
# 実際の設定ファイルを使わないよう、一時フォルダのコピーで動かします。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking

Describe "Watchdog の -Port" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_WatchdogE2E_$([Guid]::NewGuid().ToString('N'))"
    $watchdog = $null
    try {
        $copySystem = Join-Path $workDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }
        $noBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), '[]', $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), '{"autoShutdownOnDisconnect": false}', $noBom)

        $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $probe.Start(); $port = $probe.LocalEndpoint.Port; $probe.Stop()
        $watchdog = Start-Process -FilePath "powershell.exe" -ArgumentList "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$(Join-Path $copySystem 'Watchdog.ps1')`"", "-Port", "$port" -PassThru -WindowStyle Hidden

        It "指定したポート番号でサーバーが応答すること" {
            $code = 0
            for ($attempt = 0; $attempt -lt 60 -and $code -ne 200; $attempt++) {
                try {
                    $req = [System.Net.HttpWebRequest]::Create("http://localhost:$port/api/health")
                    $req.Proxy = $null
                    $req.Timeout = 2000
                    $resp = $req.GetResponse()
                    $code = [int]$resp.StatusCode
                    $resp.Close()
                }
                catch { Start-Sleep -Seconds 1 }
            }
            $code | Should Be 200
        }

        It "サーバーを終了すると、Watchdog も終了すること" {
            $req = [System.Net.HttpWebRequest]::Create("http://localhost:$port/api/shutdown")
            $req.Method = "POST"
            $req.Proxy = $null
            $req.ContentLength = 0
            $req.Headers["X-NDM-Auth"] = Get-AppAuthToken
            $req.GetResponse().Close()
            $watchdog.WaitForExit(40000) | Should Be $true
        }
    }
    finally {
        # 失敗して残ったときは、このコピーから起動したプロセスだけを止める
        if ($null -ne $watchdog -and -not $watchdog.HasExited) { try { $watchdog.Kill() } catch {} }
        Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match [regex]::Escape($workDir) } | ForEach-Object {
            try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch {}
        }
        Start-Sleep -Seconds 1
        if ((Split-Path -Leaf $workDir).StartsWith("NDM_WatchdogE2E_") -and (Test-Path -LiteralPath $workDir)) {
            Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
