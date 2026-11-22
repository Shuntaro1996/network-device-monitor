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
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking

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

    # 機器ごとの表を増やしたのに一覧へ足し忘れると、削除や IP の変更のあとも古い行が残る
    # (以前は SNMP の詳細・IP の重なりの記録などが一覧から漏れていた)。ここで足し忘れを見つける
    It "Server.ps1 で作る表が、機器ごとの表の一覧 (DeviceTableNames) か、機器と関係のない表のどちらかに入っていること" {
        $serverOnly = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"))
        $created = @([regex]::Matches($serverOnly, '(?m)^\s*\$syncHash\.(\w+)\s*=\s*\[hashtable\]::Synchronized') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
        $listBlock = [regex]::Match($serverOnly, '(?s)\$syncHash\.DeviceTableNames\s*=\s*@\((.*?)\)').Groups[1].Value
        $listed = @([regex]::Matches($listBlock, "'(\w+)'") | ForEach-Object { $_.Groups[1].Value })
        # 機器の IP をキーにしない表。ここに入れたものは、登録されていない IP の行の片付けの対象にならない
        $notPerDevice = @('IperfState', 'IperfServerState', 'MtrState')

        $created.Count | Should BeGreaterThan 20
        $listed -contains 'SnmpDetail' | Should Be $true
        (@($created | Where-Object { $listed -notcontains $_ -and $notPerDevice -notcontains $_ }) -join ',') | Should Be ''
        # 一覧の名前の書き間違い (作っていない表の名前) も見つける
        (@($listed | Where-Object { $created -notcontains $_ }) -join ',') | Should Be ''
    }

    # 取り込みで表を空にするとき、表の名前を手で並べると消し漏れが出る (以前は統計や MAC アドレスの記録が漏れていた)。
    # 共通の Clear-DeviceTables を使っていることを確かめる
    # 行の先頭から関数の名前だけが書かれた行 (呼び出し) を探す。名前だけを探すと、
    # 説明のコメント (「Clear-DeviceTables は Server.ps1 の…」) にも一致して、呼び出しが消えても通ってしまう
    It "機器の一覧を入れ替える 2 つの取り込みが、表を空にする共通の関数 (Clear-DeviceTables) を使うこと" {
        (Get-ApiRouteText -SystemDir $systemDir -Path "/api/devices/import") | Should Match '(?m)^\s*Clear-DeviceTables\s*$'
        (Get-ApiRouteText -SystemDir $systemDir -Path "/api/config/import") | Should Match '(?m)^\s*Clear-DeviceTables\s*$'
    }
}

