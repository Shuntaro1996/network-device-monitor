# ==============================================================================
# AlertDelivery.psm1 - 通知を、届くまで送り直すための待ち行列
# ==============================================================================
# 【初心者向けの簡単な解説】
# 障害の通知 (Webhook・メール) を、郵便局の窓口のように扱う部品です。
# 監視の処理は通知を「待ち行列」に入れるだけで、すぐ監視に戻ります。
# 送る係 (Server.ps1 の通知の送信スレッド) が 1 通ずつ送り、送れなければ時間をおいて送り直します。
#
# 【なぜ必要か】
# 以前は、障害のたびに 1 回だけ送って終わりでした。送り先が一時的に不通だと、その通知は二度と届かず、
# 送れなかったことも、どこにも残りませんでした。
# また、起動したときに止まっている機器は通知されず、サーバーが落ちている間に止まった機器も気づけませんでした。
#
# 【処理の流れ】
#   監視のスレッド → Get-OfflineAlertAction で通知するか決める → Add-AlertNotification で待ち行列へ
#   送信のスレッド → Invoke-AlertDeliveryPass で送る → 送れなければ時間をおいて送り直す
#   記録のスレッド → Save-AlertState で、通知済みの機器と未送信の通知をファイルへ残す
#   起動のとき     → Read-AlertState で読み、落ちる前の続きから始める
#
# 【変更するときの注意】
# - 送り先の URL やパスワードは、待ち行列にもファイルにも入れないでください (送るときに今の設定を読みます)。
#   こうしておくと、設定の誤りを直したときに、たまっていた通知もそのまま送れます。
# - 送り先が受け取ったのに応答だけが遅れた場合は、同じ通知が 2 通届くことがあります (届かないより良いため)。
# - テストは tests/AlertDelivery.Tests.ps1 です。
# ==============================================================================

# 待ち行列に入れておく上限。送り先が長く不通でもメモリが増え続けないようにする (超えたら古いものから捨て、画面に出す)
$script:MaxQueueItems = 500
# これより古い通知は送らずに捨てる。1 日前の障害を今さら知らせると、今の障害と取り違えるため
$script:MaxItemAgeHours = 24
# 送り直すまでの秒数。失敗が続くほど間をあける (6 回目からは最後の値)
$script:RetryDelays = @(10, 30, 60, 120, 300)
# 新しい通知が来たときに、待ち時間を切り上げて送ってみる間隔の下限 (秒)。送り先が不通のときに送りすぎないため
$script:MinRetryGapSec = 3
# 送り先が「その内容は受け取れない」と答えたときの状態コード。同じ内容を送り続けても届かないので、3 回であきらめて次へ進む。
# 401 / 403 / 404 は設定の誤りで、直せば届くので入れない
$script:RejectedStatusCodes = @(400, 413, 415, 422)
$script:MaxRejectedAttempts = 3
# 起動してからこの秒数は、起動時に止まっている機器の通知を待つ。
# PC の起動直後はネットワークがまだつながっておらず、全部の機器が止まって見えることがあるため
$script:StartupGraceSec = 30

function Get-StartupGraceSeconds {
    # 起動時の通知を待つ秒数を返す。値をここだけに書き、監視の処理とテストで同じ値を使うため
    return $script:StartupGraceSec
}

