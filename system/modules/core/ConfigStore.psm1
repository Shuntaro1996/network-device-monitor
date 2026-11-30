# ==============================================================================
# ConfigStore.psm1 - 設定ファイル (devices.json / config.json) の保存と控え
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器の一覧と設定のファイルを、壊さずに保存するための部品です。
#   1. 機器一覧の保存 (Save-DevicesJson): パスワードを暗号化し、書き込みの途中で止まっても壊れない方法で保存する
#   2. 自動の控え (スナップショット): 保存の前に今のファイルを system\backups へ控え、最新 5 世代を残す
#   3. 控えからの復元
#
# 【このモジュールの範囲】
# ファイルの読み書きだけです。復元した設定を動作中の監視へ反映する処理は Server.ps1 にあります。
#
# 【変更するときの注意】
# - パスワードの暗号化は Secrets.psm1 を使います。このファイルの先頭で読み込んでいるので、外さないでください
#   (機器の MAC 取得などの別スレッドは、このモジュールだけを読み込んで保存します)。
# - テストは tests/DeviceSave.Tests.ps1、tests/ConfigSave.Tests.ps1、tests/Monitor.Tests.ps1 です。
# ==============================================================================

# パスワードの暗号化 (Protect-SecretString) に使う。-Global を付けないのは、読み込んだ側の関数を増やさないため
# Secrets.psm1 はこのファイルと同じ modules\core にある
Import-Module (Join-Path $PSScriptRoot "Secrets.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
function Save-DevicesJson {
    <#
    .SYNOPSIS
        同期Hashtableの最新デバイス設定を devices.json へ安全に保存します（排他ロック・バックアップ・アトミック書き込み対応）。
    .DESCRIPTION
        一時ファイルへ書いてから置き換えるので、書き込みの途中で止まっても devices.json が壊れません。
        置き換える前に、今のファイルをスナップショットとして控えます。パスワードは暗号化して保存します。
    .PARAMETER Routine
        機器のドラッグや自動検出のような頻繁な保存で指定します。スナップショットを 1 分に 1 回に間引きます。
        それ以外 (追加・編集・削除・インポートなど) は、元に戻せるよう必ずスナップショットを取ります。
    .OUTPUTS
        保存できたら $true、できなければ $false。次のときは保存せず、今のファイルをそのまま残します。
        - 起動時に devices.json を読めなかったとき ($syncHash.DevicesLoadFailed)。空の一覧で上書きして機器が全部消えるのを防ぎます。
        - パスワードを暗号化できなかったとき。平文で保存するのを防ぎます。
    .NOTES
        保存の処理はこの関数の 1 か所だけです。Server.ps1 の Save-DevicesJson は、この関数を呼ぶだけの入口です。
        【変更するときの注意】devices.json に項目を増やすときは、下の $d に追加し、
        Server.ps1 の読み込み (Import のところ) にも追加してください。
        リモート設定 (remote) は項目を選ばずそのまま保存するので、追加は不要です。
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [Alias("Sync")]
        [object]$syncHash = $null,

        [Parameter(Mandatory = $false, Position = 1)]
        [Alias("Path")]
        [object]$filePath = "",

        [switch]$Routine
    )

    # 引数の順序・型への柔軟対応 (Save-DevicesJson $syncHash または Save-DevicesJson $filePath または 順序逆)
    if ($syncHash -is [string] -and ($filePath -is [hashtable] -or $null -eq $filePath -or [string]::IsNullOrWhiteSpace($filePath))) {
        if ($filePath -is [hashtable]) {
            $temp = $syncHash
            $syncHash = $filePath
            $filePath = $temp
        } else {
            $filePath = [string]$syncHash
            $syncHash = $null
        }
    }

    # 引数未指定時のフォールバック ($global:syncHash, $script:syncHash, 呼び出し元スコープ)
    if ($null -eq $syncHash) {
        if (Get-Variable -Name "syncHash" -Scope Global -ErrorAction SilentlyContinue) {
            $syncHash = (Get-Variable -Name "syncHash" -Scope Global).Value
        } elseif (Get-Variable -Name "syncHash" -Scope Script -ErrorAction SilentlyContinue) {
            $syncHash = (Get-Variable -Name "syncHash" -Scope Script).Value
        } elseif (Get-Variable -Name "syncHash" -Scope 1 -ErrorAction SilentlyContinue) {
            $syncHash = (Get-Variable -Name "syncHash" -Scope 1).Value
        }
    }

    if ($null -eq $syncHash) {
        Write-Warning "Save-DevicesJson: syncHash is null."
        return $false
    }

    if ($syncHash.DevicesLoadFailed) {
        if ($syncHash.PSScriptRoot) {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Save-DevicesJson skipped: devices.json could not be loaded at startup`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return $false
    }

    $filePath = [string]$filePath
    if ([string]::IsNullOrWhiteSpace($filePath)) {
        if ($syncHash.PSScriptRoot) {
            $filePath = Join-Path $syncHash.PSScriptRoot "devices.json"
        } elseif ($PSScriptRoot) {
            # devices.json は system フォルダにある。このファイルは system\modules\core にあるので 2 つ上になる
            $filePath = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) "devices.json"
        } else {
            $filePath = "devices.json"
        }
    }

    $lockObj = if ($syncHash -and $syncHash.DevicesLock) { $syncHash.DevicesLock } else { $null }
    $hasLock = $false
    if ($null -ne $lockObj) {
        [System.Threading.Monitor]::Enter($lockObj)
        $hasLock = $true
    }

    try {
        $devList = if ($syncHash -and $syncHash.Devices) { $syncHash.Devices } else { @() }
        $outList = [System.Collections.Generic.List[object]]::new()
        foreach ($ip in $devList) {
            # パスワードは保存時に自動暗号化 (Protect-SecretString は暗号化済みの値をそのまま返すので、二重に暗号化されない)
            $rawAuthPass = if ($syncHash.SnmpAuthPass -and $syncHash.SnmpAuthPass.ContainsKey($ip)) { $syncHash.SnmpAuthPass[$ip] } else { "" }
            $rawPrivPass = if ($syncHash.SnmpPrivPass -and $syncHash.SnmpPrivPass.ContainsKey($ip)) { $syncHash.SnmpPrivPass[$ip] } else { "" }
            $rawObrPass = if ($syncHash.ObrPassword -and $syncHash.ObrPassword.ContainsKey($ip)) { [string]$syncHash.ObrPassword[$ip] } else { "" }
            $encAuthPass = if ($rawAuthPass) { Protect-SecretString $rawAuthPass } else { "" }
            $encPrivPass = if ($rawPrivPass) { Protect-SecretString $rawPrivPass } else { "" }
            $encObrPass = if ($rawObrPass) { Protect-SecretString $rawObrPass } else { "" }

            # 実行時キー（Image, IsMonitored, X, Y）の統一とフォールバック
            $img = if ($syncHash.Image -and $syncHash.Image.ContainsKey($ip)) { $syncHash.Image[$ip] }
                   elseif ($syncHash.DeviceImage -and $syncHash.DeviceImage.ContainsKey($ip)) { $syncHash.DeviceImage[$ip] }
                   else { "" }

            $monitored = if ($syncHash.IsMonitored -and $syncHash.IsMonitored.ContainsKey($ip)) { [bool]$syncHash.IsMonitored[$ip] }
                         elseif ($syncHash.Enabled -and $syncHash.Enabled.ContainsKey($ip)) { [bool]$syncHash.Enabled[$ip] }
                         else { $true }

            $posX = if ($syncHash.X -and $syncHash.X.ContainsKey($ip)) { $syncHash.X[$ip] }
                    elseif ($syncHash.TopoX -and $syncHash.TopoX.ContainsKey($ip)) { $syncHash.TopoX[$ip] }
                    else { $null }

            $posY = if ($syncHash.Y -and $syncHash.Y.ContainsKey($ip)) { $syncHash.Y[$ip] }
                    elseif ($syncHash.TopoY -and $syncHash.TopoY.ContainsKey($ip)) { $syncHash.TopoY[$ip] }
                    else { $null }

            $d = @{
                ip            = $ip
                name          = if ($syncHash.DeviceName -and $syncHash.DeviceName.ContainsKey($ip)) { $syncHash.DeviceName[$ip] } else { $ip }
                community     = if ($syncHash.Community -and $syncHash.Community.ContainsKey($ip)) { $syncHash.Community[$ip] } else { "public" }
                enabled       = $monitored
                group         = if ($syncHash.Group -and $syncHash.Group.ContainsKey($ip)) { $syncHash.Group[$ip] } else { "" }
                image         = $img
                connectedTo   = if ($syncHash.ConnectedTo -and $syncHash.ConnectedTo.ContainsKey($ip)) { $syncHash.ConnectedTo[$ip] } else { "" }
                # 構成図の線に出す、最初の親の機器のポート番号 (ifIndex)。画面で手動で選んだときだけ値が入り、空なら自動
                uplinkPort    = if ($syncHash.UplinkPort -and $syncHash.UplinkPort.ContainsKey($ip)) { [string]$syncHash.UplinkPort[$ip] } else { "" }
                x             = $posX
                y             = $posY
                mac           = if ($syncHash.Mac -and $syncHash.Mac.ContainsKey($ip)) { $syncHash.Mac[$ip] } else { "" }
                vendorContact = if ($syncHash.VendorContact -and $syncHash.VendorContact.ContainsKey($ip)) { $syncHash.VendorContact[$ip] } else { "" }
                deviceType    = if ($syncHash.DeviceType -and $syncHash.DeviceType.ContainsKey($ip)) { $syncHash.DeviceType[$ip] } else { "network" }
                webUrl        = if ($syncHash.WebUrl -and $syncHash.WebUrl.ContainsKey($ip)) { $syncHash.WebUrl[$ip] } else { "" }
                checkType     = if ($syncHash.CheckType -and $syncHash.CheckType.ContainsKey($ip)) { $syncHash.CheckType[$ip] } else { "icmp" }
                port          = if ($syncHash.Port -and $syncHash.Port.ContainsKey($ip)) { $syncHash.Port[$ip] } else { 0 }
                snmpVersion   = if ($syncHash.SnmpVersion -and $syncHash.SnmpVersion.ContainsKey($ip)) { $syncHash.SnmpVersion[$ip] } else { "v2c" }
                snmpUser      = if ($syncHash.SnmpUser -and $syncHash.SnmpUser.ContainsKey($ip)) { $syncHash.SnmpUser[$ip] } else { "" }
                snmpAuthProto = if ($syncHash.SnmpAuthProto -and $syncHash.SnmpAuthProto.ContainsKey($ip)) { $syncHash.SnmpAuthProto[$ip] } else { "none" }
                snmpAuthPass  = $encAuthPass
                snmpPrivProto = if ($syncHash.SnmpPrivProto -and $syncHash.SnmpPrivProto.ContainsKey($ip)) { $syncHash.SnmpPrivProto[$ip] } else { "none" }
                snmpPrivPass  = $encPrivPass
                obrEnabled    = if ($syncHash.ObrEnabled -and $syncHash.ObrEnabled.ContainsKey($ip)) { [bool]$syncHash.ObrEnabled[$ip] } else { $false }
                obrPassword   = $encObrPass
            }

            # リモート管理の設定は、項目を選ばずそのまま保存する (パスワードだけ暗号化する)
            # 項目を選んで書き出すと、新しい項目を増やしたときに書き忘れて、設定が黙って消えるため
            $rawRemote = if ($syncHash.Remote -and $syncHash.Remote.ContainsKey($ip)) { $syncHash.Remote[$ip] } else { $null }
            if ($null -ne $rawRemote) {
                $rHash = @{}
                if ($rawRemote -is [System.Collections.IDictionary]) {
                    foreach ($k in $rawRemote.Keys) { $rHash[$k] = $rawRemote[$k] }
                }
                elseif ($null -ne $rawRemote.PSObject) {
                    foreach ($prop in $rawRemote.PSObject.Properties) { $rHash[$prop.Name] = $prop.Value }
                }
                if ($rHash.ContainsKey('password') -and -not [string]::IsNullOrWhiteSpace([string]$rHash['password'])) {
                    $rHash['password'] = Protect-SecretString ([string]$rHash['password'])
                }
                $d['remote'] = $rHash
            }

            $outList.Add($d)
        }

        $jsonStr = if ($outList.Count -eq 0) { "[]" } else { ConvertTo-Json -InputObject $outList -Depth 10 }

        for ($retry = 0; $retry -lt 5; $retry++) {
            $tmpFile = "$filePath.$([Guid]::NewGuid().ToString('N')).tmp"
            try {
                try {
                    [System.IO.File]::WriteAllText($tmpFile, $jsonStr, [System.Text.Encoding]::UTF8)
                    if (Test-Path $filePath) {
                        $backupDir = if ($syncHash -and $syncHash.BackupDir) { $syncHash.BackupDir } else { Join-Path (Split-Path -Parent $filePath) "backups" }
                        $null = Backup-ConfigSnapshot -targetFilePath $filePath -backupDir $backupDir -minIntervalSec $(if ($Routine) { 60 } else { 0 })
                    }
                    # -ErrorAction Stop がないと、失敗しても例外にならず、保存できたものとして $true を返してしまう
                    Move-Item -Path $tmpFile -Destination $filePath -Force -ErrorAction Stop
                    return $true
                } finally {
                    if (Test-Path $tmpFile) {
                        try { Remove-Item -Path $tmpFile -Force -ErrorAction SilentlyContinue } catch {}
                    }
                }
            } catch {
                if ($syncHash -and $syncHash.PSScriptRoot) {
                    try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Save-DevicesJson error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
                }
                Start-Sleep -Milliseconds 100
            }
        }
        return $false
    } catch {
        # ここへ来るのは、書き出す内容を作る途中で失敗したとき (主にパスワードを暗号化できないとき)。
        # ファイルにはまだ何も書いていないので、今の devices.json はそのまま残る
        Write-Warning "Save-DevicesJson: $($_.Exception.Message)"
        if ($syncHash.PSScriptRoot) {
            try { [System.IO.File]::AppendAllText((Join-Path $syncHash.PSScriptRoot "debug.log"), "[$((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))] Save-DevicesJson error: $($_.Exception.Message)`r`n", [System.Text.Encoding]::UTF8) } catch {}
        }
        return $false
    } finally {
        if ($hasLock) {
            [System.Threading.Monitor]::Exit($lockObj)
        }
    }
}

# ── 5. 自動スナップショット & ロールバック ───────────────────────────────────

function Backup-ConfigSnapshot {
    <#
    .SYNOPSIS
        devices.json または config.json を変更前に system/backups/ 配下へ自動スナップショット退避します。
        最新 N世代（デフォルト5世代）を保持し、古いファイルは自動ローテーション削除します。
        世代は devices.json と config.json で別々に数えるので、フォルダーには最大で 5 + 5 = 10 個が残ります。
    #>
    param(
        [string]$targetFilePath,
        [string]$backupDir,
        # 残す控えの数。以前は 20 だったが、利用者の希望で 5 にした (戻したいのは直近の変更がほとんどのため)。
        # 変更するときの注意: この数を変えたら、画面 (index.html の「設定の復元」の説明)・.github\README.md・
        #   利用手順書.html に書いてある「最新5世代」も合わせて直すこと。
        #   数を減らした直後は、次に控えを作ったときに、古い分がまとめて消える。
        [int]$maxGenerations = 5,
        # 0より大きいと、直前のスナップショットがこの秒数以内なら新しく作らない
        # (構成図で機器をドラッグするたびに保存されるため、毎回作ると5世代がすぐに入れ替わり、
        #  一括削除などの「戻したい時点」のスナップショットが数十秒で消えていた)
        [int]$minIntervalSec = 0
    )
    if (-not (Test-Path $targetFilePath)) { return $null }
    try {
        if (-not (Test-Path $backupDir)) {
            New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        }
        $baseName = [System.IO.Path]::GetFileNameWithoutExtension($targetFilePath) # "devices" or "config"
        if ($minIntervalSec -gt 0) {
            $latest = Get-ChildItem -Path $backupDir -Filter "${baseName}_*.json" -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
            # スナップショットの作成時刻はファイル名 (yyyyMMdd_HHmmss_fff) から読む (コピー元の更新日時が引き継がれるため)
            if ($latest -and $latest.Name -match "^${baseName}_(\d{8}_\d{6})") {
                $latestTime = [datetime]::ParseExact($matches[1], "yyyyMMdd_HHmmss", $null)
                if (((Get-Date) - $latestTime).TotalSeconds -lt $minIntervalSec) { return $latest.FullName }
            }
        }
        $ts = (Get-Date).ToString("yyyyMMdd_HHmmss_fff")
        $snapshotName = "${baseName}_${ts}.json"
        $snapshotPath = Join-Path $backupDir $snapshotName
        $dupIdx = 1
        while (Test-Path $snapshotPath) {
            $snapshotName = "${baseName}_${ts}_${dupIdx}.json"
            $snapshotPath = Join-Path $backupDir $snapshotName
            $dupIdx++
        }

        Copy-Item -Path $targetFilePath -Destination $snapshotPath -Force

        # 古いスナップショットのローテーション削除 (ファイル名が yyyyMMdd_HHmmss_fff なので Name 降順が最も堅牢)
        $existing = Get-ChildItem -Path $backupDir -Filter "${baseName}_*.json" | Sort-Object Name -Descending
        if ($existing.Count -gt $maxGenerations) {
            $toDelete = $existing | Select-Object -Skip $maxGenerations
            foreach ($f in $toDelete) {
                try { Remove-Item -Path $f.FullName -Force } catch {}
            }
        }
        return $snapshotPath
    } catch {
        Write-Warning "Backup-ConfigSnapshot failed: $($_.Exception.Message)"
        return $null
    }
}

# スナップショット (自動の控え) のファイル名の形。一覧 (Get-ConfigSnapshots) と復元 (Restore-ConfigSnapshot) の両方で使う
# 例: devices_20261122_133328_123.json / config_20261122_133328_123.json
# 変更するときの注意: 2 か所で同じ形を使うこと。一覧に出るのに復元できないファイルを作らないため
$script:SnapshotFileNamePattern = '^(devices|config)_[A-Za-z0-9_.\-]+\.json$'

function Get-ConfigSnapshots {
    <#
    .SYNOPSIS
        system/backups/ 配下に保存されているスナップショット一覧を取得します。
    .OUTPUTS
        新しい順の一覧 (fileName / type / createdAt / sizeBytes)。フォルダがないときや読めないときは空の配列。
    .NOTES
        一覧に出すのは、スナップショットの名前の形 ($script:SnapshotFileNamePattern) に合うファイルだけです。
        同じフォルダには、NTP サーバーの設定を変える前の控え (ntp_server_backup.json。tools\Set-NtpServer.ps1 が作る) も
        置かれます。以前は *.json をすべて一覧に出していたため、この控えが「システム設定」として一覧のいちばん上に出て、
        「この時点に戻す」を押すと必ず失敗していました。
    #>
    param([string]$backupDir)
    if (-not (Test-Path $backupDir)) { return @() }
    try {
        $files = Get-ChildItem -Path $backupDir -Filter "*.json" | Where-Object { $_.Name -match $script:SnapshotFileNamePattern } | Sort-Object Name -Descending
        $arr = @(
            foreach ($f in $files) {
                $type = if ($f.Name.StartsWith("devices_")) { "devices" } else { "config" }
                [PSCustomObject]@{
                    fileName  = $f.Name
                    type      = $type
                    createdAt = $f.CreationTime.ToString("yyyy-MM-dd HH:mm:ss")
                    sizeBytes = $f.Length
                }
            }
        )
        return $arr
    } catch {
        return @()
    }
}

function Read-ConfigSnapshot {
    <#
    .SYNOPSIS
        スナップショットを読み、書き戻す前に中身を確かめられるように返します (ファイルは何も変えません)。
    .OUTPUTS
        success が $true なら次を持つハッシュテーブル:
          bytes (ファイルのバイト列。書き戻しにそのまま使う)、data (JSON として読んだもの)、
          targetFileName (戻す先: "devices.json" か "config.json")
        $false なら error を持つハッシュテーブル。
    .NOTES
        なぜ読むだけの関数を分けたのか: 機器一覧の控えは、書き戻す前に「登録できない行が無いか」を確かめたい
        (Server.ps1 の Get-DeviceListProblems)。確かめずに書き戻すと、ファイルだけ控えの内容になり、
        動作中の一覧と食い違ってしまう。Restore-ConfigSnapshot もこの関数で読むので、名前の確かめは 1 か所だけにある。
        変更するときの注意: ファイル名の確かめ (フォルダの外を読ませない) を外さないこと。
    #>
    param(
        [string]$snapshotFileName,
        [string]$backupDir
    )
    # ファイル名に「..\」などを含めてバックアップフォルダの外のファイルを読み込ませないよう、名前の形式を限定する
    if ([string]::IsNullOrWhiteSpace($snapshotFileName) -or
        $snapshotFileName -ne [System.IO.Path]::GetFileName($snapshotFileName) -or
        $snapshotFileName -notmatch $script:SnapshotFileNamePattern -or
        $snapshotFileName.Contains('..')) {
        return @{ success = $false; error = "Invalid snapshot file name: $snapshotFileName" }
    }
    $sourcePath = Join-Path $backupDir $snapshotFileName
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        return @{ success = $false; error = "Snapshot file not found: $snapshotFileName" }
    }

    $targetFileName = if ($snapshotFileName.StartsWith("devices_")) { "devices.json" } elseif ($snapshotFileName.StartsWith("config_")) { "config.json" } else { $null }
    if (-not $targetFileName) {
        return @{ success = $false; error = "Unknown snapshot type" }
    }

    try {
        # 同一ミリ秒でのバックアップ上書き競合を防ぐため、復元元のバイト列を先にメモリへ確保
        $sourceBytes = [System.IO.File]::ReadAllBytes($sourcePath)
    }
    catch {
        return @{ success = $false; error = $_.Exception.Message }
    }
    # 壊れたスナップショットで現在の設定を上書きしないよう、JSON として読めることを先に確認する
    try {
        $data = [System.Text.Encoding]::UTF8.GetString($sourceBytes).TrimStart([char]0xFEFF) | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return @{ success = $false; error = "Snapshot file is not valid JSON: $snapshotFileName" }
    }
    return @{ success = $true; bytes = $sourceBytes; data = $data; targetFileName = $targetFileName }
}

function Restore-ConfigSnapshot {
    <#
    .SYNOPSIS
        指定されたスナップショットから設定ファイルを復元します。
        安全のため、復元直前の現行ファイルも直前スナップショットとして自動退避します。
    .OUTPUTS
        success が $true なら restoredFile と fromSnapshot を、$false なら error を持つハッシュテーブル。
    .NOTES
        ファイルを書き戻すだけです。動作中の監視へ反映する処理は呼び出し側 (Server.ps1) にあります。
        中身を確かめてから戻したいときは、先に Read-ConfigSnapshot で読んで確かめてから呼んでください。
    #>
    param(
        [string]$snapshotFileName,
        [string]$backupDir,
        [string]$targetDir
    )
    $snap = Read-ConfigSnapshot -snapshotFileName $snapshotFileName -backupDir $backupDir
    if (-not $snap.success) { return @{ success = $false; error = $snap.error } }

    $destPath = Join-Path $targetDir $snap.targetFileName
    try {
        # 復元前に現行ファイルを安全スナップショット退避
        if (Test-Path $destPath) {
            $null = Backup-ConfigSnapshot -targetFilePath $destPath -backupDir $backupDir
        }
        [System.IO.File]::WriteAllBytes($destPath, $snap.bytes)
        return @{ success = $true; restoredFile = $snap.targetFileName; fromSnapshot = $snapshotFileName }
    } catch {
        return @{ success = $false; error = $_.Exception.Message }
    }
}

Export-ModuleMember -Function Save-DevicesJson, Backup-ConfigSnapshot, Get-ConfigSnapshots, Read-ConfigSnapshot, Restore-ConfigSnapshot
