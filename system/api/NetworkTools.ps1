# ==============================================================================
# api\NetworkTools.ps1 - 経路の調査 (MTR / traceroute)、ネットワークの機器の探索、Web の応答確認
# ==============================================================================
# 【初心者向けの簡単な解説】
# 画面 (ネットワーク診断の画面と機器の探索) から呼ばれる API の処理です。
# Server.ps1 が起動時にこのファイルを読み込み、Register-ApiRoute で「HTTP の種類と URL」と処理を結び付けます。
# 要求が来ると、Server.ps1 の受付のループが一致する処理を探して実行します。
#
# 【処理の中で使えるもの】
# 各処理は Server.ps1 の受付のループの中で、ループと同じ場所 (スコープ) で実行されます。そのため次のものをそのまま使えます。
#   $request / $response (要求と応答)、$method / $urlPath、$syncHash (監視の共有データ)、
#   $ReportsDir (記録のフォルダ)、$ServerRoot (system フォルダ)、Server.ps1 とモジュールの関数
# continue を書くと、そこで処理を終えて次の要求の受付へ進みます (応答を返したあとに使います)。
#
# 【変更するときの注意】
# - $PSScriptRoot は使わないでください。このファイルの場所 (system\api) になります。system フォルダは $ServerRoot です。
# - 処理は 1 本の受付のループで動きます。時間のかかる処理は Start-BackgroundScript で別スレッドに任せてください。
# - 同じ「HTTP の種類と URL」を 2 回登録すると、起動時にエラーになります。
# ==============================================================================

Register-ApiRoute "GET" "/api/mtr" {
    # 【経路診断 (tracert)】宛先までに通る機器を順に調べる。実行は同時に 1 つだけ
    # 入力: ?action=status (経過を見る) / ?action=stop (止める) / ?ip=宛先 (開始する)
    # 結果: status は { running, output }、stop は { status: "stopping" または "not_running" }、開始は { status: "started" } / すでに実行中なら 409
    # 画面は開始したあと status を繰り返し呼んで、たまった出力を表示する
    $targetIp = $request.QueryString["ip"]
    $action = $request.QueryString["action"] # "start", "status", or "stop"
    
    if ($action -eq "status") {
        $state = $syncHash.MtrState
        Write-JsonResponse $response @{ 
            status  = "success"
            running = $state.Running
            output  = $state.Output
        }
        continue
    }

    if ($action -eq "stop") {
        if ($syncHash.MtrState.Running) {
            $syncHash.MtrState.StopRequested = $true
            $mtrProc = $syncHash.MtrState.Process
            if ($null -ne $mtrProc -and -not $mtrProc.HasExited) {
                # taskkill kills tracert.exe process tree
                try { & taskkill /F /T /PID $mtrProc.Id 2>$null } catch { }
                try { $mtrProc.Kill() } catch { }
            }
            Write-JsonResponse $response @{ status = "stopping" }
        }
        else {
            Write-JsonResponse $response @{ status = "not_running" }
        }
        continue
    }

    if ($targetIp) {
        if ($targetIp -notmatch '^[a-zA-Z0-9][a-zA-Z0-9\.\-]*$') {   # 先頭が「-」だとコマンドのオプションとして扱われるため許可しない
            Write-JsonResponse $response @{ error = "Invalid target IP address" } 400
            continue
        }
        if ($syncHash.MtrState.Running) {
            Write-JsonResponse $response @{ error = "Another MTR session is already running" } 409
            continue
        }

        $syncHash.MtrState.Running = $true
        $syncHash.MtrState.Output = ""
        $syncHash.MtrState.Target = $targetIp
        $syncHash.MtrState.Process = $null
        $syncHash.MtrState.StopRequested = $false

        # 別スレッドで tracert を動かし、出力を 1 行ずつ $syncHash.MtrState.Output にためる。
        # tracert の出力は日本語の Windows では Shift_JIS なので、そのように読む
        $mtrTaskScript = {
            param($tIp, $sync)
            $proc = $null
            try {
                $sync.MtrState.Output += "> Starting MTR Route Diagnostics for: $tIp`n"
                $sync.MtrState.Output += "> Waiting for responses from routers... (Max 30 hops)`n`n"
                
                # Using tracert -d (no DNS) for speed
                $pInfo = [System.Diagnostics.ProcessStartInfo]::new()
                $pInfo.FileName = "tracert.exe"
                $pInfo.Arguments = "-d -h 30 -w 500 $tIp"
                $pInfo.StandardOutputEncoding = [System.Text.Encoding]::GetEncoding(932)
                $pInfo.StandardErrorEncoding = [System.Text.Encoding]::GetEncoding(932)
                $pInfo.RedirectStandardOutput = $true
                $pInfo.RedirectStandardError = $true
                $pInfo.UseShellExecute = $false
                $pInfo.CreateNoWindow = $true
                
                $proc = [System.Diagnostics.Process]::new()
                $proc.StartInfo = $pInfo
                $null = $proc.Start()
                $sync.MtrState.Process = $proc   # save ref for stop API
                
                while (-not $proc.HasExited) {
                    $line = $proc.StandardOutput.ReadLine()
                    if ($null -ne $line) {
                        $sync.MtrState.Output += $line + "`n"
                    }
                    [System.Threading.Thread]::Sleep(50)
                }
                $sync.MtrState.Output += $proc.StandardOutput.ReadToEnd()
                if ($sync.MtrState.StopRequested) {
                    $sync.MtrState.Output += "`n> Diagnostics stopped by user.`n"
                }
                else {
                    $sync.MtrState.Output += "`n> Diagnostics completed.`n"
                }
            }
            catch {
                $sync.MtrState.Output += "Error during MTR: $($_.Exception.Message)"
            }
            finally {
                # 先に共有の参照 ($sync.MtrState.Process) を外してから、プロセスの部品を片付ける (Dispose)。
                # 順番が逆だと、その間に「停止」の API が片付け済みのプロセスを止めようとして例外になり、500 で失敗する
                $sync.MtrState.Process = $null
                $sync.MtrState.Running = $false
                if ($null -ne $proc) {
                    try { $proc.Dispose() } catch { }
                }
                $sync.MtrState.StopRequested = $false
            }
        }
        
        $ps = [powershell]::Create().AddScript($mtrTaskScript).AddArgument($targetIp).AddArgument($syncHash)
        # 終わったら Start-BackgroundScript 側で片付けられるよう一覧に登録する (以前は作りっぱなしで実行のたびにメモリが残った)
        $null = $script:AsyncHttpJobs.Add(@{ PS = $ps; Handle = $ps.BeginInvoke() })
        
        Write-JsonResponse $response @{ status = "started" }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing ip" } 400
    }
}