function Get-OfflineAlertAction {
    <#
    .SYNOPSIS
        障害と判定された機器を、今どう扱うかを決めます。
    .PARAMETER PreviousStatus
        これまでの状態。"Initial" (まだ一度も判定していない) / "Success" / "Failed"。
    .PARAMETER Pending
        通知を保留しているか (親の障害での抑止中や、起動直後の待ち時間中)。
    .PARAMETER InitialDown
        監視を始めた時点で止まっていた機器か。
    .PARAMETER InGrace
        起動直後の待ち時間の中か。
    .PARAMETER IsSuppressed
        親の機器の障害で、通知を抑止する機器か。
    .OUTPUTS
        "send" (通知する) / "sendInitial" (監視を始めた時点で止まっていたとして通知する) /
        "hold" (保留して、条件がそろったら通知する) / "none" (通知済みなので何もしない)
    .NOTES
        監視中に止まった機器 (Success → 障害) は、起動直後でも待たずに通知します。
    #>
    param(
        [string]$PreviousStatus,
        [bool]$Pending = $false,
        [bool]$InitialDown = $false,
        [bool]$InGrace = $false,
        [bool]$IsSuppressed = $false
    )
    $isFirstJudge = ($PreviousStatus -ne "Success" -and $PreviousStatus -ne "Failed")
    if ($PreviousStatus -eq "Success" -or ($Pending -and -not $InitialDown)) {
        if ($IsSuppressed) { return "hold" }
        return "send"
    }
    if ($isFirstJudge -or ($Pending -and $InitialDown)) {
        if ($IsSuppressed -or $InGrace) { return "hold" }
        return "sendInitial"
    }
    return "none"
}

function New-StartupOfflineNotice {
    <#
    .SYNOPSIS
        監視を始めた時点で止まっていた機器の、通知の文を作ります。
    .PARAMETER Devices
        止まっている機器の一覧。それぞれ Ip / Name。
    .OUTPUTS
        deviceName / ip / details / subject / body を持つハッシュテーブル。
    .NOTES
        複数の機器があるときは 1 通にまとめます。1 台ずつ送ると、起動のたびに台数分の通知が届き、
        送り先のサービスに「送りすぎ」として断られることもあるためです。
    #>
    param([object[]]$Devices)
    $list = @($Devices | Where-Object { $null -ne $_ })
    $text = { param($d) if ($d.Name -and $d.Name -ne $d.Ip) { "$($d.Name) ($($d.Ip))" } else { "$($d.Ip)" } }
    if ($list.Count -eq 1) {
        $name = if ($list[0].Name) { [string]$list[0].Name } else { [string]$list[0].Ip }
        return @{
            deviceName = $name
            ip         = [string]$list[0].Ip
            details    = "監視を始めた時点で、応答がありません。"
            subject    = "[障害検知] ネットワーク機器 $name ($($list[0].Ip)) は、監視を始めた時点で応答がありません"
            body       = "ネットワーク機器 $name ($($list[0].Ip)) は、監視を始めた時点で応答がありません。"
        }
    }
    $shown = @($list | Select-Object -First 30 | ForEach-Object { & $text $_ })
    $rest = if ($list.Count -gt $shown.Count) { " ほか $($list.Count - $shown.Count) 台" } else { "" }
    return @{
        deviceName = "$($list.Count) 台の機器"
        ip         = "複数"
        details    = "監視を始めた時点で、$($list.Count) 台の機器から応答がありません: $($shown -join '、')$rest"
        subject    = "[障害検知] 監視を始めた時点で、$($list.Count) 台のネットワーク機器から応答がありません"
        body       = "監視を始めた時点で、次の $($list.Count) 台のネットワーク機器から応答がありません。`n$($shown -join "`n")$(if ($rest) { "`n$($rest.Trim())" })"
    }
}

function New-AlertDeliveryState {
    <#
    .SYNOPSIS
        通知の送信の状態を入れる表を作ります ($syncHash.AlertDelivery に入れて、スレッドの間で共有します)。
    .NOTES
        Channels の AttemptCount は続けて失敗した回数、NextTryUtc は次に送ってよい時刻です。
        送り先ごと (Webhook・メール) に分けて持つので、片方が不通でも、もう片方は送れます。
    #>
    $newChannel = { [hashtable]::Synchronized(@{ AttemptCount = 0; NextTryUtc = [DateTime]::MinValue; LastTryUtc = [DateTime]::MinValue; FirstFailedAt = $null; LastError = "" }) }
    return [hashtable]::Synchronized(@{
            Queue        = [System.Collections.ArrayList]::Synchronized([System.Collections.ArrayList]::new())
            Channels     = @{ webhook = (& $newChannel); email = (& $newChannel) }
            DroppedCount = 0
            LastDropText = ""
            LastLoopUtc  = [DateTime]::UtcNow
        })
}

