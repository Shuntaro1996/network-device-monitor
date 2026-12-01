# ==============================================================================
# AlertDelivery.Tests.ps1 - 通知を届くまで送り直す処理のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 前半は、判定と待ち行列の関数を、サーバーを動かさずに確かめます (時刻は引数で渡すので、待ち時間はありません)。
# 後半は、サーバーを実際に動かして、次の場合に通知が届くことを確かめます。どれも、以前は届かなかった場合です。
#   - 起動したときに、すでに止まっていた機器
#   - 通知の送り先が、一時的に不通だったとき
#   - サーバーが落ちて再起動する間に止まった機器 (通知済みの機器は、もう一度通知しない)
#
# 【変更するときの注意】
# - 通信の相手は、すべてこの PC 自身 (127.0.0.x) です。192.0.2.x は応答しないことが決まっているテスト用のアドレスです。
# - 後半は 3 分ほどかかります。起動直後の待ち時間 (Get-StartupGraceSeconds) を待つためです。
# - 機器の停止と復旧は、TCP の待ち受け (127.0.0.3) を閉じたり開いたりして作ります。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $systemDir "modules\monitoring\AlertDelivery.psm1") -Force -DisableNameChecking
$authHeaders = @{ "X-NDM-Auth" = (Get-AppAuthToken) }

# 監視の共有データの、テスト用の小さな見本
function New-TestShared {
    param([bool]$Webhook = $true, [bool]$Email = $false)
    return [hashtable]::Synchronized(@{
            WebhookEnabled = $Webhook; WebhookUrl = "http://127.0.0.1:1/hook"
            EmailEnabled   = $Email; SmtpHost = "127.0.0.1"; SmtpTo = "a@example.test"
            AlertDelivery  = New-AlertDeliveryState
            Devices        = @("192.0.2.1", "192.0.2.2")
            DeviceName     = @{ "192.0.2.1" = "機器1"; "192.0.2.2" = "機器2" }
            Stats          = @{ "192.0.2.1" = @{ PreviousStatus = "Initial"; OfflineNotified = $false }; "192.0.2.2" = @{ PreviousStatus = "Initial"; OfflineNotified = $false } }
        })
}
function Add-TestAlert {
    param($Shared, [string]$Name, [string]$Type = "offline")
    return (Add-AlertNotification -Shared $Shared -DeviceName $Name -Ip "192.0.2.1" -EventType $Type -Details "d" -Subject "s" -Body "b")
}

Describe "Get-OfflineAlertAction (通知するかどうかの判断)" {
    It "監視中に止まった機器は、起動直後でもすぐに通知すること" {
        Get-OfflineAlertAction -PreviousStatus "Success" | Should Be "send"
        Get-OfflineAlertAction -PreviousStatus "Success" -InGrace $true | Should Be "send"
    }

    It "監視を始めた時点で止まっていた機器は、起動直後は待ち、そのあと通知すること" {
        Get-OfflineAlertAction -PreviousStatus "Initial" -InGrace $true | Should Be "hold"
        Get-OfflineAlertAction -PreviousStatus "Failed" -Pending $true -InitialDown $true -InGrace $true | Should Be "hold"
        Get-OfflineAlertAction -PreviousStatus "Failed" -Pending $true -InitialDown $true | Should Be "sendInitial"
        # 監視の途中で追加・再開した機器は、待ち時間が無いのですぐに通知する
        Get-OfflineAlertAction -PreviousStatus "Initial" | Should Be "sendInitial"
        Get-OfflineAlertAction -PreviousStatus "" | Should Be "sendInitial"
    }

    It "親の機器の障害で抑止している間は保留し、抑止が終わっても止まったままなら通知すること" {
        Get-OfflineAlertAction -PreviousStatus "Success" -IsSuppressed $true | Should Be "hold"
        Get-OfflineAlertAction -PreviousStatus "Failed" -Pending $true -IsSuppressed $true | Should Be "hold"
        Get-OfflineAlertAction -PreviousStatus "Failed" -Pending $true | Should Be "send"
        Get-OfflineAlertAction -PreviousStatus "Initial" -IsSuppressed $true | Should Be "hold"
        Get-OfflineAlertAction -PreviousStatus "Failed" -Pending $true -InitialDown $true -IsSuppressed $true | Should Be "hold"
    }

    It "通知済みの機器は、止まっている間に通知をくり返さないこと" {
        Get-OfflineAlertAction -PreviousStatus "Failed" | Should Be "none"
        Get-OfflineAlertAction -PreviousStatus "Failed" -InGrace $true | Should Be "none"
    }
}

