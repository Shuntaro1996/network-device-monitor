# ==============================================================================
# SnmpService.psm1 - SNMP・ネットワークトポロジー探索・Web/SSL監視モジュール
# ==============================================================================
# 【初心者向けの簡単な解説】
# SNMP は、機器から通信量やポートの状態などを読み取るための決まりごとです。
# このファイルには次の部品があります。
#   - Web サイトの応答と SSL 証明書の有効期限の確認
#   - 機器への問い合わせ (Get は指定した項目だけ、Walk はまとめて読む)
#   - 機器から届く SNMP Trap (通知) の読み解き
#
# 【変更するときの注意】
# - 問い合わせの関数は SharpSnmpLib に依存します。Trap の読み解きは外部ライブラリなしで動きます。
# - 問い合わせの失敗は例外にせず、空の配列を返します。「値が 0」と「読めなかった」を混同しないでください。
# - Trap は外部から届くデータなので、形式が不正でも止まらないよう、範囲の確認を外さないでください。
# - Trap のテストは tests/Monitor.Tests.ps1 の 8b です。問い合わせは実機がないと確かめられません。
# ==============================================================================

# SNMPv3 のパスワードの復号 (Secrets.psm1) と、警告の記録 (AppLog.psm1) に使う。必要なものだけを読み込む
# このファイルは modules\monitoring にあり、2 つの部品は土台の部品のフォルダ modules\core にある。
# 「1 つ上 (modules) → core」の順にたどる。このファイルを別のフォルダへ移したら、ここも合わせて直すこと
$coreModulesDir = Join-Path (Split-Path -Parent $PSScriptRoot) "core"
Import-Module (Join-Path $coreModulesDir "Secrets.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
Import-Module (Join-Path $coreModulesDir "AppLog.psm1") -DisableNameChecking -ErrorAction SilentlyContinue

# ── 1. SharpSnmpLib の初期化 ────────────────────────────────────────────────

function Initialize-SnmpLibrary {
    # moduleDir にある SharpSnmpLib.dll を読み込む。ファイルがなければ何もしない
    param([string]$moduleDir)
    if ([string]::IsNullOrWhiteSpace($moduleDir)) { return }
    $dllPath = Join-Path $moduleDir "SharpSnmpLib.dll"
    if (Test-Path $dllPath) {
        Add-Type -Path $dllPath -ErrorAction SilentlyContinue
    }
}

# ── 2. Web / SSL証明書チェック ─────────────────────────────────────────────
# 名前の注意: 以前は Check-WebAndSslEndpoint という名前だった。「Check」は PowerShell が決めている動詞の一覧
# (Get-Verb で見られる) に無いので、このモジュールを読み込むたびに「承認されていない動詞」の警告が画面に出ていた。
# 別スレッド群への読み込み ($iss.ImportPSModule) には警告を止める指定 (-DisableNameChecking) が無いため、
# 一覧にある動詞「Test」(確かめる) に名前を変えた。関数を足すときも、Get-Verb にある動詞を使うこと

function Test-WebAndSslEndpoint {
    <#
    .SYNOPSIS
        URL に接続して、応答と SSL 証明書の残り日数を確認します。
    .OUTPUTS
        Success / StatusCode / ResponseTimeMs / SslDaysRemaining / SslSubject / SslIssuer / Error を持つハッシュテーブル。
        404 や 500 が返ると Success は $false で、StatusCode に番号が入ります。
    .NOTES
        監視対象の機器は自己署名証明書が多いので、証明書の検証はしません。
        期限を読むための確認で、相手が本物かどうかは確かめていません。
    #>
    param([string]$url, [int]$timeoutMs = 4000)
    $res = @{
        Success = $false
        StatusCode = 0
        ResponseTimeMs = 0
        SslDaysRemaining = $null
        SslSubject = ""
        SslIssuer = ""
        Error = ""
    }
    if ([string]::IsNullOrWhiteSpace($url)) { return $res }
    if ($url -notmatch '^https?://') { $url = "http://$url" }
    
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        # 【証明書の受け取り役 (NdmCertCapture)】
        # 目的: 接続のときに相手から届いた証明書を覚えておき、あとで期限を読む。自己署名証明書も受け入れる (検証はしない)。
        # なぜ必要か: PowerShell 7 (.NET の新しい版) では、接続のあとに $req.ServicePoint.Certificate を読んでも
        #   常に空になり、証明書の期限が出なかった。接続のときの確認の呼び出し (ServerCertificateValidationCallback) には
        #   7 でも 5.1 でも証明書が渡されるので、そこで受け取る。
        # なぜ C# で書くのか: PowerShell のスクリプトブロックを確認の呼び出しに使うと、別スレッドで呼ばれたときに止まることがある。
        #   C# のクラスなら、どのスレッドから呼ばれても動く。
        # 変更するときの注意: 同じクラスを Server.ps1 の Test-WebAndSslEndpoint でも定義している。
        #   同じプロセスで中身の違う同じ名前のクラスは作れないので、2 か所の C# の文は同じにすること
        #   (tests\SslCertificate.Tests.ps1 が同じであることを確かめる)
        if (-not ("NdmCertCapture" -as [type])) {
            Add-Type -TypeDefinition @"
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
public class NdmCertCapture {
    public X509Certificate2 Certificate;
    public bool Accept(object sender, X509Certificate certificate, X509Chain chain, SslPolicyErrors errors) {
        if (certificate != null) { Certificate = new X509Certificate2(certificate); }
        return true;
    }
    public RemoteCertificateValidationCallback GetCallback() { return Accept; }
}
"@ -ErrorAction SilentlyContinue
        }
        $certCapture = New-Object NdmCertCapture
        $req = [System.Net.HttpWebRequest]::Create($url)
        $req.Timeout = $timeoutMs
        $req.AllowAutoRedirect = $true
        $req.ServerCertificateValidationCallback = $certCapture.GetCallback() # 自己署名証明書も許可し、届いた証明書を覚える
        $resp = $req.GetResponse()
        $sw.Stop()
        $res.Success = $true
        $res.StatusCode = [int]$resp.StatusCode
        $res.ResponseTimeMs = [int]$sw.ElapsedMilliseconds

        # 期限を読む証明書: 受け取り役が覚えたもの。無いときは ServicePoint のもの (5.1 で前の接続を使い回したときは、
        #   確認の呼び出しが起きず受け取り役が空になるが、ServicePoint には証明書が残っている)
        $sslCert = $null
        if ($url.StartsWith("https://", [System.StringComparison]::OrdinalIgnoreCase)) {
            if ($null -ne $certCapture.Certificate) { $sslCert = $certCapture.Certificate }
            elseif ($req.ServicePoint.Certificate) { $sslCert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 $req.ServicePoint.Certificate }
        }
        if ($null -ne $sslCert) {
            $cert = $sslCert
            $exp = $cert.NotAfter
            $remaining = [math]::Floor(($exp - (Get-Date)).TotalDays)
            $res.SslDaysRemaining = [int]$remaining
            $res.SslSubject = $cert.Subject
            $res.SslIssuer = $cert.Issuer
        }
        $resp.Close()
    } catch [System.Net.WebException] {
        $sw.Stop()
        $res.ResponseTimeMs = [int]$sw.ElapsedMilliseconds
        # $_ はエラー記録なので、応答は $_.Exception.Response にある (以前は常に空で、404 等でも状態コードが 0 になり、
        #  応答も閉じられずに接続が残り、同じサイトへの次の確認がタイムアウトしていた)
        $errResp = $_.Exception.Response
        if ($errResp) {
            $res.StatusCode = [int]$errResp.StatusCode
            try { $errResp.Close() } catch {}
        }
        $res.Error = $_.Exception.Message
    } catch {
        $sw.Stop()
        $res.Error = $_.Exception.Message
    }
    return $res
}

