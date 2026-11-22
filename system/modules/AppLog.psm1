# ==============================================================================
# AppLog.psm1 - 操作履歴とサーバーのログの記録
# ==============================================================================
# 【初心者向けの簡単な解説】
# 2 種類の記録を書きます。
#   - 操作履歴 (Reports\audit.log): 設定の変更やリモート操作など、「誰がいつ何をしたか」の記録
#   - サーバーのログ (system\debug.log): 動作の様子やエラーの記録。画面 (コンソール) にも色付きで表示します
#
# 【このモジュールの範囲】
# 書き込みだけです。読み出し (画面の操作履歴の表示) は Server.ps1 の /api/audit-logs にあります。
#
# 【変更するときの注意】
# - 記録の失敗で本来の操作を止めないよう、どちらの関数も例外にしません。この性質は保ってください。
# - どちらも 5MB を超えると古いほうを _1 の名前に切り替えます。
# ==============================================================================
function Log-Audit {
    <#
    .SYNOPSIS
        設定の変更やリモート操作などを、操作履歴 (reportsDirectory の audit.log) に 1 行追記します。
    .DESCRIPTION
        複数のスレッドやプログラムが同時に書いても行が混ざらないよう、名前付きミューテックス
        (プログラムをまたいで使える順番待ちの札) で順番に書き込みます。5MB を超えると audit_1.log に切り替えます。
    .NOTES
        記録の失敗で本来の操作を止めないよう、失敗しても例外にしません。パスワードを details に入れないでください。
        順番待ちが 3 秒を超えても書き込みは続けます (記録を落とさないことを優先しています)。
    #>
    param(
        [string]$action,
        [string]$target,
        [string]$details,
        [string]$clientIp = "127.0.0.1",
        [string]$reportsDirectory
    )
    try {
        if (-not $reportsDirectory) { return }
        if (-not (Test-Path $reportsDirectory)) { New-Item -ItemType Directory -Path $reportsDirectory -Force | Out-Null }
        $auditFile = Join-Path $reportsDirectory "audit.log"
        $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
        # 改行を含む値 (複数行のカスタムコマンド等) で1件の記録が複数行に分かれ、
        # 別の記録に見えてしまう (なりすまし行を書き込める) のを防ぐため、各項目の改行を置き換える
        # 置き換えの決まりは 1 か所 ($oneLine) にまとめる。項目ごとに同じ式を並べると、
        # 決まりを変えるとき (タブも置き換える、など) に直し漏れが出るため
        $oneLine = { param($v) ([string]$v) -replace "`r`n|`r|`n", " | " }
        $logLine = "[$ts] [$(& $oneLine $clientIp)] [Action: $(& $oneLine $action)] [Target: $(& $oneLine $target)] $(& $oneLine $details)`r`n"
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($logLine)

        $mutex = $null
        $hasMutex = $false
        try {
            $mutex = [System.Threading.Mutex]::new($false, "Local\NDM_AuditLog_Mutex")
            try {
                $hasMutex = $mutex.WaitOne(3000)
            } catch [System.Threading.AbandonedMutexException] {
                $hasMutex = $true
            }

            for ($attempt = 0; $attempt -lt 15; $attempt++) {
                try {
                    $aInfo = [System.IO.FileInfo]::new($auditFile)
                    if ($aInfo.Exists -and $aInfo.Length -gt 5MB) {
                        $rotAudit = Join-Path $reportsDirectory "audit_1.log"
                        Move-Item -Path $auditFile -Destination $rotAudit -Force -ErrorAction SilentlyContinue
                    }
                    $fs = [System.IO.File]::Open($auditFile, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read)
                    try {
                        $fs.Write($bytes, 0, $bytes.Length)
                        $fs.Flush()
                        break
                    } finally {
                        $fs.Dispose()
                    }
                } catch [System.IO.IOException] {
                    Start-Sleep -Milliseconds (Get-Random -Minimum 10 -Maximum 30)
                } catch {
                    break
                }
            }
        } finally {
            if ($hasMutex -and $mutex) {
                try { $mutex.ReleaseMutex() } catch {}
            }
            if ($mutex) {
                $mutex.Dispose()
            }
        }
    } catch {}
}

function Write-ServerLog {
    <#
    .SYNOPSIS
        メッセージを画面に色付きで表示し、baseDir を指定したときは debug.log にも追記します。
    .PARAMETER level
        INFO / WARN / ERROR / SUCCESS。表示の色だけが変わります。
    .NOTES
        debug.log は 5MB を超えると debug_1.log に切り替えます。書き込みの失敗は無視します。
    #>
    param(
        [string]$message,
        [string]$level = "INFO",
        [string]$baseDir = $null
    )
    $ts = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] [$level] $message"
    switch ($level) {
        "ERROR"   { Write-Host $line -ForegroundColor Red }
        "WARN"    { Write-Host $line -ForegroundColor Yellow }
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        default   { Write-Host $line -ForegroundColor Gray }
    }
    if ($baseDir) {
        try {
            $logPath = Join-Path $baseDir "debug.log"
            $dInfo = [System.IO.FileInfo]::new($logPath)
            if ($dInfo.Exists -and $dInfo.Length -gt 5MB) {
                $rotDebug = Join-Path $baseDir "debug_1.log"
                Move-Item -Path $logPath -Destination $rotDebug -Force -ErrorAction SilentlyContinue
            }
            [System.IO.File]::AppendAllText($logPath, "$line`r`n", [System.Text.Encoding]::UTF8)
        } catch {}
    }
}

Export-ModuleMember -Function Log-Audit, Write-ServerLog