Describe "New-StartupOfflineNotice (起動時に止まっていた機器の通知の文)" {
    It "1 台のときは、その機器の通知になること" {
        $n = New-StartupOfflineNotice -Devices @(@{ Ip = "192.0.2.1"; Name = "SW" })
        $n.deviceName | Should Be "SW"
        $n.ip | Should Be "192.0.2.1"
        $n.details | Should Match "監視を始めた時点"
    }

    It "複数のときは 1 通にまとめ、機器の名前を並べること" {
        $n = New-StartupOfflineNotice -Devices @(@{ Ip = "192.0.2.1"; Name = "SW" }, @{ Ip = "192.0.2.2"; Name = "192.0.2.2" })
        $n.deviceName | Should Be "2 台の機器"
        $n.details | Should Match "SW \(192\.0\.2\.1\)、192\.0\.2\.2"
        $n.body | Should Match "SW"
    }

    It "台数が多いときは、30 台まで書いて残りは台数にすること" {
        $n = New-StartupOfflineNotice -Devices @(1..45 | ForEach-Object { @{ Ip = "192.0.2.$_"; Name = "機器$_" } })
        $n.deviceName | Should Be "45 台の機器"
        $n.details | Should Match "機器30 "
        $n.details | Should Not Match "機器31 "
        $n.details | Should Match "ほか 15 台"
    }
}

