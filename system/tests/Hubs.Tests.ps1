# ==============================================================================
# Hubs.Tests.ps1 - IP アドレスのない機器 (スイッチングハブ・PoE ハブ) のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 構成図に「通り道の機器」として載せる、IP アドレスを持たないハブの機能を確かめます。
# ハブは Ping で見張らず、config.json の hubs に保存し、ほかの機器の親 (上流) として使えます。
# 確かめること:
#   1. ハブの id の形と、親をたどる処理 (PingEngine.psm1 の Test-HubId / Resolve-ParentDeviceIps)。画面 (app.js) と形がそろっていること
#   2. config.json から読んだハブの一覧の確かめ (Server.ps1 の ConvertTo-HubList)
#   3. Server.ps1 への組み込み (設定の保存・読み込み、親の障害による通知の抑止、自動の親の付け替え)
#   4. サーバーを起動して、登録・編集・削除・位置の保存・機器の削除や IP の変更との連動・取り込みとの関係
#
# 【このテストの範囲】
# 画面の動き (構成図の描き方・止まった場所の推定) は tests/app-functions.check.js で確かめます。
#
# 【変更するときの注意】
# - Server.ps1 の関数の名前を変えたら、下の Get-ServerFunctionText の呼び出しも直してください。
# - サーバーを起動するテストは、起動する PowerShell を環境変数 NDM_TEST_SERVER_SHELL で切り替えます (CLAUDE.md の決まり)。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
$serverPath = Join-Path $systemDir "Server.ps1"
$pingEnginePath = Join-Path $systemDir "modules\monitoring\PingEngine.psm1"
$appJsPath = Join-Path $systemDir "public\app.js"
Import-Module $pingEnginePath -Force -DisableNameChecking
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking

# サーバーの API には合言葉が必要なので、このファイルの呼び出しすべてにヘッダーを付ける (BulkAction.Tests.ps1 と同じ)
$authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }
$PSDefaultParameterValues = @{ "Invoke-RestMethod:Headers" = $authHeaders; "Invoke-WebRequest:Headers" = $authHeaders }

# Server.ps1 を構文として読み、指定した名前の関数の定義の文字 (function 名前 { ... }) を取り出す (起動はしない)
function Get-ServerFunctionText([string]$Name) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($serverPath, [ref]$tokens, [ref]$errors)
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
    if ($null -eq $fn) { throw "Server.ps1 に $Name が見つかりません" }
    return $fn.Extent.Text
}

$hubA = 'hub_aaaaaaaaaaaaaaaa'
$hubB = 'hub_bbbbbbbbbbbbbbbb'
$hubC = 'hub_cccccccccccccccc'

