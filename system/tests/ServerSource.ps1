# ==============================================================================
# ServerSource.ps1 - サーバーのソースを読んで確かめるテスト用の部品
# ==============================================================================
# 【初心者向けの簡単な解説】
# API の処理は Server.ps1 から system\api\*.ps1 へ分けました。ソースの文字を探して確かめるテストが
# Server.ps1 だけを読むと、移した処理が見つからなくなります。ここでは両方をまとめて読む関数を用意します。
#
# 【使い方】
# テストのファイルの先頭で、このファイルを「.」で読み込みます。
#   . (Join-Path $systemDir "tests\ServerSource.ps1")
#   $serverCode = Get-ServerSourceText -SystemDir $systemDir
#   $routeCode = Get-ApiRouteText -SystemDir $systemDir -Path "/api/devices/bulk-action"
#
# 【変更するときの注意】
# ファイル名が *.Tests.ps1 ではないので、テストとしては実行されません。
# ==============================================================================

# Server.ps1 と system\api\*.ps1 の中身を、1 つの文字列につなげて返す
# 「この書き方をどこにも使っていないこと」を確かめるテストに使う (どちらのファイルにあっても見つかるように)
function Get-ServerSourceText {
    param([Parameter(Mandatory = $true)][string]$SystemDir)
    $files = @((Join-Path $SystemDir "Server.ps1")) + @(Get-ChildItem -LiteralPath (Join-Path $SystemDir "api") -Filter "*.ps1" -File | Sort-Object Name | ForEach-Object { $_.FullName })
    return (($files | ForEach-Object { [System.IO.File]::ReadAllText($_, [System.Text.Encoding]::UTF8) }) -join "`n")
}

# API 1 つ分の処理の文字列を返す (Register-ApiRoute の行から、次の Register-ApiRoute の手前まで)
# 見つからないときは例外にする (テストが「何も見つからないので問題なし」と誤って通るのを防ぐため)
function Get-ApiRouteText {
    param(
        [Parameter(Mandatory = $true)][string]$SystemDir,
        [Parameter(Mandatory = $true)][string]$Path
    )
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $SystemDir "api") -Filter "*.ps1" -File)) {
        $text = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
        $match = [regex]::Match($text, '(?m)^Register-ApiRoute "(?:\w+|\*)" "' + [regex]::Escape($Path) + '" \{')
        if (-not $match.Success) { continue }
        $next = [regex]::Match($text.Substring($match.Index + $match.Length), '(?m)^Register-ApiRoute ')
        $length = if ($next.Success) { $match.Length + $next.Index } else { $text.Length - $match.Index }
        return $text.Substring($match.Index, $length)
    }
    throw "API route '$Path' was not found in system\api."
}