# 機器ごとの表を扱う関数 (Server.ps1 の $deviceTableHelpersScript) だけを取り出して、小さな表で動きを確かめる。
# なぜ取り出すのか: サーバーを起動したテストでは、監視の書き戻しが起きるかどうかがタイミング次第で、
#   片付けが無くても通ってしまう。関数を直接呼べば、毎回同じ条件で確かめられる。
# 取り出し方: Server.ps1 を実行せずに構文として読み、「$deviceTableHelpersScript = { ... }」の { ... } だけを読み込む。
# 変更するときの注意: 変数の名前 ($deviceTableHelpersScript) を変えたら、ここも合わせること
Describe "機器ごとの表の片付け (関数だけを取り出して確認)" {
    $parseTokens = $null
    $parseErrors = $null
    $serverAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$parseTokens, [ref]$parseErrors)
    $helperAssign = $serverAst.Find({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$deviceTableHelpersScript'
        }, $true)
    $helpersFound = $null -ne $helperAssign
    if ($helpersFound) {
        # 「{ ... }」という文字列を実行すると中身のスクリプトブロックが返るので、それをこの場に読み込む
        . (& ([scriptblock]::Create($helperAssign.Right.Extent.Text)))
    }

    # テスト用の小さな表を作る。登録されている機器は 192.0.2.10 と fe80::a (英字を含むアドレス) の 2 台
    $newFakeSyncHash = {
        $fake = [hashtable]::Synchronized(@{})
        $fake.DevicesLock = New-Object object
        $fake.DeviceTableNames = @('Status', 'SnmpDetail', 'LearnedMac', 'Remote')
        $fake.Devices = @('192.0.2.10', 'fe80::a')
        # 192.0.2.99 は登録されていない (削除の直前の監視が書き戻した、という想定の行)
        $fake.Status = [hashtable]::Synchronized(@{ '192.0.2.10' = @{ status = 'Success' }; '192.0.2.99' = @{ status = 'Success' }; 'FE80::A' = @{ status = 'Success' } })
        $fake.SnmpDetail = [hashtable]::Synchronized(@{ '192.0.2.99' = @{ sysName = 'old' }; '192.0.2.98' = @{ sysName = 'old2' } })
        $fake.LearnedMac = [hashtable]::Synchronized(@{ '192.0.2.10' = 'AA-BB' })
        # Remote は、古い設定から起動すると作られていないことがある
        $fake.Remote = $null
        # 一覧に無い表 (機器と関係のない表) は、片付けの対象にしない
        $fake.IperfState = [hashtable]::Synchronized(@{ 'running' = $true })
        return $fake
    }

    It "Server.ps1 から関数のまとまりを取り出せること" {
        $helpersFound | Should Be $true
        (Get-Command Remove-UnregisteredDeviceRows -ErrorAction SilentlyContinue) | Should Not BeNullOrEmpty
    }

    It "登録されていない IP の行だけを消し、消した IP の数を返すこと" {
        $syncHash = & $newFakeSyncHash
        $removed = Remove-UnregisteredDeviceRows
        $removed | Should Be 2
        $syncHash.Status.ContainsKey('192.0.2.99') | Should Be $false
        $syncHash.SnmpDetail.Count | Should Be 0
        $syncHash.Status.ContainsKey('192.0.2.10') | Should Be $true
        $syncHash.LearnedMac['192.0.2.10'] | Should Be 'AA-BB'
        $syncHash.IperfState.Count | Should Be 1
    }

    # 表はキーの大文字と小文字を区別しないので、片付けも区別しない (区別すると、登録されている機器の行を消してしまう)
    It "大文字と小文字だけが違うキーは、登録されている機器の行として残すこと" {
        $syncHash = & $newFakeSyncHash
        $null = Remove-UnregisteredDeviceRows
        $syncHash.Status.ContainsKey('fe80::a') | Should Be $true
    }

    It "登録されていない行が無いときは、何も消さず 0 を返すこと" {
        $syncHash = & $newFakeSyncHash
        $null = Remove-UnregisteredDeviceRows
        (Remove-UnregisteredDeviceRows) | Should Be 0
        $syncHash.Status.Count | Should Be 2
    }

    It "Clear-DeviceTables が、一覧の表をすべて空にし、一覧に無い表は変えないこと" {
        $syncHash = & $newFakeSyncHash
        Clear-DeviceTables
        $syncHash.Status.Count | Should Be 0
        $syncHash.SnmpDetail.Count | Should Be 0
        $syncHash.LearnedMac.Count | Should Be 0
        $syncHash.IperfState.Count | Should Be 1
    }

    # 統計には「障害の通知を送ったか」が入っている。取り込みで消すと、止まっていた機器が戻っても復旧の通知が出なくなる
    It "Clear-DeviceTables が、一覧にあっても統計 (Stats) は空にしないこと" {
        $syncHash = & $newFakeSyncHash
        $syncHash.DeviceTableNames = @($syncHash.DeviceTableNames) + 'Stats'
        $syncHash.Stats = [hashtable]::Synchronized(@{ '192.0.2.10' = @{ OfflineNotified = $true } })
        Clear-DeviceTables
        $syncHash.Status.Count | Should Be 0
        $syncHash.Stats['192.0.2.10'].OfflineNotified | Should Be $true
    }

    It "Get-SyncTableKeys が、表が無いときは空を、あるときはキーの写しを返すこと" {
        @(Get-SyncTableKeys $null).Count | Should Be 0
        $table = [hashtable]::Synchronized(@{ a = 1; b = 2 })
        $keys = @(Get-SyncTableKeys $table)
        # 写しなので、順に見ている途中で表を書き換えても例外にならない
        foreach ($k in $keys) { $table[$k] = 0; $table["new-$k"] = 1 }
        $keys.Count | Should Be 2
        $table.Count | Should Be 4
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

        # 以前は監視の状態の行が残り、削除した機器が状態の一覧に出続けた。
        # 削除の直前の監視が 1 回分書き戻すことがあるので、片付け (約 15 秒ごと) が終わるまで待って確かめる。
        # 片付けそのものの動きは、上の「機器ごとの表の片付け」のテストで確かめている
        It "削除した機器が、状態の一覧 (/api/status) に出ないこと" {
            $leftover = @("x")
            for ($wait = 0; $wait -lt 40 -and $leftover.Count -gt 0; $wait++) {
                $statusRes = Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 10
                $leftover = @($statusRes.PSObject.Properties.Name | Where-Object { $_ -in @("192.0.2.1", "192.0.2.2") })
                if ($leftover.Count -gt 0) { Start-Sleep -Seconds 1 }
            }
            ($leftover -join ",") | Should Be ""
        }

        # 片付けは別スレッド (記録の見守り) で動く。そこから関数が見えていないと、毎回失敗して debug.log に残る。
        # 見守りは起動してすぐ 1 回目を回るので、ここまでに少なくとも 1 回は片付けを試している
        It "別スレッドでの片付けが、失敗の記録を debug.log に残していないこと" {
            $debugLog = Join-Path $copySystem "debug.log"
            $logText = if (Test-Path -LiteralPath $debugLog) { [System.IO.File]::ReadAllText($debugLog) } else { "" }
            $logText | Should Not Match 'Remove-UnregisteredDeviceRows error'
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

        # IP の変更では、古い IP の行を機器ごとの表の一覧 ($DeviceTableNames) で消し、位置・リモート設定・SNMP で取った値を先に引き継ぐ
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