Describe "ハブの id と親のたどり方 (PingEngine.psm1)" {
    It "Test-HubId が「hub_ + 16 けたの英数字 (小文字)」だけを id とみなすこと" {
        Test-HubId 'hub_0123456789abcdef' | Should Be $true
        Test-HubId 'hub_0123456789ABCDEF' | Should Be $false   # 大文字は使わない
        Test-HubId 'hub_0123' | Should Be $false
        Test-HubId 'hub-0123456789abcdef' | Should Be $false   # 「-」は構成図の線の名前の区切りに使うので不可
        Test-HubId '192.0.2.1' | Should Be $false
        Test-HubId '' | Should Be $false
    }

    It "画面 (app.js の isHubId) と同じ形で確かめていること" {
        $psText = [System.IO.File]::ReadAllText($pingEnginePath, [System.Text.Encoding]::UTF8)
        $jsText = [System.IO.File]::ReadAllText($appJsPath, [System.Text.Encoding]::UTF8)
        $psPattern = [regex]::Match($psText, "-cmatch '(\^hub_[^']+)'").Groups[1].Value
        $jsPattern = [regex]::Match($jsText, 'function isHubId\(id\) \{[\s\S]*?/(\^hub_[^/]+)/').Groups[1].Value
        $psPattern | Should Be '^hub_[0-9a-f]{16}$'
        $jsPattern | Should Be $psPattern
    }

    It "ハブの種類の一覧が、サーバー (Test-HubKind) と画面 (app.js の HUB_KIND_LABELS) でそろっていること" {
        $serverText = [System.IO.File]::ReadAllText($serverPath, [System.Text.Encoding]::UTF8)
        $jsText = [System.IO.File]::ReadAllText($appJsPath, [System.Text.Encoding]::UTF8)
        $psKinds = [regex]::Match($serverText, "function Test-HubKind[\s\S]*?@\(([^)]*)\)").Groups[1].Value -replace "[\s']", ''
        $jsBlock = [regex]::Match($jsText, 'const HUB_KIND_LABELS = \{([^}]*)\}').Groups[1].Value
        $jsKinds = (@([regex]::Matches($jsBlock, '(\w+)\s*:') | ForEach-Object { $_.Groups[1].Value }) -join ',')
        $psKinds | Should Be 'switch,poe,poeplus'
        $jsKinds | Should Be $psKinds
    }

    It "Resolve-ParentDeviceIps が、ハブを上の IP の機器に置き換えること (ハブが 2 段でも)" {
        $hubs = @(@{ id = $hubA; connectedTo = '192.0.2.1' }, @{ id = $hubB; connectedTo = $hubA })
        $result = Resolve-ParentDeviceIps -ParentIds @($hubB) -Hubs $hubs
        ($result -join ',') | Should Be '192.0.2.1'
    }

    It "輪になったハブのつながりでも止まらず、上に IP の機器がいなければ空を返すこと" {
        $hubs = @(@{ id = $hubA; connectedTo = $hubB }, @{ id = $hubB; connectedTo = $hubA })
        $result = Resolve-ParentDeviceIps -ParentIds @($hubA) -Hubs $hubs
        $result.Count | Should Be 0
    }

    It "ハブの一覧に無い値はそのまま返し、空の値と重なりを除くこと" {
        $hubs = @(@{ id = $hubA; connectedTo = '192.0.2.1' })
        $result = Resolve-ParentDeviceIps -ParentIds @(' 192.0.2.1 ', '', $hubA, '192.0.2.9') -Hubs $hubs
        ($result -join ',') | Should Be '192.0.2.1,192.0.2.9'
        # ハブの一覧が空でも動く
        (Resolve-ParentDeviceIps -ParentIds @('192.0.2.5') -Hubs @()) -join ',' | Should Be '192.0.2.5'
    }
}