function Get-EnabledAlertChannels {
    # 今の設定で使う送り先 ("webhook" / "email") を返す。オフのものや、宛先の決まっていないものは含めない
    param([System.Collections.IDictionary]$Settings)
    if ($Settings.WebhookEnabled -and -not [string]::IsNullOrWhiteSpace([string]$Settings.WebhookUrl)) { "webhook" }
    if ($Settings.EmailEnabled -and $Settings.SmtpHost -and $Settings.SmtpTo) { "email" }
}

function Add-AlertNotification {
    <#
    .SYNOPSIS
        通知を待ち行列に入れます。送るのは別のスレッドなので、すぐに戻ります。
    .PARAMETER Shared
        監視の共有データ ($syncHash)。設定と、AlertDelivery (New-AlertDeliveryState の結果) を使います。
    .PARAMETER OccurredAt
        出来事の時刻。送るのが遅れても、起きた時刻がわかるように入れます。
    .OUTPUTS
        待ち行列に入れた数 (通知をどちらも使わない設定なら 0)。
    .NOTES
        新しい通知が来たら、送り直しの待ち時間を切り上げます。送り先が回復しているのに、
        前の失敗の待ち時間 (最大 5 分) が終わるまで新しい障害が届かないことを防ぐためです。
    #>
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Shared,
        [string]$DeviceName,
        [string]$Ip,
        [string]$EventType,
        [string]$Details = "",
        [string]$Severity = "CRITICAL",
        [string]$Subject = "",
        [string]$Body = "",
        [DateTime]$OccurredAt = (Get-Date)
    )
    $state = $Shared.AlertDelivery
    if ($null -eq $state) { return 0 }
    $added = 0
    foreach ($channel in @(Get-EnabledAlertChannels -Settings $Shared)) {
        $item = @{
            channel    = $channel
            deviceName = $DeviceName
            ip         = $Ip
            eventType  = $EventType
            details    = $Details
            severity   = $Severity
            subject    = $Subject
            body       = $Body
            occurredAt = $OccurredAt.ToString('yyyy-MM-dd HH:mm:ss')
            createdUtc = [DateTime]::UtcNow
            attempts   = 0
        }
        [System.Threading.Monitor]::Enter($state.Queue.SyncRoot)
        try {
            $null = $state.Queue.Add($item)
            while ($state.Queue.Count -gt $script:MaxQueueItems) {
                $state.Queue.RemoveAt(0)
                $state.DroppedCount = [int]$state.DroppedCount + 1
                $state.LastDropText = "たまった通知が上限（$($script:MaxQueueItems) 件）を超えました"
            }
            $channelState = $state.Channels[$channel]
            $earliest = $channelState.LastTryUtc.AddSeconds($script:MinRetryGapSec)
            if ($channelState.NextTryUtc -gt $earliest) { $channelState.NextTryUtc = $earliest }
        }
        finally { [System.Threading.Monitor]::Exit($state.Queue.SyncRoot) }
        $added++
    }
    return $added
}

function Get-AlertRetryDelaySeconds {
    # 続けて失敗した回数から、次に送り直すまでの秒数を返す (10 秒 → 30 秒 → 1 分 → 2 分 → 5 分)
    param([int]$AttemptCount)
    if ($AttemptCount -lt 1) { return 0 }
    return $script:RetryDelays[[math]::Min($AttemptCount, $script:RetryDelays.Count) - 1]
}

function Get-AlertTextWithDelay {
    # 遅れて送るときに、文の最後へ「遅れて届けている」ことを足す。今起きた障害と取り違えないようにするため
    param([string]$Text, [DateTime]$CreatedUtc, [DateTime]$NowUtc)
    if (($NowUtc - $CreatedUtc).TotalSeconds -lt 60) { return $Text }
    return "$Text（通知を送れなかったため、遅れて届けています）"
}