Register-ApiRoute "GET" "/api/scan" {
    # 【ネットワークの検索】指定した範囲に Ping を送り、応答した機器の情報を集める
    # 入力: ?start=開始 IP&end=終了 IP (同じ /24、つまり左から 3 つの数が同じ範囲だけ)
    # 結果: { activeIps: [...], hosts: [{ ip, name, mac, kind }] } / 入力が不正なとき 400
    $startIp = $request.QueryString["start"]
    $endIp = $request.QueryString["end"]
    
    if ($startIp -and $endIp) {
        $startParts = $startIp.Split('.')
        $endParts = $endIp.Split('.')
        
        $ipv4Regex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        if ($startIp -notmatch $ipv4Regex -or $endIp -notmatch $ipv4Regex) {
            # 末尾が 256 以上 (例: 10.0.0.99999) だと、その数だけ同時に Ping を送ってしまうため形式を厳密に検査
            Write-JsonResponse $response @{ error = "Invalid IP address format (start/end)" } 400
            continue
        }
        $startBase = "$($startParts[0]).$($startParts[1]).$($startParts[2])"
        $endBase = "$($endParts[0]).$($endParts[1]).$($endParts[2])"
        if ($startBase -ne $endBase) {
            # 以前は終了側の上位3オクテットを無視して開始側の範囲だけを黙って調べていた
            Write-JsonResponse $response @{ error = "Scan range must be within the same /24 network ($startBase.x)" } 400
            continue
        }

        if ($startParts.Count -eq 4 -and $endParts.Count -eq 4) {
            $base = $startBase
            $startNum = [int]$startParts[3]
            $endNum = [int]$endParts[3]
            # 開始と終了が逆に入力された場合は入れ替える (以前は結果が常に0件になった)
            if ($startNum -gt $endNum) { $tmpNum = $startNum; $startNum = $endNum; $endNum = $tmpNum }
            $respRef = $response

            Start-BackgroundScript -ArgumentList @($respRef, $base, $startNum, $endNum, $modulesDir) -ScriptBlock {
                param($respRef, $base, $startNum, $endNum, $moduleFolder)
                # 下の finally で Ping の後片付けをするため、失敗しても参照できるよう先に用意しておく
                $pingTasks = $null
                try {
                    $activeIps = [System.Collections.Generic.List[string]]::new()
                    $ttlByIp = @{}
                    # 全アドレスへ同時に Ping を送り、1.5 秒で打ち切る。1 台ずつだと、応答の無いアドレスの分だけ待ち時間が積み重なるため
                    $rangeCount = ($endNum - $startNum) + 1
                    if ($rangeCount -lt 0) { $rangeCount = 0 }
                    $pingTasks = [System.Collections.Generic.List[hashtable]]::new($rangeCount)
                    $taskArr = [System.Threading.Tasks.Task[]]::new($rangeCount)
                    for ($i = $startNum; $i -le $endNum; $i++) {
                        $target = "$base.$i"
                        $p = [System.Net.NetworkInformation.Ping]::new()
                        $pTask = $p.SendPingAsync($target, 400)
                        $idx = $i - $startNum
                        $taskArr[$idx] = $pTask
                        $pingTasks.Add(@{ IP = $target; Ping = $p; Task = $pTask })
                    }
                    try {
                        if ($taskArr.Length -gt 0) {
                            $null = [System.Threading.Tasks.Task]::WaitAll($taskArr, 1500)
                        }
                    }
                    catch {}
                    foreach ($pt in $pingTasks) {
                        try {
                            if ($pt.Task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $pt.Task.Result.Status -eq 'Success') {
                                $activeIps.Add($pt.IP)
                                if ($pt.Task.Result.Options) { $ttlByIp[$pt.IP] = $pt.Task.Result.Options.Ttl }
                            }
                        }
                        catch {}
                        try { if ($null -ne $pt.Ping) { $pt.Ping.Dispose() } } catch {}
                    }

                    # 見つかった機器の情報を集める。情報が取れなくても IP アドレスの一覧は返せるよう、それぞれの失敗では止めない
                    # 名前 (DNS)、機器番号 (ARP)、機器の説明 (SNMP) で、それぞれ機器によって取れないことがある
                    Import-Module (Join-Path $moduleFolder "monitoring\PingEngine.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
                    Import-Module (Join-Path $moduleFolder "monitoring\SnmpService.psm1") -DisableNameChecking -ErrorAction SilentlyContinue
                    $ipList = [string[]]$activeIps.ToArray()
                    $snmpInfo = @{}
                    try { if ($ipList.Count -gt 0) { $snmpInfo = Get-SnmpSystemInfoBulk -Ips $ipList } } catch {}
                    $macByIp = @{}
                    try { $macByIp = ConvertFrom-ArpTable -ArpOutput (& arp.exe -a | Out-String) } catch {}
                    # DNS は応答が遅いことがあるので、全台を同時に問い合わせて 1.5 秒で打ち切る
                    $dnsTasks = [System.Collections.Generic.List[System.Threading.Tasks.Task]]::new()
                    $dnsTaskByIp = @{}
                    foreach ($scanIp in $ipList) {
                        try {
                            $dTask = [System.Net.Dns]::GetHostEntryAsync($scanIp)
                            $dnsTasks.Add($dTask)
                            $dnsTaskByIp[$scanIp] = $dTask
                        } catch {}
                    }
                    try {
                        if ($dnsTasks.Count -gt 0) { $null = [System.Threading.Tasks.Task]::WaitAll($dnsTasks.ToArray(), 1500) }
                    } catch {}

                    $hosts = [System.Collections.Generic.List[hashtable]]::new($ipList.Length)
                    foreach ($scanIp in $ipList) {
                        $dnsName = ""
                        try {
                            $dnsTask = $dnsTaskByIp[$scanIp]
                            if ($null -ne $dnsTask -and $dnsTask.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion -and $dnsTask.Result.HostName -ne $scanIp) { $dnsName = $dnsTask.Result.HostName }
                        } catch {}
                        $snmp = $snmpInfo[$scanIp]
                        $description = if ($snmp) { $snmp.Description } else { "" }
                        $hosts.Add(@{
                            ip   = $scanIp
                            name = if ($snmp -and $snmp.Name) { $snmp.Name } else { $dnsName }
                            mac  = if ($macByIp.ContainsKey($scanIp)) { $macByIp[$scanIp] } else { "" }
                            kind = Get-ScanDeviceHint -SnmpDescription $description -Ttl $ttlByIp[$scanIp]
                        })
                    }

                    Write-JsonResponse $respRef @{ activeIps = $ipList; hosts = $hosts.ToArray() }
                }
                catch {
                    Write-JsonResponse $respRef @{ error = "Scan failed: $($_.Exception.Message)" } 500
                }
                finally {
                    # 途中で失敗しても、Ping の部品 (中で通信の口を持っている) を必ず閉じる。2 回閉じても問題はない
                    if ($null -ne $pingTasks) {
                        foreach ($pt in $pingTasks) {
                            try { if ($null -ne $pt.Ping) { $pt.Ping.Dispose() } } catch {}
                        }
                    }
                }
            }
            continue
        }
        else {
            Write-JsonResponse $response @{ error = "Invalid IP range format" } 400
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing start or end parameters" } 400
    }
}

Register-ApiRoute "GET" "/api/traceroute" {
    # 【経路の確認】宛先までに通る機器を調べ、終わってからまとめて返す (経過を見ながら調べる /api/mtr とは別物)
    # 入力: ?target=宛先の IP  結果: { hops: [{ ip, latency }], reached } / 入力が不正なとき 400
    $target = $request.QueryString["target"]
    if (-not [string]::IsNullOrWhiteSpace($target)) {
        $target = $target.Trim()
        $ipRegex = '^(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$'
        if ($target -notmatch $ipRegex) {
            Write-JsonResponse $response @{ error = "Invalid target IP address" } 400
            continue
        }

        $respRef = $response
        $targetRef = $target
        Start-BackgroundScript -ArgumentList @($respRef, $targetRef) -ScriptBlock {
            param($respRef, $targetRef)
            try {
                # 最大 20 区間まで調べる (応答しない区間が続いても 30 秒ほどで終わる長さ)
                $traceOutput = tracert -d -h 20 -w 400 $targetRef
                $hops = [System.Collections.Generic.List[hashtable]]::new()
                foreach ($line in $traceOutput) {
                    # 先頭がホップ番号の行だけを対象にする
                    # (英語版Windowsでは1行目 "Tracing route to 8.8.8.8 ..." の宛先IPが最初のホップとして誤って記録されていた)
                    if ($line -notmatch '^\s*\d+\s') { continue }
                    $hopIp = if ($line -match '(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})') { $matches[1] } else { $null }
                    # 3 回の計測のうち最後に得られた時間を代表値にする ("<1 ms" は 1 ms 未満)
                    $times = [regex]::Matches($line, '(<?\d+)\s*ms')
                    $latency = if ($times.Count -gt 0) { $times[$times.Count - 1].Groups[1].Value + " ms" } else { "" }
                    $hops.Add(@{ ip = $hopIp; latency = $latency })
                }
                # 末尾の「応答なし」は表示しても意味がないので取り除く
                while ($hops.Count -gt 0 -and $null -eq $hops[$hops.Count - 1].ip) { $hops.RemoveAt($hops.Count - 1) }

                $reached = ($hops.Count -gt 0 -and $hops[$hops.Count - 1].ip -eq $targetRef)
                # tracert では届かなくても Ping が通るなら、宛先まで到達できているものとして末尾に加える
                if (-not $reached) {
                    $pingRes = Test-Connection -ComputerName $targetRef -Count 1 -Quiet -ErrorAction SilentlyContinue
                    if ($pingRes) {
                        $hops.Add(@{ ip = $targetRef; latency = "" })
                        $reached = $true
                    }
                }

                Write-JsonResponse $respRef @{ hops = $hops.ToArray(); reached = $reached }
            }
            catch {
                Write-JsonResponse $respRef @{ error = "Traceroute failed: $($_.Exception.Message)" } 500
            }
        }
        continue
    }
    else {
        Write-JsonResponse $response @{ error = "Missing target parameter" } 400
    }
}

Register-ApiRoute "GET" "/api/web-check" {
    # 【Web サイトと SSL 証明書の確認】入力: ?url=確認先  結果: Test-WebAndSslEndpoint の内容 / url が無いとき 400
    $targetUrl = $request.QueryString["url"]
    if ($targetUrl) {
        # 応答の遅いURLだと最大4秒待つため、HTTP受付ループを止めないよう別スレッドで実行
        Start-BackgroundScript -ArgumentList @($response, $targetUrl) -ScriptBlock {
            param($response, $targetUrl)
            try {
                $res = Test-WebAndSslEndpoint -url $targetUrl
                Write-JsonResponse $response $res
            }
            catch {
                Write-JsonResponse $response @{ error = "Web check failed: $($_.Exception.Message)" } 500
            }
        }
    }
    else {
        Write-JsonResponse $response @{ error = "Missing url" } 400
    }
}
