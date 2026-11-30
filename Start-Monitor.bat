@echo off
REM =========================================================================
REM 【初心者向けの簡単な解説】
REM このファイルは、この「ネットワーク機器監視システム」を一発起動するためのスイッチです。
REM 
REM ダブルクリックすると、以下のことを自動で行います：
REM 1. 監視データを収集したり保存したりする「裏側のサーバー（PowerShell）」を起動します。
REM 2. サーバーの起動完了を確認した瞬間に「Webブラウザ」を自動で立ち上げ、監視画面（http://localhost:8081）を開きます。
REM 
REM ※ 監視を止めたいときは、この起動した黒い画面（コマンドプロンプト）の中で
REM    [Enter] キー（改行キー）を押すだけで安全にサーバーが停止し、ログが保存されます。
REM =========================================================================

setlocal
chcp 932 >nul
cd /d "%~dp0"

REM 利用者が迷わないよう、操作に使わないものを隠す (GitHub や開発ツール用のファイルです)
attrib +h ".gitignore" >nul 2>&1
attrib +h ".github" >nul 2>&1
attrib +h ".claude" >nul 2>&1

echo ==============================================
echo   Network Monitor (Single UI Version - PS)
echo ==============================================
echo.
echo [1/2] Starting local PowerShell server on port 8081...
echo [2/2] Web UI will open automatically as soon as the server is ready.
echo.
echo ==============================================
echo   Press [Enter] in this window to STOP the server
echo   and save logs to the Reports folder.
echo ==============================================

:: 起動する PowerShell を選ぶ。
:: ふだんは Windows に最初から入っている Windows PowerShell 5.1 (powershell) を使う。
:: 5.1 が使えない PC では PowerShell 7 (pwsh) を使う。サーバーは、ここで選んだものと同じ PowerShell で動く (Watchdog.ps1)。
:: どちらも見つからないときは、案内を出して終わる。
set "NDM_PS="
where powershell >nul 2>&1 && set "NDM_PS=powershell"
if not defined NDM_PS ( where pwsh >nul 2>&1 && set "NDM_PS=pwsh" )
if not defined NDM_PS (
    echo [ERROR] PowerShell が見つかりません。Windows PowerShell 5.1 か PowerShell 7 を入れてから、もう一度起動してください。
    pause
    exit /b 1
)

:: Run preflight (UTF-8 BOM check + Prerequisite check), launch Server via Watchdog, and open browser when ready
%NDM_PS% -NoProfile -ExecutionPolicy Bypass -File "system\Watchdog.ps1" -RunPreflight -LaunchBrowser
set EXIT_CODE=%errorlevel%

echo.
echo ==============================================
echo   [INFO] 監視システムが終了しました (Exit: %EXIT_CODE%)
echo ==============================================
goto :EOF