function Remove-AlertItem {
    # 待ち行列から 1 件取り除く。ほかのスレッドが足している間でも、必ずその 1 件だけを取り除く
    param($State, $Item)
    [System.Threading.Monitor]::Enter($State.Queue.SyncRoot)
    try { $State.Queue.Remove($Item) }
    finally { [System.Threading.Monitor]::Exit($State.Queue.SyncRoot) }
}

function Invoke-AlertDeliveryPass {
    <#
    .SYNOPSIS
        待ち行列の通知を、送れるところまで送ります。送信のスレッドがくり返し呼びます。
    .PARAMETER Shared
        監視の共有データ ($syncHash)。
    .PARAMETER Send
        1 通を送る処理。通知 (ハッシュテーブル) を受け取り、@{ Ok; StatusCode; Error } を返すもの。
        テストで本物の送り先を使わないよう、外から渡します。
    .PARAMETER NowUtc
        今の時刻。テストで時刻を指定するための引数です。
    .PARAMETER Force
        送り直しの待ち時間を無視して送ります (終了するときに、残りを送ってみるため)。
    .OUTPUTS
        debug.log に書く文の一覧 (なければ空)。同じ失敗が続く間は、最初の 1 回だけ書きます。
    .NOTES
        送り先ごとに、古いものから順に送ります。先頭が送れなければ、その送り先はそこで止めて次の機会を待ちます
        (順番を入れ替えると、「復旧」が「障害」より先に届くことがあるため)。
    #>
    param(
        [Parameter(Mandatory = $true)][System.Collections.IDictionary]$Shared,
        [Parameter(Mandatory = $true)][scriptblock]$Send,
        [DateTime]$NowUtc = [DateTime]::UtcNow,
        [switch]$Force
    )
    $state = $Shared.AlertDelivery
    $logs = [System.Collections.Generic.List[string]]::new()
    $enabled = @(Get-EnabledAlertChannels -Settings $Shared)
    foreach ($channel in @("webhook", "email")) {
        $label = if ($channel -eq "webhook") { "Webhook" } else { "メール" }
        $channelState = $state.Channels[$channel]
        # 設定でオフにした送り先の通知は、あとでオンにしたときに古い通知がまとめて届かないよう、片付ける
        if ($enabled -notcontains $channel) {
            foreach ($item in @($state.Queue.ToArray() | Where-Object { $_.channel -eq $channel })) { Remove-AlertItem $state $item }
            $channelState.AttemptCount = 0
            $channelState.FirstFailedAt = $null
            $channelState.LastError = ""
            continue
        }
        for ($sent = 0; $sent -lt 20; $sent++) {
            $item = $state.Queue.ToArray() | Where-Object { $_.channel -eq $channel } | Select-Object -First 1
            if ($null -eq $item) { break }
            if (($NowUtc - $item.createdUtc).TotalHours -ge $script:MaxItemAgeHours) {
                Remove-AlertItem $state $item
                $state.DroppedCount = [int]$state.DroppedCount + 1
                $state.LastDropText = "$($script:MaxItemAgeHours) 時間たっても送れませんでした"
                $logs.Add("$label の通知をあきらめました ($($script:MaxItemAgeHours) 時間送れず): $($item.eventType) $($item.deviceName) $($item.occurredAt)")
                continue
            }
            if (-not $Force -and $NowUtc -lt $channelState.NextTryUtc) { break }

            $channelState.LastTryUtc = $NowUtc
            $item.attempts = [int]$item.attempts + 1
            $result = $null
            try { $result = @(& $Send $item) | Select-Object -Last 1 } catch { $result = @{ Ok = $false; StatusCode = 0; Error = $_.Exception.Message } }
            if ($null -ne $result -and $result.Ok) {
                Remove-AlertItem $state $item
                if ($channelState.AttemptCount -gt 0) { $logs.Add("$label の通知を送れるようになりました ($($channelState.AttemptCount) 回失敗したあと)") }
                $channelState.AttemptCount = 0
                $channelState.NextTryUtc = $NowUtc
                $channelState.FirstFailedAt = $null
                $channelState.LastError = ""
                continue
            }

            $errorText = if ($null -ne $result -and $result.Error) { [string]$result.Error } else { "理由はわかりません" }
            $statusCode = if ($null -ne $result -and $result.StatusCode) { [int]$result.StatusCode } else { 0 }
            if ($channelState.AttemptCount -eq 0) {
                $channelState.FirstFailedAt = (Get-Date).ToString('HH:mm:ss')
                $logs.Add("$label の通知を送れませんでした (送れるまで送り直します): $errorText")
            }
            $channelState.AttemptCount = [int]$channelState.AttemptCount + 1
            $channelState.LastError = $errorText
            $channelState.NextTryUtc = $NowUtc.AddSeconds((Get-AlertRetryDelaySeconds $channelState.AttemptCount))
            if ($script:RejectedStatusCodes -contains $statusCode -and $item.attempts -ge $script:MaxRejectedAttempts) {
                Remove-AlertItem $state $item
                $state.DroppedCount = [int]$state.DroppedCount + 1
                $state.LastDropText = "送り先が内容を受け取れないと答えました（$statusCode）"
                $channelState.NextTryUtc = $NowUtc
                $logs.Add("$label の通知をあきらめました (送り先の応答 $statusCode): $($item.eventType) $($item.deviceName) $($item.occurredAt)")
                continue
            }
            break
        }
        # 待っている通知が無くなったら、失敗の記録も消す (あきらめて捨てたあとに、警告だけが残らないようにするため)
        if (@($state.Queue.ToArray() | Where-Object { $_.channel -eq $channel }).Count -eq 0) {
            $channelState.AttemptCount = 0
            $channelState.FirstFailedAt = $null
            $channelState.LastError = ""
        }
    }
    return , $logs.ToArray()
}