# ── 3. SNMP Get / Walk Unified (v1 / v2c / v3) ──────────────────────────────

# 警告を debug.log へ書いた組み合わせ。問い合わせのたびに同じ行が増えないよう、スレッドごとに 1 回だけ書く
$script:SnmpPrivacyWarned = @{}

function New-SnmpV3PrivacyProvider {
    <#
    .SYNOPSIS
        SNMPv3 の設定に合う「暗号化の部品」を作ります。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        SNMPv3 では、通信の中身を暗号化できます。暗号化の方式は機器の設定と同じものを選ぶ必要があります。
    .PARAMETER AuthProvider
        パスワードの確認 (認証) の部品。SNMPv3 の決まりで、暗号化するには認証も必要です。
    .PARAMETER PrivProto
        none (暗号化なし) / DES / AES / AES128。AES と AES128 は同じ 128 ビットの方式で、大文字小文字は区別しません。
    .OUTPUTS
        SharpSnmpLib の暗号化の部品。暗号化できない設定のときは例外になります。
    .NOTES
        暗号化を指定されたのに暗号化できないときは、暗号化なしで送らずに例外にします
        (以前は AES を指定しても暗号化なしで送っていて、利用者には暗号化されているように見えていた)。
        呼び出し元の catch が受けるので、その機器の SNMP の値は取得できなくなります。理由は debug.log に残します。

        AES192 / AES256 は機器によって鍵の作り方が違い、実機で確かめられないので、対応していません。
        追加するときは、実機との通信で確かめてください。
        SNMP の処理は Server.ps1 と、このファイルの両方にありますが、方式の選択はこの関数の 1 か所だけです。
    #>
    param(
        $AuthProvider,
        [string]$AuthProto = "none",
        [string]$PrivProto = "none",
        [string]$PrivPass = ""
    )
    $priv = ([string]$PrivProto).Trim().ToUpperInvariant()
    if ([string]::IsNullOrEmpty($priv) -or $priv -eq "NONE") {
        return New-Object Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider $AuthProvider
    }

    $reason = $null
    if ($AuthProto -notin @("MD5", "SHA")) {
        $reason = "encryption needs MD5 or SHA authentication"
    }
    elseif ($priv -notin @("DES", "AES", "AES128")) {
        $reason = "this encryption protocol is not supported"
    }
    if ($reason) {
        $key = "$AuthProto|$priv"
        if (-not $script:SnmpPrivacyWarned.ContainsKey($key)) {
            $script:SnmpPrivacyWarned[$key] = $true
            # パスワードは書かない。設定の組み合わせだけを残す
            # 記録先 (debug.log) は system フォルダ。このファイルは system\modules\monitoring にあるので 2 つ上になる
            $systemDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
            try { Write-ServerLog -message "SNMPv3 query skipped (auth=$AuthProto, priv=$priv): $reason." -level "WARN" -baseDir $systemDir } catch {}
        }
        throw "SNMPv3 (auth=$AuthProto, priv=$priv): $reason."
    }

    $phrase = New-Object Lextm.SharpSnmpLib.OctetString $PrivPass
    if ($priv -eq "DES") {
        return New-Object Lextm.SharpSnmpLib.Security.DESPrivacyProvider $phrase, $AuthProvider
    }
    return New-Object Lextm.SharpSnmpLib.Security.AESPrivacyProvider $phrase, $AuthProvider
}

function Invoke-SnmpGetUnified {
    <#
    .SYNOPSIS
        指定した項目 (OID) の値を機器から読み取ります。v1 / v2c / v3 に対応します。
    .PARAMETER Community
        v1 / v2c の合言葉。v3 では使いません。
    .PARAMETER AuthPass
        v3 の認証パスワード。暗号化された値 ("enc:" で始まる) は自動で復号します。PrivPass も同じです。
    .PARAMETER Oids
        読み取る項目の番号の一覧。
    .OUTPUTS
        OID と Data を持つオブジェクトの配列。失敗すると空の配列を返し、例外にはしません。
    .NOTES
        v3 の認証は MD5 / SHA、暗号化は DES / AES (128 ビット) に対応します。詳しくは New-SnmpV3PrivacyProvider を見てください。
    #>
    param(
        [string]$IP,
        [int]$Port = 161,
        [string]$Community = "public",
        [string]$Version = "v2c",
        [string]$User = "",
        [string]$AuthProto = "none",
        [string]$AuthPass = "",
        [string]$PrivProto = "none",
        [string]$PrivPass = "",
        [string[]]$Oids,
        [int]$Timeout = 2000
    )
    if ([string]::IsNullOrWhiteSpace($IP)) { return @() }
    
    # 暗号化パスワードの自動復号
    if ($AuthPass -and $AuthPass.StartsWith("enc:")) { $AuthPass = Unprotect-SecretString $AuthPass }
    if ($PrivPass -and $PrivPass.StartsWith("enc:")) { $PrivPass = Unprotect-SecretString $PrivPass }

    try {
        $ipAddr = [System.Net.IPAddress]::Parse($IP)
        $endpoint = New-Object System.Net.IPEndPoint $ipAddr, $Port
        
        if ($Version -eq "v3") {
            $discovery = New-Object Lextm.SharpSnmpLib.Messaging.Discovery 1, 1, 1024
            $report = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($discovery, $Timeout, $endpoint)
            
            $authProvider = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair.AuthenticationProvider
            if ($AuthProto -eq "MD5") {
                $authProvider = New-Object Lextm.SharpSnmpLib.Security.MD5AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
            } elseif ($AuthProto -eq "SHA") {
                $authProvider = New-Object Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
            }
            
            $privacyProvider = New-SnmpV3PrivacyProvider -AuthProvider $authProvider -AuthProto $AuthProto -PrivProto $PrivProto -PrivPass $PrivPass
            
            $userObj = New-Object Lextm.SharpSnmpLib.Security.User (New-Object Lextm.SharpSnmpLib.OctetString $User), $privacyProvider
            $registry = New-Object Lextm.SharpSnmpLib.Security.UserRegistry
            $registry.Add($userObj) | Out-Null
            
            $variableList = New-Object Collections.Generic.List[Lextm.SharpSnmpLib.Variable]
            foreach ($oid in $Oids) {
                $variableList.Add($(New-Object Lextm.SharpSnmpLib.Variable (New-Object Lextm.SharpSnmpLib.ObjectIdentifier $oid)))
            }
            
            $msgId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextMessageId
            $reqId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextRequestId
            $request = New-Object Lextm.SharpSnmpLib.Messaging.GetRequestMessage (
                [Lextm.SharpSnmpLib.VersionCode]::V3,
                $msgId,
                $reqId,
                (New-Object Lextm.SharpSnmpLib.OctetString $User),
                $variableList,
                $privacyProvider,
                $report
            )
            
            $response = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($request, $Timeout, $endpoint, $registry)
            $resVars = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($response)
            
            $result = [System.Collections.Generic.List[PSCustomObject]]::new()
            foreach ($v in $resVars) {
                $result.Add([PSCustomObject]@{
                    OID  = $v.Id.ToString()
                    Data = $v.Data.ToString()
                })
            }
            return $result.ToArray()
        } else {
            $variableList = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
            foreach ($oid in $Oids) {
                $variableList.Add([Lextm.SharpSnmpLib.Variable]::new([Lextm.SharpSnmpLib.ObjectIdentifier]::new($oid)))
            }
            $versionEnum = if ($Version -eq "V1" -or $Version -eq "v1") { [Lextm.SharpSnmpLib.VersionCode]::V1 } else { [Lextm.SharpSnmpLib.VersionCode]::V2 }
            $message = [Lextm.SharpSnmpLib.Messaging.Messenger]::Get(
                $versionEnum, 
                $endpoint, 
                $Community, 
                $variableList, 
                $Timeout
            )
            $result = [System.Collections.Generic.List[PSCustomObject]]::new()
            foreach ($v in $message) {
                $result.Add([PSCustomObject]@{
                    OID  = $v.Id.ToString()
                    Data = $v.Data.ToString()
                })
            }
            return $result.ToArray()
        }
    } catch {
        return @()
    }
}

