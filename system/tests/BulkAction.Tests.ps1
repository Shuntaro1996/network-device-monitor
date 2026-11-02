# ==============================================================================
# BulkAction.Tests.ps1 - 複数の機器への一括操作と、機器情報の控えのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 1. /api/devices/bulk-action の操作が、実際に機器の情報を変えることを確かめます。
# 2. 画面 (app.js) が送る操作の名前を、サーバーが受け付けることを確かめます。
# 3. 機器情報の控えが読む項目の名前と、SNMP の処理が書く項目の名前が同じことを確かめます。
#
# 【実機の設定を守るしくみ】
# 一時フォルダへ system をコピーして動かします。実際の devices.json / config.json は使いません。
# 機器は TEST-NET (192.0.2.x) というどこにも届かない番号で登録します。
#
# 【変更するときの注意】
# - 3 は、機器から SNMP で読んだ値が必要なので、サーバーを動かさずソースの名前を比べています。
#   実機の WiFi Band の値が控えに入ることまでは、このテストでは確かめられません。
# - 削除の確認は最後に行います。先に行うと、ほかの確認で使う機器がなくなるためです。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\Common.psm1") -Force -DisableNameChecking

# サーバーの API には合言葉が必要なので、このファイルの呼び出しすべてにヘッダーを付ける
$authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
$PSDefaultParameterValues = @{ "Invoke-RestMethod:Headers" = $authHeaders; "Invoke-WebRequest:Headers" = $authHeaders }

Describe "画面とサーバーで名前がそろっていること (ソースの比較)" {
    $serverCode = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"))
    $appCode = [System.IO.File]::ReadAllText((Join-Path $systemDir "public\app.js"))

    It "app.js が送る一括操作の名前を、サーバーがすべて受け付けること" {
        $routeStart = $serverCode.IndexOf('"/api/devices/bulk-action"')
        $routeEnd = $serverCode.IndexOf('"/api/config"', $routeStart)
        $routeCode = $serverCode.Substring($routeStart, $routeEnd - $routeStart)
        $known = @([regex]::Matches($routeCode, '\$action -eq "([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        $sent = @([regex]::Matches($appCode, "doBulkAction\('([^']+)'") | ForEach-Object { $_.Groups[1].Value })

        $sent.Count | Should BeGreaterThan 0
        @($sent | Where-Object { $known -notcontains $_.ToLower() }).Count | Should Be 0
    }

    It "機器情報の控えが読む項目が、SNMP の処理が書く項目と同じ名前であること" {
        $writeBlock = [regex]::Match($serverCode, '(?s)\$syncHash\.SnmpDetail\[\$ip\] = @\{(.*?)\n\s*\}').Groups[1].Value
        $written = @([regex]::Matches($writeBlock, '(?m)^\s*(\w+)\s*=') | ForEach-Object { $_.Groups[1].Value })
        $routeStart = $serverCode.IndexOf('"/api/config-backup/run"')
        $routeEnd = $serverCode.IndexOf('"/api/config-backup/list"', $routeStart)
        $read = @([regex]::Matches($serverCode.Substring($routeStart, $routeEnd - $routeStart), '\$snmpD\.(\w+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)

        $written -contains "wifiBand" | Should Be $true
        $read -contains "wifiBand" | Should Be $true
        @($read | Where-Object { $written -notcontains $_ }).Count | Should Be 0
    }
}

Describe "一括操作 (サーバーを起動して確認)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_BulkAction_$([Guid]::NewGuid().ToString('N'))"
    $serverProcess = $null
    try {
        $copySystem = Join-Path $workDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }

        $tcpProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $tcpProbe.Start(); $port = $tcpProbe.LocalEndpoint.Port; $tcpProbe.Stop()

        $noBom = New-Object System.Text.UTF8Encoding($false)
        $devicesPath = Join-Path $copySystem "devices.json"
        [System.IO.File]::WriteAllText($devicesPath, '[{"ip":"192.0.2.1","name":"A","group":"Old","image":"router"},{"ip":"192.0.2.2","name":"B","group":"Old","image":"router"},{"ip":"192.0.2.3","name":"C","group":"Keep","image":"router"}]', $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), '{"autoShutdownOnDisconnect": false}', $noBom)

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

        # 一括操作を送り、状態コードを返す (400 でも例外で止めず、番号で確かめるため)
        $sendAction = {
            param([string[]]$ips, [string]$action, [string]$group)
            $body = @{ ips = $ips; action = $action; group = $group } | ConvertTo-Json
            try {
                return [int](Invoke-WebRequest -Uri "$baseUrl/api/devices/bulk-action" -Method Post -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) -ContentType "application/json" -UseBasicParsing -TimeoutSec 15).StatusCode
            }
            catch {
                return [int]$_.Exception.Response.StatusCode
            }
        }
        # IP アドレスから、今の機器の情報を探す
        $getDevice = {
            param([string]$ip)
            return @((Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10).devices | Where-Object { $_.ip -eq $ip })[0]
        }

        It "サーバーが起動すること" {
            $ready | Should Be $true
        }

        It "change-group で、選んだ機器のグループだけが変わること" {
            (& $sendAction @("192.0.2.1", "192.0.2.2") "change-group" "New") | Should Be 200
            (& $getDevice "192.0.2.1").group | Should Be "New"
            (& $getDevice "192.0.2.2").group | Should Be "New"
            (& $getDevice "192.0.2.3").group | Should Be "Keep"
        }

        It "グループの変更が devices.json にも保存されること" {
            $saved = [System.IO.File]::ReadAllText($devicesPath) | ConvertFrom-Json
            @($saved | Where-Object { $_.ip -eq "192.0.2.1" })[0].group | Should Be "New"
        }

        It "知らない操作の名前は 400 で断り、何も変えないこと" {
            (& $sendAction @("192.0.2.1") "setGroup" "Wrong") | Should Be 400
            (& $getDevice "192.0.2.1").group | Should Be "New"
        }

        It "disable と enable で監視の停止と再開が切り替わること" {
            (& $sendAction @("192.0.2.1") "disable" "") | Should Be 200
            (& $getDevice "192.0.2.1").enabled | Should Be $false
            (& $sendAction @("192.0.2.1") "enable" "") | Should Be 200
            (& $getDevice "192.0.2.1").enabled | Should Be $true
        }

        It "delete で、選んだ機器だけが消えること" {
            (& $sendAction @("192.0.2.1", "192.0.2.2") "delete" "") | Should Be 200
            $remaining = @((Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10).devices | ForEach-Object { $_.ip })
            ($remaining -join ",") | Should Be "192.0.2.3"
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