function Get-AlertDeliveryIssues {
    <#
    .SYNOPSIS
        通知を送れていないことを、画面に出す知らせにします (形は RecordingHealth.psm1 の Get-RecordingIssues と同じ)。
    .OUTPUTS
        知らせの一覧。kind / severity / title / message / notify。
        notify は常に false です (送れないことを同じ送り先へ通知しても届かないため、画面だけに出します)。
    #>
    param([Parameter(Mandatory = $true)]$State)
    $issues = [System.Collections.Generic.List[object]]::new(2)
    $queue = @($State.Queue.ToArray())
    $parts = @()
    $reasons = @()
    $since = $null
    foreach ($channel in @("webhook", "email")) {
        $channelState = $State.Channels[$channel]
        $waiting = @($queue | Where-Object { $_.channel -eq $channel }).Count
        if ($waiting -eq 0 -or [int]$channelState.AttemptCount -eq 0) { continue }
        $label = if ($channel -eq "webhook") { "Webhook" } else { "メール" }
        $parts += "$label $waiting 件"
        $reasons += "${label}: $($channelState.LastError)"
        if ($channelState.FirstFailedAt -and ($null -eq $since -or $channelState.FirstFailedAt -lt $since)) { $since = $channelState.FirstFailedAt }
    }
    if ($parts.Count -gt 0) {
        $issues.Add(@{
                kind     = "alert-undelivered"
                severity = "critical"
                title    = "障害の通知"
                message  = "障害の通知を送れていません（$($parts -join '・')。$since から）。送れるまで自動で送り直しますが、それまで外部には知らせが届きません。ネットワークと通知の設定を確認してください。理由 — $($reasons -join ' / ')"
                notify   = $false
            })
    }
    if ([int]$State.DroppedCount -gt 0) {
        $issues.Add(@{
                kind     = "alert-dropped"
                severity = "warning"
                title    = "障害の通知"
                message  = "送れずにあきらめた通知が $([int]$State.DroppedCount) 件あります（$($State.LastDropText)）。内容は system\debug.log を確認してください。"
                notify   = $false
            })
    }
    return , $issues.ToArray()
}

