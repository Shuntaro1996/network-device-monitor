# ==============================================================================
# AppRunspace.psm1 - バックグラウンド処理の入れ物 (Runspace) の作成
# ==============================================================================
# 【初心者向けの簡単な解説】
# Runspace は、PowerShell の処理を別スレッドで動かすための入れ物です。
# 入れ物の中からは外の関数や変数が見えないので、ここで必要なモジュールと変数を入れてから渡します。
#
# 【変更するときの注意】
# - モジュールの探し場所は modules フォルダです。モジュールは役割ごとのフォルダ
#   (core / monitoring / operations / reports) に分かれているので、その中まで探します。
#   このファイル自身は modules\core にあるので、modules フォルダは 1 つ上になります。
# - テストは tests/Runspace.Tests.ps1 です。
# ==============================================================================

function New-AppRunspace {
    <#
    .SYNOPSIS
        モジュール定義と共通変数がセットアップされたバックグラウンド Runspace を生成します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        Runspace は、PowerShell の処理を別スレッドで動かすための入れ物です。
        入れ物の中からは外の関数や変数が見えないので、最初に必要なものを渡しておきます。
    .PARAMETER ModulesToImport
        読み込むモジュール。パス、またはモジュールの名前 (例: "PingEngine") で指定します。
        名前のときは、modules の下の役割ごとのフォルダから同じ名前のファイルを探すので、どのフォルダにあるかを書く必要はありません。
        省略すると modules の下の全部 (Common.psm1 を除く) を読み込みます。
    .PARAMETER VariablesToSet
        Runspace の中で使う変数 (名前と値のハッシュテーブル)。syncHash は別の引数で渡します。
    .OUTPUTS
        開いた状態の Runspace。使い終わったら呼び出し側で閉じてください。開けないときは例外になります。
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false, Position = 0)]
        [hashtable]$syncHash,

        [Parameter(Mandatory = $false, Position = 1)]
        [string[]]$ModulesToImport,

        [Parameter(Mandatory = $false, Position = 2)]
        [hashtable]$VariablesToSet,

        [Parameter(Mandatory = $false)]
        [ValidateSet("STA", "MTA")]
        [string]$ApartmentState = "STA",

        [Parameter(Mandatory = $false)]
        [ValidateSet("Default", "ReuseThread", "NewThread")]
        [string]$ThreadOptions = "ReuseThread"
    )

    $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()

    # モジュール探索ディレクトリの解決
    # 標準は、このファイル (modules\core) の 1 つ上の modules フォルダ。
    # syncHash に system フォルダの場所があるときは、その下の modules を使う (テストで別の場所のコピーを使うときなど)
    $modulesDir = Split-Path -Parent $PSScriptRoot
    if ($syncHash -and $syncHash.PSScriptRoot) {
        $candidate = [System.IO.Path]::Combine([string]$syncHash.PSScriptRoot, "modules")
        if ([System.IO.Directory]::Exists($candidate)) { $modulesDir = $candidate }
    }

    # modules の下にあるモジュールのファイルを、役割ごとのフォルダの中まで含めて一覧にする。
    # 名前での指定と、全部の読み込みの両方でこの一覧を使う (フォルダ名を知らなくても名前だけで探せるようにするため)。
    # 注意: 違うフォルダに同じ名前のモジュールを置かないこと。名前で探したときにどちらが選ばれるか分からなくなる
    $allModuleFiles = @()
    if ([System.IO.Directory]::Exists($modulesDir)) {
        $allModuleFiles = @([System.IO.Directory]::GetFiles($modulesDir, "*.psm1", [System.IO.SearchOption]::AllDirectories) | Sort-Object)
    }

    if ($ModulesToImport -and $ModulesToImport.Count -gt 0) {
        foreach ($mod in $ModulesToImport) {
            if ([System.IO.File]::Exists($mod) -or (Test-Path -LiteralPath $mod)) {
                $iss.ImportPSModule($mod)
            } else {
                # 名前だけのとき: 一覧の中から「名前.psm1」のファイルを探す
                $modFile = $null
                foreach ($file in $allModuleFiles) {
                    if ([System.IO.Path]::GetFileNameWithoutExtension($file) -eq $mod) { $modFile = $file; break }
                }
                if ($modFile) {
                    $iss.ImportPSModule($modFile)
                } else {
                    # modules の中にないときは、PowerShell に名前で探させる (SNMP など、外から入れたモジュール)
                    $iss.ImportPSModule($mod)
                }
            }
        }
    } else {
        # Common.psm1 は他のモジュールを読み直すだけの入口なので除く (含めると全部を 2 回読み込むことになる)
        foreach ($file in $allModuleFiles) {
            if ([System.IO.Path]::GetFileName($file) -ne "Common.psm1") {
                $iss.ImportPSModule($file)
            }
        }
    }

    $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace($iss)
    $rs.ApartmentState = [System.Threading.ApartmentState]::$ApartmentState
    $rs.ThreadOptions  = [System.Management.Automation.Runspaces.PSThreadOptions]::$ThreadOptions

    try {
        $rs.Open()
    } catch {
        if ($null -ne $rs) {
            try { $rs.Dispose() } catch {}
        }
        throw "Failed to open background Runspace: $($_.Exception.Message)"
    }

    if ($syncHash) {
        $rs.SessionStateProxy.SetVariable("syncHash", $syncHash)
    }
    if ($VariablesToSet) {
        foreach ($key in $VariablesToSet.Keys) {
            $rs.SessionStateProxy.SetVariable($key, $VariablesToSet[$key])
        }
    }

    return $rs
}

Export-ModuleMember -Function New-AppRunspace
