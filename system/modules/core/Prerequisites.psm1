# ==============================================================================
# Prerequisites.psm1 - 動作に必要なものの確認とインストール
# ==============================================================================
# 【初心者向けの簡単な解説】
# このツールを動かすのに必要なもの (PowerShell のバージョン、SNMP モジュール、iperf3 など) が
# そろっているかを調べ、足りない SNMP モジュールをインストールします。
# 起動時の確認 (tools\Check-Prerequisites.ps1) と、画面の「システム診断」から使います。
#
# 【変更するときの注意】
# - インストールを許可するモジュールは Install-PrerequisiteModule の一覧で限定しています。
#   一覧を増やすと画面から入れられるものも増えるので、必要なものだけにしてください。
# - プロジェクトの最上位 (system の 1 つ上) の場所は、このファイルが system\modules\core にあることを前提に
#   求めています (3 つ上)。このファイルを別のフォルダへ移したら、Test-SystemPrerequisites の先頭も合わせて直してください。
# ==============================================================================

function Add-UserModulePaths {
    <#
    .SYNOPSIS
        Windows PowerShell 5.1 と PowerShell 7 の、利用者ごとのモジュールの置き場所を、
        このプロセスのモジュールの探し場所 ($env:PSModulePath) に両方とも加えます。
    .DESCRIPTION
        なぜ必要か: SNMP モジュールは「Install-Module -Scope CurrentUser」で、利用者のドキュメントのフォルダに入る。
          入る場所は、入れたときの PowerShell で違う (5.1 は WindowsPowerShell\Modules、7 は PowerShell\Modules)。
          どちらも、もう一方の置き場所は探さないので、5.1 で入れたモジュールが 7 で見つからず、
          SNMP の機能 (通信量・機器の詳細) が動かなかった (逆も同じ)。両方を探し場所に加えて、どちらで入れても見つかるようにする。
        変えるのはこのプロセスの中の値だけで、PC の設定 (環境変数の保存値) は変えない。
        このプロセスから起動したスレッドや子のプロセス (Watchdog から起動するサーバー) にも引き継がれる。
    .NOTES
        変更するときの注意: 探し場所の先頭ではなく末尾に加える。先頭に加えると、7 が 5.1 用のモジュールを先に見つけてしまう。
        使う場所: Server.ps1 の先頭 (SNMP モジュールを読み込む前)、tools\Check-Prerequisites.ps1、Test-SystemPrerequisites
    #>
    $docs = [Environment]::GetFolderPath('MyDocuments')
    if ([string]::IsNullOrWhiteSpace($docs)) { return }
    $current = @(([string]$env:PSModulePath) -split ';' | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') })
    foreach ($dir in @((Join-Path $docs 'WindowsPowerShell\Modules'), (Join-Path $docs 'PowerShell\Modules'))) {
        if (-not [System.IO.Directory]::Exists($dir)) { continue }
        if ($current -contains $dir.TrimEnd('\')) { continue }
        $env:PSModulePath = ([string]$env:PSModulePath).TrimEnd(';') + ';' + $dir
        $current += $dir.TrimEnd('\')
    }
}

function Test-SystemPrerequisites {
    <#
    .SYNOPSIS
        Network Device Monitor の実行に必要なモジュール・ツール・実行環境を検査します。
    .DESCRIPTION
        起動時と画面の診断から呼ばれるので、時間のかかる Get-Module はできるだけ避け、
        先にフォルダを直接調べています。Get-Module は最後の手段です。
    .OUTPUTS
        allReady (必須のものがそろっているか) と各項目の結果を持つハッシュテーブル。
        allReady は PowerShell のバージョン、SNMP モジュール、iperf3 で判定します。実行ポリシーや Pester は含みません。
    #>
    param([string]$projectRoot = $null)
    if (-not $projectRoot) {
        # 指定がなければ、プロジェクトの最上位 (Start-Monitor.bat がある、system の 1 つ上のフォルダ) を使う。
        # このファイルは system\modules\core にあるので 3 つ上になる。
        # 下の iperf3 の探し場所は「最上位\system\iperf3.18_64」なので、system フォルダを渡すと見つからない。
        # (画面の診断 /api/system/prerequisites も、system の 1 つ上を -projectRoot に渡している)
        $projectRoot = Resolve-Path (Join-Path $PSScriptRoot "..\..\..")
    }

    # 1. PowerShell バージョン
    $psVer = $PSVersionTable.PSVersion.ToString()
    $isPsCompatible = ($PSVersionTable.PSVersion.Major -ge 5)

    # 2. 実行ポリシー
    $execPolicy = try { (Get-ExecutionPolicy).ToString() } catch { "Unknown" }
    $isPolicyOk = ($execPolicy -in @("Bypass", "Unrestricted", "RemoteSigned"))

    # 3. NuGet パッケージプロバイダー (高速ファイルシステム判定優先)
    $hasNuGet = $false
    $progFiles = $env:ProgramFiles
    if ($progFiles -and [System.IO.Directory]::Exists([System.IO.Path]::Combine($progFiles, "PackageManagement\ProviderAssemblies\nuget"))) {
        $hasNuGet = $true
    } else {
        $localApp = $env:LOCALAPPDATA
        if ($localApp -and [System.IO.Directory]::Exists([System.IO.Path]::Combine($localApp, "PackageManagement\ProviderAssemblies\nuget"))) {
            $hasNuGet = $true
        }
    }

    # 5.1 と 7 のどちらで入れたモジュールも見つかるよう、両方の置き場所を探し場所に加えておく (Add-UserModulePaths を参照)
    Add-UserModulePaths

    # 高速モジュール探索ヘルパー ($env:PSModulePath のディレクトリ直接検査 + フォールバック)
    $findModuleFast = {
        param([string]$modName)
        $envPaths = $env:PSModulePath
        if ($envPaths) {
            foreach ($mp in $envPaths.Split(';')) {
                if ([string]::IsNullOrWhiteSpace($mp)) { continue }
                # パスに使えない文字 (" など) が入った項目があると Combine は例外を投げる。
                # その項目だけ飛ばして、残りの場所の確認と、ほかの診断は続ける
                $modRoot = $null
                try { $modRoot = [System.IO.Path]::Combine($mp, $modName) } catch { continue }
                if ([System.IO.Directory]::Exists($modRoot)) {
                    # 1. バージョンサブフォルダ (例: SNMP\1.0.0.1\SNMP.psd1) の高速チェック
                    try {
                        $subDirs = [System.IO.Directory]::GetDirectories($modRoot)
                        if ($subDirs -and $subDirs.Length -gt 0) {
                            for ($i = $subDirs.Length - 1; $i -ge 0; $i--) {
                                $sd = $subDirs[$i]
                                $verCandidate = [System.IO.Path]::GetFileName($sd)
                                $psd1 = [System.IO.Path]::Combine($sd, "$modName.psd1")
                                if ([System.IO.File]::Exists($psd1)) {
                                    return @{ installed = $true; version = $verCandidate; path = $psd1 }
                                }
                                $psm1 = [System.IO.Path]::Combine($sd, "$modName.psm1")
                                if ([System.IO.File]::Exists($psm1)) {
                                    return @{ installed = $true; version = $verCandidate; path = $psm1 }
                                }
                            }
                        }
                        # 2. 直下に .psd1 / .psm1 がある場合
                        $directPsd1 = [System.IO.Path]::Combine($modRoot, "$modName.psd1")
                        if ([System.IO.File]::Exists($directPsd1)) {
                            $ver = "1.0"
                            try {
                                $txt = [System.IO.File]::ReadAllText($directPsd1)
                                if ($txt -match "ModuleVersion\s*=\s*['`"]([^'`"]+)['`"]") { $ver = $matches[1] }
                            } catch {}
                            return @{ installed = $true; version = $ver; path = $directPsd1 }
                        }
                    } catch {}
                }
            }
        }
        $m = try { Get-Module -ListAvailable -Name $modName -ErrorAction SilentlyContinue | Select-Object -First 1 } catch { $null }
        if ($null -ne $m) {
            return @{ installed = $true; version = $m.Version.ToString(); path = $m.Path }
        }
        return @{ installed = $false; version = ""; path = "" }
    }

    # 4. SNMP モジュール (トラフィック監視・機器詳細・トポロジー探索に必須)
    $snmpRes = & $findModuleFast "SNMP"
    $hasSnmp = [bool]$snmpRes.installed
    $snmpVersion = [string]$snmpRes.version
    $snmpPath = [string]$snmpRes.path

    # 5. Pester モジュール (自動テストフレームワーク)
    $pesterRes = & $findModuleFast "Pester"
    $hasPester = [bool]$pesterRes.installed
    $pesterVersion = [string]$pesterRes.version

    # 6. Iperf3 実行バイナリ (帯域計測ツール)
    $candidatePaths = @(
        (Join-Path $projectRoot "system\iperf3.18_64\iperf3.exe"),
        (Join-Path $projectRoot "tools\iperf3.exe")
    )
    $iperfPath = ""
    $hasIperf = $false
    foreach ($cand in $candidatePaths) {
        if (Test-Path $cand) {
            $hasIperf = $true
            $iperfPath = $cand
            break
        }
    }
    if (-not $hasIperf) {
        $cmdIperf = Get-Command "iperf3.exe" -ErrorAction SilentlyContinue
        if ($cmdIperf) {
            $hasIperf = $true
            $iperfPath = $cmdIperf.Source
        }
    }

    # 7. ポートの競合状態 (config.json から設定ポートを取得、デフォルト 8081)
    $port = 8081
    $configPath = Join-Path $projectRoot "system\config.json"
    if (Test-Path $configPath) {
        try {
            # 文字コード (UTF-8) を指定して読む。Get-Content は指定しないと、5.1 では日本語の Windows の文字コード (Shift_JIS) で読み、
            # 目印 (BOM) の無い UTF-8 のファイルの日本語が化ける (PowerShell 7 で書いたファイルなど)
            $cfg = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($cfg.port) { $port = [int]$cfg.port }
        } catch {}
    }
    $isPortAvailable = $true
    $listenerTest = $null
    try {
        $listenerTest = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $port)
        $listenerTest.Start()
    } catch {
        $isPortAvailable = $false
    } finally {
        if ($null -ne $listenerTest) {
            try { $listenerTest.Stop() } catch {}
        }
    }

    # 総合判定 (SNMP と PowerShell 互換性、Iperf3 が整っていれば OK)
    $allReady = ($isPsCompatible -and $hasSnmp -and $hasIperf)

    return @{
        allReady         = $allReady
        psVersion        = $psVer
        isPsCompatible   = $isPsCompatible
        executionPolicy  = $execPolicy
        isPolicyOk       = $isPolicyOk
        hasNuGet         = $hasNuGet
        snmpModule       = @{
            installed   = $hasSnmp
            version     = $snmpVersion
            path        = $snmpPath
            requiredFor = "SNMPインターフェース帯域監視、機器詳細情報、隣接トポロジー探索"
            critical    = $true
        }
        pesterModule     = @{
            installed   = $hasPester
            version     = $pesterVersion
            requiredFor = "Pester による品質保証・単体/結合自動テスト"
            critical    = $false
        }
        iperf3           = @{
            available   = $hasIperf
            path        = $iperfPath
            requiredFor = "Iperf3 帯域・スループット・ジッター計測"
            critical    = $false
        }
        portAvailable    = $isPortAvailable
    }
}

function Install-PrerequisiteModule {
    <#
    .SYNOPSIS
        指定された PowerShell モジュールをインストールします。
    .OUTPUTS
        success が $true なら message を、$false なら error を持つハッシュテーブル。
    .NOTES
        インターネットから取得して、現在のユーザーにインストールします。許可するモジュールは下の一覧で限定しています。
        一覧を増やすと、API から指定できるモジュールも増えるので、必要なものだけを追加してください。
    #>
    param([string]$moduleName = "SNMP")
    # インストールすると中のプログラムが動かせるようになるので、このアプリで必要なものだけを許可する
    if ($moduleName -notin @("SNMP")) {
        return @{ success = $false; error = "Module '$moduleName' is not allowed." }
    }
    try {
        # NuGet パッケージプロバイダーの確認・導入
        $nuGet = Get-PackageProvider -Name NuGet -ErrorAction SilentlyContinue
        if (-not $nuGet) {
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope CurrentUser -ErrorAction Stop | Out-Null
        }

        # モジュールインストール
        Install-Module -Name $moduleName -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop | Out-Null
        return @{ success = $true; message = "Module $moduleName successfully installed." }
    } catch {
        return @{ success = $false; error = $_.Exception.Message }
    }
}

Export-ModuleMember -Function Add-UserModulePaths, Test-SystemPrerequisites, Install-PrerequisiteModule