function Get-AlertStatePath {
    # 通知の状態を残すファイルの場所。Reports フォルダの直下に置く (保存日数での自動削除はフォルダだけが対象なので、消えない)
    param([Parameter(Mandatory = $true)][string]$ReportsDirectory)
    return (Join-Path $ReportsDirectory "_alert_state.json")
}

function ConvertTo-AlertStateJson {
    <#
    .SYNOPSIS
        通知済みの機器と、まだ送れていない通知を、ファイルに残す文字 (JSON) にします。
    .PARAMETER Shared
        監視の共有データ ($syncHash)。
    .OUTPUTS
        JSON の文字。送り先の URL やパスワードは含みません。
    .NOTES
        時刻は文字にして入れます。5.1 と 7 で、日時を JSON にしたときの形が違うためです。
    #>
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Shared, [DateTime]$NowUtc = [DateTime]::UtcNow)
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $offline = [System.Collections.Generic.List[object]]::new()
    foreach ($ip in @($Shared.Devices)) {
        $stats = $Shared.Stats[$ip]
        if ($null -ne $stats -and $stats.OfflineNotified) {
            $offline.Add(@{ ip = [string]$ip; name = [string]$Shared.DeviceName[$ip] })
        }
    }
    $queue = [System.Collections.Generic.List[object]]::new()
    foreach ($item in @($Shared.AlertDelivery.Queue.ToArray())) {
        $copy = @{}
        foreach ($key in @($item.Keys)) { $copy[$key] = $item[$key] }
        $copy.createdUtc = $item.createdUtc.ToString("yyyyMMddHHmmss", $inv)
        $queue.Add($copy)
    }
    return (ConvertTo-Json -Depth 4 -Compress -InputObject @{
            version  = 1
            savedUtc = $NowUtc.ToString("yyyyMMddHHmmss", $inv)
            offline  = $offline.ToArray()
            queue    = $queue.ToArray()
        })
}

function Save-AlertState {
    <#
    .SYNOPSIS
        ConvertTo-AlertStateJson の文字を、ファイルに残します。
    .NOTES
        書いている途中で PC が落ちても壊れたファイルが残らないよう、別の名前で書いてから置き換えます。
        ドライブが止まっていると待たされるので、監視や送信のスレッドからは呼ばないでください (記録のスレッドが呼びます)。
    #>
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Json)
    $tempPath = "$Path.tmp"
    [System.IO.File]::WriteAllText($tempPath, $Json, [System.Text.UTF8Encoding]::new($false))
    # 3 つ目 (控えの名前) は「なし」。$null と書くと PowerShell が空の文字に変えて渡し、必ず失敗するので、NullString を使う
    if ([System.IO.File]::Exists($Path)) { [System.IO.File]::Replace($tempPath, $Path, [NullString]::Value) }
    else { [System.IO.File]::Move($tempPath, $Path) }
}

function ConvertFrom-AlertStateTime {
    # ConvertTo-AlertStateJson が入れた時刻の文字を、日時 (UTC) に戻す。読めないときは $null
    param([string]$Text)
    $value = [DateTime]::MinValue
    $styles = [System.Globalization.DateTimeStyles]'AssumeUniversal, AdjustToUniversal'
    if (-not [DateTime]::TryParseExact($Text, "yyyyMMddHHmmss", [System.Globalization.CultureInfo]::InvariantCulture, $styles, [ref]$value)) { return $null }
    return $value
}

