# ==============================================================================
# Secrets.psm1 - 繝代せ繝ｯ繝ｼ繝峨・證怜捷蛹悶→蠕ｩ蜿ｷ
# ==============================================================================
# 縲仙・蠢・・髄縺代・邁｡蜊倥↑隗｣隱ｬ縲・# devices.json 繧・config.json 縺ｫ菫晏ｭ倥☆繧九ヱ繧ｹ繝ｯ繝ｼ繝峨ｒ縲仝indows 縺ｮ DPAPI 縺ｨ縺・≧莉慕ｵ・∩縺ｧ證怜捷蛹悶＠縺ｾ縺吶・# 證怜捷蛹悶＠縺溷､縺ｯ "enc:" 縺ｧ蟋九∪繧翫∵囓蜿ｷ蛹悶＠縺・Windows 繝ｦ繝ｼ繧ｶ繝ｼ譛ｬ莠ｺ縺励°蜈・↓謌ｻ縺帙∪縺帙ｓ縲・#
# 縲舌％縺ｮ繝｢繧ｸ繝･繝ｼ繝ｫ縺ｮ遽・峇縲・# 證怜捷蛹悶→蠕ｩ蜿ｷ縺ｮ 2 縺､縺縺代〒縺吶ゆｿ晏ｭ倥・蜃ｦ逅・(ConfigStore.psm1) 繧・Γ繝ｼ繝ｫ騾∽ｿ｡ (AlertManager.psm1) 縺ｪ縺ｩ縺ｯ縲・# 繝代せ繝ｯ繝ｼ繝峨ｒ謇ｱ縺・→縺阪↓縺薙・繝｢繧ｸ繝･繝ｼ繝ｫ繧定ｪｭ縺ｿ霎ｼ繧薙〒菴ｿ縺・∪縺吶・#
# 縲仙､画峩縺吶ｋ縺ｨ縺阪・豕ｨ諢上・# - 證怜捷蛹悶・譁ｹ蠑上ｒ螟峨∴繧九→縲∽ｻ翫∪縺ｧ縺ｫ菫晏ｭ倥＠縺溘ヱ繧ｹ繝ｯ繝ｼ繝峨′隱ｭ繧√↑縺上↑繧翫∪縺吶ょ､峨∴繧九↑繧牙商縺・ｽ｢蠑上ｂ隱ｭ繧√ｋ繧医≧縺ｫ縺励※縺上□縺輔＞縲・# - 繝・せ繝医・ tests/Monitor.Tests.ps1 縺ｨ tests/DeviceSave.Tests.ps1 縺ｧ縺吶・#   DeviceSave.Tests.ps1 縺ｯ Invoke-DpapiProtect 繧偵悟ｿ・★螟ｱ謨励☆繧九阪ｂ縺ｮ縺ｫ蟾ｮ縺玲崛縺医ｋ縺ｮ縺ｧ縲・未謨ｰ蜷阪ｒ螟峨∴縺ｪ縺・〒縺上□縺輔＞縲・# ==============================================================================

Add-Type -AssemblyName System.Security

function Invoke-DpapiProtect {
    # DPAPI を呼ぶ部分だけを分けた小さな関数。
    # 暗号化の失敗は普通には起こせないので、テストでここだけを「必ず失敗する」ものに差し替えられるようにしている
    # (tests/DeviceSave.Tests.ps1)。Export していないので、外からは呼べない
    param([byte[]]$bytes)
    return ,[System.Security.Cryptography.ProtectedData]::Protect(
        $bytes,
        $null,
        [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
}

function Protect-SecretString {
    <#
    .SYNOPSIS
        平文文字列を現在のWindowsユーザーの資格情報を用いてDPAPIで暗号化します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        DPAPI は Windows の暗号化の機能で、鍵の管理を Windows に任せられます。
        暗号化したユーザー本人しか復号できないので、devices.json を別のPCや別のユーザーへコピーすると読めなくなります。
    .OUTPUTS
        "enc:" で始まる暗号文。入力が空なら空文字。すでに "enc:" で始まる値はそのまま返すので、二重には暗号化しません。
    .NOTES
        暗号化に失敗すると例外にします。平文のまま返さないのは、呼び出し側がそのままファイルや画面へ
        出してしまい、パスワードが読める形で残るのを防ぐためです。空文字を返さないのは、次の保存で
        パスワードが消えてしまうためです。
        【変更するときの注意】呼び出し側は、例外になってもよい場所で使ってください。
        API の処理の中なら、Server.ps1 の共通の catch が画面へ 500 のエラーとして返します。
        起動時の読み込みのように止めたくない場所では、Server.ps1 の Protect-SecretOrKeep を使います。
    #>
    param([string]$plainText)
    if ([string]::IsNullOrEmpty($plainText)) { return "" }
    if ($plainText.StartsWith("enc:")) { return $plainText } # 既に暗号化済み
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($plainText)
        $encBytes = Invoke-DpapiProtect $bytes
        return "enc:" + [System.Convert]::ToBase64String($encBytes)
    } catch {
        # 例外の文にパスワードを入れないこと (画面やログに表示されるため)
        throw "パスワードを暗号化できなかったので、保存を中止しました: $($_.Exception.Message)"
    }
}

function Unprotect-SecretString {
    <#
    .SYNOPSIS
        DPAPIで暗号化された文字列（enc:...）を復号します。平文の場合はそのまま返します。
    .OUTPUTS
        復号した文字列。復号できないとき (別のユーザーが暗号化した値など) は、警告を出して空文字を返します。
        例外にしないので、呼び出し側は空文字かどうかで失敗を判断してください。
    #>
    param([string]$cipherText)
    if ([string]::IsNullOrEmpty($cipherText)) { return "" }
    if (-not $cipherText.StartsWith("enc:")) { return $cipherText } # 平文互換
    try {
        $b64 = $cipherText.Substring(4)
        $encBytes = [System.Convert]::FromBase64String($b64)
        $decBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
            $encBytes,
            $null,
            [System.Security.Cryptography.DataProtectionScope]::CurrentUser
        )
        return [System.Text.Encoding]::UTF8.GetString($decBytes)
    } catch {
        Write-Warning "DPAPI decryption failed: $($_.Exception.Message)"
        return ""
    }
}

Export-ModuleMember -Function Protect-SecretString, Unprotect-SecretString