# SNMPv3 の Walk で読む行数の上限 (Get-SnmpV3SubtreeRows が使う)。
# 安全のための上限で、ふつうの機器ではここまで届かない。届いたときは debug.log に 1 行残す。
# 以前は 200 行で止めていて、MAC アドレスを 200 個より多く覚えたスイッチでは、MAC アドレスの表やポートの表が
# 途中までしか読めず、構成図の線に親のポートの通信量が出なかった (v2c には上限が無いのに v3 だけ止まっていた)。
# 変更するときの注意: 1 行ごとに機器へ問い合わせるので、行数に比例して時間がかかる (LAN で 1 行数ミリ秒)。
#   SNMPv3 の決まりでは、最初の問い合わせ (Discovery) から 150 秒ほど過ぎると機器に断られることがあるため、
#   上限を大きくしすぎないこと。
$script:SnmpV3WalkMaxRows = 20000

function Get-SnmpV3SubtreeRows {
    <#
    .SYNOPSIS
        SNMPv3 で、RootOid より下の項目を、1 行ずつ (GetNext を繰り返して) 読み取ります。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        SNMP の表 (ポートの一覧や MAC アドレスの表など) は、「この番号の次の項目をください」(GetNext) を
        繰り返すと、端から順に 1 行ずつ読めます。これを Walk (歩くように順に読む) と呼びます。
        v2c はライブラリの Walk をそのまま使えますが、このライブラリ (SharpSnmpLib 7.5) の Walk には
        SNMPv3 の暗号化の部品を渡せる形が無いため、v3 だけはここで GetNext を繰り返します。
    .PARAMETER RootOid
        読み始める項目の番号 (Lextm.SharpSnmpLib.ObjectIdentifier)。この番号より下だけを読みます。
    .PARAMETER PrivacyProvider
        New-SnmpV3PrivacyProvider で作った暗号化の部品。Report は最初の問い合わせ (Discovery) の応答、
        Registry は利用者の一覧 (UserRegistry) です。どれも呼び出し側で作って渡します。
    .OUTPUTS
        OID と Data を持つオブジェクトを 1 行ずつ返します (受け取る側の @(...) で配列になります)。
        途中で問い合わせが失敗したとき (応答が無いなど) は例外にします。受け取る側の catch で受けてください。
    .NOTES
        【読み終わりの判定】次のどれかで止めます。
          - 返ってきた番号が RootOid の下でなくなった (RootOid + "." で始まらない)
            以前の Server.ps1 の写しは「.」を付けずに比べていたため、1.3.6.1.2.1.2.2.1.1 を読むときに、
            別の列の 1.3.6.1.2.1.2.2.1.10 まで読み込んでいた。
          - 表の終わり (EndOfMibView) が返ってきた
          - 番号が前に進まない (同じ番号や、前の番号が返ってきた)。おかしな機器で止まらなくなるのを防ぐ
          - 上限 ($script:SnmpV3WalkMaxRows 行) に届いた。理由を debug.log に残す
        【なぜ 1 か所にまとめたか】Server.ps1 の $snmpHelpersScript と、このファイルの Invoke-SnmpWalkUnified の
        両方が v3 の Walk を持っていて、以前は片方 (このファイル) がライブラリに無い呼び方をしていたため、
        時間のかかる処理のスレッド群 (機器の詳細の SNMP 情報) で、v3 の機器の表が黙って空になっていた。
        今は両方がこの関数を呼ぶので、読み方を直すときはここだけ直せばよい。
    #>
    param(
        $Endpoint,
        $RootOid,
        [string]$User,
        $PrivacyProvider,
        $Report,
        $Registry,
        [int]$Timeout = 2000
    )
    $rootText = $RootOid.ToString()
    $prefix = $rootText + "."
    $currentOid = $RootOid
    $count = 0
    while ($true) {
        if ($count -ge $script:SnmpV3WalkMaxRows) {
            # 記録先 (debug.log) は system フォルダ。このファイルは system\modules\monitoring にあるので 2 つ上になる
            $systemDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
            try { Write-ServerLog -message "SNMPv3 walk of $rootText stopped after $count rows (limit). The rest of the table was not read." -level "WARN" -baseDir $systemDir } catch {}
            break
        }
        $variableList = New-Object Collections.Generic.List[Lextm.SharpSnmpLib.Variable]
        $variableList.Add((New-Object Lextm.SharpSnmpLib.Variable $currentOid))
        $msgId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextMessageId
        $reqId = [Lextm.SharpSnmpLib.Messaging.Messenger]::NextRequestId
        $request = New-Object Lextm.SharpSnmpLib.Messaging.GetNextRequestMessage (
            [Lextm.SharpSnmpLib.VersionCode]::V3,
            $msgId,
            $reqId,
            (New-Object Lextm.SharpSnmpLib.OctetString $User),
            $variableList,
            $PrivacyProvider,
            $Report
        )
        $response = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($request, $Timeout, $Endpoint, $Registry)
        $resVars = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::Variables($response)
        if ($null -eq $resVars -or $resVars.Count -eq 0) { break }

        $nextVar = $resVars[0]
        $nextOid = $nextVar.Id
        $nextText = $nextOid.ToString()
        if (-not $nextText.StartsWith($prefix)) { break }
        if ($null -ne $nextVar.Data -and $nextVar.Data.TypeCode -eq [Lextm.SharpSnmpLib.SnmpType]::EndOfMibView) { break }
        if ($nextOid.CompareTo($currentOid) -le 0) { break }

        [PSCustomObject]@{
            OID  = $nextText
            Data = $nextVar.Data.ToString()
        }
        $currentOid = $nextOid
        $count++
    }
}

