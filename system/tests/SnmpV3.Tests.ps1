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
        # 動かす PowerShell は、サーバーと同じ切り替え (NDM_TEST_SERVER_SHELL。Run-Tests.ps1 -ServerShell pwsh で 7) に従う
        $childShell = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
        $lines = & $childShell -NoProfile -ExecutionPolicy Bypass -File $script -ModulePath (Join-Path $systemDir "modules\monitoring\SnmpService.psm1") 2>&1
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

# 【SNMPv3 の Walk (GetNext を 1 行ずつ繰り返す読み方) の動き】
# 実機の代わりに、決まった表を持つ「偽の機器」(FakeAgent) を C# の小さな部品で用意し、Get-SnmpV3SubtreeRows を動かす。
# 偽の部品は一度読み込むと消せないので、上のテストと同じく別のプロセスで動かす。
# debug.log に書く確かめ (上限に届いたとき) があるので、モジュールは一時フォルダに写してから読み込む
# (本物の system\debug.log を汚さないため。記録先はモジュールの場所から 2 つ上のフォルダになる)。
Describe "Get-SnmpV3SubtreeRows (SNMPv3 の表を 1 行ずつ読む)" {
    $workDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_SnmpV3Walk_$([Guid]::NewGuid().ToString('N'))"
    $copySystem = Join-Path $workDir "system"
    $null = New-Item -ItemType Directory -Path $copySystem
    Copy-Item -LiteralPath (Join-Path $systemDir "modules") -Destination $copySystem -Recurse
    $script = Join-Path $workDir "Run.ps1"
    # 結果を「事例の名前=行の数/最初の行の番号/最後の行の番号」の形で 1 行ずつ出す
    $body = @'
param([string]$ModulePath)
Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
namespace Lextm.SharpSnmpLib {
    public enum VersionCode { V1 = 0, V2 = 1, V3 = 3 }
    public enum SnmpType { Integer32, OctetString, EndOfMibView }
    public class OctetString { public string V; public OctetString(string v) { V = v; } public override string ToString() { return V; } }
    public class FakeData { public SnmpType TypeCode; public string V; public FakeData(SnmpType t, string v) { TypeCode = t; V = v; } public override string ToString() { return V; } }
    public class ObjectIdentifier : IComparable<ObjectIdentifier>, IComparable {
        private readonly string _text; public readonly uint[] Parts;
        public ObjectIdentifier(string text) { _text = text; Parts = Array.ConvertAll(text.Split('.'), uint.Parse); }
        public override string ToString() { return _text; }
        public int CompareTo(ObjectIdentifier other) {
            int n = Math.Min(Parts.Length, other.Parts.Length);
            for (int i = 0; i < n; i++) { if (Parts[i] != other.Parts[i]) return Parts[i] < other.Parts[i] ? -1 : 1; }
            return Parts.Length.CompareTo(other.Parts.Length);
        }
        public int CompareTo(object other) { return CompareTo((ObjectIdentifier)other); }
    }
    public class Variable {
        public ObjectIdentifier Id; public FakeData Data;
        public Variable(ObjectIdentifier id) { Id = id; }
        public Variable(ObjectIdentifier id, FakeData data) { Id = id; Data = data; }
    }
}
namespace Lextm.SharpSnmpLib.Messaging {
    using Lextm.SharpSnmpLib;
    public static class Messenger { public static int NextMessageId { get { return 1; } } public static int NextRequestId { get { return 1; } } }
    public class GetNextRequestMessage {
        public IList<Variable> Vars;
        public GetNextRequestMessage(VersionCode v, int messageId, int requestId, OctetString user, IList<Variable> vars, object privacy, object report) { Vars = vars; }
    }
    // 偽の機器: Table を番号の小さい順に持ち、GetNext に「聞かれた番号の次の行」を返す。表の終わりでは EndOfMibView を返す
    // Mode = "stuck" のときは、いつも表の最初の行を返す (番号が前に進まない、おかしな機器のまね)
    public static class FakeAgent {
        public static List<Variable> Table = new List<Variable>();
        public static string Mode = "normal";
    }
    public static class SnmpMessageExtension {
        public static Variable GetResponse(GetNextRequestMessage request, int timeout, System.Net.IPEndPoint receiver, object registry) {
            ObjectIdentifier current = request.Vars[0].Id;
            if (FakeAgent.Mode == "stuck") return FakeAgent.Table[0];
            foreach (Variable v in FakeAgent.Table) { if (v.Id.CompareTo(current) > 0) return v; }
            return new Variable(current, new FakeData(SnmpType.EndOfMibView, ""));
        }
        public static IList<Variable> Variables(Variable response) { return new List<Variable> { response }; }
    }
}
"@
Import-Module $ModulePath -DisableNameChecking
$root = "1.3.6.1.2.1.2.2.1.1"
# 偽の機器の表に 1 行足す (番号 $oid、値 $value)
function Add-FakeRow([string]$oid, [string]$value) {
    $id = New-Object Lextm.SharpSnmpLib.ObjectIdentifier $oid
    $data = New-Object Lextm.SharpSnmpLib.FakeData ([Lextm.SharpSnmpLib.SnmpType]::Integer32), $value
    [Lextm.SharpSnmpLib.Messaging.FakeAgent]::Table.Add((New-Object Lextm.SharpSnmpLib.Variable $id, $data))
}
# 偽の機器の表を作り直す: 読む列 ($root.1 ～ $root.$rows) と、そのあとに続く別の項目 ($extra)
function Set-FakeTable([int]$rows, [string[]]$extra) {
    [Lextm.SharpSnmpLib.Messaging.FakeAgent]::Table.Clear()
    for ($i = 1; $i -le $rows; $i++) { Add-FakeRow "$root.$i" "$i" }
    foreach ($oid in $extra) { Add-FakeRow $oid "x" }
}
function Show-Rows([string]$caseName, $rows) {
    $rows = @($rows)
    $first = if ($rows.Count -gt 0) { $rows[0].OID } else { "" }
    $last = if ($rows.Count -gt 0) { $rows[-1].OID } else { "" }
    "$caseName=$($rows.Count)/$first/$last"
}
$rootOid = New-Object Lextm.SharpSnmpLib.ObjectIdentifier $root

# 1. 200 行より多い表 (以前の Server.ps1 の写しは 200 行で止めていた) と、すぐ後ろに別の列 (…1.10) がある表
Set-FakeTable 450 @("1.3.6.1.2.1.2.2.1.10.1", "1.3.6.1.2.1.2.2.1.10.2")
Show-Rows "many" (Get-SnmpV3SubtreeRows -Endpoint $null -RootOid $rootOid -User "u" -PrivacyProvider $null -Report $null -Registry $null -Timeout 100)

# 2. 表の終わり (EndOfMibView) で止まること
Set-FakeTable 3 @()
Show-Rows "end" (Get-SnmpV3SubtreeRows -Endpoint $null -RootOid $rootOid -User "u" -PrivacyProvider $null -Report $null -Registry $null -Timeout 100)

# 3. 番号が前に進まない機器で、止まらなくならないこと
Set-FakeTable 3 @()
[Lextm.SharpSnmpLib.Messaging.FakeAgent]::Mode = "stuck"
Show-Rows "stuck" (Get-SnmpV3SubtreeRows -Endpoint $null -RootOid $rootOid -User "u" -PrivacyProvider $null -Report $null -Registry $null -Timeout 100)
[Lextm.SharpSnmpLib.Messaging.FakeAgent]::Mode = "normal"

# 4. 上限に届いたら止めて、debug.log に残すこと (上限を 5 行に下げて確かめる)
& (Get-Module SnmpService) { $script:SnmpV3WalkMaxRows = 5 }
Set-FakeTable 20 @()
Show-Rows "limit" (Get-SnmpV3SubtreeRows -Endpoint $null -RootOid $rootOid -User "u" -PrivacyProvider $null -Report $null -Registry $null -Timeout 100)
'@
    [System.IO.File]::WriteAllText($script, $body, (New-Object System.Text.UTF8Encoding($true)))
    $results = @{}
    $debugLogText = ""
    try {
        # 動かす PowerShell は、サーバーと同じ切り替え (NDM_TEST_SERVER_SHELL。Run-Tests.ps1 -ServerShell pwsh で 7) に従う
        $childShell = if ($env:NDM_TEST_SERVER_SHELL) { $env:NDM_TEST_SERVER_SHELL } else { "powershell.exe" }
        $lines = & $childShell -NoProfile -ExecutionPolicy Bypass -File $script -ModulePath (Join-Path $copySystem "modules\monitoring\SnmpService.psm1") 2>&1
        foreach ($line in $lines) {
            $parts = ([string]$line) -split '=', 2
            if ($parts.Length -eq 2) { $results[$parts[0]] = $parts[1] }
        }
        $debugLog = Join-Path $copySystem "debug.log"
        if (Test-Path -LiteralPath $debugLog) { $debugLogText = [System.IO.File]::ReadAllText($debugLog) }
    } finally {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It "200 行より多い表も最後まで読み、すぐ後ろの別の列 (番号の先頭が同じ …1.10) は読まないこと" {
        $results["many"] | Should Be "450/1.3.6.1.2.1.2.2.1.1.1/1.3.6.1.2.1.2.2.1.1.450"
    }

    It "表の終わり (EndOfMibView) で止まること" {
        $results["end"] | Should Be "3/1.3.6.1.2.1.2.2.1.1.1/1.3.6.1.2.1.2.2.1.1.3"
    }

    It "番号が前に進まない機器では、同じ行を繰り返さずに止まること" {
        $results["stuck"] | Should Be "1/1.3.6.1.2.1.2.2.1.1.1/1.3.6.1.2.1.2.2.1.1.1"
    }

    It "上限に届いたら止めて、debug.log に理由を残すこと" {
        $results["limit"] | Should Be "5/1.3.6.1.2.1.2.2.1.1.1/1.3.6.1.2.1.2.2.1.1.5"
        $debugLogText | Should Match 'SNMPv3 walk of 1\.3\.6\.1\.2\.1\.2\.2\.1\.1 stopped after 5 rows'
    }
}

Describe "SNMPv3 の暗号化の処理が 1 か所にまとまっていること" {
    It "Server.ps1 と SnmpService.psm1 の問い合わせが、共通の関数を使うこと" {
        $server = Get-ServerSourceText -SystemDir $systemDir
        $service = [System.IO.File]::ReadAllText((Join-Path $systemDir "modules\monitoring\SnmpService.psm1"), [System.Text.Encoding]::UTF8)
        $server | Should Not Match "DESPrivacyProvider"
        ([regex]::Matches($server, "New-SnmpV3PrivacyProvider -AuthProvider")).Count | Should Be 2
        ([regex]::Matches($service, "New-SnmpV3PrivacyProvider -AuthProvider")).Count | Should Be 2
    }

    It "別スレッドでも使えるよう、Server.ps1 の SNMP の処理が SnmpService.psm1 を読み込むこと" {
        $server = Get-ServerSourceText -SystemDir $systemDir
        $server | Should Match '\$snmpHelpersScript = \{[^\}]*?Import-Module[^\r\n]*SnmpService\.psm1'
    }

    # 「return ,配列」(先頭にカンマ) で返すと、呼び出し側の @(...) が「全部の行をまとめた 1 件」になり、
    # foreach で 1 行ずつ読めなくなる (以前、最適化の作業でこの形に変わっていた)。
    # 実機が無くても、返し方の形だけはソースで確かめられる
    It "SnmpService.psm1 の Get と Walk が、結果を 1 行ずつ返す形 (先頭にカンマを付けない) であること" {
        $service = [System.IO.File]::ReadAllText((Join-Path $systemDir "modules\monitoring\SnmpService.psm1"), [System.Text.Encoding]::UTF8)
        # 行の先頭の return だけを見る (説明のコメントに、使ってはいけない書き方として同じ文字が書いてあるため)
        $service | Should Not Match '(?m)^\s*return\s*,\s*\$result'
    }

    # Ping・SNMP などの見張りのスレッドで動くのは、Server.ps1 の $snmpHelpersScript にある同じ名前の関数
    # (あとから作るので、モジュールの関数より優先される)。時間のかかる処理のスレッド群では、モジュールの関数が動く。
    # 両方が動くので、モジュールだけを確かめても、こちらが「return ,配列」に変わると気付けない。こちらも確かめる。
    # 取り出し方: Server.ps1 を実行せずに構文として読み、2 つの関数の本体の文字だけを見る
    It "Server.ps1 の SNMP の問い合わせ (別スレッドで動く写し) も、結果を 1 行ずつ返す形であること" {
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$tokens, [ref]$errors)
        $funcs = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in @('Invoke-SnmpGetUnified', 'Invoke-SnmpWalkUnified') }, $true))
        $funcs.Count | Should Be 2
        foreach ($f in $funcs) {
            $f.Extent.Text | Should Not Match '(?m)^\s*return\s*,'
            # SNMPv3 の暗号化は、共通の関数で選ぶこと (この関数は SnmpService.psm1 にある)
            $f.Extent.Text | Should Match 'New-SnmpV3PrivacyProvider'
        }
    }

    # 時間のかかる API の処理を動かすスレッド群 ($asyncWorkerPool) では、SnmpService.psm1 の Get / Walk が動く。
    # 読み込まないと、機器の詳細の SNMP 情報などが「関数が見つからない」で失敗する
    It "時間のかかる処理のスレッド群が、SnmpService.psm1 を読み込むこと" {
        $serverOnly = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"), [System.Text.Encoding]::UTF8)
        $serverOnly | Should Match '\$iss\.ImportPSModule\([^\r\n]*SnmpService\.psm1'
    }

    # $iss では、モジュールの関数が同じ名前の写しより必ず優先されるので、写しを足しても使われない (以前は足していた)。
    # 写しが使われると思って直すと、直したつもりで動きが変わらないため、写しを足さないことを確かめる
    It "時間のかかる処理のスレッド群に、Server.ps1 の関数の写しを足していないこと" {
        $serverOnly = [System.IO.File]::ReadAllText((Join-Path $systemDir "Server.ps1"), [System.Text.Encoding]::UTF8)
        $serverOnly | Should Not Match '\$iss\.Commands\.Add'
    }

    # 以前、モジュールの v3 の Walk は、ライブラリ (SharpSnmpLib 7.5) に無い「引数 9 個の Messenger.Walk」を呼んでいて、
    # 時間のかかる処理のスレッド群では、v3 の機器の表 (ポート・経路・CPU など) がエラーも出ずに空になっていた。
    # Server.ps1 の写しは 200 行で止めていた。今は両方が 1 行ずつ読む共通の関数 (Get-SnmpV3SubtreeRows) を使う
    It "v3 の Walk は、両方とも共通の関数 Get-SnmpV3SubtreeRows で読み、v3 で Messenger.Walk を呼ばないこと" {
        $service = [System.IO.File]::ReadAllText((Join-Path $systemDir "modules\monitoring\SnmpService.psm1"), [System.Text.Encoding]::UTF8)
        $tokens = $null; $errors = $null
        $serverAst = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$tokens, [ref]$errors)
        $serviceAst = [System.Management.Automation.Language.Parser]::ParseInput($service, [ref]$tokens, [ref]$errors)
        foreach ($ast in @($serverAst, $serviceAst)) {
            $walk = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-SnmpWalkUnified' }, $true)
            $walk | Should Not BeNullOrEmpty
            $walk.Extent.Text | Should Match 'Get-SnmpV3SubtreeRows -Endpoint'
            # Messenger.Walk を呼ぶのは v2c の 1 か所だけ (引数 7 個の形)
            ([regex]::Matches($walk.Extent.Text, 'Messenger\]::Walk\(')).Count | Should Be 1
            $walk.Extent.Text | Should Not Match 'safetyLimit'
        }
        # Server.ps1 (モジュールの外) から呼ぶので、モジュールの外へ出していること (出していないと「関数が見つからない」で v3 の Walk が空になる)
        $service | Should Match 'Export-ModuleMember[^\r\n]*Get-SnmpV3SubtreeRows'
    }

    # 返し方の違いがどう効くかを、小さな関数で確かめる (Invoke-DeviceWalk と同じ @(...) で受ける)
    It "1 行ずつ返す形なら、@(...) で受けたときに行の数がそのまま数えられること" {
        $rows = { $r = [System.Collections.Generic.List[PSCustomObject]]::new(); $r.Add([PSCustomObject]@{ OID = '1'; Data = 'a' }); $r.Add([PSCustomObject]@{ OID = '2'; Data = 'b' }); return $r.ToArray() }
        $wrapped = { $r = [System.Collections.Generic.List[PSCustomObject]]::new(); $r.Add([PSCustomObject]@{ OID = '1'; Data = 'a' }); $r.Add([PSCustomObject]@{ OID = '2'; Data = 'b' }); return , $r.ToArray() }
        @(& $rows).Count | Should Be 2
        @(& $rows)[0].Data | Should Be 'a'
        # カンマを付けると 1 件になってしまう (これを防ぐのが上のテスト)
        @(& $wrapped).Count | Should Be 1
    }
}
