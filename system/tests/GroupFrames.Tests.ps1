# ==============================================================================
# GroupFrames.Tests.ps1 - 構成図のグループの枠を、手で決めた大きさの保存のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 構成図のグループの枠は、端をドラッグして大きさを変えられ、その大きさを config.json の groupFrames に保存します。
# 保存する形は [{ name: "グループ名", x, y, w, h }, ...] の配列です。
# このテストでは、サーバー側の次の点を確かめます。
#   - 画面から届いた枠の値のうち、壊れた値や極端な値を捨てること (ConvertTo-GroupFrameList)
#   - 大文字と小文字だけが違うグループ名 ("Office" と "office") の枠を、別々に保存できること
#   - 前の版の形 ({ "グループ名": {...} }) で保存した config.json も読めること
#   - どの保存の操作でも、config.json から枠の大きさが消えないこと (New-ConfigSaveObject)
#
# 【このテストの範囲】
# Server.ps1 は起動すると監視を始めてしまうので、実行せずに構文として読み、関数だけを取り出して動かします。
# 画面のドラッグの動き (app.js) は、このテストでは確かめていません。
# 画面側の形の変換 (groupFramesFromServer / groupFramesToList) は tests/app-functions.check.js で確かめます。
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
. ([scriptblock]::Create((Get-ServerFunctionText "ConvertTo-GroupFrameList")))
. ([scriptblock]::Create((Get-ServerFunctionText "New-ConfigSaveObject")))

# 結果の配列から、名前が一致する (大文字と小文字まで同じ) 枠を探す
function Find-Frame($list, [string]$name) {
    return @($list | Where-Object { $_.name -ceq $name })[0]
}

Describe "ConvertTo-GroupFrameList (枠の値の確かめ)" {
    It "正しい値はそのまま残し、小数は 1 けたに丸めること" {
        $raw = '[{"name":"T","x":1.234,"y":-20,"w":300.06,"h":200}]' | ConvertFrom-Json
        $result = ConvertTo-GroupFrameList $raw
        $result.Count | Should Be 1
        $result[0].name | Should Be "T"
        $result[0].x | Should Be 1.2
        $result[0].y | Should Be -20
        $result[0].w | Should Be 300.1
        $result[0].h | Should Be 200
    }

    It "幅や高さが 0 以下・数でない・極端に大きい値・名前の無い枠は捨て、ほかの枠は残すこと" {
        $raw = '[{"name":"neg","x":0,"y":0,"w":-5,"h":10},{"name":"zero","x":0,"y":0,"w":10,"h":0},{"name":"text","x":"abc","y":0,"w":10,"h":10},{"name":"huge","x":1e9,"y":0,"w":10,"h":10},{"x":0,"y":0,"w":10,"h":10},{"name":"ok","x":0,"y":0,"w":10,"h":10}]' | ConvertFrom-Json
        $result = ConvertTo-GroupFrameList $raw
        @($result | ForEach-Object { $_.name }) -join "," | Should Be "ok"
    }

    It "空の一覧や値の無いときは、空の配列を返すこと (null にならないこと)" {
        $empty = ConvertTo-GroupFrameList ('[]' | ConvertFrom-Json)
        ($null -eq $empty) | Should Be $false
        $empty.Count | Should Be 0
        (ConvertTo-GroupFrameList $null).Count | Should Be 0
    }

    # 「return ,配列」をやめると、1 つだけのときに配列でなくなり、config.json に配列として書けなくなる
    It "枠が 1 つだけでも、配列のまま返すこと" {
        $result = ConvertTo-GroupFrameList ('[{"name":"Only","x":0,"y":0,"w":10,"h":10}]' | ConvertFrom-Json)
        ($result -is [array]) | Should Be $true
        (@{ groupFrames = $result } | ConvertTo-Json -Depth 5 -Compress) | Should Match '"groupFrames":\['
    }

    It "長すぎるグループ名は捨てること" {
        $raw = @(@{ name = ("a" * 101); x = 0; y = 0; w = 10; h = 10 })
        (ConvertTo-GroupFrameList $raw).Count | Should Be 0
    }

    # 以前は { "Office": {...}, "office": {...} } の形で送っていて、PowerShell 5.1 が読めずに 400 になっていた
    It "大文字と小文字だけが違うグループ名の枠を、別々に残すこと" {
        $body = '{"frames":[{"name":"Office","x":0,"y":0,"w":100,"h":50},{"name":"office","x":500,"y":0,"w":200,"h":80}]}'
        $payload = $body | ConvertFrom-Json
        $result = ConvertTo-GroupFrameList $payload.frames
        $result.Count | Should Be 2
        (Find-Frame $result "Office").w | Should Be 100
        (Find-Frame $result "office").w | Should Be 200
    }

    It "大文字と小文字だけが違う 2 つの枠を config.json に書いても、読み直せること" {
        $list = ConvertTo-GroupFrameList @(@{ name = "Office"; x = 0; y = 0; w = 100; h = 50 }, @{ name = "office"; x = 1; y = 1; w = 200; h = 80 })
        $json = @{ groupFrames = $list } | ConvertTo-Json -Depth 5
        $reread = ConvertTo-GroupFrameList ($json | ConvertFrom-Json).groupFrames
        $reread.Count | Should Be 2
        (Find-Frame $reread "office").h | Should Be 80
    }

    It "同じ名前 (大文字と小文字まで同じ) が 2 つあるときは、最初の 1 つを使うこと" {
        $result = ConvertTo-GroupFrameList @(@{ name = "G"; x = 0; y = 0; w = 10; h = 10 }, @{ name = "G"; x = 0; y = 0; w = 99; h = 99 })
        $result.Count | Should Be 1
        $result[0].w | Should Be 10
    }

    It "前の版の形 (グループ名をキーにしたもの) の config.json も読めること" {
        $old = '{"T":{"x":1,"y":2,"w":300,"h":200}}' | ConvertFrom-Json
        $result = ConvertTo-GroupFrameList $old
        $result.Count | Should Be 1
        $result[0].name | Should Be "T"
        $result[0].w | Should Be 300
        # ハッシュテーブルで渡されたときも同じように読めること
        (ConvertTo-GroupFrameList @{ "G" = @{ x = 5; y = 6; w = 7; h = 8 } })[0].h | Should Be 8
    }
}

