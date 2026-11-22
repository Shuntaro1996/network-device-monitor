# ==============================================================================
# GroupFrames.Tests.ps1 - 構成図のグループの枠を、手で決めた大きさの保存のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 構成図のグループの枠は、端をドラッグして大きさを変えられ、その大きさを config.json の groupFrames に保存します。
# このテストでは、サーバー側の次の 2 点を確かめます。
#   - 画面から届いた枠の値のうち、壊れた値や極端な値を捨てること (ConvertTo-GroupFrameTable)
#   - どの保存の操作でも、config.json から枠の大きさが消えないこと (New-ConfigSaveObject)
#
# 【このテストの範囲】
# Server.ps1 は起動すると監視を始めてしまうので、実行せずに構文として読み、2 つの関数だけを取り出して動かします。
# 画面のドラッグの動き (app.js) は、このテストでは確かめていません。
#
# 【変更するときの注意】
# - 関数の名前を変えたら、下の Get-ServerFunctionText の呼び出しも直してください。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
$serverPath = Join-Path $systemDir "Server.ps1"

# Server.ps1 から、指定した名前の関数の定義の文字 (function 名前 { ... }) を取り出す
function Get-ServerFunctionText([string]$Name) {
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($serverPath, [ref]$tokens, [ref]$errors)
    $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true)
    if ($null -eq $fn) { throw "Server.ps1 に $Name が見つかりません" }
    return $fn.Extent.Text
}

# 取り出した関数を、このテストの中で使えるように定義する
. ([scriptblock]::Create((Get-ServerFunctionText "ConvertTo-GroupFrameTable")))
. ([scriptblock]::Create((Get-ServerFunctionText "New-ConfigSaveObject")))

Describe "ConvertTo-GroupFrameTable (枠の値の確かめ)" {
    It "正しい値はそのまま残し、小数は 1 けたに丸めること" {
        $raw = '{"T":{"x":1.234,"y":-20,"w":300.06,"h":200}}' | ConvertFrom-Json
        $result = ConvertTo-GroupFrameTable $raw
        $result.Count | Should Be 1
        $result["T"].x | Should Be 1.2
        $result["T"].y | Should Be -20
        $result["T"].w | Should Be 300.1
        $result["T"].h | Should Be 200
    }

    It "幅や高さが 0 以下・数でない・極端に大きい値の枠は捨て、ほかの枠は残すこと" {
        $raw = '{"neg":{"x":0,"y":0,"w":-5,"h":10},"zero":{"x":0,"y":0,"w":10,"h":0},"text":{"x":"abc","y":0,"w":10,"h":10},"huge":{"x":1e9,"y":0,"w":10,"h":10},"ok":{"x":0,"y":0,"w":10,"h":10}}' | ConvertFrom-Json
        $result = ConvertTo-GroupFrameTable $raw
        @($result.Keys) -join "," | Should Be "ok"
    }

    It "空の一覧や値の無いときは、空の表を返すこと" {
        (ConvertTo-GroupFrameTable ('{}' | ConvertFrom-Json)).Count | Should Be 0
        (ConvertTo-GroupFrameTable $null).Count | Should Be 0
    }

    It "長すぎるグループ名は捨てること" {
        $raw = @{ ("a" * 101) = @{ x = 0; y = 0; w = 10; h = 10 } }
        (ConvertTo-GroupFrameTable $raw).Count | Should Be 0
    }

    It "ハッシュテーブル (起動時以外の呼び出し) でも同じように読めること" {
        $result = ConvertTo-GroupFrameTable @{ "G" = @{ x = 5; y = 6; w = 7; h = 8 } }
        $result["G"].h | Should Be 8
    }
}

Describe "config.json に書く内容 (New-ConfigSaveObject)" {
    It "枠の大きさ (groupFrames) を含めること" {
        $syncHash = @{ GroupFrames = @{ "T" = @{ x = 1; y = 2; w = 3; h = 4 } }; PollInterval = 1000 }
        $obj = New-ConfigSaveObject
        $obj.groupFrames["T"].w | Should Be 3
        $obj.pollInterval | Should Be 1000
    }

    # 設定の画面の保存 (POST /api/config) が別の項目一覧を作ると、保存のたびに枠の大きさが消える。
    # 同じ関数を使っていることを、ソースの文字で確かめる
    It "設定の保存と枠の保存の両方が、New-ConfigSaveObject で config.json を書くこと" {
        $settings = [System.IO.File]::ReadAllText((Join-Path $systemDir "api\Settings.ps1"), [System.Text.Encoding]::UTF8)
        ([regex]::Matches($settings, 'Save-ConfigJsonSafely \(New-ConfigSaveObject\)')).Count | Should Be 2
        $settings | Should Not Match '\$configObj = @\{'
    }

    It "起動時の読み込みで、config.json の groupFrames を読むこと" {
        Get-ServerFunctionText "Import-ConfigToSyncHash" | Should Match 'GroupFrames = ConvertTo-GroupFrameTable \$savedConfig\.groupFrames'
    }
}
