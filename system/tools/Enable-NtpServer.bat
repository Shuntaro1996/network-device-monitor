@echo off
REM =========================================================================
REM 【初心者向けの簡単な解説】
REM この PC を NTP サーバー (スイッチなどの機器に時刻を配るサーバー) にします。
REM ダブルクリックすると、変える内容を表示してから「実行しますか？」と聞きます。
REM 管理者の権限が必要なので、Windows の確認画面 (UAC) が出たら「はい」を押してください。
REM 中身の処理は Set-NtpServer.ps1 と modules\operations\NtpServer.psm1 にあります。
REM =========================================================================

setlocal
chcp 932 >nul
cd /d "%~dp0"

powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Set-NtpServer.ps1" -Mode Enable
pause