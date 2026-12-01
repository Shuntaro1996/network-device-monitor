# ==============================================================================
# AlertManager.psm1 - Webhook・メール通知・多段アラート管理モジュール
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器に障害が起きたときなどに、外部へ知らせる部品です。
# - Webhook: Slack / Teams / Discord などが用意した URL へ、通知の内容を送ります。
# - メール: SMTP サーバー (メールを配送するサーバー) を通して送ります。
# 音で知らせる機能は画面側 (app.js) にあり、このファイルにはありません。
#
# 【呼び出し元】
# Server.ps1 の通知の送信のスレッド (障害・復旧・記録の異常の通知) と、設定画面の「テスト送信」です。
# 送れなかったときに送り直す処理は AlertDelivery.psm1 にあり、このファイルは 1 通を 1 回送るだけです。
#
# 【変更するときの注意】
# - 通知に失敗しても監視を止めないよう、通常は例外を投げずに $false を返します。
#   テスト送信だけは失敗の理由を画面に出すため、-ThrowOnError で例外にします。
# - テストは tests/AlertManager.Tests.ps1 です。送信内容を変えたら確認してください。
# ==============================================================================

# メールのパスワードの復号 (Unprotect-SecretString) に使う。必要な Secrets.psm1 だけを読み込む
# このファイルは modules\monitoring にあり、Secrets.psm1 は土台の部品のフォルダ modules\core にある。
# 「1 つ上 (modules) → core」の順にたどる。「..」を使わないのは、同じファイルが別の書き方のパスで
# 2 回読み込まれたように見えるのを避けるため。このファイルを別のフォルダへ移したら、ここも合わせて直すこと
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) "core\Secrets.psm1") -DisableNameChecking -ErrorAction SilentlyContinue