Describe "通知の待ち行列" {
    It "設定で使う送り先の分だけ待ち行列に入れ、どちらも使わないなら入れないこと" {
        $both = New-TestShared -Webhook $true -Email $true
        Add-TestAlert $both "A" | Should Be 2
        (@($both.AlertDelivery.Queue.ToArray() | ForEach-Object { $_.channel }) -join ',') | Should Be 'webhook,email'
        $none = New-TestShared -Webhook $false -Email $false
        Add-TestAlert $none "A" | Should Be 0
        $none.AlertDelivery.Queue.Count | Should Be 0
        # オンでも、送り先が空なら入れない (送れない通知がたまり続けないように)
        $noUrl = New-TestShared; $noUrl.WebhookUrl = " "
        Add-TestAlert $noUrl "A" | Should Be 0
    }

    It "古いものから順に送り、送れたものは待ち行列から消えること" {
        $shared = New-TestShared
        "A", "B", "C" | ForEach-Object { $null = Add-TestAlert $shared $_ }
        $sent = New-Object System.Collections.ArrayList
        $logs = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) $null = $sent.Add($i.deviceName); @{ Ok = $true; StatusCode = 200; Error = "" } }
        ($sent -join ',') | Should Be 'A,B,C'
        $shared.AlertDelivery.Queue.Count | Should Be 0
        $logs.Count | Should Be 0
    }

    It "送れないときは待ち行列に残し、間隔を広げながら送り直し、順番を守ること" {
        $shared = New-TestShared
        $state = $shared.AlertDelivery
        $null = Add-TestAlert $shared "A" "offline"
        $null = Add-TestAlert $shared "A" "online"
        $t = [DateTime]::UtcNow
        $tries = New-Object System.Collections.ArrayList
        $fail = { param($i) $null = $tries.Add($i.eventType); @{ Ok = $false; StatusCode = 0; Error = "つながりません" } }
        $logs = Invoke-AlertDeliveryPass -Shared $shared -Send $fail -NowUtc $t
        # 先頭が送れなければ、次の「復旧」は送らない (復旧が障害より先に届かないように)
        ($tries -join ',') | Should Be 'offline'
        $state.Queue.Count | Should Be 2
        $logs.Count | Should Be 1
        $logs[0] | Should Match "つながりません"

        # 10 秒たつまでは送らず、たったら送る。失敗が続く間は、記録を増やさない
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send $fail -NowUtc $t.AddSeconds(9)
        $tries.Count | Should Be 1
        $again = Invoke-AlertDeliveryPass -Shared $shared -Send $fail -NowUtc $t.AddSeconds(10)
        $tries.Count | Should Be 2
        $again.Count | Should Be 0
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send $fail -NowUtc $t.AddSeconds(39)
        $tries.Count | Should Be 2
        (@(1, 2, 3, 4, 5, 6, 50) | ForEach-Object { Get-AlertRetryDelaySeconds $_ }) -join ',' | Should Be '10,30,60,120,300,300,300'

        # 送れるようになったら、たまっていたものを順に送り、記録に残す
        $sent = New-Object System.Collections.ArrayList
        $done = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) $null = $sent.Add($i.eventType); @{ Ok = $true; StatusCode = 200; Error = "" } } -NowUtc $t.AddSeconds(41)
        ($sent -join ',') | Should Be 'offline,online'
        $state.Queue.Count | Should Be 0
        $state.Channels.webhook.AttemptCount | Should Be 0
        $done[0] | Should Match "送れるようになりました"
    }

    It "送る処理が例外になっても、待ち行列に残って送り直せること" {
        $shared = New-TestShared
        $null = Add-TestAlert $shared "A"
        $logs = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) throw "壊れた応答" }
        $shared.AlertDelivery.Queue.Count | Should Be 1
        $logs[0] | Should Match "壊れた応答"
    }

    It "新しい通知が来たら、長い待ち時間を切り上げて送ってみること" {
        $shared = New-TestShared
        $null = Add-TestAlert $shared "A"
        $t = [DateTime]::UtcNow.AddSeconds(-60)
        foreach ($n in 1..5) { $null = Invoke-AlertDeliveryPass -Shared $shared -Send { @{ Ok = $false; StatusCode = 0; Error = "x" } } -NowUtc $t -Force }
        ($shared.AlertDelivery.Channels.webhook.NextTryUtc -gt [DateTime]::UtcNow.AddSeconds(200)) | Should Be $true
        $null = Add-TestAlert $shared "B"
        $sent = New-Object System.Collections.ArrayList
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) $null = $sent.Add($i.deviceName); @{ Ok = $true; StatusCode = 200; Error = "" } }
        ($sent -join ',') | Should Be 'A,B'
    }

    It "片方の送り先が不通でも、もう片方は送れること" {
        $shared = New-TestShared -Webhook $true -Email $true
        $null = Add-TestAlert $shared "A"
        $sent = New-Object System.Collections.ArrayList
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) if ($i.channel -eq 'email') { $null = $sent.Add($i.deviceName); @{ Ok = $true } } else { @{ Ok = $false; StatusCode = 0; Error = "x" } } }
        ($sent -join ',') | Should Be 'A'
        (@($shared.AlertDelivery.Queue.ToArray() | ForEach-Object { $_.channel }) -join ',') | Should Be 'webhook'
    }

    It "送り先が内容を受け取れないと答えたものは 3 回であきらめて次へ進み、設定の誤り (404 など) はあきらめないこと" {
        $shared = New-TestShared
        "BAD", "GOOD" | ForEach-Object { $null = Add-TestAlert $shared $_ }
        $sent = New-Object System.Collections.ArrayList
        $send = { param($i) if ($i.deviceName -eq 'BAD') { @{ Ok = $false; StatusCode = 400; Error = "Bad Request" } } else { $null = $sent.Add($i.deviceName); @{ Ok = $true } } }
        foreach ($n in 1..2) { $null = Invoke-AlertDeliveryPass -Shared $shared -Send $send -Force }
        $sent.Count | Should Be 0
        $logs = Invoke-AlertDeliveryPass -Shared $shared -Send $send -Force
        ($sent -join ',') | Should Be 'GOOD'
        $shared.AlertDelivery.DroppedCount | Should Be 1
        (($logs -join "`n") -match "あきらめました") | Should Be $true

        $notFound = New-TestShared
        $null = Add-TestAlert $notFound "A"
        foreach ($n in 1..10) { $null = Invoke-AlertDeliveryPass -Shared $notFound -Send { @{ Ok = $false; StatusCode = 404; Error = "Not Found" } } -Force }
        $notFound.AlertDelivery.Queue.Count | Should Be 1
        $notFound.AlertDelivery.DroppedCount | Should Be 0
    }

    It "24 時間より古い通知は送らずに捨て、新しいものは送ること" {
        $shared = New-TestShared
        $null = Add-TestAlert $shared "OLD"
        $shared.AlertDelivery.Queue[0].createdUtc = [DateTime]::UtcNow.AddHours(-25)
        $null = Add-TestAlert $shared "NEW"
        $sent = New-Object System.Collections.ArrayList
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) $null = $sent.Add($i.deviceName); @{ Ok = $true } }
        ($sent -join ',') | Should Be 'NEW'
        $shared.AlertDelivery.DroppedCount | Should Be 1
    }

    It "たまりすぎたら古いものから捨て、上限 (500 件) を超えないこと" {
        $shared = New-TestShared
        foreach ($n in 1..520) { $null = Add-TestAlert $shared "N$n" }
        $shared.AlertDelivery.Queue.Count | Should Be 500
        $shared.AlertDelivery.Queue[0].deviceName | Should Be 'N21'
        $shared.AlertDelivery.DroppedCount | Should Be 20
    }

    It "設定で通知をオフにしたら、たまっていた通知を片付けること" {
        $shared = New-TestShared
        $null = Add-TestAlert $shared "A"
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send { @{ Ok = $false; StatusCode = 0; Error = "x" } }
        (Get-AlertDeliveryIssues -State $shared.AlertDelivery).Count | Should Be 1
        $shared.WebhookEnabled = $false
        $called = New-Object System.Collections.ArrayList
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send { $null = $called.Add(1); @{ Ok = $true } }
        $shared.AlertDelivery.Queue.Count | Should Be 0
        $called.Count | Should Be 0
        (Get-AlertDeliveryIssues -State $shared.AlertDelivery).Count | Should Be 0
    }

    It "遅れて送るときだけ、遅れたことを文に足すこと" {
        $t = [DateTime]::UtcNow
        Get-AlertTextWithDelay -Text "x" -CreatedUtc $t -NowUtc $t.AddSeconds(59) | Should Be "x"
        Get-AlertTextWithDelay -Text "x" -CreatedUtc $t -NowUtc $t.AddSeconds(60) | Should Match "遅れて届けています"
    }
}

