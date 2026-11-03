# ==============================================================================
# SnmpV3.Tests.ps1 - SNMPv3 の暗号化方式の選択のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器の設定どおりの暗号化方式が選ばれることと、暗号化できない設定で平文のまま送らないことを確かめます。
#
# 【このテストの範囲】
# SharpSnmpLib の代わりに、同じ名前の小さな部品を使います。選択の処理だけを確かめるテストで、
# 実機との通信や、実際の暗号の計算は確かめていません。
#
# 【変更するときの注意】
# - 代わりの部品は一度読み込むと消せません。他のテストに影響しないよう、別のプロセスで動かします。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
# API の処理は system\api に分かれているので、ソースを読むテストは Server.ps1 と合わせて読む (Get-ServerSourceText)
. (Join-Path $here "ServerSource.ps1")
$systemDir = Split-Path -Parent $here

Describe "New-SnmpV3PrivacyProvider (暗号化方式の選択)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_SnmpV3_$([Guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $workDir
    $script = Join-Path $workDir "Run.ps1"
    # 結果を「事例の名前=部品の名前/暗号化のパスワード」の形で 1 行ずつ出す
    $body = @'
param([string]$ModulePath)
Add-Type -TypeDefinition @"
namespace Lextm.SharpSnmpLib { public class OctetString { public string V; public OctetString(string v) { V = v; } } }
namespace Lextm.SharpSnmpLib.Security {
    public class DefaultPrivacyProvider { public object Auth; public DefaultPrivacyProvider(object a) { Auth = a; } }
    public class DESPrivacyProvider { public Lextm.SharpSnmpLib.OctetString Phrase; public object Auth; public DESPrivacyProvider(Lextm.SharpSnmpLib.OctetString p, object a) { Phrase = p; Auth = a; } }
    public class AESPrivacyProvider { public Lextm.SharpSnmpLib.OctetString Phrase; public object Auth; public AESPrivacyProvider(Lextm.SharpSnmpLib.OctetString p, object a) { Phrase = p; Auth = a; } }
}
"@
Import-Module $ModulePath -DisableNameChecking
$auth = "AUTH"
$cases = @(
    @("none", "SHA", "none"), @("empty", "SHA", ""), @("des", "SHA", "DES"), @("aes", "SHA", "AES"), @("aes128", "MD5", "AES128"),
    @("lower", "SHA", "aes"), @("aes256", "SHA", "AES256"), @("noauth", "none", "AES"), @("noauthdes", "none", "DES")
)
foreach ($c in $cases) {
    try {
        $r = New-SnmpV3PrivacyProvider -AuthProvider $auth -AuthProto $c[1] -PrivProto $c[2] -PrivPass "privpass1"
        $phrase = if ($r.PSObject.Properties['Phrase']) { $r.Phrase.V } else { "" }
        "$($c[0])=$($r.GetType().Name)/$phrase/$($r.Auth)"
    } catch {
        "$($c[0])=THROW"
    }
}
'@
    [System.IO.File]::WriteAllText($script, $body, (New-Object System.Text.UTF8Encoding($true)))
    $results = @{}
    try {
        $lines = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -ModulePath (Join-Path $systemDir "modules\SnmpService.psm1") 2>&1
        foreach ($line in $lines) {
            $parts = ([string]$line) -split '=', 2
            if ($parts.Length -eq 2) { $results[$parts[0]] = $parts[1] }
        }
    } finally {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "暗号化なしの設定では、暗号化しない部品を選ぶこと" {
        $results["none"] | Should Be "DefaultPrivacyProvider//AUTH"
        $results["empty"] | Should Be "DefaultPrivacyProvider//AUTH"
    }

    It "DES の設定では DES を選ぶこと" {
        $results["des"] | Should Be "DESPrivacyProvider/privpass1/AUTH"
    }

    It "AES と AES128 の設定では AES を選び、大文字小文字を区別しないこと" {
        $results["aes"] | Should Be "AESPrivacyProvider/privpass1/AUTH"
        $results["aes128"] | Should Be "AESPrivacyProvider/privpass1/AUTH"
        $results["lower"] | Should Be "AESPrivacyProvider/privpass1/AUTH"
    }

    It "対応していない方式では、暗号化なしで送らずに例外にすること" {
        $results["aes256"] | Should Be "THROW"
    }

    It "認証なしで暗号化を指定したときも、暗号化なしで送らずに例外にすること" {
        $results["noauth"] | Should Be "THROW"
        $results["noauthdes"] | Should Be "THROW"
    }
}

Describe "SNMPv3 の暗号化の処理が 1 か所にまとまっていること" {
    It "Server.ps1 と SnmpService.psm1 の問い合わせが、共通の関数を使うこと" {
        $server = Get-ServerSourceText -SystemDir $systemDir
        $service = [System.IO.File]::ReadAllText((Join-Path $systemDir "modules\SnmpService.psm1"), [System.Text.Encoding]::UTF8)
        $server | Should Not Match "DESPrivacyProvider"
        ([regex]::Matches($server, "New-SnmpV3PrivacyProvider -AuthProvider")).Count | Should Be 2
        ([regex]::Matches($service, "New-SnmpV3PrivacyProvider -AuthProvider")).Count | Should Be 2
    }

    It "別スレッドでも使えるよう、Server.ps1 の SNMP の処理が SnmpService.psm1 を読み込むこと" {
        $server = Get-ServerSourceText -SystemDir $systemDir
        $server | Should Match '\$snmpHelpersScript = \{[^\}]*?Import-Module[^\r\n]*SnmpService\.psm1'
    }
}
