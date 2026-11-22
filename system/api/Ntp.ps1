# ==============================================================================
# api\Ntp.ps1 - この PC の NTP サーバー (機器に時刻を配るしくみ) の状態の読み出し
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (システム設定の「NTP サーバー」の欄) から呼ばれる API の処理です。
# Server.ps1 が起動時にこのファイルを読み込み、Register-ApiRoute で「HTTP の種類と URL」と処理を結び付けます。
# 要求が来ると、Server.ps1 の受付のループが一致する処理を探して実行します。
#
# 【処理の中で使えるもの】
# 各処理は Server.ps1 の受付のループの中で、ループと同じ場所 (スコープ) で実行されます。そのため次のものをそのまま使えます。
#   $request / $response (要求と応答)、$method / $urlPath、$syncHash (監視の共有データ)、
#   $ReportsDir (記録のフォルダ)、$ServerRoot (system フォルダ)、$modulesDir (modules フォルダ)、Server.ps1 とモジュールの関数
#
# 【変更するときの注意】
# - ここからは状態を読むだけにしてください。NTP サーバーにする / やめる設定の変更は、Windows の設定を変えるので
#   管理者として実行する tools\Set-NtpServer.ps1 (Enable-NtpServer.bat / Disable-NtpServer.bat) だけで行います。
#   画面から変えられるようにすると、監視の画面を開ける人なら誰でも Windows の設定を変えられることになるためです。
# - $PSScriptRoot は使わないでください。このファイルの場所 (system\api) になります。system フォルダは $ServerRoot です。
# ==============================================================================

Register-ApiRoute "GET" "/api/ntp/status" {
    # 【NTP サーバーの状態】入力: なし
    # 結果: NtpServer.psm1 の Get-NtpServerStatus の内容に status = "success" を足したもの / 読めなかったら 500
    # ファイアウォールの確認に 1〜2 秒かかることがあるので、画面全体が止まらないよう別スレッドで調べる
    Start-BackgroundScript -ArgumentList @($response, (Join-Path $modulesDir "operations\NtpServer.psm1")) -ScriptBlock {
        param($response, $ntpModulePath)
        try {
            Import-Module $ntpModulePath -DisableNameChecking -ErrorAction Stop
            $ntp = Get-NtpServerStatus
            $ntp.status = "success"
            Write-JsonResponse $response $ntp
        }
        catch {
            Write-JsonResponse $response @{ status = "error"; error = "NTP サーバーの状態を読み取れませんでした" } 500
        }
    }
}
