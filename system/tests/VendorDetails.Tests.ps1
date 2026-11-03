# ==============================================================================
# VendorDetails.Tests.ps1 - 「個別仕様」タブの値のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器の詳細画面の「個別仕様」タブは、機器から値を読み取っていません。
# 見本の数字を実機の値と誤解しないよう、すべて N/A (未計測) を返すことを確かめます。
#
# 【変更するときの注意】
# この値を返す処理は実機の SNMP の応答が必要なので、サーバーを動かさずソースを確かめています。
# 実際の値を読めるようにしたら、このテストも合わせて書き直してください。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
# 機器の詳細の API は system\api\DeviceSnmp.ps1 にあるので、Server.ps1 と合わせて読む
. (Join-Path $here "ServerSource.ps1")
$serverCode = Get-ServerSourceText -SystemDir (Split-Path -Parent $here)

Describe "個別仕様タブの値" {
    $start = $serverCode.IndexOf('$vendor = @{}')
    $end = $serverCode.IndexOf('# Enhance interface data', $start)
    $assignments = @([regex]::Matches($serverCode.Substring($start, $end - $start), '\$vendor\.(\w+) = (.+)'))

    It "カメラ・UPS・スイッチの項目がそろっていること" {
        $names = @($assignments | ForEach-Object { $_.Groups[1].Value })
        foreach ($name in @("resolution", "fps", "temperature", "fanSpeed", "batteryStatus", "voltage", "load", "fanStatus", "powerRedundancy", "chassisTemp")) {
            $names -contains $name | Should Be $true
        }
    }

    It "種類以外の値がすべて N/A であること" {
        $values = @($assignments | Where-Object { $_.Groups[1].Value -ne "type" } | ForEach-Object { $_.Groups[2].Value.Trim() })
        @($values | Where-Object { $_ -ne '"N/A"' }).Count | Should Be 0
    }
}