Describe "Get-AlertDeliveryIssues (画面に出す知らせ)" {
    It "送れている間と、まだ送っていない間は、知らせを出さないこと" {
        $shared = New-TestShared
        (Get-AlertDeliveryIssues -State $shared.AlertDelivery).Count | Should Be 0
        $null = Add-TestAlert $shared "A"
        (Get-AlertDeliveryIssues -State $shared.AlertDelivery).Count | Should Be 0
    }

    It "送れないときは、件数と理由を知らせ、外部への通知の対象にはしないこと" {
        $shared = New-TestShared -Webhook $true -Email $true
        $null = Add-TestAlert $shared "A"
        $null = Add-TestAlert $shared "B"
        $null = Invoke-AlertDeliveryPass -Shared $shared -Send { param($i) if ($i.channel -eq 'webhook') { @{ Ok = $false; StatusCode = 0; Error = "名前を解決できません" } } else { @{ Ok = $true } } }
        $issues = Get-AlertDeliveryIssues -State $shared.AlertDelivery
        $issues.Count | Should Be 1
        $issues[0].kind | Should Be "alert-undelivered"
        $issues[0].severity | Should Be "critical"
        $issues[0].notify | Should Be $false
        $issues[0].message | Should Match "Webhook 2 件"
        $issues[0].message | Should Match "名前を解決できません"
        $issues[0].message | Should Not Match "メール"
        # 送り先の URL は、画面の知らせに出さない
        $issues[0].message | Should Not Match "127\.0\.0\.1"
    }

    It "あきらめた通知があれば、件数を知らせること" {
        $shared = New-TestShared
        $shared.AlertDelivery.DroppedCount = 3
        $shared.AlertDelivery.LastDropText = "理由"
        $issues = Get-AlertDeliveryIssues -State $shared.AlertDelivery
        $issues[0].kind | Should Be "alert-dropped"
        $issues[0].message | Should Match "3 件"
    }
}

