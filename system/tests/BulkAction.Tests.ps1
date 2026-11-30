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
    # また、取り込みごとに入れ替えの処理を持つと、行の確かめや巻き戻しを付け忘れる (以前は 1 行のエラーで機器が全部消えた)。
    # 3 つの取り込みが共通の Import-DeviceListToSyncHash を使い、その中で Clear-DeviceTables を使っていることを確かめる。
    # 行の中の呼び出しを探す。名前だけを探すと、説明のコメントにも一致して、呼び出しが消えても通ってしまう
    It "機器の一覧を入れ替える 3 つの取り込みが、共通の入れ替えの処理 (Import-DeviceListToSyncHash) を使うこと" {
        foreach ($path in @("/api/devices/import", "/api/config/import", "/api/snapshots/restore")) {
            (Get-ApiRouteText -SystemDir $systemDir -Path $path) | Should Match '(?m)^[^#\r\n]*Import-DeviceListToSyncHash -Items'
            # 取り込みの処理の中で、表を直接空にしないこと (行の確かめと巻き戻しを通らなくなる)
            (Get-ApiRouteText -SystemDir $systemDir -Path $path) | Should Not Match '(?m)^\s*Clear-DeviceTables\s*$'
        }
        $serverOnly = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"))
        $importFn = [regex]::Match($serverOnly, '(?s)function Import-DeviceListToSyncHash \{.*?\n\}').Value
        $importFn | Should Match '(?m)^\s*Clear-DeviceTables\s*$'
        $importFn | Should Match 'Restore-DeviceTables \$before'
    }

    # 使えないグループ名の一覧は、サーバー (Get-GroupNameProblem) と画面 (RESERVED_GROUP_NAMES) の 2 か所にある。
    # 片方だけ直すと、画面では通るのにサーバーで断られる (または逆) ので、同じであることを確かめる
    It "使えないグループ名の一覧が、サーバーと画面で同じであること" {
        $serverOnly = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"))
        $psBlock = [regex]::Match($serverOnly, '(?s)function Get-GroupNameProblem.*?\$reserved = @\((.*?)\)').Groups[1].Value
        $jsBlock = [regex]::Match($appCode, '(?s)const RESERVED_GROUP_NAMES = \[(.*?)\];').Groups[1].Value
        $psNames = @([regex]::Matches($psBlock, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
        $jsNames = @([regex]::Matches($jsBlock, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
        $psNames.Count | Should BeGreaterThan 5
        ($psNames -join ',') | Should BeExactly ($jsNames -join ',')
        $psNames -ccontains 'constructor' | Should Be $true
    }

    # API の処理 (system\api) は、サーバーのループと同じ場所で動く。そこで $port に値を入れると、サーバー自身の
    # ポート番号を上書きし、要求の送り元の確かめ (Test-ApiRequestAllowed) が別の番号で比べて、画面からの操作が拒否される
    # (以前 iperf の処理で起きた。一括登録の修正でも、機器のポート番号を $port に入れかけた)。
    # 調べ方: ファイルを構文として読み、「$port = ...」と「foreach ($port in ...)」を探す (コメントの中の文字は数えない)
    It "API の処理が、サーバー自身のポート番号の変数 (`$port) を書き換えないこと" {
        foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $systemDir "api") -Filter "*.ps1" -File)) {
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            $writes = @($ast.FindAll({
                        param($n)
                        ($n -is [System.Management.Automation.Language.AssignmentStatementAst] -and $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and $n.Left.VariablePath.UserPath -eq 'port') -or
                        ($n -is [System.Management.Automation.Language.ForEachStatementAst] -and $n.Variable.VariablePath.UserPath -eq 'port')
                    }, $true))
            "$($file.Name): $($writes.Count)" | Should Be "$($file.Name): 0"
        }
    }

    # 統計の入れ物 ($syncHash.Stats[IP]) を別の場所で作ると、項目が抜けやすい。
    # 以前は IP の変更の処理が、直近の結果の一覧 (RecentResults) などの無い入れ物を作っていて、
    # 監視を再開すると Ping の処理がまるごと止まっていた。作るのは Initialize-DeviceLog だけにしている。
    # 調べ方: 構文として読み、「$syncHash.Stats[...] = 新しい表」の代入を探す。
    #   「$syncHash.Stats[新しい IP] = $syncHash.Stats[古い IP]」のような、今ある入れ物の移し替えは数えない
    It "統計の入れ物を新しく作るのが、Server.ps1 の Initialize-DeviceLog だけであること" {
        $files = @(Get-Item -LiteralPath (Join-Path $systemDir "Server.ps1")) + @(Get-ChildItem -LiteralPath (Join-Path $systemDir "api") -Filter "*.ps1" -File)
        $found = [System.Collections.Generic.List[string]]::new()
        foreach ($file in $files) {
            $tokens = $null; $errors = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            $creates = @($ast.FindAll({
                        param($n)
                        $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                        $n.Left -is [System.Management.Automation.Language.IndexExpressionAst] -and
                        $n.Left.Target -is [System.Management.Automation.Language.MemberExpressionAst] -and
                        $n.Left.Target.Member.Extent.Text -eq 'Stats' -and
                        $n.Right.Extent.Text -match 'Synchronized|@\{'
                    }, $true))
            foreach ($c in $creates) {
                # 代入を含む関数の名前を探す (関数の外なら「(関数の外)」)
                $owner = $c.Parent
                while ($owner -and -not ($owner -is [System.Management.Automation.Language.FunctionDefinitionAst])) { $owner = $owner.Parent }
                $found.Add("$($file.Name):$(if ($owner) { $owner.Name } else { '(関数の外)' })")
            }
        }
        ($found -join ',') | Should Be 'Server.ps1:Initialize-DeviceLog'
    }

    # Ping の処理は 1 本のループで全部の機器を順に見る。1 台の統計の更新でエラーになったとき、
    # 受け止めずにループの外まで伝わると、全部の機器の監視と通知が止まる (以前はそうなっていた)。
    # 調べ方: Ping の処理 ($pingScript) の中から、直近の結果を足す行 (RecentResults.Add) を囲む try を探し、
    #   catch があること、catch の中でエラーを投げ直していないことを確かめる
    It "Ping の処理が、1 台の統計の更新のエラーを受け止めて、ほかの機器の監視を続けること" {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$tokens, [ref]$errors)
        $pingAssign = @($ast.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
                    $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
                    $n.Left.VariablePath.UserPath -eq 'pingScript'
                }, $true))
        $pingAssign.Count | Should Be 1
        $statsTry = @($pingAssign[0].FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.TryStatementAst] -and
                    $n.Body.Extent.Text -match 'RecentResults\.Add\(' -and
                    $n.Finally -and $n.Finally.Extent.Text -match 'Monitor\]::Exit\(\$stats\.SyncRoot\)'
                }, $true))
        $statsTry.Count | Should Be 1
        $statsTry[0].CatchClauses.Count | Should Be 1
        $statsTry[0].CatchClauses[0].Body.Extent.Text | Should Not Match '(?m)^\s*throw\b'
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

