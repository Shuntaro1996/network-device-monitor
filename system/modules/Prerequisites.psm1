# ==============================================================================
# Prerequisites.psm1 - 蜍穂ｽ懊↓蠢・ｦ√↑繧ゅ・縺ｮ遒ｺ隱阪→繧､繝ｳ繧ｹ繝医・繝ｫ
# ==============================================================================
# 縲仙・蠢・・髄縺代・邁｡蜊倥↑隗｣隱ｬ縲・# 縺薙・繝・・繝ｫ繧貞虚縺九☆縺ｮ縺ｫ蠢・ｦ√↑繧ゅ・ (PowerShell 縺ｮ繝舌・繧ｸ繝ｧ繝ｳ縲ヾNMP 繝｢繧ｸ繝･繝ｼ繝ｫ縲（perf3 縺ｪ縺ｩ) 縺・# 縺昴ｍ縺｣縺ｦ縺・ｋ縺九ｒ隱ｿ縺ｹ縲∬ｶｳ繧翫↑縺・SNMP 繝｢繧ｸ繝･繝ｼ繝ｫ繧偵う繝ｳ繧ｹ繝医・繝ｫ縺励∪縺吶・# 襍ｷ蜍墓凾縺ｮ遒ｺ隱・(tools\Check-Prerequisites.ps1) 縺ｨ縲∫判髱｢縺ｮ縲後す繧ｹ繝・Β險ｺ譁ｭ縲阪°繧我ｽｿ縺・∪縺吶・#
# 縲仙､画峩縺吶ｋ縺ｨ縺阪・豕ｨ諢上・# - 繧､繝ｳ繧ｹ繝医・繝ｫ繧定ｨｱ蜿ｯ縺吶ｋ繝｢繧ｸ繝･繝ｼ繝ｫ縺ｯ Install-PrerequisiteModule 縺ｮ荳隕ｧ縺ｧ髯仙ｮ壹＠縺ｦ縺・∪縺吶・#   荳隕ｧ繧貞｢励ｄ縺吶→逕ｻ髱｢縺九ｉ蜈･繧後ｉ繧後ｋ繧ゅ・繧ょ｢励∴繧九・縺ｧ縲∝ｿ・ｦ√↑繧ゅ・縺縺代↓縺励※縺上□縺輔＞縲・# - 繝励Ο繧ｸ繧ｧ繧ｯ繝医・蝣ｴ謇縺ｯ縲√％縺ｮ繝輔ぃ繧､繝ｫ縺・system\modules 縺ｫ縺ゅｋ縺薙→繧貞燕謠舌↓豎ゅａ縺ｦ縺・∪縺吶・# ==============================================================================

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
        $projectRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
    }

    # 1. PowerShell バージョン
    $psVer = $PSVersionTable.PSVersion.ToString()
    $isPsCompatible = ($PSVersionTable.PSVersion.Major -ge 5)

    # 2. 実行ポリシー
    $execPolicy = try { (Get-ExecutionPolicy).ToString() } catch { "Unknown" }
    $isPolicyOk = ($execPolicy -in @("Bypass", "Unrestricted", "RemoteSigned"))

    # 3. NuGet パッケージプロバイダー (高速ファイルシステム判定優先)
    $hasNuGet = $false
    foreach ($nuGetDir in @(
        (Join-Path $env:ProgramFiles "PackageManagement\ProviderAssemblies\nuget"),
        (Join-Path $env:LOCALAPPDATA "PackageManagement\ProviderAssemblies\nuget")
    )) {
        if ($nuGetDir -and [System.IO.Directory]::Exists($nuGetDir)) {
            $hasNuGet = $true
            break
        }
    }

    # 高速モジュール探索ヘルパー ($env:PSModulePath のディレクトリ直接検査 + フォールバック)
    $findModuleFast = {
        param([string]$modName)
        $modPaths = ($env:PSModulePath -split ';') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        foreach ($mp in $modPaths) {
            $modRoot = Join-Path $mp $modName
            if ([System.IO.Directory]::Exists($modRoot)) {
                # 1. バージョンサブフォルダ (例: SNMP\1.0.0.1\SNMP.psd1) の高速チェック
                try {
                    $subDirs = [System.IO.Directory]::GetDirectories($modRoot)
                    if ($subDirs -and $subDirs.Length -gt 0) {
                        for ($i = $subDirs.Length - 1; $i -ge 0; $i--) {
                            $sd = $subDirs[$i]
                            $verCandidate = [System.IO.Path]::GetFileName($sd)
                            $psd1 = Join-Path $sd "$modName.psd1"
                            $psm1 = Join-Path $sd "$modName.psm1"
                            if ([System.IO.File]::Exists($psd1)) {
                                return @{ installed = $true; version = $verCandidate; path = $psd1 }
                            } elseif ([System.IO.File]::Exists($psm1)) {
                                return @{ installed = $true; version = $verCandidate; path = $psm1 }
                            }
                        }
                    }
                    # 2. 直下に .psd1 / .psm1 がある場合
                    $directPsd1 = Join-Path $modRoot "$modName.psd1"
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
            $cfg = Get-Content -Raw $configPath | ConvertFrom-Json
            if ($cfg.port) { $port = [int]$cfg.port }
        } catch {}
    }
    $isPortAvailable = $true
    try {
        $listenerTest = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, $port)
        $listenerTest.Start()
        $listenerTest.Stop()
    } catch {
        $isPortAvailable = $false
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

Export-ModuleMember -Function Test-SystemPrerequisites, Install-PrerequisiteModule