function Invoke-SnmpWalkUnified {
    <#
    .SYNOPSIS
        OIDStart より下の項目をまとめて読み取ります (例: すべてのポートの通信量)。
    .OUTPUTS
        OID と Data を持つオブジェクトの配列。失敗すると空の配列を返し、例外にはしません。
    .NOTES
        引数と認証の扱いは Invoke-SnmpGetUnified と同じです。v3 の設定を直すときは両方を直してください。
        v3 で 1 行ずつ読む処理は Get-SnmpV3SubtreeRows にあります (読み終わりの判定や上限もそこ)。
        【返し方の注意 (Get と Walk の両方)】結果は「return $result.ToArray()」で、1 行ずつ返す形にしています。
        「return ,$result.ToArray()」(先頭にカンマ) に変えないでください。カンマを付けると配列がまるごと 1 個として返り、
        呼び出し側の @(...) が「全部の行をまとめた 1 件」になります。すると foreach で 1 行ずつ読めず、
        $row.Data が全部の値をつなげた文字列になって、通信量・MAC アドレス・隣接機器などの読み取りが壊れます
        (Server.ps1 の Invoke-DeviceWalk は @(...) で受けています)。
        【どちらの関数が動くか】Server.ps1 の $snmpHelpersScript にも同じ名前の関数があります。
          - メインのスレッドと、Ping・SNMP などの見張りのスレッド: Server.ps1 の関数 (あとから作るので、こちらより優先される)
          - 時間のかかる処理のスレッド群 ($asyncWorkerPool。機器の詳細の SNMP 情報など): この関数
            (スレッド群の準備 ($iss) でモジュールとして読み込んだ関数は、同じ名前の写しより優先されるため)
        どちらも動くので、2 つの返し方と v3 の扱いをそろえておくこと。
    #>
    param(
        [string]$IP,
        [int]$Port = 161,
        [string]$Community = "public",
        [string]$Version = "v2c",
        [string]$User = "",
        [string]$AuthProto = "none",
        [string]$AuthPass = "",
        [string]$PrivProto = "none",
        [string]$PrivPass = "",
        [string]$OIDStart,
        [int]$Timeout = 2000
    )
    if ([string]::IsNullOrWhiteSpace($IP) -or [string]::IsNullOrWhiteSpace($OIDStart)) { return @() }

    # 暗号化パスワードの自動復号
    if ($AuthPass -and $AuthPass.StartsWith("enc:")) { $AuthPass = Unprotect-SecretString $AuthPass }
    if ($PrivPass -and $PrivPass.StartsWith("enc:")) { $PrivPass = Unprotect-SecretString $PrivPass }

    try {
        $ipAddr = [System.Net.IPAddress]::Parse($IP)
        $endpoint = New-Object System.Net.IPEndPoint $ipAddr, $Port
        $rootOid = New-Object Lextm.SharpSnmpLib.ObjectIdentifier $OIDStart
        
        if ($Version -eq "v3") {
            $discovery = New-Object Lextm.SharpSnmpLib.Messaging.Discovery 1, 1, 1024
            $report = [Lextm.SharpSnmpLib.Messaging.SnmpMessageExtension]::GetResponse($discovery, $Timeout, $endpoint)
            
            $authProvider = [Lextm.SharpSnmpLib.Security.DefaultPrivacyProvider]::DefaultPair.AuthenticationProvider
            if ($AuthProto -eq "MD5") {
                $authProvider = New-Object Lextm.SharpSnmpLib.Security.MD5AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
            } elseif ($AuthProto -eq "SHA") {
                $authProvider = New-Object Lextm.SharpSnmpLib.Security.SHA1AuthenticationProvider (New-Object Lextm.SharpSnmpLib.OctetString $AuthPass)
            }
            
            $privacyProvider = New-SnmpV3PrivacyProvider -AuthProvider $authProvider -AuthProto $AuthProto -PrivProto $PrivProto -PrivPass $PrivPass
            
            $userObj = New-Object Lextm.SharpSnmpLib.Security.User (New-Object Lextm.SharpSnmpLib.OctetString $User), $privacyProvider
            $registry = New-Object Lextm.SharpSnmpLib.Security.UserRegistry
            $registry.Add($userObj) | Out-Null
            
            # 以前はここで、暗号化の部品を渡す形の Messenger.Walk (引数 9 個) を呼んでいた。
            # このライブラリ (SharpSnmpLib 7.5) にはその形が無く、毎回例外 → 下の catch で空の配列になり、
            # v3 の機器の表 (ポート・経路・CPU など) が、エラーも出ずに空になっていた。
            $result = [System.Collections.Generic.List[PSCustomObject]]::new()
            foreach ($row in (Get-SnmpV3SubtreeRows -Endpoint $endpoint -RootOid $rootOid -User $User -PrivacyProvider $privacyProvider -Report $report -Registry $registry -Timeout $Timeout)) {
                $result.Add($row)
            }
            return $result.ToArray()
        } else {
            $vList = [System.Collections.Generic.List[Lextm.SharpSnmpLib.Variable]]::new()
            $versionEnum = if ($Version -eq "V1" -or $Version -eq "v1") { [Lextm.SharpSnmpLib.VersionCode]::V1 } else { [Lextm.SharpSnmpLib.VersionCode]::V2 }
            [Lextm.SharpSnmpLib.Messaging.Messenger]::Walk(
                $versionEnum,
                $endpoint,
                $Community,
                $rootOid,
                $vList,
                $Timeout,
                [Lextm.SharpSnmpLib.Messaging.WalkMode]::WithinSubtree
            ) | Out-Null

            $result = [System.Collections.Generic.List[PSCustomObject]]::new()
            foreach ($v in $vList) {
                $result.Add([PSCustomObject]@{
                    OID  = $v.Id.ToString()
                    Data = $v.Data.ToString()
                })
            }
            return $result.ToArray()
        }
    } catch {
        return @()
    }
}

# ── SNMP Trap の解析 ─────────────────────────────────────────────────────────
# 【初心者向けの簡単な解説】
# SNMP Trap は、機器が「ポートが切れた」「再起動した」などを自分から知らせてくる通知です。
# データは BER という「種類・長さ・中身」を繰り返す形式の 2 進データで届くので、ここで読み解きます。
# SNMP モジュールが入っていない PC でも受信できるよう、外部ライブラリは使いません。

function Read-BerElement {
    # $offset の位置にある 1 要素の「種類 (tag)・中身の開始位置・中身の長さ」を返す
    param([byte[]]$buffer, [int]$offset, [int]$limit)
    if ($offset + 2 -gt $limit) { throw "BER: データが途中で切れています" }
    $tag = [int]$buffer[$offset]
    $lengthByte = [int]$buffer[$offset + 1]
    $valueStart = $offset + 2
    $length = $lengthByte
    if ($lengthByte -ge 0x80) {
        $lengthBytes = $lengthByte -band 0x7F
        if ($lengthBytes -lt 1 -or $lengthBytes -gt 4 -or ($valueStart + $lengthBytes) -gt $limit) { throw "BER: 長さの形式が不正です" }
        $length = [long]0
        for ($i = 0; $i -lt $lengthBytes; $i++) { $length = ($length * 256) + $buffer[$valueStart + $i] }
        $valueStart += $lengthBytes
    }
    if ($valueStart + $length -gt $limit) { throw "BER: 長さがデータの範囲を超えています" }
    return @{ Tag = $tag; ValueStart = $valueStart; Length = [int]$length; End = $valueStart + [int]$length }
}

