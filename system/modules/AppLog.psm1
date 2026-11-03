# ==============================================================================
# AppLog.psm1 - 謫堺ｽ懷ｱ･豁ｴ縺ｨ繧ｵ繝ｼ繝舌・縺ｮ繝ｭ繧ｰ縺ｮ險倬鹸
# ==============================================================================
# 縲仙・蠢・・髄縺代・邁｡蜊倥↑隗｣隱ｬ縲・# 2 遞ｮ鬘槭・險倬鹸繧呈嶌縺阪∪縺吶・#   - 謫堺ｽ懷ｱ･豁ｴ (Reports\audit.log): 險ｭ螳壹・螟画峩繧・Μ繝｢繝ｼ繝域桃菴懊↑縺ｩ縲√瑚ｪｰ縺後＞縺､菴輔ｒ縺励◆縺九阪・險倬鹸
#   - 繧ｵ繝ｼ繝舌・縺ｮ繝ｭ繧ｰ (system\debug.log): 蜍穂ｽ懊・讒伜ｭ舌ｄ繧ｨ繝ｩ繝ｼ縺ｮ險倬鹸縲ら判髱｢ (繧ｳ繝ｳ繧ｽ繝ｼ繝ｫ) 縺ｫ繧り牡莉倥″縺ｧ陦ｨ遉ｺ縺励∪縺・#
# 縲舌％縺ｮ繝｢繧ｸ繝･繝ｼ繝ｫ縺ｮ遽・峇縲・# 譖ｸ縺崎ｾｼ縺ｿ縺縺代〒縺吶りｪｭ縺ｿ蜃ｺ縺・(逕ｻ髱｢縺ｮ謫堺ｽ懷ｱ･豁ｴ縺ｮ陦ｨ遉ｺ) 縺ｯ Server.ps1 縺ｮ /api/audit-logs 縺ｫ縺ゅｊ縺ｾ縺吶・#
# 縲仙､画峩縺吶ｋ縺ｨ縺阪・豕ｨ諢上・# - 險倬鹸縺ｮ螟ｱ謨励〒譛ｬ譚･縺ｮ謫堺ｽ懊ｒ豁｢繧√↑縺・ｈ縺・√←縺｡繧峨・髢｢謨ｰ繧ゆｾ句､悶↓縺励∪縺帙ｓ縲ゅ％縺ｮ諤ｧ雉ｪ縺ｯ菫昴▲縺ｦ縺上□縺輔＞縲・# - 縺ｩ縺｡繧峨ｂ 5MB 繧定ｶ・∴繧九→蜿､縺・⊇縺・ｒ _1 縺ｮ蜷榊燕縺ｫ蛻・ｊ譖ｿ縺医∪縺吶・# ==============================================================================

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
        $oneLine = { param($v) ([string]$v) -replace "`r`n|`r|`n", " | " }
        $logLine = "[$ts] [$(& $oneLine $clientIp)] [Action: $(& $oneLine $action)] [Target: $(& $oneLine $target)] $(& $oneLine $details)`r`n"
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($logLine)

        $mutex = $null
        $hasMutex = $false
        try {
            $mutex = New-Object System.Threading.Mutex($false, "Local\NDM_AuditLog_Mutex")
            try {
                $hasMutex = $mutex.WaitOne(3000)
            } catch [System.Threading.AbandonedMutexException] {
                $hasMutex = $true
            }

            for ($attempt = 0; $attempt -lt 15; $attempt++) {
                try {
                    if (Test-Path $auditFile) {
                        $aInfo = Get-Item $auditFile -ErrorAction SilentlyContinue
                        if ($aInfo -and $aInfo.Length -gt 5MB) {
                            $rotAudit = Join-Path $reportsDirectory "audit_1.log"
                            Move-Item -Path $auditFile -Destination $rotAudit -Force -ErrorAction SilentlyContinue
                        }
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
            if (Test-Path $logPath) {
                $dInfo = Get-Item $logPath -ErrorAction SilentlyContinue
                if ($dInfo -and $dInfo.Length -gt 5MB) {
                    $rotDebug = Join-Path $baseDir "debug_1.log"
                    Move-Item -Path $logPath -Destination $rotDebug -Force -ErrorAction SilentlyContinue
                }
            }
            [System.IO.File]::AppendAllText($logPath, "$line`r`n", [System.Text.Encoding]::UTF8)
        } catch {}
    }
}

Export-ModuleMember -Function Log-Audit, Write-ServerLog