# 一覧の取り込みの共通の処理 (Server.ps1 の Import-DeviceListToSyncHash と、行の確かめの関数) を取り出して確かめる。
# なぜ取り出すのか: 「確かめたあとで思わぬエラーになったときに元に戻すこと」は、サーバーを起動したテストでは
#   エラーを起こせない。関数だけなら、監視の記録の準備 (Initialize-DeviceLog) を偽物にして、わざと失敗させられる。
# 取り出し方: Server.ps1 を構文として読み、名前を指定した関数の定義だけをこの場に読み込む
#   (Set-DeviceRecordInSyncHash などは本物を使う。パスワードの暗号化は、先頭で読み込んだ Common.psm1 の本物)。
# 変更するときの注意: 関数の名前を変えたら、下の $functionNames も合わせること
Describe "一覧の取り込みの共通の処理 (関数だけを取り出して確認)" {
    $parseTokens = $null
    $parseErrors = $null
    $serverAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$parseTokens, [ref]$parseErrors)
    $helperAssign = $serverAst.Find({
            param($node)
            $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$deviceTableHelpersScript'
        }, $true)
    . (& ([scriptblock]::Create($helperAssign.Right.Extent.Text)))
    $functionNames = @('Unprotect-SecretOrKeep', 'Protect-SecretOrKeep', 'Set-DeviceRecordInSyncHash', 'Get-GroupNameProblem',
        'Get-DeviceRecordProblem', 'Get-DeviceListProblems', 'New-DeviceListProblemMessage', 'Import-DeviceListToSyncHash')
    foreach ($fnName in $functionNames) {
        $fnAst = $serverAst.Find({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $fnName }, $true)
        if ($fnAst) { . ([scriptblock]::Create($fnAst.Extent.Text)) }
    }

    # 監視の記録の準備の偽物。本物と同じく、統計の入れ物が無いときだけ作る。
    # $script:failInitIp の IP のときは、わざと失敗する (取り込みの途中の思わぬエラーの代わり)
    $script:failInitIp = ''
    function Initialize-DeviceLog {
        param([string]$ip)
        if ($ip -eq $script:failInitIp) { throw "test failure for $ip" }
        if (-not $syncHash.Stats.ContainsKey($ip)) { $syncHash.Stats[$ip] = [hashtable]::Synchronized(@{ Total = 0 }) }
    }

    # テスト用の表。登録されている機器は A (192.0.2.1)・B (192.0.2.2)・C (192.0.2.3) の 3 台で、どれも統計を持っている
    $newImportSyncHash = {
        $fake = [hashtable]::Synchronized(@{})
        $fake.DevicesLock = New-Object object
        $names = @('Status', 'Stats', 'History', 'Community', 'DeviceName', 'IsMonitored', 'Group', 'Image', 'ConnectedTo', 'UplinkPort',
            'X', 'Y', 'Mac', 'VendorContact', 'DeviceType', 'WebUrl', 'CheckType', 'Port',
            'SnmpVersion', 'SnmpUser', 'SnmpAuthProto', 'SnmpAuthPass', 'SnmpPrivProto', 'SnmpPrivPass', 'ObrEnabled', 'ObrPassword', 'Remote')
        $fake.DeviceTableNames = $names
        foreach ($n in $names) { $fake[$n] = [hashtable]::Synchronized(@{}) }
        $fake.Devices = @('192.0.2.1', '192.0.2.2', '192.0.2.3')
        $i = 0
        foreach ($pair in @(@('192.0.2.1', 'A'), @('192.0.2.2', 'B'), @('192.0.2.3', 'C'))) {
            $i++
            $fake.DeviceName[$pair[0]] = $pair[1]
            $fake.Group[$pair[0]] = 'G'
            $fake.IsMonitored[$pair[0]] = $true
            $fake.Stats[$pair[0]] = [hashtable]::Synchronized(@{ Total = 10 * $i; OfflineNotified = $true })
        }
        return $fake
    }

    It "Server.ps1 から取り込みの関数を取り出せること" {
        foreach ($fnName in $functionNames) { (Get-Command $fnName -ErrorAction SilentlyContinue) | Should Not BeNullOrEmpty }
        (Get-Command Copy-DeviceTables -ErrorAction SilentlyContinue) | Should Not BeNullOrEmpty
    }

    It "Get-DeviceListProblems が、登録できない行を何番目かと理由つきで全部見つけること" {
        $items = @(
            [pscustomobject]@{ ip = '192.0.2.1'; name = 'ok' },
            [pscustomobject]@{ ip = '192.0.2.2'; port = '80/tcp' },
            $null,
            [pscustomobject]@{ ip = '999.1.1.1' },
            [pscustomobject]@{ name = 'no ip' },
            [pscustomobject]@{ ip = '192.0.2.6'; group = 'constructor' },
            [pscustomobject]@{ ip = '192.0.2.7'; group = 'Constructor'; port = '8080' }
        )
        # 結果は「return ,配列」で返るので、@( ) で包まない (包むと、配列がもう 1 段包まれる)
        $problems = Get-DeviceListProblems $items
        $problems.Count | Should Be 4
        (@($problems | ForEach-Object { $_.row }) -join ',') | Should Be '2,4,5,6'
        $problems[0].reason | Should Match 'ポート番号「80/tcp」'
        $problems[1].reason | Should Match 'IP アドレスの形'
        $problems[2].reason | Should Match 'IP アドレスがありません'
        $problems[3].reason | Should Match '「constructor」は使えません'
        # 画面に出す文は、何番目の機器か・IP・理由を並べる
        $message = New-DeviceListProblemMessage $problems
        $message | Should Match '何も変えていません'
        $message | Should Match '2 番目の機器 \(IP: 192\.0\.2\.2\)'
    }

    It "Get-GroupNameProblem が、使えない名前だけを断り、大文字と小文字を区別すること" {
        (Get-GroupNameProblem 'toString') | Should Match '使えません'
        (Get-GroupNameProblem ' __proto__ ') | Should Match '使えません'
        (Get-GroupNameProblem 'ToString') | Should BeNullOrEmpty
        (Get-GroupNameProblem '') | Should BeNullOrEmpty
        (Get-GroupNameProblem $null) | Should BeNullOrEmpty
    }

    It "登録できない行が 1 行でもあれば、何も変えずに理由を返すこと" {
        $syncHash = & $newImportSyncHash
        $statsBefore = $syncHash.Stats['192.0.2.1']
        $result = Import-DeviceListToSyncHash -Items @([pscustomobject]@{ ip = '192.0.2.9'; name = 'N' }, [pscustomobject]@{ ip = '192.0.2.10'; port = 'abc' })
        $result.ok | Should Be $false
        $result.problems.Count | Should Be 1
        (@($syncHash.Devices) -join ',') | Should Be '192.0.2.1,192.0.2.2,192.0.2.3'
        $syncHash.DeviceName['192.0.2.2'] | Should Be 'B'
        $syncHash.DeviceName.ContainsKey('192.0.2.9') | Should Be $false
        [object]::ReferenceEquals($syncHash.Stats['192.0.2.1'], $statsBefore) | Should Be $true
    }

    It "入れ替えの途中で思わぬエラーになったら、機器の一覧と表を取り込む前に戻してからエラーにすること" {
        $syncHash = & $newImportSyncHash
        $statsBefore = $syncHash.Stats['192.0.2.2']
        $script:failInitIp = '192.0.2.9'
        try {
            $thrown = $null
            try { $null = Import-DeviceListToSyncHash -Items @([pscustomobject]@{ ip = '192.0.2.2'; name = 'B2' }, [pscustomobject]@{ ip = '192.0.2.9'; name = 'N' }) }
            catch { $thrown = $_.Exception.Message }
            $thrown | Should Match '取り込む前の機器の一覧に戻しました'
        }
        finally { $script:failInitIp = '' }
        (@($syncHash.Devices) -join ',') | Should Be '192.0.2.1,192.0.2.2,192.0.2.3'
        $syncHash.DeviceName['192.0.2.1'] | Should Be 'A'
        $syncHash.DeviceName['192.0.2.2'] | Should Be 'B'
        $syncHash.Group['192.0.2.3'] | Should Be 'G'
        $syncHash.DeviceName.ContainsKey('192.0.2.9') | Should Be $false
        # 名前の違いで消した統計も、元の入れ物に戻る
        [object]::ReferenceEquals($syncHash.Stats['192.0.2.2'], $statsBefore) | Should Be $true
    }

    It "IP と名前が前と同じ機器だけ統計を引き継ぎ、名前が違う機器と一覧から消えた機器の統計は消すこと" {
        $syncHash = & $newImportSyncHash
        $statsA = $syncHash.Stats['192.0.2.1']
        $result = Import-DeviceListToSyncHash -Items @(
            [pscustomobject]@{ ip = '192.0.2.1'; name = 'A' },
            [pscustomobject]@{ ip = '192.0.2.2'; name = 'B-new' },
            [pscustomobject]@{ ip = '192.0.2.4'; name = 'D' }
        )
        $result.ok | Should Be $true
        $result.count | Should Be 3
        # 同じ機器 (IP も名前も同じ): 前の統計をそのまま使う
        [object]::ReferenceEquals($syncHash.Stats['192.0.2.1'], $statsA) | Should Be $true
        $syncHash.Stats['192.0.2.1'].Total | Should Be 10
        # 別の機器 (IP は同じで名前が違う): 新しい統計 (前の障害の記録や「通知を送った」印を持たない)
        $syncHash.Stats['192.0.2.2'].Total | Should Be 0
        $syncHash.Stats['192.0.2.2'].OfflineNotified | Should BeNullOrEmpty
        # 一覧から消えた機器: 統計も消す
        $syncHash.Stats.ContainsKey('192.0.2.3') | Should Be $false
        $syncHash.Stats['192.0.2.4'].Total | Should Be 0
    }

    It "名前の大文字と小文字が違うだけでも、別の機器として統計を引き継がないこと" {
        $syncHash = & $newImportSyncHash
        $null = Import-DeviceListToSyncHash -Items @([pscustomobject]@{ ip = '192.0.2.1'; name = 'a' })
        $syncHash.Stats['192.0.2.1'].Total | Should Be 0
    }

    It "名前を省いた機器は、前も後も IP が名前になるので、同じ機器として統計を引き継ぐこと" {
        $syncHash = & $newImportSyncHash
        $syncHash.DeviceName['192.0.2.1'] = '192.0.2.1'
        $null = Import-DeviceListToSyncHash -Items @([pscustomobject]@{ ip = '192.0.2.1' })
        $syncHash.Stats['192.0.2.1'].Total | Should Be 10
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
        # JSON を送って、応答の本文を返す
        $post = {
            param([string]$path, $body)
            # -InputObject で渡すと、1 件の配列も配列のまま JSON になる (パイプで渡すと 1 件の配列がほどけてしまう)
            return Invoke-RestMethod -Uri "$baseUrl$path" -Method Post -Body ([System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $body -Depth 5))) -ContentType "application/json" -TimeoutSec 15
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

        # 以前は、登録済みの機器の行が途中 (数でない port) で失敗すると、応答は「飛ばした」なのに、
        # それまでに書いた名前やグループが変わったまま devices.json に保存されていた
        It "一括登録で中身に問題がある行は、登録済みの機器の値を何も変えずに飛ばし、その IP を返すこと" {
            $res = & $post "/api/devices/bulk" @(@{ ip = "192.0.2.4"; name = "Broken"; group = "Other"; port = "80/tcp" }, @{ ip = "192.0.2.5"; name = "E" })
            $res.skipped | Should Be 1
            (@($res.skippedIps) -join ",") | Should Be "192.0.2.4"
            # 飛ばした行の機器は、前の値のまま
            $kept = & $getDevice "192.0.2.4"
            $kept.name | Should Be "D2"
            $kept.group | Should Not Be "Other"
            # 問題のない行は登録される
            (& $getDevice "192.0.2.5").name | Should Be "E"
            # 保存したファイルにも、飛ばした行の値は入っていない
            $saved = [System.IO.File]::ReadAllText($devicesPath) | ConvertFrom-Json
            @($saved | Where-Object { $_.ip -eq "192.0.2.4" })[0].name | Should Be "D2"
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

        # 以前は、一時停止のまま登録した機器 (統計の入れ物がまだ無い) の IP を変えると、IP の変更の処理が
        # 項目の足りない統計を作っていた。監視を再開すると、足りない項目 (RecentResults) を使うところでエラーになり、
        # Ping の処理がまるごと止まって、全部の機器の状態の更新と通知が止まっていた。
        # 確かめ方: 再開した機器が 1 回は Ping されたのを待ってから、Ping の処理が動き続けている
        #   (/api/health の lastPingLoopUtc が進み続ける) ことを見る。止まっていると時刻が進まない
        It "一時停止中の機器の IP を変えてから監視を再開しても、Ping の監視が止まらないこと" {
            $null = & $post "/api/devices/bulk" @(@{ ip = "192.0.2.7"; name = "P"; enabled = $false })
            $null = & $post "/api/device/edit" @{ oldIp = "192.0.2.7"; newIp = "192.0.2.70"; name = "P"; group = ""; enabled = $false }
            (& $post "/api/device/toggle" @{ ip = "192.0.2.70" }).enabled | Should Be $true

            # 再開した機器に、一時停止 (Paused) 以外の状態が付くまで待つ (= 少なくとも 1 回は Ping の結果を処理した)
            $pinged = $false
            for ($wait = 0; $wait -lt 30 -and -not $pinged; $wait++) {
                $row = (Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 10).'192.0.2.70'
                $pinged = ($null -ne $row -and $row.status -and $row.status -ne "Paused")
                if (-not $pinged) { Start-Sleep -Seconds 1 }
            }
            $pinged | Should Be $true

            # 状態は統計を更新する前に書かれるので、そのあとも Ping の処理が回り続けているかを、時刻が進むことで確かめる
            Start-Sleep -Seconds 2
            $first = (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).lastPingLoopUtc
            Start-Sleep -Seconds 3
            $second = (Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 5).lastPingLoopUtc
            $second | Should Not Be $first
        }

        # JSON を送って、状態コードと応答の本文を返す (400 でも例外で止めず、本文の理由まで確かめるため)
        $postRaw = {
            param([string]$path, $body)
            $bytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $body -Depth 6))
            try {
                $r = Invoke-WebRequest -Uri "$baseUrl$path" -Method Post -Body $bytes -ContentType "application/json" -UseBasicParsing -TimeoutSec 15
                $text = [System.Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
                return @{ code = [int]$r.StatusCode; body = ($text | ConvertFrom-Json) }
            }
            catch {
                $resp = $_.Exception.Response
                if ($null -eq $resp) { throw }
                # Windows PowerShell 5.1 は、エラーの応答の本文を読み終えて ErrorDetails に入れている (応答の流れからはもう読めない)
                $text = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { '{}' }
                return @{ code = [int]$resp.StatusCode; body = ($text | ConvertFrom-Json) }
            }
        }
        $deviceIpList = { (@((Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10).devices | ForEach-Object { $_.ip }) -join ',') }
        $backupDir = Join-Path $copySystem "backups"
        $configPath = Join-Path $copySystem "config.json"

        # 以前は、取り込むファイルの途中の行 (数でない port など) でエラーになると、機器の一覧を空にしたまま止まり、
        # 機器が全部消えて監視が止まり、次の保存で空の devices.json が書かれていた
        It "機器一覧の取り込みで、登録できない行が 1 行でもあれば 400 で断り、機器の一覧も devices.json も変えないこと" {
            $ipsBefore = & $deviceIpList
            $fileBefore = [System.IO.File]::ReadAllText($devicesPath)
            $res = & $postRaw "/api/devices/import" @(@{ ip = "192.0.2.80"; name = "X" }, @{ ip = "192.0.2.81"; name = "Y"; port = "80/tcp" })
            $res.code | Should Be 400
            $res.body.error | Should Match '2 番目の機器'
            $res.body.error | Should Match '何も変えていません'
            @($res.body.invalidRows).Count | Should Be 1
            (& $deviceIpList) | Should Be $ipsBefore
            [System.IO.File]::ReadAllText($devicesPath) | Should Be $fileBefore
        }

        It "バックアップからの復元で、機器の一覧に登録できない行があれば 400 で断り、設定も機器も変えないこと" {
            $ipsBefore = & $deviceIpList
            $warnBefore = (Invoke-RestMethod -Uri "$baseUrl/api/config" -TimeoutSec 10).latencyWarningMs
            $res = & $postRaw "/api/config/import" @{ systemConfig = @{ latencyWarningMs = ([int]$warnBefore + 7) }; devices = @(@{ ip = "192.0.2.80" }, @{ ip = "bad-ip" }) }
            $res.code | Should Be 400
            $res.body.error | Should Match 'IP アドレスの形'
            (Invoke-RestMethod -Uri "$baseUrl/api/config" -TimeoutSec 10).latencyWarningMs | Should Be $warnBefore
            (& $deviceIpList) | Should Be $ipsBefore
        }

        It "控えへの巻き戻しで、機器一覧の控えに登録できない行があれば 400 で断り、devices.json を書き戻さないこと" {
            $null = New-Item -ItemType Directory -Force -Path $backupDir
            $badSnapName = "devices_20000101_000000_000.json"
            [System.IO.File]::WriteAllText((Join-Path $backupDir $badSnapName), '[{"ip":"192.0.2.90","name":"S"},{"ip":"192.0.2.91","port":"80/tcp"}]', $noBom)
            $ipsBefore = & $deviceIpList
            $fileBefore = [System.IO.File]::ReadAllText($devicesPath)
            $res = & $postRaw "/api/snapshots/restore" @{ fileName = $badSnapName }
            $res.code | Should Be 400
            $res.body.error | Should Match '2 番目の機器'
            [System.IO.File]::ReadAllText($devicesPath) | Should Be $fileBefore
            (& $deviceIpList) | Should Be $ipsBefore
        }

        # "constructor" などのグループ名は、画面の内部の表がもともと持っている名前とぶつかり、構成図が描けなくなる
        It "使えないグループ名は、機器の登録・編集・一括登録・一括のグループ変更のどれでも断り、何も変えないこと" {
            $groupBefore = (& $getDevice "192.0.2.5").group
            $edit = & $postRaw "/api/device/edit" @{ oldIp = "192.0.2.5"; newIp = "192.0.2.5"; name = "E"; group = "constructor"; enabled = $true }
            $edit.code | Should Be 400
            $edit.body.error | Should Match '「constructor」は使えません'
            (& $getDevice "192.0.2.5").group | Should Be $groupBefore

            $single = & $postRaw "/api/device" @{ ip = "192.0.2.83"; name = "Z1"; group = "__proto__" }
            $single.code | Should Be 400
            (& $getDevice "192.0.2.83") | Should BeNullOrEmpty

            # 一括登録は、その行だけ飛ばし、理由を skippedDetails で返す
            $bulk = & $postRaw "/api/devices/bulk" @(@{ ip = "192.0.2.82"; name = "Z"; group = "toString" })
            $bulk.code | Should Be 200
            $bulk.body.skipped | Should Be 1
            @($bulk.body.skippedDetails)[0].reason | Should Match '「toString」は使えません'
            (& $getDevice "192.0.2.82") | Should BeNullOrEmpty

            $change = & $postRaw "/api/devices/bulk-action" @{ ips = @("192.0.2.5"); action = "change-group"; group = "valueOf" }
            $change.code | Should Be 400
            (& $getDevice "192.0.2.5").group | Should Be $groupBefore
        }

        # 以前は、復元したバックアップをそのまま config.json に書いていた。古いバックアップには枠の大きさ (groupFrames) が無いので、
        # 画面には今の枠が出ているのにファイルには無く、再起動すると枠が消えていた
        It "バックアップから設定を戻したあと、構成図の枠の大きさも config.json に保存されていること" {
            $frames = & $postRaw "/api/topology/group-frames" @{ frames = @(@{ name = "Keep"; x = 1; y = 2; w = 300; h = 200 }) }
            $frames.code | Should Be 200
            # 枠の大きさを持たない古いバックアップを戻す
            $res = & $postRaw "/api/config/import" @{ systemConfig = @{ soundEnabled = $false } }
            $res.code | Should Be 200
            $saved = [System.IO.File]::ReadAllText($configPath) | ConvertFrom-Json
            $keep = @($saved.groupFrames | Where-Object { $_.name -eq "Keep" })
            $keep.Count | Should Be 1
            $keep[0].w | Should Be 300
            # 無人運用の設定 (画面に項目が無い) も消えずに残っている (消えると、テストのサーバーが勝手に終わる設定に戻る)
            $saved.autoShutdownOnDisconnect | Should Be $false
        }

        It "設定の控えへ巻き戻したあとも、構成図の枠の大きさが config.json に保存されていること" {
            # 枠の大きさを保存する前の控え (中に groupFrames が無いもの) を選ぶ
            $oldSnap = @(Get-ChildItem -LiteralPath $backupDir -Filter "config_*.json" -File | Where-Object { [System.IO.File]::ReadAllText($_.FullName) -notmatch 'groupFrames' })[0]
            $oldSnap | Should Not BeNullOrEmpty
            $res = & $postRaw "/api/snapshots/restore" @{ fileName = $oldSnap.Name }
            $res.code | Should Be 200
            $saved = [System.IO.File]::ReadAllText($configPath) | ConvertFrom-Json
            @($saved.groupFrames | Where-Object { $_.name -eq "Keep" }).Count | Should Be 1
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
