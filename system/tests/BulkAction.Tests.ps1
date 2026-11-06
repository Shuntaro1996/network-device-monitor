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
    # API の処理は system\api に分かれているので、Server.ps1 と合わせて読む
    . (Join-Path $systemDir "tests\ServerSource.ps1")
    $serverCode = Get-ServerSourceText -SystemDir $systemDir
    $appCode = [System.IO.File]::ReadAllText((Join-Path $systemDir "public\app.js"))

    It "app.js が送る一括操作の名前を、サーバーがすべて受け付けること" {
        $routeCode = Get-ApiRouteText -SystemDir $systemDir -Path "/api/devices/bulk-action"
        $known = @([regex]::Matches($routeCode, '\$action -eq "([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
        $sent = @([regex]::Matches($appCode, "doBulkAction\('([^']+)'") | ForEach-Object { $_.Groups[1].Value })

        $sent.Count | Should BeGreaterThan 0
        @($sent | Where-Object { $known -notcontains $_.ToLower() }).Count | Should Be 0
    }

    It "機器情報の控えが読む項目が、SNMP の処理が書く項目と同じ名前であること" {
        $writeBlock = [regex]::Match($serverCode, '(?s)\$syncHash\.SnmpDetail\[\$ip\] = @\{(.*?)\n\s*\}').Groups[1].Value
        $written = @([regex]::Matches($writeBlock, '(?m)^\s*(\w+)\s*=') | ForEach-Object { $_.Groups[1].Value })
        $read = @([regex]::Matches((Get-ApiRouteText -SystemDir $systemDir -Path "/api/config-backup/run"), '\$snmpD\.(\w+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)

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
        # 192.0.2.4 は削除のテスト用: 親が 2 台 (192.0.2.3 と 192.0.2.1) で、SNMPv3 のユーザー名を持つ
        [System.IO.File]::WriteAllText($devicesPath, '[{"ip":"192.0.2.1","name":"A","group":"Old","image":"router"},{"ip":"192.0.2.2","name":"B","group":"Old","image":"router"},{"ip":"192.0.2.3","name":"C","group":"Keep","image":"router","vendorContact":"VC3","x":10,"y":20,"remote":{"enabled":true,"protocol":"ssh","host":"h3"}},{"ip":"192.0.2.4","name":"D","group":"Keep","image":"pc","connectedTo":"192.0.2.3,192.0.2.1","snmpVersion":"v3","snmpUser":"user4"}]', $noBom)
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

        It "delete で、選んだ機器だけが消え、残った機器の接続先からも外れること" {
            (& $sendAction @("192.0.2.1", "192.0.2.2") "delete" "") | Should Be 200
            $remaining = @((Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10).devices | ForEach-Object { $_.ip })
            ($remaining -join ",") | Should Be "192.0.2.3,192.0.2.4"
            (& $getDevice "192.0.2.4").connectedTo | Should Be "192.0.2.3"
        }

        # 1 台の削除と一括削除は同じ処理 (Remove-DevicesFromSyncHash) を通る。
        # 以前は 1 台の削除で SNMP の認証情報などが残り、同じ IP を項目を省いて登録し直すと引き継がれていた
        It "1 台の削除のあと同じ IP を登録し直しても、消した機器の SNMP の設定を引き継がないこと" {
            $post = {
                param([string]$path, $body)
                # -InputObject で渡すと、1 件の配列も配列のまま JSON になる (パイプで渡すと 1 件の配列がほどけてしまう)
                return Invoke-RestMethod -Uri "$baseUrl$path" -Method Post -Body ([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $body -Depth 5))) -ContentType "application/json" -TimeoutSec 15
            }
            $null = & $post "/api/devices/delete" @{ ip = "192.0.2.4" }
            $remaining = @((Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10).devices | ForEach-Object { $_.ip })
            ($remaining -join ",") | Should Be "192.0.2.3"

            # この API は機器の配列を受け取る
            $null = & $post "/api/devices/bulk" @(@{ ip = "192.0.2.4"; name = "D2" })
            $readded = & $getDevice "192.0.2.4"
            $readded.name | Should Be "D2"
            $readded.snmpUser | Should Be ""
            $readded.snmpVersion | Should Be "v2c"
        }

        # IP の変更では、古い IP の行を機器ごとの表の一覧 ($DeviceTableNames) で消し、位置とリモート設定だけを先に引き継ぐ
        It "IP を変えると、送らなかった項目・構成図の位置・リモート設定が新しい IP に引き継がれ、古い IP は消えること" {
            $body = [System.Text.Encoding]::UTF8.GetBytes('{"oldIp":"192.0.2.3","newIp":"192.0.2.30","name":"C","group":"Keep"}')
            $null = Invoke-RestMethod -Uri "$baseUrl/api/device/edit" -Method Post -Body $body -ContentType "application/json" -TimeoutSec 15

            $ipsNow = @((Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10).devices | ForEach-Object { $_.ip })
            $ipsNow -contains "192.0.2.3" | Should Be $false
            $moved = & $getDevice "192.0.2.30"
            $moved.vendorContact | Should Be "VC3"
            $moved.x | Should Be 10
            $moved.y | Should Be 20
            $moved.remote.host | Should Be "h3"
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
