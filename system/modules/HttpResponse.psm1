# ==============================================================================
# HttpResponse.psm1 - 逕ｻ髱｢ (繝悶Λ繧ｦ繧ｶ) 縺ｸ縺ｮ蠢懃ｭ斐・菴懊ｊ譁ｹ
# ==============================================================================
# 縲仙・蠢・・髄縺代・邁｡蜊倥↑隗｣隱ｬ縲・# 繧ｵ繝ｼ繝舌・縺檎判髱｢縺ｸ霑斐☆繝・・繧ｿ縺ｮ蠖｢繧偵◎繧阪∴繧九◆繧√・驛ｨ蜩√〒縺吶・#   - Write-JsonResponse: 繝・・繧ｿ繧・JSON 縺ｫ縺励※霑斐＠縲∵磁邯壹ｒ髢峨§繧・#   - Get-MimeType: 繝輔ぃ繧､繝ｫ縺ｮ諡｡蠑ｵ蟄舌°繧峨√ヶ繝ｩ繧ｦ繧ｶ縺ｸ莨昴∴繧九後ヵ繧｡繧､繝ｫ縺ｮ遞ｮ鬘槭阪ｒ豎ｺ繧√ｋ
#
# 縲仙､画峩縺吶ｋ縺ｨ縺阪・豕ｨ諢上・# - Write-JsonResponse 縺ｯ譎る俣縺ｮ縺九°繧・API 縺ｮ蛻･繧ｹ繝ｬ繝・ラ () 縺ｧ繧ゆｽｿ縺・∪縺吶・#   Server.ps1 縺後％縺ｮ髢｢謨ｰ縺ｮ荳ｭ霄ｫ繧貞挨繧ｹ繝ｬ繝・ラ縺ｸ蜀吶＠縺ｦ縺・ｋ縺ｮ縺ｧ縲√⊇縺九・繝｢繧ｸ繝･繝ｼ繝ｫ縺ｮ髢｢謨ｰ繧貞他縺ｰ縺ｪ縺・〒縺上□縺輔＞縲・# ==============================================================================

function Write-JsonResponse {
    <#
    .SYNOPSIS
        データを JSON にして HTTP の応答として送り、接続を閉じます。
    .NOTES
        相手が先に切断していても処理を止めないよう、失敗は例外にしません。
        この関数のあとは同じ応答に書き込めないので、呼び出し側はすぐに処理を終えてください。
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

Export-ModuleMember -Function Write-JsonResponse, Get-MimeType
