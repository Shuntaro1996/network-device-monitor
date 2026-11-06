# ==============================================================================
# HttpResponse.psm1 - 画面 (ブラウザ) との受け渡しの部品
# ==============================================================================
# 【初心者向けの簡単な解説】
# サーバーが画面から受け取るデータと、画面へ返すデータの形をそろえるための部品です。
#   - Read-JsonRequestBody: 画面から送られてきた本文 (JSON) を読み、PowerShell のデータにする
#   - Write-JsonResponse: データを JSON にして返し、接続を閉じる
#   - Get-MimeType: ファイルの拡張子から、ブラウザへ伝える「ファイルの種類」を決める
#
# 【変更するときの注意】
# - Write-JsonResponse は、時間のかかる API の別スレッド (Start-BackgroundScript) でも使います。
#   Server.ps1 がこの関数の中身を別スレッドへ写しているので、ほかのモジュールの関数を呼ばないでください。
# - 以前は Server.ps1 にも同じ名前の関数があり、こちらを上書きしていました (JSON にする深さなどが違っていた)。
#   今はここだけが使われます。Server.ps1 に同じ名前の関数を作り直さないでください。
# ==============================================================================

function Read-JsonRequestBody {
    <#
    .SYNOPSIS
        画面から送られてきた要求の本文を UTF-8 で読み、JSON として PowerShell のデータに変換します。
    .OUTPUTS
        変換したデータ。本文が空のときは $null。本文が JSON でないときは例外になります
        (受付のループが 500 として返すので、呼び出し側で特別な処理は要りません)。
    .NOTES
        なぜ 1 か所にまとめたか: 以前は API ごとに同じ 3 行 (読む → 文字列にする → 変換する) が 20 か所ほど並んでいました。
        本文をそのまま使う API (ファイルに保存するもの・空の本文を許すもの) は、この関数を使わずに読んでいます。
        配列で届いた本文 (例: 機器の一括登録) は、1 件でも配列のまま返します (「,」はそのための書き方)。
        本文は 1 回しか読めないので、同じ要求で 2 回呼ばないでください。
    #>
    param([Parameter(Mandatory = $true)]$Request)
    $reader = New-Object System.IO.StreamReader($Request.InputStream, [System.Text.Encoding]::UTF8)
    $body = $reader.ReadToEnd()
    return , ($body | ConvertFrom-Json)
}

function Write-JsonResponse {
    <#
    .SYNOPSIS
        データを JSON にして HTTP の応答として送り、接続を閉じます。
    .NOTES
        相手が先に切断していても処理を止めないよう、失敗は例外にしません。
        この関数のあとは同じ応答に書き込めないので、呼び出し側はすぐに処理を終えてください。
        深さ (-Depth 10) を浅くすると、入れ子の深いデータ (機器の状態のポートごとのエラー数など) が文字列に化けます。
    #>
    param(
        $response,
        $data,
        [int]$statusCode = 200
    )
    try {
        $json = $data | ConvertTo-Json -Depth 10 -Compress
        $buffer = [System.Text.Encoding]::UTF8.GetBytes($json)
        $response.ContentType = "application/json; charset=utf-8"
        $response.StatusCode = $statusCode
        $response.ContentLength64 = $buffer.Length
        $response.OutputStream.Write($buffer, 0, $buffer.Length)
        $response.Close()
    } catch {
        try { $response.Close() } catch {}
    }
}

function Get-MimeType {
    # 拡張子 (".html" など) から、ブラウザへ伝えるファイルの種類を返す。知らない拡張子はダウンロード扱いにする
    # 応答に nosniff を付けているので、.js や .css の種類が違うとブラウザが読み込みを拒否する
    # 文字コードも HTTP ヘッダーで明示する (index.html は冒頭の長い解説コメントにより <meta charset> が
    # 先頭 1024 バイトより後ろにあり、ブラウザによっては文字コードの推定や再読み込みが起きていたため)
    param([string]$ext)
    switch ($ext.ToLower()) {
        ".html" { "text/html; charset=utf-8" }
        ".css"  { "text/css; charset=utf-8" }
        ".js"   { "application/javascript; charset=utf-8" }
        ".json" { "application/json; charset=utf-8" }
        ".png"  { "image/png" }
        ".jpg"  { "image/jpeg" }
        ".jpeg" { "image/jpeg" }
        ".ico"  { "image/x-icon" }
        ".svg"  { "image/svg+xml" }
        ".txt"  { "text/plain; charset=utf-8" }
        ".csv"  { "text/csv; charset=shift_jis" }
        default { "application/octet-stream" }
    }
}

Export-ModuleMember -Function Read-JsonRequestBody, Write-JsonResponse, Get-MimeType