function Send-WebhookNotification {
    <#
    .SYNOPSIS
        Webhook（Discord, Slack, Teams等）へJSON通知を送信します。
        Warning（注意）/ Critical（障害）の多段階レベルに対応。
    .PARAMETER occurredAt
        出来事の時刻の文字。送るのが遅れたときに、起きた時刻を知らせるためのもの。省略すると今の時刻になります。
    .PARAMETER Detailed
        結果を @{ Ok; StatusCode; Error } で返します (送り直すかどうかを決める AlertDelivery.psm1 用)。
        StatusCode は送り先の応答の番号で、つながらなかったときは 0 です。
    .OUTPUTS
        送れたら $true、失敗したら $false。URL が空のときは通知を使わない設定なので、何も返しません。
    .NOTES
        4 秒で打ち切ります。相手が応答しないときに、通知の待ち時間が長引かないようにするためです。
    #>
    param(
        [string]$url,
        [string]$deviceName,
        [string]$ip,
        [string]$eventType,
        [string]$details = "",
        [string]$severity = "CRITICAL", # WARNING or CRITICAL
        [string]$occurredAt = "",
        [switch]$ThrowOnError,          # テスト送信用: 失敗時に理由を例外で返す
        [switch]$Detailed
    )
    if ([string]::IsNullOrWhiteSpace($url)) {
        if ($Detailed) { return @{ Ok = $false; StatusCode = 0; Error = "Webhook の URL が設定されていません" } }
        return
    }

    # http / https 以外 (file: など) を受け付けると、通知内容がPC内のファイルに書き込まれてしまうため送らない
    $uriObj = $null
    if (-not [System.Uri]::TryCreate($url.Trim(), [System.UriKind]::Absolute, [ref]$uriObj) -or $uriObj.Scheme -notin @("http", "https")) {
        if ($ThrowOnError) { throw "Webhook URL は http:// または https:// で始まる必要があります" }
        if ($Detailed) { return @{ Ok = $false; StatusCode = 0; Error = "Webhook URL は http:// または https:// で始まる必要があります" } }
        return $false
    }

    # 出来事の種類ごとの絵文字と見出し。種類を増やすときは、下の 2 つの switch の両方に追加する
    $emoji = switch ($eventType) {
        "offline"   { [char]::ConvertFromUtf32(0x1F534) } # 🔴
        "online"    { [char]::ConvertFromUtf32(0x1F7E2) } # 🟢
        "warning"   { [char]::ConvertFromUtf32(0x26A0) }  # ⚠️
        "critical"  { [char]::ConvertFromUtf32(0x1F6A8) } # 🚨
        "latency"   { [char]::ConvertFromUtf32(0x26A0) }  # ⚠️
        "test"      { [char]::ConvertFromUtf32(0x1F514) } # 🔔
        "recording" { [char]::ConvertFromUtf32(0x1F4BE) } # 💾
        "recording-ok" { [char]::ConvertFromUtf32(0x1F7E2) } # 🟢
        default     { [char]::ConvertFromUtf32(0x1F4E2) } # 📢
    }

    $title = switch ($eventType) {
        "offline"   { "【障害発生】機器オフライン検知" }
        "online"    { "【正常復旧】機器オンライン復帰" }
        "warning"   { "【注意・警告】監視閾値超過 / 遅延悪化" }
        "critical"  { "【重度障害】通信断・連続応答失敗" }
        "latency"   { "【遅延警告】応答時間悪化" }
        "test"      { "【テスト通知】Webhook疎通テスト" }
        "recording" { "【記録の異常】監視データの記録に問題があります" }
        "recording-ok" { "【記録の回復】監視データの記録が回復しました" }
        default     { "ネットワーク監視アラート" }
    }

    $ts = if ([string]::IsNullOrWhiteSpace($occurredAt)) { (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") } else { $occurredAt }
    $msgText = "$emoji **$title**`n[重要度]: $severity`n[対象機器]: $deviceName ($ip)`n[検知日時]: $ts`n[詳細]: $details"

    # 受け取るサービスによって読む項目が違うので、同じ内容を複数の項目に入れる
    # Slack / Teams は text、Discord は content を表示する。それ以外の項目は自作の受信側が機器ごとに処理するためのもの
    $bodyObj = @{
        text       = $msgText
        content    = $msgText   # Discord compatibility
        title      = "$emoji $title"
        severity   = $severity
        deviceName = $deviceName
        ip         = $ip
        eventType  = $eventType
        timestamp  = $ts
        details    = $details
    }
    $jsonPayload = $bodyObj | ConvertTo-Json -Depth 3

    try {
        $webReq = [System.Net.WebRequest]::Create($uriObj)
        $webReq.Method = "POST"
        $webReq.ContentType = "application/json; charset=utf-8"
        $webReq.Timeout = 4000
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($jsonPayload)
        $webReq.ContentLength = $bytes.Length
        $reqStream = $webReq.GetRequestStream()
        try {
            $reqStream.Write($bytes, 0, $bytes.Length)
        } finally {
            $reqStream.Close()
        }
        $webResp = $null
        try {
            $webResp = $webReq.GetResponse()
            if ($Detailed) { return @{ Ok = $true; StatusCode = [int]$webResp.StatusCode; Error = "" } }
            return $true
        } catch [System.Net.WebException] {
            # 接続の失敗に加え、相手が 500 などを返したときもここに来る
            # 応答を閉じないと接続が残り続けるので、失敗のときも閉じる
            $webErr = $_.Exception
            $webErrCode = 0
            if ($webErr.Response) {
                try { $webErrCode = [int]$webErr.Response.StatusCode } catch {}
                try { $webErr.Response.Close(); $webErr.Response.Dispose() } catch {}
            }
            if ($ThrowOnError) { throw $webErr.Message }
            if ($Detailed) { return @{ Ok = $false; StatusCode = $webErrCode; Error = $webErr.Message } }
            return $false
        } finally {
            if ($null -ne $webResp) {
                try { $webResp.Close(); $webResp.Dispose() } catch {}
            }
        }
    } catch {
        if ($ThrowOnError) { throw }
        if ($Detailed) { return @{ Ok = $false; StatusCode = 0; Error = $_.Exception.GetBaseException().Message } }
        return $false
    }
}

function Send-EmailNotification {
    <#
    .SYNOPSIS
        SMTP経由でアラートメールを送信します。
        パスワードがDPAPI暗号化（enc:...）されている場合は自動復号して利用します。
    .PARAMETER to
        宛先。カンマまたはセミコロンで区切って複数指定できます。
    .PARAMETER from
        差出人。省略すると monitor@localhost を使います。
    .OUTPUTS
        送れたら $true、失敗したら $false。失敗の理由は警告として出力し、例外にはしません。
    .NOTES
        8 秒で打ち切ります。smtpUser が空のときは認証なしで送ります。
    #>
    param(
        [string]$smtpHost,
        [int]$smtpPort,
        [bool]$useSsl,
        [string]$smtpUser,
        [string]$smtpPass,
        [string]$from,
        [string]$to,
        [string]$subject,
        [string]$body,
        [switch]$Detailed   # 結果を @{ Ok; StatusCode; Error } で返す (AlertDelivery.psm1 用。メールでは StatusCode は常に 0)
    )
    if ([string]::IsNullOrWhiteSpace($smtpHost) -or [string]::IsNullOrWhiteSpace($to)) {
        if ($Detailed) { return @{ Ok = $false; StatusCode = 0; Error = "メールのサーバーか宛先が設定されていません" } }
        return $false
    }
    $mail = $null
    $smtp = $null
    try {
        # 暗号化パスワードの自動復号
        $actualPass = if ($smtpPass -and $smtpPass.StartsWith("enc:")) {
            Unprotect-SecretString $smtpPass
        } else {
            $smtpPass
        }

        $mail = [System.Net.Mail.MailMessage]::new()
        $fromAddr = if ($from) { $from } else { "monitor@localhost" }
        $mail.From = [System.Net.Mail.MailAddress]::new($fromAddr)
        foreach ($addr in ($to -split '[,;]')) {
            $trimmed = $addr.Trim()
            if ($trimmed) { $mail.To.Add($trimmed) }
        }
        $mail.Subject = $subject
        $mail.Body = $body
        $mail.IsBodyHtml = $false
        $mail.BodyEncoding = [System.Text.Encoding]::UTF8
        $mail.SubjectEncoding = [System.Text.Encoding]::UTF8

        $smtp = [System.Net.Mail.SmtpClient]::new($smtpHost, $smtpPort)
        $smtp.EnableSsl = $useSsl
        $smtp.Timeout = 8000
        if (-not [string]::IsNullOrWhiteSpace($smtpUser)) {
            $smtp.Credentials = [System.Net.NetworkCredential]::new($smtpUser, $actualPass)
        }
        $smtp.Send($mail)
        if ($Detailed) { return @{ Ok = $true; StatusCode = 0; Error = "" } }
        return $true
    } catch {
        if ($Detailed) { return @{ Ok = $false; StatusCode = 0; Error = $_.Exception.GetBaseException().Message } }
        Write-Warning "SMTP notification error: $($_.Exception.Message)"
        return $false
    } finally {
        # 送信に失敗したときも接続を閉じる (閉じないと失敗のたびに接続が残り続ける)
        if ($mail) { try { $mail.Dispose() } catch {} }
        if ($smtp) { try { $smtp.Dispose() } catch {} }
    }
}

Export-ModuleMember -Function Send-WebhookNotification, Send-EmailNotification