function ConvertFrom-BerOid {
    # OID の 2 進データを "1.3.6.1..." の文字に直す
    # 先頭の 1 バイトに最初の 2 つの番号が入り、以降は 1 バイトの 7 ビットずつをつなげて 1 つの番号にする (最上位ビットが 1 なら続きがある)
    param([byte[]]$buffer, [int]$start, [int]$length)
    if ($length -lt 1) { return "" }
    $first = [int]$buffer[$start]
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add([string][math]::Min(2, [math]::Floor($first / 40)))
    $parts.Add([string]($first - (40 * [math]::Min(2, [math]::Floor($first / 40)))))
    [uint64]$value = 0
    for ($i = $start + 1; $i -lt $start + $length; $i++) {
        $value = ($value * 128) + ($buffer[$i] -band 0x7F)
        if (($buffer[$i] -band 0x80) -eq 0) {
            $parts.Add([string]$value)
            $value = 0
        }
    }
    return ($parts -join ".")
}

function ConvertFrom-BerValue {
    # 変数の中身を、画面に出せる文字に直す
    param([byte[]]$buffer, [hashtable]$element)
    $start = $element.ValueStart
    $length = $element.Length
    # 中身が空の値 (noSuchObject など) はよく届く正常なデータ。読み飛ばす
    if ($length -le 0) { return "" }
    switch ($element.Tag) {
        0x02 {
            # INTEGER (符号付き整数)
            if ($length -eq 0) { return "0" }
            [long]$number = if ($buffer[$start] -ge 0x80) { -1 } else { 0 }
            for ($i = 0; $i -lt [math]::Min($length, 8); $i++) { $number = ($number * 256) + $buffer[$start + $i] }
            return [string]$number
        }
        0x04 {
            # OCTET STRING: 文字として読めれば文字で、読めなければ 16 進で表す
            $isText = $true
            for ($i = $start; $i -lt $start + $length; $i++) {
                $b = $buffer[$i]
                if ($b -lt 0x20 -and $b -ne 0x09 -and $b -ne 0x0A -and $b -ne 0x0D) { $isText = $false; break }
            }
            if ($isText) { return [System.Text.Encoding]::UTF8.GetString($buffer, $start, $length) }
            return ([System.BitConverter]::ToString($buffer, $start, $length) -replace '-', ':')
        }
        0x05 { return "" }
        0x06 { return (ConvertFrom-BerOid $buffer $start $length) }
        0x40 {
            # IpAddress
            if ($length -eq 4) { return "$($buffer[$start]).$($buffer[$start + 1]).$($buffer[$start + 2]).$($buffer[$start + 3])" }
            return ""
        }
        { $_ -in @(0x41, 0x42, 0x43, 0x46) } {
            # Counter32 / Gauge32 / TimeTicks / Counter64 (符号なし整数)
            # 大きな値は先頭に 0 が付いて 9 バイトになるので、先頭の 0 を飛ばしてから読む
            [uint64]$number = 0
            $first = $start
            while ($first -lt ($start + $length - 1) -and $buffer[$first] -eq 0) { $first++ }
            $lastExclusive = [math]::Min($start + $length, $first + 8)
            for ($i = $first; $i -lt $lastExclusive; $i++) { $number = ($number * 256) + $buffer[$i] }
            return [string]$number
        }
        default { return ([System.BitConverter]::ToString($buffer, $start, $length) -replace '-', ':') }
    }
}

function ConvertFrom-SnmpTrapPacket {
    <#
    .SYNOPSIS
        受信した UDP データを SNMP Trap (v1 / v2c Trap / v2c Inform) として解析します。
        SNMPv3 は暗号化されていて読めないため Version = "v3" だけを返します。形式が不正なときは例外を投げます。
    .OUTPUTS
        Version / Pdu ("Trap" または "Inform") / PduTagOffset / TrapOid / Enterprise / AgentAddress / UptimeTicks / VarBinds を持つハッシュテーブル。
        Server.ps1 は PduTagOffset の位置の 1 バイトを書き換えて、Inform への返事を作ります。
    .NOTES
        コミュニティ名の確認はしていません。どの機器からの通知でも読み解きます。
    #>
    param([Parameter(Mandatory = $true)][byte[]]$Packet)

    $message = Read-BerElement $Packet 0 $Packet.Length
    if ($message.Tag -ne 0x30) { throw "SNMP のデータではありません" }
    $limit = $message.End

    $versionEl = Read-BerElement $Packet $message.ValueStart $limit
    if ($versionEl.Tag -ne 0x02) { throw "SNMP のバージョンを読み取れません" }
    $versionCode = [int](ConvertFrom-BerValue $Packet $versionEl)
    if ($versionCode -eq 3) { return @{ Version = "v3"; Pdu = "Trap"; VarBinds = @() } }
    if ($versionCode -ne 0 -and $versionCode -ne 1) { throw "未対応の SNMP バージョンです: $versionCode" }

    $communityEl = Read-BerElement $Packet $versionEl.End $limit
    if ($communityEl.Tag -ne 0x04) { throw "コミュニティ名を読み取れません" }
    $pduEl = Read-BerElement $Packet $communityEl.End $limit

    $result = @{
        Version     = if ($versionCode -eq 0) { "v1" } else { "v2c" }
        Pdu         = "Trap"
        PduTagOffset = $communityEl.End
        TrapOid     = ""
        TrapName    = ""
        Enterprise  = ""
        AgentAddress = ""
        UptimeTicks = ""
        VarBinds    = @()
    }

    $pos = $pduEl.ValueStart
    if ($pduEl.Tag -eq 0xA4) {
        # SNMPv1 Trap: 送信元の種類・アドレス・Trap 番号が決まった順で並ぶ
        if ($versionCode -ne 0) { throw "バージョンと Trap の形式が一致しません" }
        $enterpriseEl = Read-BerElement $Packet $pos $pduEl.End
        $result.Enterprise = ConvertFrom-BerValue $Packet $enterpriseEl
        $agentEl = Read-BerElement $Packet $enterpriseEl.End $pduEl.End
        $result.AgentAddress = ConvertFrom-BerValue $Packet $agentEl
        $genericEl = Read-BerElement $Packet $agentEl.End $pduEl.End
        $generic = [int](ConvertFrom-BerValue $Packet $genericEl)
        $specificEl = Read-BerElement $Packet $genericEl.End $pduEl.End
        $specific = [int](ConvertFrom-BerValue $Packet $specificEl)
        $timeEl = Read-BerElement $Packet $specificEl.End $pduEl.End
        $result.UptimeTicks = ConvertFrom-BerValue $Packet $timeEl
        # v2c と同じ形の番号にそろえる (RFC 3584 の対応表)
        $result.TrapOid = if ($generic -ge 0 -and $generic -le 5) { "1.3.6.1.6.3.1.1.5.$($generic + 1)" } else { "$($result.Enterprise).0.$specific" }
        $pos = $timeEl.End
    }
    elseif ($pduEl.Tag -eq 0xA7 -or $pduEl.Tag -eq 0xA6) {
        # SNMPv2c Trap / Inform: 番号類は変数の一覧の中に入っている
        if ($versionCode -ne 1) { throw "バージョンと Trap の形式が一致しません" }
        if ($pduEl.Tag -eq 0xA6) { $result.Pdu = "Inform" }
        $requestIdEl = Read-BerElement $Packet $pos $pduEl.End
        $errorEl = Read-BerElement $Packet $requestIdEl.End $pduEl.End
        $errorIndexEl = Read-BerElement $Packet $errorEl.End $pduEl.End
        $pos = $errorIndexEl.End
    }
    else {
        throw ("Trap ではない SNMP データです (種類: 0x{0:X2})" -f $pduEl.Tag)
    }

    # 変数の一覧 (上限 50 個。悪意あるデータで処理が重くならないようにする)
    $listEl = Read-BerElement $Packet $pos $pduEl.End
    if ($listEl.Tag -ne 0x30) { throw "変数の一覧を読み取れません" }
    $binds = [System.Collections.Generic.List[hashtable]]::new()
    $pos = $listEl.ValueStart
    while ($pos -lt $listEl.End -and $binds.Count -lt 50) {
        $bindEl = Read-BerElement $Packet $pos $listEl.End
        if ($bindEl.Tag -ne 0x30) { throw "変数の形式が不正です" }
        $oidEl = Read-BerElement $Packet $bindEl.ValueStart $bindEl.End
        $valueEl = Read-BerElement $Packet $oidEl.End $bindEl.End
        $oid = ConvertFrom-BerValue $Packet $oidEl
        $value = ConvertFrom-BerValue $Packet $valueEl
        if ($oid -eq "1.3.6.1.2.1.1.3.0") { $result.UptimeTicks = $value }
        elseif ($oid -eq "1.3.6.1.6.3.1.1.4.1.0") { $result.TrapOid = $value }
        else { $binds.Add(@{ Oid = $oid; Value = $value }) }
        $pos = $bindEl.End
    }
    $result.VarBinds = $binds.ToArray()
    return $result
}