Describe "ハブの一覧の確かめ (ConvertTo-HubList)" {
    . ([scriptblock]::Create((Get-ServerFunctionText "Get-GroupNameProblem")))
    . ([scriptblock]::Create((Get-ServerFunctionText "Split-HubParentList")))
    . ([scriptblock]::Create((Get-ServerFunctionText "ConvertTo-HubCoordinate")))
    . ([scriptblock]::Create((Get-ServerFunctionText "Test-HubKind")))
    . ([scriptblock]::Create((Get-ServerFunctionText "ConvertTo-HubPortCount")))
    . ([scriptblock]::Create((Get-ServerFunctionText "ConvertTo-HubList")))

    It "PoE+ ハブ (poeplus) を種類として残すこと" {
        $raw = "[{`"id`":`"$hubA`",`"name`":`"A`",`"kind`":`"poeplus`"}]" | ConvertFrom-Json
        (ConvertTo-HubList $raw)[0].kind | Should Be 'poeplus'
    }

    It "ポート数は 1〜256 の整数だけを残し、それ以外は「決めていない」(`$null) にすること" {
        ConvertTo-HubPortCount 8 | Should Be 8
        ConvertTo-HubPortCount '24' | Should Be 24
        ConvertTo-HubPortCount 256 | Should Be 256
        foreach ($bad in @(0, 257, -1, '8.5', 'abc', '', ' ', $null)) {
            $null -eq (ConvertTo-HubPortCount $bad) | Should Be $true
        }
        $raw = "[{`"id`":`"$hubA`",`"name`":`"A`",`"ports`":16},{`"id`":`"$hubB`",`"name`":`"B`",`"ports`":`"x`"}]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        $result[0].ports | Should Be 16
        $null -eq $result[1].ports | Should Be $true
    }

    It "正しい項目はそのまま残し、位置は小数 1 けたに丸めること" {
        $raw = "[{`"id`":`"$hubA`",`"name`":`"PoE-A`",`"kind`":`"poe`",`"group`":`"G`",`"connectedTo`":`"192.0.2.1`",`"memo`":`"m`",`"x`":1.26,`"y`":-3}]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        $result.Count | Should Be 1
        $result[0].id | Should Be $hubA
        $result[0].name | Should Be 'PoE-A'
        $result[0].kind | Should Be 'poe'
        $result[0].group | Should Be 'G'
        $result[0].connectedTo | Should Be '192.0.2.1'
        $result[0].memo | Should Be 'm'
        $result[0].x | Should Be 1.3
        $result[0].y | Should Be (-3)   # 負の数は ( ) で囲む (囲まないと文字の "-3" として比べられる)
    }

    It "id の形が違うもの・名前が空のもの・同じ id の 2 件目は捨て、ほかは残すこと" {
        $raw = "[{`"id`":`"hub-bad`",`"name`":`"X`"},{`"id`":`"$hubA`",`"name`":`"  `"},{`"id`":`"$hubB`",`"name`":`"B1`"},{`"id`":`"$hubB`",`"name`":`"B2`"},null]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        @($result | ForEach-Object { $_.name }) -join ',' | Should Be 'B1'
    }

    It "名前の改行などの目に見えない文字は空白にすること (操作履歴の 1 行が切れないように)" {
        $raw = "[{`"id`":`"$hubA`",`"name`":`"A\nB\t`"}]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        $result[0].name | Should Be 'A B'
    }

    It "種類が分からなければスイッチングハブ、使えないグループ名は「グループなし」にすること" {
        $raw = "[{`"id`":`"$hubA`",`"name`":`"A`",`"kind`":`"router`",`"group`":`"constructor`"}]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        $result[0].kind | Should Be 'switch'
        $result[0].group | Should Be ''
    }

    It "親は IP かハブの id の形のものだけを 2 つまで残し、自分自身は外すこと" {
        $raw = "[{`"id`":`"$hubA`",`"name`":`"A`",`"connectedTo`":`"$hubA, bad value ,192.0.2.1,$hubB,192.0.2.2`"}]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        $result[0].connectedTo | Should Be "192.0.2.1,$hubB"
    }

    It "位置が数でない・極端な値なら、未配置 (`$null) にすること" {
        $raw = "[{`"id`":`"$hubA`",`"name`":`"A`",`"x`":`"abc`",`"y`":1e9}]" | ConvertFrom-Json
        $result = ConvertTo-HubList $raw
        $null -eq $result[0].x | Should Be $true
        $null -eq $result[0].y | Should Be $true
    }

    It "1 件だけのオブジェクトや空の値でも、配列で返すこと" {
        $one = "{`"id`":`"$hubA`",`"name`":`"A`"}" | ConvertFrom-Json
        $result = ConvertTo-HubList $one
        ($result -is [array]) | Should Be $true
        $result.Count | Should Be 1
        $empty = ConvertTo-HubList $null
        ($empty -is [array]) | Should Be $true
        $empty.Count | Should Be 0
    }
}

Describe "Server.ps1 への組み込み (ソースの確認)" {
    $tokens = $null; $errors = $null
    $serverAst = [System.Management.Automation.Language.Parser]::ParseFile($serverPath, [ref]$tokens, [ref]$errors)

    # 起動時に config.json を読むとき、ハブのグループ名を Get-GroupNameProblem で確かめる。
    # PowerShell は実行がたどり着いた所で関数を作るので、読み込みより後ろで定義すると、起動時にエラーになる
    It "グループ名の確かめ (Get-GroupNameProblem) が、起動時の設定の読み込みより前に定義されていること" {
        $def = $serverAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-GroupNameProblem' }, $true)
        # 関数の中ではない (いちばん外側の) Import-ConfigToSyncHash の呼び出し = 起動時の読み込み
        $calls = @($serverAst.FindAll({ param($n)
                    $n -is [System.Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Import-ConfigToSyncHash'
                }, $true) | Where-Object {
                $p = $_.Parent
                $inFunction = $false
                while ($null -ne $p) { if ($p -is [System.Management.Automation.Language.FunctionDefinitionAst]) { $inFunction = $true; break }; $p = $p.Parent }
                -not $inFunction
            })
        $calls.Count | Should BeGreaterThan 0
        $def.Extent.StartOffset | Should BeLessThan $calls[0].Extent.StartOffset
        # ハブの一覧の確かめも、起動時の読み込みより前にある
        $hubDef = $serverAst.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'ConvertTo-HubList' }, $true)
        $hubDef.Extent.StartOffset | Should BeLessThan $calls[0].Extent.StartOffset
    }

    It "config.json に書く内容と読み込みに、ハブ (hubs) が入っていること" {
        Get-ServerFunctionText "New-ConfigSaveObject" | Should Match 'hubs\s*=\s*@\(\$syncHash\.Hubs\)'
        Get-ServerFunctionText "Import-ConfigToSyncHash" | Should Match '\$syncHash\.Hubs = ConvertTo-HubList \$savedConfig\.hubs'
    }

    It "Ping のループの親の判定が、ハブをたどる関数を使い、結果を @() で包んでいないこと" {
        $serverText = [System.IO.File]::ReadAllText($serverPath, [System.Text.Encoding]::UTF8)
        $serverText | Should Match '\$parentIps = Resolve-ParentDeviceIps -ParentIds'
        $serverText | Should Not Match '\$parentIps = @\(Resolve-ParentDeviceIps'
    }

    It "自動で親を付け替える処理が、ハブを親にした機器を飛ばすこと" {
        $text = [regex]::Match([System.IO.File]::ReadAllText($serverPath, [System.Text.Encoding]::UTF8), '(?s)function Update-AutoTopology \{.*?\n    \}').Value
        $text | Should Match "\(\^\|,\)\\s\*hub_"
    }
}

