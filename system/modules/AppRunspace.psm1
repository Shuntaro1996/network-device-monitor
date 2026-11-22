# ==============================================================================
# AppRunspace.psm1 - バックグラウンド処理の入れ物 (Runspace) の作成
# ==============================================================================
# 【初心者向けの簡単な解説】
# Runspace は、PowerShell の処理を別スレッドで動かすための入れ物です。
# 入れ物の中からは外の関数や変数が見えないので、ここで必要なモジュールと変数を入れてから渡します。
#
# 【変更するときの注意】
# - モジュールの探し場所は、このファイルと同じ modules フォルダです。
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
        読み込むモジュール。パス、または modules フォルダの中の名前で指定します。省略すると modules フォルダの全部を読み込みます。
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
    $modulesDir = $PSScriptRoot
    if ($syncHash -and $syncHash.PSScriptRoot) {
        $candidate = [System.IO.Path]::Combine([string]$syncHash.PSScriptRoot, "modules")
        if ([System.IO.Directory]::Exists($candidate)) { $modulesDir = $candidate }
    }

    if ($ModulesToImport -and $ModulesToImport.Count -gt 0) {
        foreach ($mod in $ModulesToImport) {
            if ([System.IO.File]::Exists($mod) -or (Test-Path -LiteralPath $mod)) {
                $iss.ImportPSModule($mod)
            } else {
                $modFile = [System.IO.Path]::Combine($modulesDir, "$mod.psm1")
                if ([System.IO.File]::Exists($modFile)) {
                    $iss.ImportPSModule($modFile)
                } else {
                    $iss.ImportPSModule($mod)
                }
            }
        }
    } else {
        if ([System.IO.Directory]::Exists($modulesDir)) {
            # Common.psm1 は他のモジュールを読み直すだけの入口なので除く (含めると全部を 2 回読み込むことになる)
            $moduleFiles = [System.IO.Directory]::GetFiles($modulesDir, "*.psm1")
            foreach ($file in $moduleFiles) {
                if ([System.IO.Path]::GetFileName($file) -ne "Common.psm1") {
                    $iss.ImportPSModule($file)
                }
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
