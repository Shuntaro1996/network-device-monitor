# ==============================================================================
# Set-NtpServer.ps1 - この PC を NTP サーバー (機器に時刻を配るサーバー) にする / やめる
# ==============================================================================
# 【初心者向けの簡単な解説】
# Enable-NtpServer.bat / Disable-NtpServer.bat から呼ばれます。直接実行するときは次のとおりです。
#   powershell.exe -ExecutionPolicy Bypass -File Set-NtpServer.ps1 -Mode Enable    (NTP サーバーにする)
#   powershell.exe -ExecutionPolicy Bypass -File Set-NtpServer.ps1 -Mode Disable   (やめて元の設定に戻す)
#   -Preview を付けると、何も変えずに、変える内容だけを表示します。
#
# 流れ:
#   1. 管理者の権限が無ければ、管理者として起動し直す (Windows の確認画面 (UAC) が出ます)
#   2. 変える内容を表示する
#   3. 「Y」を入れたときだけ、実際に変える
#   4. 変えたあとの状態を表示する
#
# 【変更するときの注意】
# - 実際に設定を変える手順は modules\operations\NtpServer.psm1 (Enable-NtpServerSetting / Disable-NtpServerSetting) にあります。
# - 変える前の設定は system\backups\ntp_server_backup.json に残し、Disable で元に戻すときに使います。
#   このフォルダには設定の自動の控え (devices_*.json / config_*.json) もありますが、画面の「設定の控え」の一覧には
#   その名前の形のファイルだけが出ます (ConfigStore.psm1 の Get-ConfigSnapshots)。ファイル名を devices_ や config_ で
#   始まる名前に変えないでください。一覧に出て、「この時点に戻す」で設定ファイルを上書きできてしまいます。
# - このスクリプトは Windows の設定を変えます。自動テストからは -Preview でだけ動かしてください。
# ==============================================================================
param(
    [Parameter(Mandatory = $true)][ValidateSet('Enable', 'Disable')][string]$Mode,
    [switch]$Preview
)

$systemDir = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $systemDir "modules\operations\NtpServer.psm1") -Force -DisableNameChecking
$backupPath = Join-Path $systemDir "backups\ntp_server_backup.json"

# ── 1. 管理者の権限の確認 ─────────────────────────────────────────────────
# レジストリ・サービス・ファイアウォールの変更には管理者の権限が要る。
# 無いときは、同じ引数で管理者として起動し直し、このウィンドウは終える (確認だけの -Preview は権限が無くても動く)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $Preview) {
    Write-Host "管理者の権限が必要です。Windows の確認画面が出たら「はい」を押してください。" -ForegroundColor Yellow
    try {
        Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Mode', $Mode) -ErrorAction Stop
    }
    catch {
        Write-Host "管理者として起動できませんでした (確認画面で「いいえ」を押したときなど)。何も変えていません。" -ForegroundColor Red
    }
    return
}

$title = if ($Mode -eq 'Enable') { "この PC を NTP サーバーにします" } else { "NTP サーバーをやめて、元の設定に戻します" }
Write-Host ""
Write-Host "=== $title ===" -ForegroundColor Cyan
Write-Host ""

# ── 2. 変える内容の表示 ──────────────────────────────────────────────────
# -WhatIf で呼ぶと、関数は何も変えずに「何を変えるか」だけを表示する
Write-Host "次の内容を変えます:" -ForegroundColor Cyan
if ($Mode -eq 'Enable') { Enable-NtpServerSetting -BackupPath $backupPath -WhatIf }
else { Disable-NtpServerSetting -BackupPath $backupPath -WhatIf }
Write-Host ""
if ($Mode -eq 'Enable') {
    Write-Host "※ 機器が時刻を聞きに来られるよう、ファイアウォールで UDP の 123 番を、同じネットワークの相手にだけ開けます。" -ForegroundColor Yellow
}

if ($Preview) {
    Write-Host "(確認だけのため、何も変えていません)" -ForegroundColor Gray
    return
}

# ── 3. 実行の確認 ────────────────────────────────────────────────────────
$answer = Read-Host "実行しますか？ (Y / N)"
if ($answer -notmatch '^[Yy]$') {
    Write-Host "やめました。何も変えていません。" -ForegroundColor Yellow
    Read-Host "Enter キーで閉じます" | Out-Null
    return
}

try {
    if ($Mode -eq 'Enable') { Enable-NtpServerSetting -BackupPath $backupPath -ErrorAction Stop }
    else { Disable-NtpServerSetting -BackupPath $backupPath -ErrorAction Stop }
    Write-Host ""
    Write-Host "完了しました。" -ForegroundColor Green
}
catch {
    # 途中で失敗したときは、どこまで変わったかを下の状態の表示で確かめられるようにする
    Write-Host ""
    Write-Host "途中で失敗しました: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "下の今の状態を確かめてください。元に戻すときは Disable-NtpServer.bat を実行してください。" -ForegroundColor Red
}

# ── 4. 変えたあとの状態の表示 ────────────────────────────────────────────
$s = Get-NtpServerStatus
Write-Host ""
Write-Host "今の状態:" -ForegroundColor Cyan
Write-Host ("  時刻を配っているか     : {0}" -f $(if ($s.active) { "はい" } else { "いいえ" }))
Write-Host ("  Windows Time サービス : {0} (起動のしかた: {1})" -f $s.serviceStatus, $s.serviceStartType)
Write-Host ("  この PC の時刻の合わせ先: {0}" -f $(if ($s.source) { $s.source } else { "取得できません" }))
if ($Mode -eq 'Enable' -and $s.addresses.Count -gt 0) {
    Write-Host ""
    Write-Host "機器の NTP サーバーの設定には、次のどれか (機器と同じネットワークのアドレス) を入れてください:" -ForegroundColor Cyan
    $s.addresses | ForEach-Object { Write-Host "  $_" }
}
Write-Host ""
Read-Host "Enter キーで閉じます" | Out-Null