Describe "ハブの登録・編集・削除 (サーバーを起動して確認)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_Hubs_$([Guid]::NewGuid().ToString('N'))"
    $serverProcess = $null
    try {
        $copySystem = Join-Path $workDir "system"
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }

        $tcpProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
        $tcpProbe.Start(); $port = $tcpProbe.LocalEndpoint.Port; $tcpProbe.Stop()

        # 機器: スイッチ (192.0.2.1) → PoE ハブ A → カメラ 2 台 (192.0.2.11 / .12)。192.0.2.20 は親なし。
        # 192.0.2.x (説明用のアドレス) は応答しないので、どの機器も「止まっている」になる
        $noBom = New-Object System.Text.UTF8Encoding($false)
        $devicesPath = Join-Path $copySystem "devices.json"
        $configPath = Join-Path $copySystem "config.json"
        [System.IO.File]::WriteAllText($devicesPath, "[{`"ip`":`"192.0.2.1`",`"name`":`"SW`",`"image`":`"router`"},{`"ip`":`"192.0.2.11`",`"name`":`"CamA`",`"image`":`"camera`",`"connectedTo`":`"$hubA`"},{`"ip`":`"192.0.2.12`",`"name`":`"CamB`",`"image`":`"camera`",`"connectedTo`":`"$hubA`"},{`"ip`":`"192.0.2.20`",`"name`":`"Other`"}]", $noBom)
        [System.IO.File]::WriteAllText($configPath, "{`"autoShutdownOnDisconnect`": false, `"hubs`": [{`"id`":`"$hubA`",`"name`":`"PoE-A`",`"kind`":`"poe`",`"group`":`"Platform`",`"connectedTo`":`"192.0.2.1`",`"memo`":`"m`"}]}", $noBom)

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
                # Windows PowerShell 5.1 は、エラーの応答の本文を読み終えて ErrorDetails に入れている
                $text = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message } else { '{}' }
                return @{ code = [int]$resp.StatusCode; body = ($text | ConvertFrom-Json) }
            }
        }
        $getAll = { Invoke-RestMethod -Uri "$baseUrl/api/devices" -TimeoutSec 10 }
        $getHub = { param([string]$id) @((& $getAll).hubs | Where-Object { $_.id -eq $id })[0] }
        $getDevice = { param([string]$ip) @((& $getAll).devices | Where-Object { $_.ip -eq $ip })[0] }
        $savedHubs = { @(([System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json).hubs) }

        It "サーバーが起動すること" {
            $ready | Should Be $true
        }

        It "機器の一覧 (/api/devices) が、config.json のハブを 1 件でも配列で返すこと" {
            $all = & $getAll
            @($all.hubs).Count | Should Be 1
            # 1 件でも JSON の配列であること (配列でないと、画面がハブを読めない)
            $raw = (Invoke-WebRequest -Uri "$baseUrl/api/devices" -UseBasicParsing -TimeoutSec 10).Content
            $raw | Should Match '"hubs"\s*:\s*\['
            $all.hubs[0].name | Should Be 'PoE-A'
            $all.hubs[0].connectedTo | Should Be '192.0.2.1'
        }

        # 親がハブのとき、ハブの上のスイッチが止まっていれば、カメラの通知を止める (Resolve-ParentDeviceIps)。
        # 以前の判定はハブの id の状態を探し、見つからないので「親は止まっていない」とみなしていた
        It "親がハブでも、ハブの上の機器が止まっていれば、子の機器の通知が抑止されること" {
            $suppressed = $false
            for ($wait = 0; $wait -lt 45 -and -not $suppressed; $wait++) {
                $st = Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 10
                $suppressed = ($st.'192.0.2.1'.status -eq 'Failed' -and $st.'192.0.2.11'.isSuppressed -eq $true -and $st.'192.0.2.12'.isSuppressed -eq $true)
                if (-not $suppressed) { Start-Sleep -Seconds 1 }
            }
            $suppressed | Should Be $true
            # 親の無い機器は抑止しない
            (Invoke-RestMethod -Uri "$baseUrl/api/status" -TimeoutSec 10).'192.0.2.20'.isSuppressed | Should Be $false
        }

        $script:hubBId = $null
        It "ハブを登録すると、id が付いて一覧と config.json に入ること (ハブの下にハブも置けること)" {
            $res = & $postRaw "/api/hub" @{ name = "SW-B"; kind = "switch"; group = "Platform"; connectedTo = $hubA; memo = "" }
            $res.code | Should Be 200
            Test-HubId $res.body.hub.id | Should Be $true
            $script:hubBId = $res.body.hub.id
            (& $getHub $script:hubBId).connectedTo | Should Be $hubA
            @(& $savedHubs | Where-Object { $_.id -eq $script:hubBId }).Count | Should Be 1
        }

        It "名前が空・種類が違う・使えないグループ名・登録されていない親・親が 3 つのときは 400 で断り、何も足さないこと" {
            $before = @((& $getAll).hubs).Count
            (& $postRaw "/api/hub" @{ name = " "; kind = "switch" }).code | Should Be 400
            (& $postRaw "/api/hub" @{ name = "X"; kind = "router" }).code | Should Be 400
            (& $postRaw "/api/hub" @{ name = "X`nY"; kind = "switch" }).code | Should Be 400
            $grp = & $postRaw "/api/hub" @{ name = "X"; kind = "switch"; group = "constructor" }
            $grp.code | Should Be 400
            $grp.body.error | Should Match '「constructor」は使えません'
            $parent = & $postRaw "/api/hub" @{ name = "X"; kind = "switch"; connectedTo = "192.0.2.99" }
            $parent.code | Should Be 400
            $parent.body.error | Should Match '見つかりません'
            (& $postRaw "/api/hub" @{ name = "X"; kind = "switch"; connectedTo = "192.0.2.1,192.0.2.20,$hubA" }).code | Should Be 400
            @((& $getAll).hubs).Count | Should Be $before
        }

        It "親子が輪になる親や、自分自身を親にする編集は 400 で断ること" {
            # B の親は A。A の親を B にすると輪になる
            $loop = & $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A"; kind = "poe"; group = "Platform"; connectedTo = $script:hubBId; memo = "m" }
            $loop.code | Should Be 400
            $loop.body.error | Should Match '輪'
            (& $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A"; kind = "poe"; connectedTo = $hubA }).code | Should Be 400
            (& $getHub $hubA).connectedTo | Should Be '192.0.2.1'
        }

        It "id の無い編集は 400、登録されていない id の編集は 404 で断ること" {
            (& $postRaw "/api/hub/edit" @{ id = "x"; name = "A"; kind = "poe" }).code | Should Be 400
            (& $postRaw "/api/hub/edit" @{ id = $hubC; name = "A"; kind = "poe" }).code | Should Be 404
        }

        # ここでのハブ A のポート: 上 1 (192.0.2.1) + 下 3 (カメラ 2 台・ハブ B) = 4 本
        It "ポート数は、つながっている線の数より少なくできず、数でない値も断ること" {
            $few = & $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A"; kind = "poe"; ports = 3; group = "Platform"; connectedTo = "192.0.2.1"; memo = "m" }
            $few.code | Should Be 400
            $few.body.error | Should Match '少なく'
            (& $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A"; kind = "poe"; ports = "abc"; group = "Platform"; connectedTo = "192.0.2.1"; memo = "m" }).code | Should Be 400
            $ok = & $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A"; kind = "poe"; ports = 4; group = "Platform"; connectedTo = "192.0.2.1"; memo = "m" }
            $ok.code | Should Be 200
            (& $getHub $hubA).ports | Should Be 4
            @(& $savedHubs | Where-Object { $_.id -eq $hubA })[0].ports | Should Be 4
        }

        # 構成図の「リンク追加」は、機器なら /api/device/edit、ハブなら /api/hub/edit を通るので、ここで止まる
        It "ポートに空きの無いハブには、機器の登録・編集 (構成図のリンク追加)・ハブの登録でつなげず、何も変えないこと" {
            $add = & $postRaw "/api/device" @{ ip = "192.0.2.13"; name = "CamC"; connectedTo = $hubA }
            $add.code | Should Be 400
            $add.body.error | Should Match '「PoE-A」のポートに空きがありません'
            $null -eq (& $getDevice "192.0.2.13") | Should Be $true

            $link = & $postRaw "/api/device/edit" @{ oldIp = "192.0.2.20"; newIp = "192.0.2.20"; name = "Other"; group = ""; enabled = $true; connectedTo = $hubA }
            $link.code | Should Be 400
            (& $getDevice "192.0.2.20").connectedTo | Should Be ''

            (& $postRaw "/api/hub" @{ name = "SW-C"; kind = "switch"; connectedTo = $hubA }).code | Should Be 400
            @((& $getAll).hubs).Count | Should Be 2
        }

        It "満杯のハブの下に前からつながっている機器は、つなぎ直さない編集ならできること" {
            $res = & $postRaw "/api/device/edit" @{ oldIp = "192.0.2.11"; newIp = "192.0.2.11"; name = "CamA"; group = ""; enabled = $true; image = "camera"; connectedTo = $hubA }
            $res.code | Should Be 200
            (& $getDevice "192.0.2.11").connectedTo | Should Be $hubA
        }

        It "ポート数を空にすると上限が無くなり、つなげるようになること" {
            $open = & $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A"; kind = "poe"; ports = ""; group = "Platform"; connectedTo = "192.0.2.1"; memo = "m" }
            $open.code | Should Be 200
            $null -eq (& $getHub $hubA).ports | Should Be $true
            (& $postRaw "/api/device/edit" @{ oldIp = "192.0.2.20"; newIp = "192.0.2.20"; name = "Other"; group = ""; enabled = $true; connectedTo = $hubA }).code | Should Be 200
            (& $getDevice "192.0.2.20").connectedTo | Should Be $hubA
            # あとのテストのために元に戻す
            (& $postRaw "/api/device/edit" @{ oldIp = "192.0.2.20"; newIp = "192.0.2.20"; name = "Other"; group = ""; enabled = $true; connectedTo = "" }).code | Should Be 200
        }

        It "PoE+ ハブを登録でき、種類とポート数が config.json に保存されること" {
            $res = & $postRaw "/api/hub" @{ name = "PoE+-C"; kind = "poeplus"; ports = 8; connectedTo = "192.0.2.20" }
            $res.code | Should Be 200
            $res.body.hub.kind | Should Be 'poeplus'
            $res.body.hub.ports | Should Be 8
            $saved = @(& $savedHubs | Where-Object { $_.id -eq $res.body.hub.id })[0]
            $saved.kind | Should Be 'poeplus'
            $saved.ports | Should Be 8
            # あとのテストのために消す
            (& $postRaw "/api/hub/delete" @{ id = $res.body.hub.id }).code | Should Be 200
        }

        It "構成図の位置の保存で、ハブの位置は config.json に、機器の位置は devices.json に入ること" {
            $res = & $postRaw "/api/devices/positions" @(@{ ip = $hubA; x = 12.34; y = -5 }, @{ ip = "192.0.2.20"; x = 1; y = 2 })
            $res.code | Should Be 200
            $savedA = @(& $savedHubs | Where-Object { $_.id -eq $hubA })[0]
            $savedA.x | Should Be 12.3
            # 負の数は ( ) で囲む。囲まないと Pester には文字の "-5" として渡り、PowerShell 7 が書く -5.0 と文字で比べて食い違う
            $savedA.y | Should Be (-5)
            (& $getDevice "192.0.2.20").x | Should Be 1
        }

        It "ハブの名前とメモを変えても位置は残り、グループを変えると位置が消えること" {
            $keep = & $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A2"; kind = "poe"; group = "Platform"; connectedTo = "192.0.2.1"; memo = "new memo" }
            $keep.code | Should Be 200
            $a = & $getHub $hubA
            $a.name | Should Be 'PoE-A2'
            $a.memo | Should Be 'new memo'
            $a.x | Should Be 12.3
            $moved = & $postRaw "/api/hub/edit" @{ id = $hubA; name = "PoE-A2"; kind = "poe"; group = "Other"; connectedTo = "192.0.2.1"; memo = "new memo" }
            $moved.code | Should Be 200
            $null -eq (& $getHub $hubA).x | Should Be $true
        }

        It "機器の IP を変えると、その機器を親にしていたハブの親も新しい IP に変わること" {
            $res = & $postRaw "/api/device/edit" @{ oldIp = "192.0.2.1"; newIp = "192.0.2.2"; name = "SW"; group = ""; enabled = $true; image = "router" }
            $res.code | Should Be 200
            (& $getHub $hubA).connectedTo | Should Be '192.0.2.2'
            @(& $savedHubs | Where-Object { $_.id -eq $hubA })[0].connectedTo | Should Be '192.0.2.2'
        }

        It "機器一覧の取り込み (CSV など) では、ハブは消えないこと" {
            $before = @((& $getAll).hubs).Count
            $res = & $postRaw "/api/devices/import" @(
                @{ ip = "192.0.2.2"; name = "SW"; image = "router" },
                @{ ip = "192.0.2.11"; name = "CamA"; connectedTo = $hubA },
                @{ ip = "192.0.2.12"; name = "CamB"; connectedTo = $hubA },
                @{ ip = "192.0.2.20"; name = "Other" })
            $res.code | Should Be 200
            @((& $getAll).hubs).Count | Should Be $before
            (& $getDevice "192.0.2.11").connectedTo | Should Be $hubA
        }

        It "機器を消すと、その機器を親にしていたハブから親が外れること" {
            $res = & $postRaw "/api/devices/delete" @{ ip = "192.0.2.2" }
            $res.code | Should Be 200
            (& $getHub $hubA).connectedTo | Should Be ''
            @(& $savedHubs | Where-Object { $_.id -eq $hubA })[0].connectedTo | Should Be ''
        }

        It "ハブを消すと、そのハブを親にしていた機器とハブから親が外れ、devices.json と config.json にも残らないこと" {
            $res = & $postRaw "/api/hub/delete" @{ id = $hubA }
            $res.code | Should Be 200
            $null -eq (& $getHub $hubA) | Should Be $true
            (& $getDevice "192.0.2.11").connectedTo | Should Be ''
            (& $getDevice "192.0.2.12").connectedTo | Should Be ''
            (& $getHub $script:hubBId).connectedTo | Should Be ''
            [System.IO.File]::ReadAllText($devicesPath, [System.Text.Encoding]::UTF8) | Should Not Match $hubA
            @(& $savedHubs | Where-Object { $_.id -eq $hubA }).Count | Should Be 0
            (& $postRaw "/api/hub/delete" @{ id = $hubA }).code | Should Be 404
        }

        It "バックアップからの復元で、ハブの項目が無い古いバックアップなら今のハブを残し、項目があれば入れ替えること" {
            $old = & $postRaw "/api/config/import" @{ systemConfig = @{ soundEnabled = $false } }
            $old.code | Should Be 200
            @((& $getAll).hubs | ForEach-Object { $_.id }) -join ',' | Should Be $script:hubBId

            $new = & $postRaw "/api/config/import" @{ systemConfig = @{ hubs = @(@{ id = $hubC; name = "Restored"; kind = "switch"; group = ""; connectedTo = "192.0.2.20" }) } }
            $new.code | Should Be 200
            @((& $getAll).hubs | ForEach-Object { $_.id }) -join ',' | Should Be $hubC
            @(& $savedHubs | ForEach-Object { $_.id }) -join ',' | Should Be $hubC
        }

        It "ハブの保存に失敗した記録が debug.log に無いこと" {
            $debugLog = Join-Path $copySystem "debug.log"
            $logText = if (Test-Path -LiteralPath $debugLog) { [System.IO.File]::ReadAllText($debugLog) } else { "" }
            $logText | Should Not Match 'Failed to save hubs'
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
