# ==============================================================================
# api\Hubs.ps1 - IP アドレスのない機器 (スイッチングハブ・PoE ハブ) の登録・編集・削除
# ==============================================================================
# 【初心者向けの簡単な解説】
# 構成図に「通り道の機器」として載せる、IP アドレスを持たないハブを扱う API です。
# ハブは Ping で見張らず、構成図に表示するのと、ほかの機器の親 (上流) として使うだけです。
# 画面 (機器の管理の画面と、構成図の編集の欄) から呼ばれます。一覧の読み出しは GET /api/devices の hubs で行います。
#
# Server.ps1 が起動時にこのファイルを読み込み、Register-ApiRoute で「HTTP の種類と URL」と処理を結び付けます。
#
# 【処理の中で使えるもの】
# 各処理は Server.ps1 の受付のループの中で、ループと同じ場所 (スコープ) で実行されます。そのため次のものをそのまま使えます。
#   $request / $response (要求と応答)、$syncHash (監視の共有データ)、$ReportsDir (記録のフォルダ)、
#   Server.ps1 とモジュールの関数 (ハブの確かめと保存は Server.ps1 の「IP アドレスのない機器」の関数を使う)
# continue を書くと、そこで処理を終えて次の要求の受付へ進みます (応答を返したあとに使います)。
#
# 【変更するときの注意】
# - $PSScriptRoot は使わないでください。このファイルの場所 (system\api) になります。
# - ハブの一覧 ($syncHash.Hubs) は、項目を直接書き換えず、Set-HubList で丸ごと入れ替えてください
#   (Ping のループが別のスレッドで読んでいるため)。Set-HubList が config.json への保存もします。
# - 保存に失敗しても、動作中の一覧は新しいままです (画面と合わせるため)。その場合は 500 で知らせ、再起動すると元に戻ります。
# - 変数の名前は、受付のループの変数 ($port など) とぶつからないよう、hub で始まる名前にしています。
# ==============================================================================

Register-ApiRoute "POST" "/api/hub" {
    # 【ハブの登録】
    # 入力: { name, kind ("switch" / "poe" / "poeplus"), ports (1〜256。空なら決めない), group,
    #        connectedTo (親の IP かハブの id を「,」区切りで 2 つまで), memo }
    # 結果: 成功なら { status: "success", hub: 登録したハブ }
    #       / 入力に問題があれば 400 { error: 理由 } (親にしたハブのポートに空きが無いときも) / 登録が 200 台に達していれば 400
    #       / config.json に保存できなければ 500 (動作中は登録済み。再起動すると消える)
    $hubPayload = try { Read-JsonRequestBody $request } catch { $null }
    $hubProblem = Get-HubRecordProblem -Payload $hubPayload
    if (-not $hubProblem -and @($syncHash.Hubs).Count -ge 200) {
        $hubProblem = "IP のない機器は 200 台まで登録できます。使っていないものを消してから登録してください"
    }
    if ($hubProblem) {
        Write-JsonResponse $response @{ status = "error"; error = $hubProblem } 400
        continue
    }
    $hubRecord = New-HubRecord -Payload $hubPayload -Id (New-HubId)
    $hubSaved = Set-HubList -Hubs (@($syncHash.Hubs) + @($hubRecord))
    Log-Audit -action "HUB_ADD" -target $hubRecord.id -details "IP-less hub '$($hubRecord.name)' ($($hubRecord.kind)) added" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
    if ($hubSaved) {
        Write-JsonResponse $response @{ status = "success"; hub = $hubRecord }
    }
    else {
        Write-JsonResponse $response @{ status = "error"; error = "登録しましたが、config.json に保存できませんでした。再起動すると消えます。詳しくは system\debug.log を確認してください。" } 500
    }
}