function Get-SnmpSystemInfoBulk {
    <#
    .SYNOPSIS
        複数の機器に SNMP (v2c) で機器名と説明を一度に問い合わせます。スキャンの結果の表示に使います。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        SNMP に対応した機器は、自分の名前 (sysName) と説明 (sysDescr: 機種や OS など) を教えてくれます。
        1 台ずつ応答を待つと遅いので、全台へ先に送ってから、届いた順に受け取ります。
        SNMP モジュールが入っていない PC でも動くよう、外部ライブラリは使いません。
    .PARAMETER Ips
        問い合わせる機器のアドレス。
    .PARAMETER Community
        SNMP の合言葉。
    .PARAMETER TimeoutMs
        応答を待つ時間の合計。応答しない機器があっても、この時間で終わります。
    .OUTPUTS
        IP アドレスをキー、Name と Description を持つハッシュテーブルを値とするハッシュテーブル。応答のない機器は含みません。
    .NOTES
        応答がないのは珍しくありません (SNMP が無効、合言葉が違うなど)。失敗は例外にしません。
        機器によっては、合言葉の違う問い合わせを受けると警告の通知 (authenticationFailure) を出します。
    #>
    param(
        [string[]]$Ips,
        [string]$Community = "public",
        [int]$Port = 161,
        [int]$TimeoutMs = 1200
    )

    $results = @{}
    if (-not $Ips -or $Ips.Count -eq 0) { return $results }

    # BER 形式 (種類・長さ・中身) の 1 要素を作る。インライン展開でスクリプトブロック呼び出しオーバーヘッドを排除
    $commBytes = [System.Text.Encoding]::ASCII.GetBytes($Community)
    $bindList = [byte[]]@(
        0x30, 12, 0x06, 8, 0x2B, 6, 1, 2, 1, 1, 1, 0, 0x05, 0,  # 1.3.6.1.2.1.1.1.0 (sysDescr)
        0x30, 12, 0x06, 8, 0x2B, 6, 1, 2, 1, 1, 5, 0, 0x05, 0   # 1.3.6.1.2.1.1.5.0 (sysName)
    )
    $pduPayload = [byte[]](@(0x02, 1, 1, 0x02, 1, 0, 0x02, 1, 0, 0x30, $bindList.Length) + $bindList)
    $pdu = [byte[]](@(0xA0, $pduPayload.Length) + $pduPayload)
    $commTlv = [byte[]](@(0x04, $commBytes.Length) + $commBytes)
    $msgPayload = [byte[]](@(0x02, 1, 1) + $commTlv + $pdu)
    $packet = [byte[]](@(0x30, $msgPayload.Length) + $msgPayload)

    $client = [System.Net.Sockets.UdpClient]::new(0)
    try {
        foreach ($ip in $Ips) {
            try { $null = $client.Send($packet, $packet.Length, $ip, $Port) } catch {}
        }
        $client.Client.ReceiveTimeout = 200
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        $remote = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
        while ((Get-Date) -lt $deadline -and $results.Count -lt $Ips.Count) {
            try { $reply = $client.Receive([ref]$remote) }
            catch { continue }   # 時間切れと、相手のポートが閉じているときの通知は、どちらも次の受信へ進む
            $source = $remote.Address.ToString()
            if ($Ips -notcontains $source) { continue }
            try {
                $message = Read-BerElement $reply 0 $reply.Length
                $version = Read-BerElement $reply $message.ValueStart $message.End
                $communityEl = Read-BerElement $reply $version.End $message.End
                $response = Read-BerElement $reply $communityEl.End $message.End
                if ($response.Tag -ne 0xA2) { continue }
                $requestId = Read-BerElement $reply $response.ValueStart $response.End
                $errorStatus = Read-BerElement $reply $requestId.End $response.End
                $errorIndex = Read-BerElement $reply $errorStatus.End $response.End
                $list = Read-BerElement $reply $errorIndex.End $response.End
                $info = @{ Name = ""; Description = "" }
                $pos = $list.ValueStart
                while ($pos -lt $list.End) {
                    $bind = Read-BerElement $reply $pos $list.End
                    $oidEl = Read-BerElement $reply $bind.ValueStart $bind.End
                    $valueEl = Read-BerElement $reply $oidEl.End $bind.End
                    $oid = ConvertFrom-BerOid $reply $oidEl.ValueStart $oidEl.Length
                    # 0x04 (文字) 以外は「その項目はありません」の知らせなどなので使わない
                    if ($valueEl.Tag -eq 0x04) {
                        $value = ConvertFrom-BerValue $reply $valueEl
                        if ($oid -eq "1.3.6.1.2.1.1.1.0") { $info.Description = $value }
                        elseif ($oid -eq "1.3.6.1.2.1.1.5.0") { $info.Name = $value }
                    }
                    $pos = $bind.End
                }
                $results[$source] = $info
            }
            catch { continue }   # 外部から届くデータなので、形式が不正なものは読み飛ばす
        }
    }
    finally { $client.Close() }
    return $results
}

