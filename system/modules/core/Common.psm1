# ==============================================================================
# Common.psm1 - 共通の部品をまとめて読み込む入口
# ==============================================================================
# 【初心者向けの簡単な解説】
# 以前はこのファイル 1 つに、暗号化・記録・認証・保存・診断など目的の違う部品がすべて入っていました。
# 目的ごとに直しやすくするため、今は次のファイルに分けています。このファイルは、それらをまとめて読み込むだけです。
# 次のファイルは、すべてこのファイルと同じ modules\core (土台の部品のフォルダ) にあります。
#
#   Secrets.psm1        パスワードの暗号化と復号
#   AccessGuard.psm1    受け付けてよい相手かの判定 (このPCからか・別のサイトからでないか・合言葉・ログの送信元)
#   AppLog.psm1         操作履歴 (audit.log) とサーバーのログ (debug.log) の記録
#   HttpResponse.psm1   画面への応答 (JSON とファイルの種類)
#   ConfigStore.psm1    devices.json / config.json の保存、自動の控えと復元
#   Prerequisites.psm1  動作に必要なものの確認と SNMP モジュールのインストール
#   AppRunspace.psm1    バックグラウンド処理の入れ物 (Runspace) の作成
#
# 【なぜ入口を残すのか】
# Server.ps1・Watchdog.ps1・テスト・別スレッドの 30 か所以上が「Common.psm1 を読み込む」書き方をしています。
# 入口を残すと、それらを書き換えずに済み、書き換え漏れで別スレッドだけ関数が見つからない事故を防げます。
# 新しく書くコードでは、必要なモジュールだけを直接読み込んでください (読み込む量が減り、依存がはっきりします)。
#
# 【変更するときの注意】
# - -Global を付けて読み込むので、読み込んだ側からは各モジュールの関数を名前だけで呼べます。
#   モジュール名を付けて呼ぶときは「Common\関数名」ではなく「AppLog\Log-Audit」のように本来のモジュール名を使ってください。
# - 部品を増やしたら、下の一覧にも追加してください。一覧の部品は、このファイルと同じフォルダ (modules\core) に置いてください
#   (同じフォルダの中だけを探します)。特定の機能だけで使う部品は、core ではなく monitoring などのフォルダに置きます。
# - iperf3 のオプションの安全確認 (ConvertTo-SafeIperfOptions) は IperfRunner.psm1 へ移しました。
# ==============================================================================

$coreModules = @("Secrets", "AccessGuard", "AppLog", "HttpResponse", "ConfigStore", "Prerequisites", "AppRunspace")
foreach ($moduleName in $coreModules) {
    # -Force: テストで Common.psm1 を読み込み直したときに、分けたモジュールも最新の中身で読み込み直すため
    # 1 つ読み込めなくても残りは読み込み、どれが読めなかったかを警告で知らせる。
    # (失敗で繰り返しを止めると後ろのモジュールまで読まれず、呼び出し側は -ErrorAction SilentlyContinue で
    #  読み込むことが多いので、ずっと後で「関数が見つからない」となり原因が分からなくなるため。警告はその設定でも表示される)
    try {
        $modulePath = [System.IO.Path]::Combine($PSScriptRoot, "$moduleName.psm1")
        Import-Module -Name $modulePath -Global -Force -DisableNameChecking -ErrorAction Stop
    }
    catch {
        Write-Warning "Common.psm1: $moduleName.psm1 を読み込めませんでした: $($_.Exception.Message)"
    }
}

# このモジュール自身は関数を持たない (関数はすべて上のモジュールにある)
Export-ModuleMember -Function @()