Describe "config.json に書く内容 (New-ConfigSaveObject)" {
    It "枠の大きさ (groupFrames) を含めること" {
        $syncHash = @{ GroupFrames = @(@{ name = "T"; x = 1; y = 2; w = 3; h = 4 }); PollInterval = 1000 }
        $obj = New-ConfigSaveObject
        @($obj.groupFrames)[0].w | Should Be 3
        $obj.pollInterval | Should Be 1000
    }

    # 設定の画面の保存 (POST /api/config) が別の項目一覧を作ると、保存のたびに枠の大きさが消える。
    # バックアップからの復元と控えへの巻き戻しも、届いた内容そのものを書くと、古いバックアップに無い枠の大きさが
    # ファイルから消える (画面には残るので、再起動すると枠が消えていた)。
    # 4 つの API が同じ関数で config.json を書いていることを、API ごとにソースの文字で確かめる
    It "設定の保存・枠の保存・バックアップからの復元・控えへの巻き戻しが、New-ConfigSaveObject で config.json を書くこと" {
        $settings = [System.IO.File]::ReadAllText((Join-Path $systemDir "api\Settings.ps1"), [System.Text.Encoding]::UTF8)
        foreach ($path in @("/api/config", "/api/topology/group-frames", "/api/config/import", "/api/snapshots/restore")) {
            # API 1 つ分 (Register-ApiRoute の行から、次の Register-ApiRoute の手前まで) を取り出す
            $start = [regex]::Match($settings, '(?m)^Register-ApiRoute "POST" "' + [regex]::Escape($path) + '" \{')
            $start.Success | Should Be $true
            $rest = $settings.Substring($start.Index + $start.Length)
            $next = [regex]::Match($rest, '(?m)^Register-ApiRoute ')
            $routeText = if ($next.Success) { $rest.Substring(0, $next.Index) } else { $rest }
            "${path}: $([regex]::IsMatch($routeText, 'Save-ConfigJsonSafely \(New-ConfigSaveObject\)'))" | Should Be "${path}: True"
        }
        # 届いた内容 ($cfg) をそのまま書く形に戻っていないこと
        $settings | Should Not Match 'Save-ConfigJsonSafely \$cfg'
        $settings | Should Not Match '\$configObj = @\{'
    }

    It "起動時の読み込みと枠の保存の API が、同じ確かめ (ConvertTo-GroupFrameList) を通すこと" {
        Get-ServerFunctionText "Import-ConfigToSyncHash" | Should Match 'GroupFrames = ConvertTo-GroupFrameList \$savedConfig\.groupFrames'
        $settings = [System.IO.File]::ReadAllText((Join-Path $systemDir "api\Settings.ps1"), [System.Text.Encoding]::UTF8)
        $settings | Should Match 'GroupFrames = ConvertTo-GroupFrameList \$payload\.frames'
    }
}