function Get-SnmpTrapDisplay {
    <#
    .SYNOPSIS
        解析済みの Trap を、画面に出す重要度と説明文に直します。
    .OUTPUTS
        Severity と Message を持つハッシュテーブル。知らない番号は「機器固有の通知」(Notice) にします。
    .NOTES
        画面の負担を抑えるため、Message は 2,000 文字で切ります。外部から届く文字を含むので、画面では escapeHTML を通してください。
    #>
    param([Parameter(Mandatory = $true)][hashtable]$Trap)

    $known = @{
        "1.3.6.1.6.3.1.1.5.1" = @{ Name = "coldStart"; Text = "機器が起動しました（電源投入など）"; Severity = "Notice" }
        "1.3.6.1.6.3.1.1.5.2" = @{ Name = "warmStart"; Text = "機器が再起動しました"; Severity = "Notice" }
        "1.3.6.1.6.3.1.1.5.3" = @{ Name = "linkDown"; Text = "ポートの接続が切れました"; Severity = "Warning" }
        "1.3.6.1.6.3.1.1.5.4" = @{ Name = "linkUp"; Text = "ポートの接続が回復しました"; Severity = "Informational" }
        "1.3.6.1.6.3.1.1.5.5" = @{ Name = "authenticationFailure"; Text = "SNMP の認証に失敗しました（コミュニティ名の誤りなど）"; Severity = "Warning" }
        "1.3.6.1.6.3.1.1.5.6" = @{ Name = "egpNeighborLoss"; Text = "隣接するルーターとの接続が失われました"; Severity = "Warning" }
    }
    $info = if ($known.ContainsKey([string]$Trap.TrapOid)) { $known[[string]$Trap.TrapOid] } else { @{ Name = [string]$Trap.TrapOid; Text = "機器固有の通知"; Severity = "Notice" } }

    $bindText = @($Trap.VarBinds | ForEach-Object { "$($_.Oid)=$($_.Value)" }) -join ", "
    $message = "[SNMP Trap $($Trap.Version)] $($info.Name): $($info.Text)"
    if ($bindText) { $message += " | $bindText" }
    if ($message.Length -gt 2000) { $message = $message.Substring(0, 2000) + "...(省略)" }
    return @{ Severity = $info.Severity; Message = $message }
}

# ── 構成図の線の通信量 (親の機器のポートごとの値) ─────────────────────────────
# 【初心者向けの簡単な解説】
# 構成図の線 (子の機器 → 親の機器) の真ん中には通信量を出しています。
# 親の機器 (スイッチなど) が SNMP に対応していれば、「子がつながっているポート」の値がいちばん正確です。
# 機器全体の値は全ポートの合計なので、線 1 本の量にはなりません。
# ここには、そのための計算の部品を置いています。SNMP の問い合わせはせず、受け取った値だけで計算するので、実機なしでテストできます。
#   - Get-PortRateMap   : カウンタ値から、ポートごとと機器全体の通信量 (Mbps) を計算する
#   - ConvertTo-MacKey  : MAC アドレスの書き方 (区切り・大文字小文字) をそろえる
#   - Get-FdbPortMap    : 親の機器の MAC アドレス表から「この MAC はどのポートの先にいるか」の表を作る
#   - Get-UplinkTraffic : 子の機器 1 台について、線に出す「親のポートの値」を決める
# テストは tests/Monitor.Tests.ps1 の「構成図の線の通信量」です。

function Get-PortRateMap {
    <#
    .SYNOPSIS
        前回と今回のポートごとのカウンタ値から、ポートごとと機器全体の通信量 (Mbps) を計算します。
    .PARAMETER CurIn
        今回の受信カウンタ。ポート番号 (ifIndex の文字列) → 受信したバイト数の累計。CurOut は送信。
    .PARAMETER PrevIn
        前回の受信カウンタ。PrevIn か PrevOut が $null なら初回なので、計算できず $null を返します。
    .PARAMETER Seconds
        前回から今回までの秒数。0 以下のときも $null を返します。
    .OUTPUTS
        @{ tx = 機器全体の送信 Mbps; rx = 受信 Mbps; ports = @{ "ifIndex" = @{ tx; rx } } }
        ports には、前回と今回の両方で送信・受信の値があるポートだけが入ります。
    .NOTES
        なぜポートごとに差を取るのか: 合計してから差を取ると、1 ポートのカウンタが一周・リセットしただけで、
        機器全体の値が負の値や数百 Gbps に狂うためです。機器全体の値は、ポートごとの差を足して作ります。
        カウンタは 32bit (ifInOctets / ifOutOctets) なので、一周したときは 2^32 を足します。
        それでも負や 2^32 を超えるときは、機器の再起動などでカウンタが 0 に戻ったとみなし、0 として扱います。
        変更時の注意: 64bit のカウンタ (ifHCInOctets) に変えるときは、一周の値 ($wrap) も変えてください。
    #>
    param([hashtable]$CurIn, [hashtable]$CurOut, [hashtable]$PrevIn, [hashtable]$PrevOut, [double]$Seconds)
    if ($Seconds -le 0 -or $null -eq $PrevIn -or $null -eq $PrevOut -or $null -eq $CurIn -or $null -eq $CurOut) { return $null }

    $wrap = 4294967296.0
    $sec = [double]$Seconds
    $factor = 8.0 / $sec / 1000000.0

    # 1 ポート分の「今回 - 前回」をインライン計算。前回の値がないポートは除外
    $dIn = @{}
    $sumIn = 0.0
    foreach ($k in $CurIn.Keys) {
        if ($PrevIn.ContainsKey($k)) {
            $d = [double]$CurIn[$k] - [double]$PrevIn[$k]
            if ($d -lt 0.0) { $d += $wrap }
            if ($d -lt 0.0 -or $d -gt $wrap) { $d = 0.0 }
            $dIn[[string]$k] = $d
            $sumIn += $d
        }
    }

    $dOut = @{}
    $sumOut = 0.0
    foreach ($k in $CurOut.Keys) {
        if ($PrevOut.ContainsKey($k)) {
            $d = [double]$CurOut[$k] - [double]$PrevOut[$k]
            if ($d -lt 0.0) { $d += $wrap }
            if ($d -lt 0.0 -or $d -gt $wrap) { $d = 0.0 }
            $dOut[[string]$k] = $d
            $sumOut += $d
        }
    }

    # 「受信 (In)」は機器がそのポートで受け取った量、「送信 (Out)」はそのポートから出した量
    $ports = @{}
    foreach ($k in $dIn.Keys) {
        if ($dOut.ContainsKey($k)) {
            $ports[$k] = @{
                tx = [math]::Round([double]$dOut[$k] * $factor, 2)
                rx = [math]::Round([double]$dIn[$k] * $factor, 2)
            }
        }
    }
    return @{
        tx    = [math]::Round($sumOut * $factor, 2)
        rx    = [math]::Round($sumIn * $factor, 2)
        ports = $ports
    }
}

function ConvertTo-MacKey {
    <#
    .SYNOPSIS
        MAC アドレスを「AA:BB:CC:DD:EE:FF」(大文字・コロン区切り) の形にそろえます。
    .OUTPUTS
        そろえた文字列。MAC アドレスとして読めない値 ("-" や空など) は空文字を返します。
    .NOTES
        機器や Windows の ARP 表によって「aa-bb-cc-dd-ee-ff」「AABBCCDDEEFF」「Hex-STRING: AA BB ...」と
        書き方が違うため、比べる前に必ずこの形にそろえます。
    #>
    param([string]$Mac)
    if ([string]::IsNullOrWhiteSpace($Mac)) { return '' }
    $hex = ($Mac -replace '^\s*Hex-STRING:\s*', '') -replace '[\s:\-\.]', ''
    if ($hex -notmatch '^[0-9A-Fa-f]{12}$') { return '' }
    return (($hex.ToUpper() -split '(?<=\G.{2})(?=.)') -join ':')
}

