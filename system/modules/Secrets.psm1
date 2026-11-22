# ==============================================================================
# Secrets.psm1 - パスワードの暗号化と復号
# ==============================================================================
# 【初心者向けの簡単な解説】
# devices.json や config.json に保存するパスワードを、Windows の DPAPI という仕組みで暗号化します。
# 暗号化した値は "enc:" で始まり、暗号化した Windows ユーザー本人しか元に戻せません。
#
# 【このモジュールの範囲】
# 暗号化と復号の 2 つだけです。保存の処理 (ConfigStore.psm1) やメール送信 (AlertManager.psm1) などは、
# パスワードを扱うときにこのモジュールを読み込んで使います。
#
# 【変更するときの注意】
# - 暗号化の方式を変えると、今までに保存したパスワードが読めなくなります。変えるなら古い形式も読めるようにしてください。
# - テストは tests/Monitor.Tests.ps1 と tests/DeviceSave.Tests.ps1 です。
#   DeviceSave.Tests.ps1 は Invoke-DpapiProtect を「必ず失敗する」ものに差し替えるので、関数名を変えないでください。
# ==============================================================================

Add-Type -AssemblyName System.Security

function Invoke-DpapiProtect {
    # DPAPI を呼ぶ部分だけを分けた小さな関数。
    # 暗号化の失敗は普通には起こせないので、テストでここだけを「必ず失敗する」ものに差し替えられるようにしている
    # (tests/DeviceSave.Tests.ps1)。Export していないので、外からは呼べない
    param(
        [Alias('data')]
        [byte[]]$bytes
    )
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