function Read-AlertState {
    <#
    .SYNOPSIS
        落ちる前に残した通知の状態を読みます。
    .PARAMETER MaxAgeSeconds
        これより古いファイルは使いません。標準は 10 分で、見張り (Watchdog) や PC の再起動が終わる長さです。
        古い状態を使うと、何日も前に通知した障害を「通知済み」とみなして、知らせなくなるためです。
    .OUTPUTS
        Offline (Ip / Name の一覧) と Queue (待ち行列に入れる形の一覧)。使えるファイルが無ければ、どちらも空。
    .NOTES
        ファイルが壊れていても起動を止めないよう、例外にはしません。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$MaxAgeSeconds = 600,
        [DateTime]$NowUtc = [DateTime]::UtcNow
    )
    $result = @{ Offline = @(); Queue = @() }
    try {
        if (-not [System.IO.File]::Exists($Path)) { return $result }
        $data = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -eq $data -or [string]$data.version -ne "1") { return $result }
        $savedUtc = ConvertFrom-AlertStateTime ([string]$data.savedUtc)
        # 未来の時刻のファイル (PC の時計を戻したときなど) も、どれだけ前のものかわからないので使わない
        if ($null -eq $savedUtc -or ($NowUtc - $savedUtc).TotalSeconds -gt $MaxAgeSeconds -or ($NowUtc - $savedUtc).TotalSeconds -lt -60) { return $result }
        $offline = foreach ($o in @($data.offline)) { if ($null -ne $o -and $o.ip) { @{ Ip = [string]$o.ip; Name = [string]$o.name } } }
        $queue = foreach ($q in @($data.queue)) {
            if ($null -eq $q -or @("webhook", "email") -notcontains [string]$q.channel) { continue }
            $createdUtc = ConvertFrom-AlertStateTime ([string]$q.createdUtc)
            if ($null -eq $createdUtc) { continue }
            @{
                channel    = [string]$q.channel
                deviceName = [string]$q.deviceName
                ip         = [string]$q.ip
                eventType  = [string]$q.eventType
                details    = [string]$q.details
                severity   = [string]$q.severity
                subject    = [string]$q.subject
                body       = [string]$q.body
                occurredAt = [string]$q.occurredAt
                createdUtc = $createdUtc
                attempts   = 0
            }
        }
        $result.Offline = @($offline)
        $result.Queue = @($queue | Select-Object -Last $script:MaxQueueItems)
        return $result
    }
    catch { return @{ Offline = @(); Queue = @() } }
}

function Restore-AlertState {
    <#
    .SYNOPSIS
        Read-AlertState で読んだ状態を、監視の共有データへ入れます。監視のスレッドを始める前に 1 回だけ呼びます。
    .OUTPUTS
        引き継いだ機器の数 (Devices) と、未送信の通知の数 (Queue)。
    .NOTES
        「通知済み」は、IP と機器の名前が同じで、監視中の機器にだけ引き継ぎます。
        IP を別の機器に付け替えていたときに、その機器の障害が通知されなくなるのを防ぐためです。
    #>
    param([Parameter(Mandatory = $true)][System.Collections.IDictionary]$Shared, [Parameter(Mandatory = $true)]$Saved)
    $deviceCount = 0
    foreach ($o in @($Saved.Offline)) {
        $stats = $Shared.Stats[$o.Ip]
        if ($null -eq $stats -or @($Shared.Devices) -notcontains $o.Ip -or [string]$Shared.DeviceName[$o.Ip] -cne $o.Name) { continue }
        $stats.PreviousStatus = "Failed"
        $stats.OfflineNotified = $true
        $deviceCount++
    }
    foreach ($item in @($Saved.Queue)) { $null = $Shared.AlertDelivery.Queue.Add($item) }
    return @{ Devices = $deviceCount; Queue = @($Saved.Queue).Count }
}

Export-ModuleMember -Function Get-StartupGraceSeconds, Get-OfflineAlertAction, New-StartupOfflineNotice, New-AlertDeliveryState, Get-EnabledAlertChannels, Add-AlertNotification, Get-AlertRetryDelaySeconds, Get-AlertTextWithDelay, Invoke-AlertDeliveryPass, Get-AlertDeliveryIssues, Get-AlertStatePath, ConvertTo-AlertStateJson, Save-AlertState, Read-AlertState, Restore-AlertState
