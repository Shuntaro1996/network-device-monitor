# ==============================================================================
# TlsTestServer.ps1 - SSL 証明書の確認のテストに使う、小さな HTTPS のサーバー
# ==============================================================================
# 【初心者向けの簡単な解説】
# Web の確認 (Test-WebAndSslEndpoint) が、相手の SSL 証明書の期限を読めるかを確かめるための部品です。
# テスト用の証明書をメモリの中で作り、この PC の中 (127.0.0.1) だけで待ち受ける HTTPS のサーバーを動かします。
# どこにもつながらず、PC の証明書の保管場所 (証明書ストア) にも証明書を入れません。
#
# 【使い方】
#   . (Join-Path $systemDir "tests\TlsTestServer.ps1")
#   $tls = Start-TestTlsServer -ValidDays 30
#   ... "https://127.0.0.1:$($tls.Port)/" へ接続する ...
#   Stop-TestTlsServer $tls
#
# 【変更するときの注意】
# - ファイル名が *.Tests.ps1 ではないので、テストとしては実行されません。
# - サーバーは別のスレッド (Runspace) で動き、Stop-TestTlsServer を呼ぶまで接続を何回でも受け付けます。
#   呼び忘れると、テストが終わるまでスレッドが残るので、finally で必ず呼んでください。
# - 証明書の作成に使う CertificateRequest は、Windows PowerShell 5.1 (.NET Framework 4.7.2 以上) と PowerShell 7 の両方にあります。
# ==============================================================================

# HTTPS のサーバーを起動する
# 入力: -ValidDays 証明書の期限 (今から何日後か)
# 結果: @{ Port = 待ち受けの番号; NotAfter = 証明書の期限; Subject = 証明書の名前; ... 止めるための値 }
function Start-TestTlsServer {
    param([int]$ValidDays = 30)

    # 1. テスト用の自己署名証明書をメモリの中で作る
    #   PFX の形で書き出して読み込み直すのは、作ったままの証明書では、サーバーとして暗号化の鍵を使えないことがあるため
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    $certRequest = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest ("CN=ndm-test", $rsa, [System.Security.Cryptography.HashAlgorithmName]::SHA256, [System.Security.Cryptography.RSASignaturePadding]::Pkcs1)
    $notAfter = [DateTimeOffset]::Now.AddDays($ValidDays)
    $tempCert = $certRequest.CreateSelfSigned([DateTimeOffset]::Now.AddDays(-1), $notAfter)
    $pfxBytes = $tempCert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, "ndm-test")
    $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2 ($pfxBytes, "ndm-test")
    $tempCert.Dispose()

    # 2. この PC の中だけで待ち受ける。番号は空いているものを選ばせる (0 を渡す)
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback, 0)
    $listener.Start()

    # 3. 別のスレッドで、接続を 1 つずつ受け付けて "ok" を返す。待ち受けを止めると AcceptTcpClient が例外になり、終わる
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    $null = $ps.AddScript({
            param($l, $c)
            while ($true) {
                try { $client = $l.AcceptTcpClient() } catch { break }
                $ssl = $null
                try {
                    $ssl = New-Object System.Net.Security.SslStream ($client.GetStream(), $false)
                    $ssl.AuthenticateAsServer($c, $false, [System.Security.Authentication.SslProtocols]::Tls12, $false)
                    $buffer = New-Object byte[] 8192
                    $null = $ssl.Read($buffer, 0, $buffer.Length)
                    $reply = [System.Text.Encoding]::ASCII.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: text/plain`r`nContent-Length: 2`r`nConnection: close`r`n`r`nok")
                    $ssl.Write($reply)
                    $ssl.Flush()
                }
                catch {}
                finally {
                    if ($ssl) { try { $ssl.Dispose() } catch {} }
                    try { $client.Close() } catch {}
                }
            }
        }).AddArgument($listener).AddArgument($cert)
    $handle = $ps.BeginInvoke()

    return @{
        Port     = $listener.LocalEndpoint.Port
        NotAfter = $cert.NotAfter
        Subject  = $cert.Subject
        Listener = $listener
        Shell    = $ps
        Runspace = $runspace
        Handle   = $handle
        Cert     = $cert
    }
}

# Start-TestTlsServer で起動したサーバーを止め、スレッドと証明書を片付ける
function Stop-TestTlsServer {
    param($Server)
    if ($null -eq $Server) { return }
    try { $Server.Listener.Stop() } catch {}
    try { $null = $Server.Handle.AsyncWaitHandle.WaitOne(3000) } catch {}
    try { $Server.Shell.Dispose() } catch {}
    try { $Server.Runspace.Dispose() } catch {}
    try { $Server.Cert.Dispose() } catch {}
}