Register-ApiRoute "POST" "/api/hub/edit" {
    # 【ハブの編集】
    # 入力: { id, name, kind, ports, group, connectedTo, memo }  (送った内容で置き換える。送らなかった項目は空になるので、画面からは全部を送ること)
    # 結果: 成功なら { status: "success", hub } / id が無いとき 400 / 見つからないとき 404 / 入力に問題があれば 400 / 保存に失敗したら 500
    #   ポート数を、今つながっている線の数 (上と下の合計) より少なくすると 400 (Get-HubRecordProblem)
    # 構成図の位置は引き継ぐ。ただしグループを変えたときは位置を消す (機器の編集と同じ決まり。新しいグループの近くに置き直されるように)
    $hubPayload = try { Read-JsonRequestBody $request } catch { $null }
    $hubId = if ($null -ne $hubPayload) { ([string]$hubPayload.id).Trim() } else { '' }
    if (-not (Test-HubId $hubId)) {
        Write-JsonResponse $response @{ status = "error"; error = "id がありません" } 400
        continue
    }
    $hubCurrent = @($syncHash.Hubs | Where-Object { $null -ne $_ -and $_.id -ceq $hubId }) | Select-Object -First 1
    if ($null -eq $hubCurrent) {
        Write-JsonResponse $response @{ status = "error"; error = "この機器は見つかりません (消された可能性があります)。画面を開き直してください" } 404
        continue
    }
    $hubProblem = Get-HubRecordProblem -Payload $hubPayload -SelfId $hubId
    if ($hubProblem) {
        Write-JsonResponse $response @{ status = "error"; error = $hubProblem } 400
        continue
    }
    $hubGroupChanged = (([string]$hubPayload.group).Trim() -cne [string]$hubCurrent.group)
    $hubRecord = if ($hubGroupChanged) {
        New-HubRecord -Payload $hubPayload -Id $hubId
    }
    else {
        New-HubRecord -Payload $hubPayload -Id $hubId -X $hubCurrent.x -Y $hubCurrent.y
    }
    # 並び順はそのまま、このハブだけを差し替えた一覧を作る
    $hubNewList = foreach ($h in @($syncHash.Hubs)) {
        if ($null -eq $h) { continue }
        if ($h.id -ceq $hubId) { $hubRecord } else { $h }
    }
    $hubSaved = Set-HubList -Hubs @($hubNewList)
    Log-Audit -action "HUB_EDIT" -target $hubId -details "IP-less hub '$($hubRecord.name)' ($($hubRecord.kind)) updated" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
    if ($hubSaved) {
        Write-JsonResponse $response @{ status = "success"; hub = $hubRecord }
    }
    else {
        Write-JsonResponse $response @{ status = "error"; error = "変更しましたが、config.json に保存できませんでした。再起動すると元に戻ります。詳しくは system\debug.log を確認してください。" } 500
    }
}

Register-ApiRoute "POST" "/api/hub/delete" {
    # 【ハブの削除】
    # 入力: { id }
    # 結果: 成功なら { status: "success" } / id が無いとき 400 / 見つからないとき 404 / 保存に失敗したら 500
    # 消したハブを親にしていた機器とハブからは、その親を外す (残ると、構成図で存在しない親を指し続ける)。
    #   機器の親は devices.json、ハブの親は config.json に保存する。
    #   親を外された機器は、ハブの上の機器に自動ではつなぎ直さない (どこにつながっているかは利用者にしかわからないため)
    $hubPayload = try { Read-JsonRequestBody $request } catch { $null }
    $hubId = if ($null -ne $hubPayload) { ([string]$hubPayload.id).Trim() } else { '' }
    if (-not (Test-HubId $hubId)) {
        Write-JsonResponse $response @{ status = "error"; error = "id がありません" } 400
        continue
    }
    $hubCurrent = @($syncHash.Hubs | Where-Object { $null -ne $_ -and $_.id -ceq $hubId }) | Select-Object -First 1
    if ($null -eq $hubCurrent) {
        Write-JsonResponse $response @{ status = "error"; error = "この機器は見つかりません (すでに消されている可能性があります)" } 404
        continue
    }

    # 1. 機器の親から外す (機器の表を書き換えるので、ほかの処理と同じ鍵を取る)
    [System.Threading.Monitor]::Enter($syncHash.DevicesLock)
    try {
        $hubDeviceChanged = $false
        foreach ($ctKey in @(Get-SyncTableKeys $syncHash.ConnectedTo)) {
            $parts = Split-HubParentList ([string]$syncHash.ConnectedTo[$ctKey])
            if ($parts -ccontains $hubId) {
                $syncHash.ConnectedTo[$ctKey] = (@($parts | Where-Object { $_ -cne $hubId }) -join ',')
                $hubDeviceChanged = $true
            }
        }
        if ($hubDeviceChanged) { Save-DevicesJson }
    }
    finally {
        [System.Threading.Monitor]::Exit($syncHash.DevicesLock)
    }

    # 2. ハブの一覧から消し、ほかのハブの親からも外す (1 回の入れ替えで保存する)
    $hubNewList = foreach ($h in @($syncHash.Hubs)) {
        if ($null -eq $h -or $h.id -ceq $hubId) { continue }
        $parts = Split-HubParentList ([string]$h.connectedTo)
        if ($parts -ccontains $hubId) {
            $copy = @{}
            foreach ($k in $h.Keys) { $copy[$k] = $h[$k] }
            $copy.connectedTo = (@($parts | Where-Object { $_ -cne $hubId }) -join ',')
            $copy
        }
        else { $h }
    }
    $hubSaved = Set-HubList -Hubs @($hubNewList)
    Log-Audit -action "HUB_DELETE" -target $hubId -details "IP-less hub '$($hubCurrent.name)' deleted" -clientIp $request.RemoteEndPoint.Address.ToString() -reportsDirectory $ReportsDir
    if ($hubSaved) {
        Write-JsonResponse $response @{ status = "success" }
    }
    else {
        Write-JsonResponse $response @{ status = "error"; error = "削除しましたが、config.json に保存できませんでした。再起動すると元に戻ります。詳しくは system\debug.log を確認してください。" } 500
    }
}
