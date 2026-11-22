# ==============================================================================
# DeviceSave.Tests.ps1 - 機器一覧の保存とパスワードの暗号化のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# 機器一覧を保存する処理は ConfigStore.psm1 の Save-DevicesJson の 1 か所にまとまっています。
# ここでは次のことを確かめます。
#   - 監視中に使う項目 (OBR の設定など) がすべて保存されること
#   - パスワードを暗号化できないときは、平文で保存せず、元のファイルも変えないこと
#   - Server.ps1 の別スレッドからも保存できること
#
# 【変更するときの注意】
# 実際の system フォルダの devices.json に触らないよう、必ず一時フォルダで動かしてください。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\core\Common.psm1") -Force -DisableNameChecking

function New-SaveTestFolder {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_DeviceSave_$([Guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Remove-SaveTestFolder([string]$dir) {
    # 別のフォルダを消す事故を防ぐため、このテストが作った名前のフォルダだけを消す
    if ((Split-Path -Leaf $dir).StartsWith("NDM_DeviceSave_") -and (Test-Path -LiteralPath $dir)) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe "1. 監視中に使う項目の保存" {
    It "OBR の設定と、リモート設定のすべての項目が保存され、パスワードが暗号化されること" {
        $dir = New-SaveTestFolder
        try {
            $sync = @{
                PSScriptRoot = $dir
                BackupDir    = (Join-Path $dir "backups")
                Devices      = @("192.0.2.1")
                ObrEnabled   = @{ "192.0.2.1" = $true }
                ObrPassword  = @{ "192.0.2.1" = "ObrPlain#1" }
                Remote       = @{ "192.0.2.1" = @{ enabled = $true; protocol = "ssh"; password = "RemotePlain#2"; futureField = "keep-me" } }
            }
            $path = Join-Path $dir "devices.json"
            Save-DevicesJson $sync $path | Should Be $true

            $raw = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $raw | Should Not Match "ObrPlain"
            $raw | Should Not Match "RemotePlain"
            $saved = @($raw | ConvertFrom-Json)[0]
            $saved.obrEnabled | Should Be $true
            $saved.obrPassword.StartsWith("enc:") | Should Be $true
            $saved.remote.password.StartsWith("enc:") | Should Be $true
            $saved.remote.futureField | Should Be "keep-me"
        }
        finally { Remove-SaveTestFolder $dir }
    }

    It "手動で選んだ親のポート (uplinkPort) が保存され、未設定の機器は空で保存されること" {
        $dir = New-SaveTestFolder
        try {
            $sync = @{
                PSScriptRoot = $dir
                BackupDir    = (Join-Path $dir "backups")
                Devices      = @("192.0.2.1", "192.0.2.2")
                ConnectedTo  = @{ "192.0.2.1" = "192.0.2.254"; "192.0.2.2" = "192.0.2.254" }
                UplinkPort   = @{ "192.0.2.1" = "10003" }
            }
            $path = Join-Path $dir "devices.json"
            Save-DevicesJson $sync $path | Should Be $true

            # PS 5.1 の ConvertFrom-Json は配列を 1 つの塊で返すので、ForEach-Object で 1 台ずつに分けてから探す
            $saved = @([System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ })
            ($saved | Where-Object { $_.ip -eq "192.0.2.1" }).uplinkPort | Should Be "10003"
            ($saved | Where-Object { $_.ip -eq "192.0.2.2" }).uplinkPort | Should Be ""
        }
        finally { Remove-SaveTestFolder $dir }
    }

    It "-Routine の保存は、スナップショットを 1 分に 1 回に間引くこと" {
        $dir = New-SaveTestFolder
        try {
            $backupDir = Join-Path $dir "backups"
            $sync = @{ PSScriptRoot = $dir; BackupDir = $backupDir; Devices = @("192.0.2.1"); DeviceName = @{ "192.0.2.1" = "A" } }
            $path = Join-Path $dir "devices.json"
            Save-DevicesJson $sync $path | Should Be $true
            foreach ($name in @("B", "C", "D")) {
                $sync.DeviceName["192.0.2.1"] = $name
                Save-DevicesJson -syncHash $sync -filePath $path -Routine | Should Be $true
            }
            @(Get-ChildItem -LiteralPath $backupDir -File).Count | Should Be 1
            (@([System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)[0]).name | Should Be "D"
        }
        finally { Remove-SaveTestFolder $dir }
    }

    It "起動時に devices.json を読めなかったときは、空の一覧で上書きしないこと" {
        $dir = New-SaveTestFolder
        try {
            $path = Join-Path $dir "devices.json"
            [System.IO.File]::WriteAllText($path, "ORIGINAL")
            $sync = @{ PSScriptRoot = $dir; BackupDir = (Join-Path $dir "backups"); Devices = @(); DevicesLoadFailed = $true }
            Save-DevicesJson $sync $path | Should Be $false
            [System.IO.File]::ReadAllText($path) | Should Be "ORIGINAL"
        }
        finally { Remove-SaveTestFolder $dir }
    }
}

Describe "2. パスワードを暗号化できないとき" {
    # 暗号化の失敗は普通には起こせないので、DPAPI を呼ぶ部分だけを「必ず失敗する」ものに差し替える
    Mock -ModuleName Secrets Invoke-DpapiProtect { throw "DPAPI is unavailable" }

    It "Protect-SecretString は平文を返さず、例外にすること" {
        { Protect-SecretString -plainText "PlainSecret" } | Should Throw
    }

    It "暗号化済みの値と空の値は、DPAPI を呼ばないのでそのまま返すこと" {
        Protect-SecretString -plainText "enc:AAAA" | Should Be "enc:AAAA"
        Protect-SecretString -plainText "" | Should Be ""
    }

    It "Save-DevicesJson は保存をやめて false を返し、元のファイルを変えないこと" {
        $dir = New-SaveTestFolder
        try {
            $path = Join-Path $dir "devices.json"
            [System.IO.File]::WriteAllText($path, "ORIGINAL")
            $sync = @{
                PSScriptRoot = $dir
                BackupDir    = (Join-Path $dir "backups")
                Devices      = @("192.0.2.1")
                SnmpAuthPass = @{ "192.0.2.1" = "PlainSecret" }
            }
            Save-DevicesJson $sync $path | Should Be $false
            [System.IO.File]::ReadAllText($path) | Should Be "ORIGINAL"
            @(Get-ChildItem -LiteralPath $dir -Filter "*.tmp").Count | Should Be 0
        }
        finally { Remove-SaveTestFolder $dir }
    }
}

Describe "3. Server.ps1 の保存の入口" {
    # Server.ps1 全体は動かさず、保存の入口のスクリプトだけを取り出して、別スレッドと同じ条件で動かす
    $tokens = $null; $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $systemDir "Server.ps1"), [ref]$tokens, [ref]$errors)
    $assignment = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -eq '$saveDevicesJsonScript'
    }, $true)
    $scriptText = $assignment.Right.Extent.Text.Trim()
    $scriptBody = $scriptText.Substring(1, $scriptText.Length - 2)

    function Invoke-SaveInNewRunspace([object]$sync, [string]$call) {
        # 新しい Runspace にはモジュールが読み込まれていない (実際の MAC 取得スレッドと同じ状態)
        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.Open()
        $runspace.SessionStateProxy.SetVariable("syncHash", $sync)
        $ps = [powershell]::Create()
        $ps.Runspace = $runspace
        try {
            $null = $ps.AddScript($scriptBody + "`n" + $call)
            return @($ps.Invoke() | ForEach-Object { [string]$_ })
        }
        finally { $runspace.Close(); $ps.Dispose() }
    }

    function New-RunspaceSaveFolder {
        $dir = New-SaveTestFolder
        # 本物と同じ modules\core の形にする (Server.ps1 の保存の入口は modules\core\ConfigStore.psm1 を読み込むため)
        $modules = Join-Path $dir "modules\core"
        New-Item -ItemType Directory -Path $modules -Force | Out-Null
        # 保存に使う ConfigStore.psm1 と、それが読み込む Secrets.psm1 だけを置く (別スレッドが余計なモジュールに頼っていないことも確かめる)
        foreach ($moduleFile in @("ConfigStore.psm1", "Secrets.psm1")) {
            Copy-Item -LiteralPath (Join-Path $systemDir "modules\core\$moduleFile") -Destination $modules
        }
        return $dir
    }

    It "モジュールが読み込まれていない別スレッドからでも、Save-DevicesJson -Routine で保存できること" {
        $dir = New-RunspaceSaveFolder
        try {
            $path = Join-Path $dir "devices.json"
            [System.IO.File]::WriteAllText($path, "[]")
            $sync = [hashtable]::Synchronized(@{
                PSScriptRoot = $dir
                BackupDir    = (Join-Path $dir "backups")
                DevicesLock  = [object]::new()
                Devices      = @("192.0.2.9")
            })
            $null = Invoke-SaveInNewRunspace $sync "Save-DevicesJson -Routine"
            [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | Should Match "192\.0\.2\.9"
        }
        finally { Remove-SaveTestFolder $dir }
    }

    It "画面の操作の保存 (-Routine なし) に失敗したときは、例外で知らせること" {
        $dir = New-RunspaceSaveFolder
        try {
            # 保存先のファイルを開いたまま他から触れないようにして、置き換えを必ず失敗させる
            $path = Join-Path $dir "devices.json"
            [System.IO.File]::WriteAllText($path, "[]")
            $sync = [hashtable]::Synchronized(@{
                PSScriptRoot = $dir
                BackupDir    = (Join-Path $dir "backups")
                DevicesLock  = [object]::new()
                Devices      = @("192.0.2.9")
            })
            $lock = [System.IO.File]::Open($path, 'Open', 'ReadWrite', 'None')
            try {
                $result = Invoke-SaveInNewRunspace $sync 'try { Save-DevicesJson; "NO_ERROR" } catch { "SAVE_FAILED" }'
            }
            finally { $lock.Close() }
            ($result -join ",") | Should Be "SAVE_FAILED"
        }
        finally { Remove-SaveTestFolder $dir }
    }
}
