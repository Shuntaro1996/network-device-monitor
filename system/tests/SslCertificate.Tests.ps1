# ==============================================================================
# SslCertificate.Tests.ps1 - Web の確認で SSL 証明書の期限を読めることのテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器の Web 画面の確認 (Test-WebAndSslEndpoint) は、相手の SSL 証明書の期限が残り何日かを調べます。
# 以前の書き方は、接続のあとに証明書を読んでいたため、PowerShell 7 では常に空になり、期限が出ませんでした。
# 今は接続のときに証明書を受け取っているので、5.1 でも 7 でも読めることを確かめます。
#
# 【確かめ方】
# テスト用の HTTPS のサーバー (tests\TlsTestServer.ps1。この PC の中だけで動く) に、
# 期限が 30 日後の証明書を持たせて、2 か所の Test-WebAndSslEndpoint (SnmpService.psm1 と Server.ps1) から確認します。
# PowerShell 7 (pwsh) が入っている PC では、7 でも同じことを確かめます (入っていなければ、その確認だけ飛ばします)。
#
# 【変更するときの注意】
# - 2 か所の Test-WebAndSslEndpoint は、同じ名前の C# のクラス (NdmCertCapture) を定義する。中身が違うと、
#   あとから読み込んだほうで定義に失敗するので、2 か所の C# の文が同じであることも確かめている。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
. (Join-Path $here "TlsTestServer.ps1")

# Server.ps1 から、名前を指定した関数の定義の文字列を取り出す (Server.ps1 は実行しない)
function Get-ServerFunctionDefinition([string]$Name) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$null, [ref]$null)
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
    if ($null -eq $fn) { throw "function $Name was not found in Server.ps1" }
    return $fn.Extent.Text
}

# ファイルの中から、NdmCertCapture を定義する C# の文 (@" から "@ まで) を取り出す
function Get-CertCaptureSource([string]$Path) {
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($text, '(?s)@"\r?\n(using System\.Net\.Security;.*?public class NdmCertCapture.*?)\r?\n"@')
    if (-not $m.Success) { return "" }
    return ($m.Groups[1].Value -replace "`r`n", "`n")
}

Describe "SSL 証明書の期限の読み取り (Test-WebAndSslEndpoint)" {
    $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
    $tls = $null
    try {
        $tls = Start-TestTlsServer -ValidDays 30
        $url = "https://127.0.0.1:$($tls.Port)/"
        # 期限は 30 日後なので、残りの日数は 29 (切り捨て) か 30 になる
        $expectedDays = @(29, 30)

        It "2 か所の証明書の受け取り役 (C#) が同じ文であること" {
            $moduleSource = Get-CertCaptureSource (Join-Path $systemDir "modules\monitoring\SnmpService.psm1")
            $serverSource = Get-CertCaptureSource (Join-Path $systemDir "Server.ps1")
            $moduleSource | Should Match 'class NdmCertCapture'
            $serverSource | Should Be $moduleSource
        }

        It "SnmpService.psm1 の Test-WebAndSslEndpoint が、5.1 で期限の日数と証明書の名前を読むこと" {
            Import-Module (Join-Path $systemDir "modules\monitoring\SnmpService.psm1") -Force -DisableNameChecking
            $res = SnmpService\Test-WebAndSslEndpoint -url $url
            $res.Success | Should Be $true
            $res.StatusCode | Should Be 200
            $expectedDays -contains $res.SslDaysRemaining | Should Be $true
            $res.SslSubject | Should Be "CN=ndm-test"
        }

        It "Server.ps1 の Test-WebAndSslEndpoint も、5.1 で期限の日数を読むこと" {
            . ([scriptblock]::Create((Get-ServerFunctionDefinition "Test-WebAndSslEndpoint")))
            $res = Test-WebAndSslEndpoint -url $url
            $res.Success | Should Be $true
            $expectedDays -contains $res.SslDaysRemaining | Should Be $true
        }

        # 7 では、接続のあとに証明書を読む前の書き方 ($req.ServicePoint.Certificate) だと常に空になっていた
        It "PowerShell 7 でも、2 か所の Test-WebAndSslEndpoint が期限の日数を読むこと" -Skip:($null -eq $pwshCmd) {
            $childScript = Join-Path ([System.IO.Path]::GetTempPath()) ("NDM_SslCheck_" + [Guid]::NewGuid().ToString("N") + ".ps1")
            $body = @'
param([string]$SystemDir, [string]$Url)
Import-Module (Join-Path $SystemDir "modules\monitoring\SnmpService.psm1") -Force -DisableNameChecking
"version=" + $PSVersionTable.PSVersion.Major
"module=" + (SnmpService\Test-WebAndSslEndpoint -url $Url).SslDaysRemaining
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $SystemDir "Server.ps1"), [ref]$null, [ref]$null)
$fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-WebAndSslEndpoint' }, $true)
. ([scriptblock]::Create($fn.Extent.Text))
"server=" + (Test-WebAndSslEndpoint -url $Url).SslDaysRemaining
'@
            [System.IO.File]::WriteAllText($childScript, $body, (New-Object System.Text.UTF8Encoding($true)))
            try {
                $results = @{}
                foreach ($line in @(& $pwshCmd.Source -NoProfile -ExecutionPolicy Bypass -File $childScript -SystemDir $systemDir -Url $url 2>&1)) {
                    $parts = ([string]$line) -split '=', 2
                    if ($parts.Length -eq 2) { $results[$parts[0]] = $parts[1] }
                }
                $results['version'] | Should Be "7"
                $expectedDays -contains [int]$results['module'] | Should Be $true
                $expectedDays -contains [int]$results['server'] | Should Be $true
            }
            finally {
                Remove-Item -LiteralPath $childScript -Force -ErrorAction SilentlyContinue
            }
        }

        It "http (SSL ではない) の確認では、期限を空のままにすること" {
            $res = SnmpService\Test-WebAndSslEndpoint -url "http://127.0.0.1:$($tls.Port)/" -timeoutMs 1500
            $res.SslDaysRemaining | Should BeNullOrEmpty
        }
    }
    finally {
        Stop-TestTlsServer $tls
    }
}
