# ==============================================================================
# AppRunspace.psm1 - 繝舌ャ繧ｯ繧ｰ繝ｩ繧ｦ繝ｳ繝牙・逅・・蜈･繧檎黄 (Runspace) 縺ｮ菴懈・
# ==============================================================================
# 縲仙・蠢・・髄縺代・邁｡蜊倥↑隗｣隱ｬ縲・# Runspace 縺ｯ縲￣owerShell 縺ｮ蜃ｦ逅・ｒ蛻･繧ｹ繝ｬ繝・ラ縺ｧ蜍輔°縺吶◆繧√・蜈･繧檎黄縺ｧ縺吶・# 蜈･繧檎黄縺ｮ荳ｭ縺九ｉ縺ｯ螟悶・髢｢謨ｰ繧・､画焚縺瑚ｦ九∴縺ｪ縺・・縺ｧ縲√％縺薙〒蠢・ｦ√↑繝｢繧ｸ繝･繝ｼ繝ｫ縺ｨ螟画焚繧貞・繧後※縺九ｉ貂｡縺励∪縺吶・#
# 縲仙､画峩縺吶ｋ縺ｨ縺阪・豕ｨ諢上・# - 繝｢繧ｸ繝･繝ｼ繝ｫ縺ｮ謗｢縺怜ｴ謇縺ｯ縲√％縺ｮ繝輔ぃ繧､繝ｫ縺ｨ蜷後§ modules 繝輔か繝ｫ繝縺ｧ縺吶・# - 繝・せ繝医・ tests/Runspace.Tests.ps1 縺ｧ縺吶・# ==============================================================================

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
        $candidate = Join-Path $syncHash.PSScriptRoot "modules"
        if (Test-Path $candidate) { $modulesDir = $candidate }
    }

    if ($ModulesToImport -and $ModulesToImport.Count -gt 0) {
        foreach ($mod in $ModulesToImport) {
            if (Test-Path $mod) {
                $iss.ImportPSModule($mod)
            } else {
                $modFile = Join-Path $modulesDir "$mod.psm1"
                if (Test-Path $modFile) {
                    $iss.ImportPSModule($modFile)
                } else {
                    $iss.ImportPSModule($mod)
                }
            }
        }
    } else {
        if (Test-Path $modulesDir) {
            # Common.psm1 は他のモジュールを読み直すだけの入口なので除く (含めると全部を 2 回読み込むことになる)
            Get-ChildItem -Path $modulesDir -Filter "*.psm1" -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "Common.psm1" } | ForEach-Object {
                $iss.ImportPSModule($_.FullName)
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