function Get-FdbPortMap {
    <#
    .SYNOPSIS
        親の機器 (スイッチなど) の MAC アドレス表から、「MAC アドレス → その MAC がいるポートの番号 (ifIndex)」の表を作ります。
    .PARAMETER FdbPortRows
        MAC アドレス表のポートの列を Walk した結果 (OID と Data の配列)。次のどちらの形でも読めます。
          dot1dTpFdbPort  1.3.6.1.2.1.17.4.3.1.2.<MAC の 6 つの数字>             値 = ブリッジのポート番号
          dot1qTpFdbPort  1.3.6.1.2.1.17.7.1.2.2.1.2.<VLAN 番号>.<MAC の 6 つの数字>  値 = ブリッジのポート番号
        どちらも OID の末尾 6 つの数字が MAC アドレス (10 進数) なので、末尾だけを読みます。
    .PARAMETER BasePortRows
        dot1dBasePortIfIndex (1.3.6.1.2.1.17.1.4.1.2.<ブリッジのポート番号>、値 = ifIndex) を Walk した結果。
    .OUTPUTS
        @{ "AA:BB:CC:DD:EE:FF" = "ifIndex" }
    .NOTES
        MAC アドレス表のポート番号は「ブリッジのポート番号」で、通信量の表の番号 (ifIndex) とは別の番号です。
        そのため BasePortRows で ifIndex に読み替えます。読み替え表が 1 件も取れない機器に限り、
        2 つの番号が同じとみなします (小型のスイッチの多くは同じ番号を使うため)。
        読み替え表があるのに載っていないポートは、間違ったポートを出さないよう使いません。
        ポート番号 0 は「機器自身」などポートが決まらない行なので使いません。
        同じ MAC が複数の VLAN で別のポートに見えたときは、最初に見つかったポートを使います。
    #>
    param($FdbPortRows, $BasePortRows)
    $bridgeToIf = @{}
    foreach ($r in @($BasePortRows)) {
        if ($null -eq $r) { continue }
        $bridgePort = ([string]$r.OID) -replace '^.*\.', ''
        $ifIndex = ([string]$r.Data).Trim()
        if ($ifIndex -match '^\d+$' -and $ifIndex -ne '0') { $bridgeToIf[$bridgePort] = $ifIndex }
    }

    $map = @{}
    foreach ($r in @($FdbPortRows)) {
        if ($null -eq $r) { continue }
        $parts = @(([string]$r.OID).Trim('.') -split '\.')
        if ($parts.Count -lt 6) { continue }
        $hex = ''
        $ok = $true
        foreach ($o in $parts[($parts.Count - 6)..($parts.Count - 1)]) {
            $n = 0
            if (-not [int]::TryParse($o, [ref]$n) -or $n -lt 0 -or $n -gt 255) { $ok = $false; break }
            $hex += $n.ToString('X2')
        }
        if (-not $ok) { continue }

        $bridgePort = ([string]$r.Data).Trim()
        if ($bridgePort -notmatch '^\d+$' -or $bridgePort -eq '0') { continue }
        $ifIndex = if ($bridgeToIf.ContainsKey($bridgePort)) { $bridgeToIf[$bridgePort] } elseif ($bridgeToIf.Count -eq 0) { $bridgePort } else { $null }
        if (-not $ifIndex) { continue }

        $mac = ConvertTo-MacKey $hex
        if ($mac -and -not $map.ContainsKey($mac)) { $map[$mac] = $ifIndex }
    }
    return $map
}

function Get-UplinkTraffic {
    <#
    .SYNOPSIS
        子の機器 1 台について、構成図の線に出す「親の機器のポートの通信量」を決めます。
    .PARAMETER ConnectedTo
        子の機器の接続先 (親の IP。カンマ区切りで 2 台まで)。最初の親だけを対象にします。
    .PARAMETER ManualPort
        画面で手動で選んだ親のポート (ifIndex)。空なら自動で見つけたポートを使います。
    .PARAMETER AutoPort
        親の MAC アドレス表から自動で見つけたポート (ifIndex)。
    .PARAMETER ParentPorts
        親の機器のポートごとの通信量 (Get-PortRateMap の ports)。
    .PARAMETER ParentPortNames
        親の機器のポート名の表 (ifIndex → "GigabitEthernet0/3" など)。
    .OUTPUTS
        ポートが決まらないときは $null。決まったときは次の表:
          parent   : 親の IP
          ifIndex  : 親のポート番号
          portName : ポート名 (わからないときは "ポート <番号>")
          source   : "manual" (手動) か "auto" (自動)
          tx       : 子 → 親の向きの量 (Mbps)。親のポートの「受信」の値。まだ値がないときは "-"
          rx       : 親 → 子の向きの量 (Mbps)。親のポートの「送信」の値。まだ値がないときは "-"
    .NOTES
        向きに注意: 線の「↑」は子の送信 (子 → 親) です。親のポートから見ると、子が送ったものは「受信」になります。
        そのため tx に親のポートの rx を、rx に親のポートの tx を入れます。
        手動の指定を自動より優先するのは、自動の判定 (MAC アドレス表) が、間にハブがある構成などで
        間違うことがあり、そのときに利用者が直せるようにするためです。
        2 台目の親への線は、ポートを指定する欄がないため対象にしません (子の機器の値で表示します)。
    #>
    param([string]$ConnectedTo, [string]$ManualPort, [string]$AutoPort, [hashtable]$ParentPorts, [hashtable]$ParentPortNames)
    # /api/status から機器の台数分、頻繁に呼ばれるので、パイプライン (ForEach-Object) を使わず軽い書き方にしている
    $parent = $null
    foreach ($p in ([string]$ConnectedTo).Split(',')) { $t = $p.Trim(); if ($t) { $parent = $t; break } }
    if (-not $parent) { return $null }

    $manual = ([string]$ManualPort).Trim()
    $auto = ([string]$AutoPort).Trim()
    if ($manual) { $port = $manual; $source = 'manual' }
    elseif ($auto) { $port = $auto; $source = 'auto' }
    else { return $null }

    $name = if ($ParentPortNames -and $ParentPortNames.ContainsKey($port) -and $ParentPortNames[$port]) { [string]$ParentPortNames[$port] } else { "ポート $port" }
    $rate = if ($ParentPorts -and $ParentPorts.ContainsKey($port)) { $ParentPorts[$port] } else { $null }
    return @{
        parent   = $parent
        ifIndex  = $port
        portName = $name
        source   = $source
        tx       = if ($rate) { $rate.rx } else { '-' }
        rx       = if ($rate) { $rate.tx } else { '-' }
    }
}

# Get-SnmpV3SubtreeRows は Server.ps1 の $snmpHelpersScript (モジュールの外) からも呼ぶので、外へ出す。外すと v3 の Walk が動かなくなる
Export-ModuleMember -Function Initialize-SnmpLibrary, New-SnmpV3PrivacyProvider, Test-WebAndSslEndpoint, Invoke-SnmpGetUnified, Get-SnmpV3SubtreeRows, Invoke-SnmpWalkUnified, Get-SnmpSystemInfoBulk, ConvertFrom-SnmpTrapPacket, Get-SnmpTrapDisplay, Get-PortRateMap, ConvertTo-MacKey, Get-FdbPortMap, Get-UplinkTraffic