Describe "通知の状態の保存と引き継ぎ" {
    $stateDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_AlertState_$([Guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $stateDir
    $statePath = Get-AlertStatePath -ReportsDirectory $stateDir
    try {
        It "通知済みの機器と未送信の通知を残して、読み戻せること (2 回目以降の書き込みも)" {
            $shared = New-TestShared
            $shared.Stats["192.0.2.1"].OfflineNotified = $true
            $null = Add-TestAlert $shared "機器1"
            # 2 回目はすでにあるファイルの置き換えになる (以前の書き方では、ここで必ず失敗していた)
            Save-AlertState -Path $statePath -Json '{}'
            Save-AlertState -Path $statePath -Json (ConvertTo-AlertStateJson -Shared $shared)
            $saved = Read-AlertState -Path $statePath
            @($saved.Offline).Count | Should Be 1
            $saved.Offline[0].Ip | Should Be "192.0.2.1"
            @($saved.Queue).Count | Should Be 1
            $saved.Queue[0].deviceName | Should Be "機器1"
            $saved.Queue[0].occurredAt | Should Be $shared.AlertDelivery.Queue[0].occurredAt
            ([math]::Abs(($saved.Queue[0].createdUtc - [DateTime]::UtcNow).TotalSeconds) -lt 30) | Should Be $true
            (Test-Path -LiteralPath "$statePath.tmp") | Should Be $false
        }

        It "送り先の URL やメールの設定を、ファイルに残さないこと" {
            $text = [System.IO.File]::ReadAllText($statePath)
            $text | Should Not Match "http"
            $text | Should Not Match "example\.test"
        }

        It "引き継いだ機器は、もう一度通知せず、復旧したら通知できる状態になること" {
            $next = New-TestShared
            $result = Restore-AlertState -Shared $next -Saved (Read-AlertState -Path $statePath)
            $result.Devices | Should Be 1
            $result.Queue | Should Be 1
            $next.Stats["192.0.2.1"].OfflineNotified | Should Be $true
            Get-OfflineAlertAction -PreviousStatus $next.Stats["192.0.2.1"].PreviousStatus | Should Be "none"
            # 通知していない機器は、起動時に止まっていれば通知の対象のまま
            Get-OfflineAlertAction -PreviousStatus $next.Stats["192.0.2.2"].PreviousStatus | Should Be "sendInitial"
            # 引き継いだ通知も、そのまま送れること
            $sent = New-Object System.Collections.ArrayList
            $null = Invoke-AlertDeliveryPass -Shared $next -Send { param($i) $null = $sent.Add($i.deviceName); @{ Ok = $true } }
            ($sent -join ',') | Should Be '機器1'
        }

        It "IP を別の機器に付け替えていたら、通知済みとして引き継がないこと" {
            $renamed = New-TestShared
            $renamed.DeviceName["192.0.2.1"] = "別の機器"
            (Restore-AlertState -Shared $renamed -Saved (Read-AlertState -Path $statePath)).Devices | Should Be 0
            $renamed.Stats["192.0.2.1"].OfflineNotified | Should Be $false
        }

        It "古い状態 (10 分より前) と、未来の時刻の状態は使わないこと" {
            @((Read-AlertState -Path $statePath -NowUtc ([DateTime]::UtcNow.AddMinutes(9))).Offline).Count | Should Be 1
            @((Read-AlertState -Path $statePath -NowUtc ([DateTime]::UtcNow.AddMinutes(11))).Offline).Count | Should Be 0
            @((Read-AlertState -Path $statePath -NowUtc ([DateTime]::UtcNow.AddMinutes(-5))).Offline).Count | Should Be 0
        }

        It "ファイルが無い・壊れている・形が違うときも、例外にせず空を返すこと" {
            foreach ($text in "", "{", "[]", "null", '{"version":2,"savedUtc":"20261130000000"}', '{"version":1}', '{"version":1,"savedUtc":"x","offline":5}') {
                [System.IO.File]::WriteAllText($statePath, $text)
                $saved = Read-AlertState -Path $statePath
                @($saved.Offline).Count | Should Be 0
                @($saved.Queue).Count | Should Be 0
            }
            @((Read-AlertState -Path (Join-Path $stateDir "none.json")).Offline).Count | Should Be 0
        }
    }
    finally { Remove-Item -LiteralPath $stateDir -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe "通知の通しテスト (実際のサーバー)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_AlertE2E_$([Guid]::NewGuid().ToString('N'))"
    $copySystem = Join-Path $workDir "system"
    $received = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
    # テストの間で使い回すもの。変数の見える範囲 (It の中と外) に左右されないよう、1 つの入れ物に入れる
    $ctx = @{ Hook = $null; Tcp = $null; Server = $null; Helpers = (New-Object System.Collections.ArrayList) }

    $freePort = { $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0); $l.Start(); $p = $l.LocalEndpoint.Port; $l.Stop(); $p }
    $port = & $freePort
    $hookPort = & $freePort
    $tcpPort = & $freePort
    $baseUrl = "http://localhost:$port"

    # 通知を受け取る模擬の送り先。受け取った内容を $received にためる
    $startHook = {
        $l = New-Object System.Net.HttpListener
        $l.Prefixes.Add("http://127.0.0.1:$hookPort/")
        $l.Start()
        $ctx.Hook = $l
        $ps = [PowerShell]::Create()
        $null = $ps.AddScript({
                param($l, $received)
                while ($l.IsListening) {
                    try {
                        $c = $l.GetContext()
                        $reader = New-Object System.IO.StreamReader($c.Request.InputStream, [System.Text.Encoding]::UTF8)
                        $null = $received.Add(($reader.ReadToEnd() | ConvertFrom-Json))
                        $c.Response.StatusCode = 200
                        $c.Response.Close()
                    }
                    catch { break }
                }
            }).AddArgument($l).AddArgument($received)
        $null = $ps.BeginInvoke()
        $null = $ctx.Helpers.Add($ps)
    }
    $stopHook = { if ($ctx.Hook) { $ctx.Hook.Stop(); $ctx.Hook.Close(); $ctx.Hook = $null } }
    # 監視される機器の代わりの、TCP の待ち受け。受けた接続をすぐ閉じ続ける (閉じないと待ち行列があふれて、応答しなくなるため)
    $startTcp = {
        $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Parse("127.0.0.3"), $tcpPort)
        $l.Start(200)
        $ctx.Tcp = $l
        $ps = [PowerShell]::Create()
        $null = $ps.AddScript({ param($l) while ($true) { try { $l.AcceptTcpClient().Close() } catch { break } } }).AddArgument($l)
        $null = $ps.BeginInvoke()
        $null = $ctx.Helpers.Add($ps)
    }
    $stopTcp = { if ($ctx.Tcp) { $ctx.Tcp.Stop(); $ctx.Tcp = $null } }
    $startServer = {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        # サーバーを動かす PowerShell。環境変数 NDM_TEST_SERVER_SHELL があればそれ (Run-Tests.ps1 -ServerShell pwsh で 7)、無ければ 5.1
        $psi.FileName = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
        $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $copySystem 'Server.ps1')`" -Port $port"
        $psi.WorkingDirectory = $copySystem
        # UseShellExecute を true にするのは、テストが開いた待ち受け (TCP) を、サーバーのプロセスに受け継がせないため。
        # false だと、PowerShell 5.1 ではサーバーが待ち受けを持ち続け、テストで閉じても機器が止まったことにならない
        $psi.UseShellExecute = $true
        $psi.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
        $ctx.Server = [System.Diagnostics.Process]::Start($psi)
        for ($i = 0; $i -lt 60; $i++) {
            try { if ((Invoke-RestMethod -Uri "$baseUrl/api/health" -TimeoutSec 2).status -eq "ok") { return $true } } catch {}
            Start-Sleep -Seconds 1
        }
        return $false
    }
    $waitUntil = {
        param([scriptblock]$condition, [int]$seconds)
        $deadline = [DateTime]::Now.AddSeconds($seconds)
        while ([DateTime]::Now -lt $deadline) {
            if (& $condition) { return $true }
            Start-Sleep -Milliseconds 500
        }
        return $false
    }
    $getStatus = { Invoke-RestMethod -Uri "$baseUrl/api/status" -Headers $authHeaders -TimeoutSec 5 }
    $isFailed = { param($ip) try { (& $getStatus).$ip.status -eq "Failed" } catch { $false } }
    # 状態のファイルに、その機器が「通知済み」と残っているか ($expected どおりか)。未送信の通知が残っている間は、まだとみなす
    # (送った記録がファイルに移る前にサーバーを落とすと、同じ通知がもう一度送られるため)
    $isSavedAsNotified = {
        param($name, $expected)
        try {
            $saved = [System.IO.File]::ReadAllText($statePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            return ((@($saved.queue | Where-Object { $null -ne $_ }).Count -eq 0) -and ((@($saved.offline | Where-Object { $_.name -eq $name }).Count -eq 1) -eq $expected))
        }
        catch { return $false }
    }
    $count = { param($type, $name) @($received.ToArray() | Where-Object { $_.eventType -eq $type -and $_.deviceName -eq $name }).Count }

    try {
        $null = & robocopy $systemDir $copySystem /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 /XF devices.json config.json debug.log debug_1.log .bom_cache /XD backups tests iperf3.18_64
        if ($LASTEXITCODE -ge 8) { throw "Failed to copy the system folder (robocopy exit code $LASTEXITCODE)." }
        $noBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "devices.json"), "[{`"ip`":`"192.0.2.50`",`"name`":`"DOWN1`",`"group`":`"T`"},{`"ip`":`"192.0.2.51`",`"name`":`"DOWN2`",`"group`":`"T`"},{`"ip`":`"127.0.0.3`",`"name`":`"TOGGLE`",`"group`":`"T`",`"checkType`":`"tcp`",`"port`":$tcpPort}]", $noBom)
        [System.IO.File]::WriteAllText((Join-Path $copySystem "config.json"), "{`"autoShutdownOnDisconnect`": false, `"pollInterval`": 1000, `"webhookEnabled`": true, `"webhookUrl`": `"http://127.0.0.1:$hookPort/hook`"}", $noBom)
        $statePath = Join-Path $workDir "Reports\_alert_state.json"
        & $startHook
        & $startTcp

        It "起動時に止まっていた機器を、待ち時間のあとに 1 通にまとめて通知すること" {
            (& $startServer) | Should Be $true
            Start-Sleep -Seconds 12
            # 起動直後の待ち時間の中では、まだ通知しない
            $received.Count | Should Be 0
            (& $waitUntil { (& $count "offline" "2 台の機器") -ge 1 } 60) | Should Be $true
            $notice = @($received.ToArray() | Where-Object { $_.deviceName -eq "2 台の機器" })[0]
            $notice.details | Should Match "DOWN1"
            $notice.details | Should Match "DOWN2"
            $received.Count | Should Be 1
        }

        It "監視中の停止と復旧を、これまでどおり通知すること" {
            & $stopTcp
            (& $waitUntil { (& $count "offline" "TOGGLE") -eq 1 } 30) | Should Be $true
            & $startTcp
            (& $waitUntil { (& $count "online" "TOGGLE") -eq 1 } 30) | Should Be $true
        }

        It "送り先が不通の間は画面に知らせ、つながったら、起きた時刻のまま届けること" {
            & $stopHook
            $received.Clear()
            & $stopTcp
            (& $waitUntil { & $isFailed "127.0.0.3" } 30) | Should Be $true
            $stoppedAt = [DateTime]::Now
            (& $waitUntil { @((& $getStatus)._recording | Where-Object { $_.kind -eq "alert-undelivered" }).Count -eq 1 } 30) | Should Be $true
            $issue = @((& $getStatus)._recording | Where-Object { $_.kind -eq "alert-undelivered" })[0]
            $issue.message | Should Match "Webhook 1 件"
            $issue.title | Should Be "障害の通知"
            Start-Sleep -Seconds 8
            & $startHook
            (& $waitUntil { (& $count "offline" "TOGGLE") -eq 1 } 75) | Should Be $true
            $late = @($received.ToArray() | Where-Object { $_.deviceName -eq "TOGGLE" })[0]
            # 時刻は、届いたときではなく、止まったとき
            ([math]::Abs(([datetime]$late.timestamp - $stoppedAt).TotalSeconds) -lt 8) | Should Be $true
            # 送れるようになったら、画面の知らせは消える
            (& $waitUntil { @((& $getStatus)._recording | Where-Object { $_.kind -eq "alert-undelivered" }).Count -eq 0 } 15) | Should Be $true
            $debugText = [System.IO.File]::ReadAllText((Join-Path $copySystem "debug.log"), [System.Text.Encoding]::UTF8)
            $debugText | Should Match "送れるまで送り直します"
            $debugText | Should Match "送れるようになりました"
            # 送り先の URL (合言葉が入ることがある) は、記録に残さない
            $debugText | Should Not Match "/hook"
        }

        It "落ちて再起動しても、通知済みの機器を 2 度通知せず、復旧は通知すること" {
            # 状態がファイルに残るのを待ってから、異常終了させる
            (& $waitUntil { & $isSavedAsNotified "TOGGLE" $true } 30) | Should Be $true
            $received.Clear()
            $ctx.Server.Kill()
            $null = $ctx.Server.WaitForExit(5000)
            (& $startServer) | Should Be $true
            Start-Sleep -Seconds ((Get-StartupGraceSeconds) + 12)
            $received.Count | Should Be 0
            & $startTcp
            (& $waitUntil { (& $count "online" "TOGGLE") -eq 1 } 30) | Should Be $true
            $received.Count | Should Be 1
        }

        It "サーバーが落ちている間に止まった機器を、再起動のあとに通知すること" {
            (& $waitUntil { & $isSavedAsNotified "TOGGLE" $false } 30) | Should Be $true
            $received.Clear()
            $ctx.Server.Kill()
            $null = $ctx.Server.WaitForExit(5000)
            & $stopTcp
            (& $startServer) | Should Be $true
            (& $waitUntil { (& $count "offline" "TOGGLE") -eq 1 } 75) | Should Be $true
            # 落ちる前に通知していた DOWN1 / DOWN2 は、もう一度通知しない
            $received.Count | Should Be 1
        }

        It "正しく終了したら、状態のファイルを残さないこと" {
            $null = Invoke-RestMethod -Uri "$baseUrl/api/shutdown" -Method Post -Headers $authHeaders -TimeoutSec 15
            $ctx.Server.WaitForExit(45000) | Should Be $true
            $ctx.Server.ExitCode | Should Be 0
            (Test-Path -LiteralPath $statePath) | Should Be $false
        }
    }
    finally {
        if ($ctx.Server -and -not $ctx.Server.HasExited) { try { $ctx.Server.Kill(); $null = $ctx.Server.WaitForExit(5000) } catch {} }
        try { & $stopTcp } catch {}
        try { & $stopHook } catch {}
        foreach ($ps in $ctx.Helpers) { try { $ps.Stop(); $ps.Dispose() } catch {} }
        # 別のフォルダを消さないよう、このテストが付けた名前のときだけ消す
        if ((Split-Path -Leaf $workDir).StartsWith("NDM_AlertE2E_") -and (Test-Path -LiteralPath $workDir)) {
            Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
