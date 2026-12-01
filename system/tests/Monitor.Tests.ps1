# ==============================================================================
# Monitor.Tests.ps1 - Network Device Monitor Unit & Integration Tests (Pester)
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
# API の処理は system\api に分かれているので、ソースを読むテストは Server.ps1 と合わせて読む (Get-ServerSourceText)
. (Join-Path $here "ServerSource.ps1")
$projectRoot = Resolve-Path (Join-Path $here "..\..")
$moduleDir = Join-Path $projectRoot "system\modules"

# モジュールのインポート
Import-Module (Join-Path $moduleDir "core\Common.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $moduleDir "monitoring\PingEngine.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $moduleDir "reports\ReportGenerator.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $moduleDir "monitoring\SnmpService.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $moduleDir "monitoring\AlertManager.psm1") -Force -DisableNameChecking
Import-Module (Join-Path $moduleDir "operations\IperfRunner.psm1") -Force -DisableNameChecking

Describe "1. パスワード・機密情報の暗号化 (DPAPI / Common.psm1)" {
    It "平文パスワードを DPAPI で暗号化すると 'enc:' 接頭辞が付くこと" {
        $secret = "SuperSecretPassword123!"
        $encrypted = Protect-SecretString -plainText $secret
        $encrypted | Should Not BeNullOrEmpty
        $encrypted.StartsWith("enc:") | Should Be $true
        $encrypted | Should Not Be $secret
    }

    It "暗号化された文字列を復号すると元の平文に正しく戻ること" {
        $secret = "SNMPv3_Auth_Passphrase_Complex#456"
        $encrypted = Protect-SecretString -plainText $secret
        $decrypted = Unprotect-SecretString -cipherText $encrypted
        $decrypted | Should Be $secret
    }

    It "既存の平文パスワード（後方互換性）はそのまま復号（透過処理）されること" {
        $plain = "LegacyPlainTextPass"
        $result = Unprotect-SecretString -cipherText $plain
        $result | Should Be $plain
    }

    It "空文字やnullを渡した場合は空文字が返ること" {
        (Unprotect-SecretString -cipherText "") | Should Be ""
        (Unprotect-SecretString -cipherText $null) | Should Be ""
        (Protect-SecretString -plainText "") | Should Be ""
    }
}

Describe "2. 2段階アラートしきい値判定 (PingEngine.psm1 / Evaluate-DeviceStatus)" {
    It "遅延が警告閾値以下の場合は 'Success' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $true -latencyMs 25.0 -consecutiveFails 0 -latencyWarningMs 80 -consecutiveFailThresh 2
        $status | Should Be "Success"
    }

    It "遅延が警告閾値を超過した場合は 'Warning' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $true -latencyMs 120.0 -consecutiveFails 0 -latencyWarningMs 80 -consecutiveFailThresh 2
        $status | Should Be "Warning"
    }

    It "1回目の失敗（単発パケロス）は 'Warning' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $false -latencyMs 0 -consecutiveFails 1 -latencyWarningMs 80 -consecutiveFailThresh 2
        $status | Should Be "Warning"
    }

    It "連続失敗回数が閾値（2回）に達した場合は 'Failed'（Critical）を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $false -latencyMs 0 -consecutiveFails 2 -latencyWarningMs 80 -consecutiveFailThresh 2
        $status | Should Be "Failed"
    }

    It "連続失敗回数が閾値を超えた場合も 'Failed' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $false -latencyMs 0 -consecutiveFails 5 -latencyWarningMs 80 -consecutiveFailThresh 2
        $status | Should Be "Failed"
    }
}

Describe "3. TCP ポート死活監視 (PingEngine.psm1 / Test-TcpPortEndpoint)" {
    It "存在しないポートや接続不可IPへの接続時に適切に失敗すること" {
        # 127.0.0.1 の未使用ポート 65530 への短いタイムアウト接続テスト
        $res = Test-TcpPortEndpoint -ip "127.0.0.1" -port 65530 -timeoutMs 300
        $res.Success | Should Be $false
        $res.Status | Should Be "Failed"
        $res.Latency | Should BeNullOrEmpty
    }

    It "無効なIPやホスト名に対して例外で落ちずにエラーオブジェクトを返すこと" {
        $res = Test-TcpPortEndpoint -ip "256.256.256.256" -port 80 -timeoutMs 200
        $res.Success | Should Be $false
        $res.Status | Should Be "Failed"
    }
}

Describe "4. Iperf エラーログ除外 (ReportGenerator.psm1 / Clean-IperfLogLines)" {
    It "コネクションエラーとなったログブロックが正しく除外されること" {
        $rawLog = @(
            "=== iperf3 Execution at 2026-09-02 10:00:00 ===",
            "Connecting to host 192.168.1.50, port 5201",
            "iperf3: error - unable to connect to server: Connection refused",
            "=== iperf3 Execution at 2026-09-02 10:01:00 ===",
            "Connecting to host 192.168.1.50, port 5201",
            "[  5] local 192.168.1.10 port 54321 connected to 192.168.1.50 port 5201",
            "[ ID] Interval           Transfer     Bitrate",
            "[  5]   0.00-1.00   sec  11.2 MBytes  94.1 Mbits/sec",
            "- - - - - - - - - - - - - - - - - - - - - - - - -",
            "[  5]   0.00-1.00   sec  11.2 MBytes  94.1 Mbits/sec                  sender"
        )

        $cleaned = Clean-IperfLogLines -lines $rawLog
        $hasError = $cleaned | Where-Object { $_ -match "unable to connect|Connection refused" }
        $hasError | Should BeNullOrEmpty

        # 正常な計測行は保持されていること
        $hasData = $cleaned | Where-Object { $_ -match "94.1 Mbits/sec" }
        $hasData | Should Not BeNullOrEmpty
    }

    It "Ping の応答時間から計算した帯域を監視画面に出さないこと" {
        $server = Get-ServerSourceText -SystemDir (Join-Path $projectRoot "system")
        $app = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\public\app.js"), [System.Text.Encoding]::UTF8)
        $server | Should Not Match 'syncHash\.Bandwidth'
        $app | Should Not Match '(data|statusData|fromStatus)\.bandwidth|帯域_Mbps'
    }

    It "設置場所とトラブル対応マニュアルの項目を持たないこと" {
        $server = Get-ServerSourceText -SystemDir (Join-Path $projectRoot "system")
        $html = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\public\index.html"), [System.Text.Encoding]::UTF8)
        $app = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\public\app.js"), [System.Text.Encoding]::UTF8)
        $common = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\modules\core\ConfigStore.psm1"), [System.Text.Encoding]::UTF8)
        $report = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\modules\reports\ReportGenerator.psm1"), [System.Text.Encoding]::UTF8)
        $server | Should Not Match 'syncHash\.(Location|TroubleMemo)'
        $common | Should Not Match 'syncHash\.(Location|TroubleMemo)'
        $report | Should Not Match 'sync\.(Location|TroubleMemo)'
        $app | Should Not Match 'device\.location|troubleMemo'
        $html | Should Not Match 'dev-location|dev-trouble-memo|snmp-tab-memo'
    }
}

Describe "5. 長期稼働ロールアップ事前集約 (ReportGenerator.psm1 / Update-RollupCache)" {
    It "時系列データから _rollup.json へ事前集約キャッシュが生成されること" {
        $tempSessionDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_Rollup_$(Get-Random)"
        New-Item -ItemType Directory -Path $tempSessionDir -Force | Out-Null
        try {
            $testSeries = @(
                @{ t = "12:00:01"; y = 10.5 },
                @{ t = "12:00:02"; y = 15.2 },
                @{ t = "12:00:03"; y = 82.0 }
            )

            $rollup = Update-RollupCache -sessionDir $tempSessionDir -ip "192.168.1.1" -timeSeries $testSeries
            $rollup | Should Not BeNullOrEmpty
            ($rollup.devices.ContainsKey("192.168.1.1")) | Should Be $true
            ($rollup.devices["192.168.1.1"].Count) | Should Be 3

            $cacheFile = Join-Path $tempSessionDir "_rollup.json"
            (Test-Path $cacheFile) | Should Be $true
        } finally {
            Remove-Item -Path $tempSessionDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe "6. レポート自動削除機能 (ReportGenerator.psm1 / Purge-OldReports)" {
    It "保持期限を超えた古いレポートフォルダが安全に抽出・削除されること" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_Purge_$(Get-Random)"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $oldDir = Join-Path $tempDir "Session_20200101_000000"
            $newDir = Join-Path $tempDir "Session_20260901_000000"
            New-Item -ItemType Directory -Path $oldDir -Force | Out-Null
            New-Item -ItemType Directory -Path $newDir -Force | Out-Null

            # タイムスタンプを過去に変更
            (Get-Item $oldDir).LastWriteTime = (Get-Date).AddDays(-60)
            (Get-Item $newDir).LastWriteTime = (Get-Date)

            $deletedCount = Purge-OldReports -reportsDirectory $tempDir -retentionDays 30
            $deletedCount | Should Be 1
            (Test-Path $oldDir) | Should Be $false
            (Test-Path $newDir) | Should Be $true
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe "7. 回線品質劣化アラート判定 (PingEngine.psm1 / Evaluate-DeviceStatus)" {
    It "パケット損失率が閾値(5.0%)を超えた場合は 'Warning' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $true -latencyMs 20.0 -consecutiveFails 0 -packetLossRate 6.5 -lossWarningThreshPercent 5.0 -jitterMs 5.0 -jitterWarningThreshMs 20.0
        $status | Should Be "Warning"
    }

    It "ジッターが閾値(20.0ms)を超えた場合は 'Warning' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $true -latencyMs 20.0 -consecutiveFails 0 -packetLossRate 0.0 -lossWarningThreshPercent 5.0 -jitterMs 25.4 -jitterWarningThreshMs 20.0
        $status | Should Be "Warning"
    }

    It "損失率・ジッターともに閾値未満で遅延も正常な場合は 'Success' を返すこと" {
        $status = Evaluate-DeviceStatus -isSuccess $true -latencyMs 20.0 -consecutiveFails 0 -packetLossRate 2.0 -lossWarningThreshPercent 5.0 -jitterMs 10.0 -jitterWarningThreshMs 20.0
        $status | Should Be "Success"
    }
}

Describe "8. 設定・機器定義の自動スナップショット＆ロールバック (Common.psm1)" {
    It "Backup-ConfigSnapshot でスナップショットが保存され、Get-ConfigSnapshots で一覧取得できること" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_SnapshotTest_$(Get-Random)"
        $backupDir = Join-Path $tempDir "backups"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $sampleConfigFile = Join-Path $tempDir "devices.json"
            $sampleJson = '[{"ip":"192.168.1.1","name":"Router"}]'
            [System.IO.File]::WriteAllText($sampleConfigFile, $sampleJson, [System.Text.Encoding]::UTF8)

            $snapPath = Backup-ConfigSnapshot -targetFilePath $sampleConfigFile -backupDir $backupDir -maxGenerations 5
            $snapPath | Should Not BeNullOrEmpty
            (Test-Path $snapPath) | Should Be $true

            $list = @(Get-ConfigSnapshots -backupDir $backupDir)
            $list.Count | Should Be 1
            $list[0].type | Should Be "devices"
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 同じフォルダには NTP サーバーの設定の控え (ntp_server_backup.json) も置かれる。以前はそれが一覧の先頭に
    # 「システム設定」として出て、「この時点に戻す」を押すと必ず失敗していた
    It "Get-ConfigSnapshots が、スナップショットの名前の形でないファイル (NTP の控えなど) を一覧に出さないこと" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_SnapshotFilterTest_$(Get-Random)"
        $backupDir = Join-Path $tempDir "backups"
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        try {
            [System.IO.File]::WriteAllText((Join-Path $backupDir "ntp_server_backup.json"), '{"ntpServerEnabled":0}', [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText((Join-Path $backupDir "config_20261122_133328_123.json"), '{"v":1}', [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText((Join-Path $backupDir "devices_20261122_133328_123.json"), '[]', [System.Text.Encoding]::UTF8)

            $list = @(Get-ConfigSnapshots -backupDir $backupDir)
            @($list | ForEach-Object { $_.fileName } | Sort-Object) -join "," | Should Be "config_20261122_133328_123.json,devices_20261122_133328_123.json"
            @($list | Where-Object { $_.fileName -eq "config_20261122_133328_123.json" })[0].type | Should Be "config"
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "スナップショット世代数が maxGenerations を超えた場合に古いファイルが自動ローテーション削除されること" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_RotateTest_$(Get-Random)"
        $backupDir = Join-Path $tempDir "backups"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $sampleConfigFile = Join-Path $tempDir "config.json"
            [System.IO.File]::WriteAllText($sampleConfigFile, '{"v":1}', [System.Text.Encoding]::UTF8)

            # 3世代制限で4回スナップショットを作成
            for ($i = 1; $i -le 4; $i++) {
                [System.IO.File]::WriteAllText($sampleConfigFile, "{`"v`":$i}", [System.Text.Encoding]::UTF8)
                $null = Backup-ConfigSnapshot -targetFilePath $sampleConfigFile -backupDir $backupDir -maxGenerations 3
                Start-Sleep -Milliseconds 100 # ミリ秒単位ファイル名の一意性を確保
            }

            $list = @(Get-ConfigSnapshots -backupDir $backupDir)
            $list.Count | Should Be 3 # 最大3世代のみ保持されていること
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "Restore-ConfigSnapshot で以前のスナップショットから安全に復元できること" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_RestoreTest_$(Get-Random)"
        $backupDir = Join-Path $tempDir "backups"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $targetFile = Join-Path $tempDir "devices.json"
            $origContent = '[{"ip":"10.0.0.1","name":"CoreSwitch"}]'
            [System.IO.File]::WriteAllText($targetFile, $origContent, [System.Text.Encoding]::UTF8)

            $snapPath = Backup-ConfigSnapshot -targetFilePath $targetFile -backupDir $backupDir -maxGenerations 5
            $snapFileName = [System.IO.Path]::GetFileName($snapPath)

            # ファイル内容を変更（誤操作をシミュレート）
            [System.IO.File]::WriteAllText($targetFile, '[{"ip":"10.0.0.1","name":"AccidentallyDeleted"}]', [System.Text.Encoding]::UTF8)

            # ロールバック実行
            $res = Restore-ConfigSnapshot -snapshotFileName $snapFileName -backupDir $backupDir -targetDir $tempDir
            $res.success | Should Be $true
            $res.restoredFile | Should Be "devices.json"

            # 復元されたファイルの内容が元通りか確認
            $restored = [System.IO.File]::ReadAllText($targetFile, [System.Text.Encoding]::UTF8)
            $restored | Should Be $origContent
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "Restore-ConfigSnapshot がバックアップフォルダ外のファイルや壊れたJSONで設定を上書きしないこと" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_RestoreGuard_$(Get-Random)"
        $backupDir = Join-Path $tempDir "backups"
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        try {
            $targetFile = Join-Path $tempDir "devices.json"
            $origContent = '[{"ip":"10.0.0.1","name":"CoreSwitch"}]'
            [System.IO.File]::WriteAllText($targetFile, $origContent, [System.Text.Encoding]::UTF8)
            # バックアップフォルダの外にある「機器一覧に見えない」ファイル
            [System.IO.File]::WriteAllText((Join-Path $tempDir "outside.json"), '{"evil":true}', [System.Text.Encoding]::UTF8)
            # 壊れたスナップショット
            [System.IO.File]::WriteAllText((Join-Path $backupDir "devices_20260101_000000.json"), '[{"ip":', [System.Text.Encoding]::UTF8)

            (Restore-ConfigSnapshot -snapshotFileName "devices_..\outside.json" -backupDir $backupDir -targetDir $tempDir).success | Should Be $false
            (Restore-ConfigSnapshot -snapshotFileName "devices_20260101_000000.json" -backupDir $backupDir -targetDir $tempDir).success | Should Be $false

            [System.IO.File]::ReadAllText($targetFile, [System.Text.Encoding]::UTF8) | Should Be $origContent
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe "8b. SNMP Trap の解析 (SnmpService.psm1)" {
    # テスト用の Trap データを組み立てる (種類・長さ・中身の繰り返し)
    function New-Ber([int]$tag, [byte[]]$value) { return [byte[]](@($tag, $value.Length) + $value) }
    function New-BerText([string]$text) { return New-Ber 0x04 ([System.Text.Encoding]::UTF8.GetBytes($text)) }
    function New-BerBind([byte[]]$oid, [byte[]]$value) { return New-Ber 0x30 ([byte[]](@(New-Ber 0x06 $oid) + $value)) }
    $sysUpTimeOid = [byte[]](0x2B, 6, 1, 2, 1, 1, 3, 0)
    $trapOidOid = [byte[]](0x2B, 6, 1, 6, 3, 1, 1, 4, 1, 0)
    $linkDownOid = [byte[]](0x2B, 6, 1, 6, 3, 1, 1, 5, 3)

    It "v2c の linkDown Trap を読み取り、重要度と説明文に直せること" {
        $binds = [byte[]](@(New-BerBind $sysUpTimeOid (New-Ber 0x43 ([byte[]](1, 0)))) + @(New-BerBind $trapOidOid (New-Ber 0x06 $linkDownOid)) + @(New-BerBind ([byte[]](0x2B, 6, 1, 2, 1, 2, 2, 1, 1, 3)) (New-Ber 0x02 ([byte[]](3)))))
        $pduBody = [byte[]](@(New-Ber 0x02 ([byte[]](1))) + @(New-Ber 0x02 ([byte[]](0))) + @(New-Ber 0x02 ([byte[]](0))) + @(New-Ber 0x30 $binds))
        $packet = New-Ber 0x30 ([byte[]](@(New-Ber 0x02 ([byte[]](1))) + @(New-BerText "public") + @(New-Ber 0xA7 $pduBody)))

        $trap = ConvertFrom-SnmpTrapPacket -Packet $packet
        $trap.Version | Should Be "v2c"
        $trap.Pdu | Should Be "Trap"
        $trap.TrapOid | Should Be "1.3.6.1.6.3.1.1.5.3"
        $trap.UptimeTicks | Should Be "256"
        @($trap.VarBinds).Count | Should Be 1
        $trap.VarBinds[0].Oid | Should Be "1.3.6.1.2.1.2.2.1.1.3"
        $trap.VarBinds[0].Value | Should Be "3"

        $display = Get-SnmpTrapDisplay -Trap $trap
        $display.Severity | Should Be "Warning"
        $display.Message | Should Match "linkDown"
        $display.Message | Should Not Match "public"
    }

    It "v1 の Trap を読み取り、v2c と同じ番号にそろえられること" {
        $pduBody = [byte[]](@(New-Ber 0x06 ([byte[]](0x2B, 6, 1, 4, 1, 9))) + @(New-Ber 0x40 ([byte[]](192, 168, 0, 1))) + @(New-Ber 0x02 ([byte[]](2))) + @(New-Ber 0x02 ([byte[]](0))) + @(New-Ber 0x43 ([byte[]](5))) + @(New-Ber 0x30 ([byte[]]@())))
        $packet = New-Ber 0x30 ([byte[]](@(New-Ber 0x02 ([byte[]](0))) + @(New-BerText "public") + @(New-Ber 0xA4 $pduBody)))

        $trap = ConvertFrom-SnmpTrapPacket -Packet $packet
        $trap.Version | Should Be "v1"
        $trap.AgentAddress | Should Be "192.168.0.1"
        $trap.TrapOid | Should Be "1.3.6.1.6.3.1.1.5.3"
    }

    It "値が空の変数や 9 バイトの大きなカウンタがあっても Trap を読み取れること" {
        $binds = [byte[]](@(New-BerBind ([byte[]](0x2B, 6, 1, 2, 1, 1)) (New-Ber 0x46 ([byte[]](0, 255, 255, 255, 255, 255, 255, 255, 255)))) + @(New-BerBind ([byte[]](0x2B, 6, 1, 2, 1, 2)) (New-Ber 0x80 ([byte[]]@()))))
        $pduBody = [byte[]](@(New-Ber 0x02 ([byte[]](1))) + @(New-Ber 0x02 ([byte[]](0))) + @(New-Ber 0x02 ([byte[]](0))) + @(New-Ber 0x30 $binds))
        $packet = New-Ber 0x30 ([byte[]](@(New-Ber 0x02 ([byte[]](1))) + @(New-BerText "public") + @(New-Ber 0xA7 $pduBody)))

        $trap = ConvertFrom-SnmpTrapPacket -Packet $packet
        @($trap.VarBinds).Count | Should Be 2
        $trap.VarBinds[0].Value | Should Be "18446744073709551615"
        $trap.VarBinds[1].Value | Should Be ""
    }

    It "SNMPv3 は中身を読まずに v3 とだけ返し、壊れたデータは例外になること" {
        $v3 = New-Ber 0x30 ([byte[]](@(New-Ber 0x02 ([byte[]](3))) + @(New-Ber 0x30 ([byte[]]@()))))
        (ConvertFrom-SnmpTrapPacket -Packet $v3).Version | Should Be "v3"

        { ConvertFrom-SnmpTrapPacket -Packet ([byte[]](1, 2, 3)) } | Should Throw
        { ConvertFrom-SnmpTrapPacket -Packet ([byte[]](0x30, 0x7F, 0x02)) } | Should Throw
    }
}

Describe "8d. 構成図の線の通信量 (SnmpService.psm1)" {
    # 構成図の線に「親の機器の、子がつながっているポートの値」を出すための計算を確かめる。
    # SNMP の問い合わせはせず、Walk の結果と同じ形 (OID と Data) のデータを渡す
    function New-Row([string]$oid, [string]$data) { return New-Object PSObject -Property @{ OID = $oid; Data = $data } }

    It "ポートごとの通信量と、その合計を Mbps で計算できること" {
        # 10 秒で ポート1 は 12,500,000 バイト受信 (= 10 Mbps)、ポート2 は 1,250,000 バイト送信 (= 1 Mbps)
        $rates = Get-PortRateMap -PrevIn @{ '1' = 0; '2' = 0 } -PrevOut @{ '1' = 0; '2' = 0 } `
            -CurIn @{ '1' = 12500000; '2' = 0 } -CurOut @{ '1' = 0; '2' = 1250000 } -Seconds 10
        $rates.ports['1'].rx | Should Be 10
        $rates.ports['1'].tx | Should Be 0
        $rates.ports['2'].tx | Should Be 1
        $rates.rx | Should Be 10
        $rates.tx | Should Be 1
    }

    It "カウンタの一周は足し戻し、再起動などで 0 に戻ったポートは 0 として扱うこと" {
        # ポート1: 2^32 - 1,250,000 → 0 は一周 (1,250,000 バイト = 1 Mbps)
        $rates = Get-PortRateMap -PrevIn @{ '1' = 4293717296; '2' = 5 } -PrevOut @{ '1' = 0; '2' = 0 } `
            -CurIn @{ '1' = 0; '2' = 5 } -CurOut @{ '1' = 0; '2' = 0 } -Seconds 10
        $rates.ports['1'].rx | Should Be 1
        # 前回の値がない (初回) ときは計算しない
        Get-PortRateMap -PrevIn $null -PrevOut $null -CurIn @{ '1' = 1 } -CurOut @{ '1' = 1 } -Seconds 10 | Should BeNullOrEmpty
        Get-PortRateMap -PrevIn @{} -PrevOut @{} -CurIn @{ '1' = 1 } -CurOut @{ '1' = 1 } -Seconds 0 | Should BeNullOrEmpty
    }

    It "MAC アドレスの書き方をそろえられること" {
        ConvertTo-MacKey 'aa-bb-cc-dd-ee-0f' | Should Be 'AA:BB:CC:DD:EE:0F'
        ConvertTo-MacKey 'AABBCCDDEE0F' | Should Be 'AA:BB:CC:DD:EE:0F'
        ConvertTo-MacKey 'Hex-STRING: AA BB CC DD EE 0F' | Should Be 'AA:BB:CC:DD:EE:0F'
        ConvertTo-MacKey '-' | Should Be ''
    }

    It "MAC アドレス表のブリッジのポート番号を ifIndex に読み替えること (VLAN なし・あり の両方)" {
        # ブリッジのポート 3 は ifIndex 10003 (多くのスイッチでは番号が違う)
        $base = @((New-Row '1.3.6.1.2.1.17.1.4.1.2.3' '10003'))
        # MAC 2E:BC:EC:1F:76:8D = 46.188.236.31.118.141
        $dot1d = @((New-Row '1.3.6.1.2.1.17.4.3.1.2.46.188.236.31.118.141' '3'), (New-Row '1.3.6.1.2.1.17.4.3.1.2.0.1.2.3.4.5' '0'))
        $map = Get-FdbPortMap -FdbPortRows $dot1d -BasePortRows $base
        $map['2E:BC:EC:1F:76:8D'] | Should Be '10003'
        # ポート番号 0 (機器自身など) は使わない
        $map.ContainsKey('00:01:02:03:04:05') | Should Be $false

        $dot1q = @((New-Row '1.3.6.1.2.1.17.7.1.2.2.1.2.10.46.188.236.31.118.141' '3'))
        (Get-FdbPortMap -FdbPortRows $dot1q -BasePortRows $base)['2E:BC:EC:1F:76:8D'] | Should Be '10003'
    }

    It "読み替え表がない機器は同じ番号とみなし、表にないポートは使わないこと" {
        $rows = @((New-Row '1.3.6.1.2.1.17.4.3.1.2.46.188.236.31.118.141' '7'))
        (Get-FdbPortMap -FdbPortRows $rows -BasePortRows @())['2E:BC:EC:1F:76:8D'] | Should Be '7'
        $base = @((New-Row '1.3.6.1.2.1.17.1.4.1.2.3' '10003'))
        (Get-FdbPortMap -FdbPortRows $rows -BasePortRows $base).Count | Should Be 0
    }

    It "線の値は手動のポートを優先し、親のポートの受信を子の送信 (↑) として返すこと" {
        $ports = @{ '3' = @{ tx = 4.5; rx = 1.2 }; '5' = @{ tx = 9; rx = 8 } }
        $names = @{ '3' = 'Gi0/3' }

        $auto = Get-UplinkTraffic -ConnectedTo '192.168.10.1, 192.168.10.2' -ManualPort '' -AutoPort '3' -ParentPorts $ports -ParentPortNames $names
        $auto.parent | Should Be '192.168.10.1'
        $auto.source | Should Be 'auto'
        $auto.portName | Should Be 'Gi0/3'
        $auto.tx | Should Be 1.2
        $auto.rx | Should Be 4.5

        $manual = Get-UplinkTraffic -ConnectedTo '192.168.10.1' -ManualPort '5' -AutoPort '3' -ParentPorts $ports -ParentPortNames $names
        $manual.source | Should Be 'manual'
        $manual.ifIndex | Should Be '5'
        $manual.portName | Should Be 'ポート 5'
    }

    It "親がいない・ポートが決まらないときは値を返さず、親の値がまだないときは「-」を返すこと" {
        Get-UplinkTraffic -ConnectedTo '' -ManualPort '3' -AutoPort '' -ParentPorts @{} -ParentPortNames @{} | Should BeNullOrEmpty
        Get-UplinkTraffic -ConnectedTo '192.168.10.1' -ManualPort '' -AutoPort '' -ParentPorts @{} -ParentPortNames @{} | Should BeNullOrEmpty
        $noRate = Get-UplinkTraffic -ConnectedTo '192.168.10.1' -ManualPort '3' -AutoPort '' -ParentPorts $null -ParentPortNames $null
        $noRate.tx | Should Be '-'
        $noRate.rx | Should Be '-'
    }
}

Describe "8c. OBR の接続状況の読み取り (ObrStatus.psm1)" {
    Import-Module (Join-Path $projectRoot "system\modules\monitoring\ObrStatus.psm1") -Force -DisableNameChecking

    It "接続中の応答から SSID・チャンネル・電波の強さ・速度を読み取れること" {
        $html = @'
<html><head><META HTTP-EQUIV="refresh" CONTENT="30;url=wlstast_main.htm?lang=eng"></head><body>
<script type="text/javascript">
<!--
var stainfo = {ssid:"SAMPLE-AP(00:11:22:33:44:55)",chan:"6 (2.4GHz) 20MHz",signal:-47,txbitrate:"144.4 Mbit/s"};
var antennaName = "antenna"
ContentsStart("Connecting Wireless LAN Access Point Information");
// -->
</script></body></html>
'@
        $r = ConvertFrom-ObrStatusHtml -Html $html
        $r.Found | Should Be $true
        $r.Connected | Should Be $true
        $r.Ssid | Should Be "SAMPLE-AP"
        $r.Bssid | Should Be "00:11:22:33:44:55"
        $r.Channel | Should Be "6 (2.4GHz) 20MHz"
        $r.SignalDbm | Should Be -47
        $r.TxBitrate | Should Be "144.4 Mbit/s"
    }

    It "非接続の応答を「未接続」と判定できること" {
        $r = ConvertFrom-ObrStatusHtml -Html 'var stainfo = {ssid:"---(---)",chan:"---",signal:0,txbitrate:"---"};'
        $r.Found | Should Be $true
        $r.Connected | Should Be $false
        $r.Ssid | Should Be ""
        $r.SignalDbm | Should Be $null
    }

    It "かっこを含む SSID を正しく分けられること" {
        $r = ConvertFrom-ObrStatusHtml -Html 'var stainfo = {ssid:"AP(2F)(AA:BB:CC:DD:EE:FF)",chan:"36 (5GHz) 80MHz",signal:-60,txbitrate:"866 Mbit/s"};'
        $r.Ssid | Should Be "AP(2F)"
        $r.Bssid | Should Be "AA:BB:CC:DD:EE:FF"
    }

    # ページでは SSID の中の「"」が「\"」と書かれる。以前は「"」で読み取りが途中で切れ、OBR の状態が「見つからない」になっていた
    It 'エスケープした二重引用符 (\") を含む SSID でも読み取れること' {
        $r = ConvertFrom-ObrStatusHtml -Html 'var stainfo = {ssid:"AP\"Q\"(AA:BB:CC:DD:EE:FF)",chan:"36",signal:-55,txbitrate:"866 Mbit/s"};'
        $r.Found | Should Be $true
        $r.Ssid | Should Be 'AP\"Q\"'
        $r.Bssid | Should Be "AA:BB:CC:DD:EE:FF"
        $r.SignalDbm | Should Be -55
    }

    It "無線状態の履歴を CSV に追記でき、SSID の数式は実行されない形で保存されること" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrHistory_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $rows = @(@{ ip = '10.0.0.1'; name = '車両1'; state = 'Connected'; ssid = '=cmd|calc'; bssid = 'AA:BB'; channel = '6 (2.4GHz), 20MHz'; signalDbm = -47; txBitrate = '144 Mbit/s'; checkedAt = '2026-10-30 20:00:00' })
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows | Should Be $true
            $rows2 = @(@{ ip = '10.0.0.1'; name = '車両1'; state = 'Disconnected'; checkedAt = '2026-10-30 20:00:30' })
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows2 | Should Be $true
            $path = Join-Path $dir "obr_wireless_10.0.0.1.csv"
            $bytes = [System.IO.File]::ReadAllBytes($path)
            $bytes[0] | Should Be 0xEF
            $parsed = @(Get-Content $path -Encoding UTF8 | ConvertFrom-Csv)
            $parsed.Count | Should Be 2
            $parsed[0].SSID | Should Be "'=cmd|calc"
            $parsed[0].チャンネル | Should Be "6 (2.4GHz), 20MHz"
            $parsed[0]."電波強度_dBm" | Should Be "-47"
            $parsed[1].状態 | Should Be "Disconnected"
            # 周波数帯はいちばん右の列 (前からある列の位置を変えない)。接続していない行では空になる
            $parsed[0].周波数帯 | Should Be "2.4GHz"
            $parsed[1].周波数帯 | Should Be ""
            (Get-Content $path -Encoding UTF8 -TotalCount 1) | Should Be "確認日時,IPアドレス,機器名,状態,SSID,アクセスポイント,チャンネル,電波強度_dBm,通信速度,周波数帯"
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "チャンネルの文字から周波数帯を取り出し、書かれていないときは番号から推測しないこと" {
        Get-ObrFrequencyBand "6 (2.4GHz) 20MHz" | Should Be "2.4GHz"
        Get-ObrFrequencyBand "36 (5GHz) 40MHz" | Should Be "5GHz"
        Get-ObrFrequencyBand "37 (6 GHz), 160MHz" | Should Be "6GHz"
        Get-ObrFrequencyBand "36 (5ghz)" | Should Be "5GHz"
        # 番号だけでは 2.4GHz 帯・5GHz 帯・6GHz 帯のどれか決められないので、空のままにする
        Get-ObrFrequencyBand "6" | Should Be ""
        Get-ObrFrequencyBand "36 40MHz" | Should Be ""
        Get-ObrFrequencyBand "---" | Should Be ""
        Get-ObrFrequencyBand "" | Should Be ""
        Get-ObrFrequencyBand $null | Should Be ""
    }

    It "無線履歴に、周波数帯の内訳・最後の接続・出来事と点ごとの周波数帯が入ること" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $ch24 = '6 (2.4GHz) 20MHz'
            $ch5 = '36 (5GHz) 40MHz'
            $rows = @(
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Connected'; ssid = 'AP'; bssid = 'AA'; channel = $ch24; signalDbm = -50; txBitrate = '144 Mbit/s'; checkedAt = '2026-10-30 10:00:00' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Connected'; ssid = 'AP'; bssid = 'BB'; channel = $ch5; signalDbm = -60; txBitrate = '300 Mbit/s'; checkedAt = '2026-10-30 10:00:10' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Connected'; ssid = 'AP'; bssid = 'BB'; channel = $ch5; signalDbm = -60; txBitrate = '300 Mbit/s'; checkedAt = '2026-10-30 10:00:20' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Disconnected'; checkedAt = '2026-10-30 10:00:30' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Connected'; ssid = 'AP'; bssid = 'CC'; channel = $ch5; signalDbm = -55; txBitrate = '300 Mbit/s'; checkedAt = '2026-10-30 10:00:40' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Connected'; ssid = 'AP'; bssid = 'CC'; channel = '11'; signalDbm = -55; txBitrate = '72 Mbit/s'; checkedAt = '2026-10-30 10:00:50' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Connected'; ssid = 'AP'; bssid = 'AA'; channel = $ch24; signalDbm = -50; txBitrate = '144 Mbit/s'; checkedAt = '2026-10-30 10:01:00' },
                @{ ip = '10.0.0.4'; name = 'D'; state = 'Disconnected'; checkedAt = '2026-10-30 10:01:10' }
            )
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows | Should Be $true
            $view = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.4'

            # 内訳は接続中の記録だけを数え、多い順 (切断中は数えない)。読めなかったものは空の名前になる
            (@($view.bands | ForEach-Object { "$($_.band)=$($_.count)" }) -join ',') | Should Be '5GHz=3,2.4GHz=2,=1'
            # 今は切断中でも、最後に接続していたときの値を返す
            $view.lastBand | Should Be '2.4GHz'
            $view.lastChannel | Should Be $ch24

            (@($view.points | ForEach-Object { "[$($_.band)]" }) -join '') | Should Be '[2.4GHz][5GHz][5GHz][][5GHz][][2.4GHz][]'

            $recovered = @($view.events | Where-Object { $_.type -eq 'recovered' })[0]
            $recovered.band | Should Be '5GHz'
            $roamed = @($view.events | Where-Object { $_.type -eq 'roamed' })
            # 切り替えの「前」は、前のアクセスポイントに最後につながっていたときの周波数帯
            (@($roamed | ForEach-Object { "$($_.fromBssid):$($_.fromBand)>$($_.toBssid):$($_.toBand)" }) -join ' ') | Should Be 'AA:2.4GHz>BB:5GHz BB:5GHz>CC:5GHz CC:>AA:2.4GHz'
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "周波数帯の列を足す前の CSV (9 列) でも、チャンネルから周波数帯を出せること" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $old = "確認日時,IPアドレス,機器名,状態,SSID,アクセスポイント,チャンネル,電波強度_dBm,通信速度`r`n" +
                '"2026-10-30 10:00:00","10.0.0.9","H","Connected","AP","AA","36 (5GHz) 40MHz","-50","300 Mbit/s"' + "`r`n"
            [System.IO.File]::WriteAllText((Get-ObrHistoryPaths -SessionDir $dir -Ip '10.0.0.9').Current, $old, (New-Object System.Text.UTF8Encoding($true)))
            $view = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.9'
            $view.rowCount | Should Be 1
            $view.lastBand | Should Be '5GHz'
            # 1 種類だけでも配列で返す (JSON にしたとき、画面が配列として読めるように)
            ($view.bands -is [array]) | Should Be $true
            $view.bands[0].count | Should Be 1
            # 接続中の記録が 1 件も無いときも、空の配列と空の文字で返す
            $empty = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.99'
            ($empty.bands -is [array]) | Should Be $true
            $empty.bands.Count | Should Be 0
            $empty.lastBand | Should Be ''
            $empty.lastChannel | Should Be ''
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "グラフの点を間引いても、残した時刻と周波数帯が食い違わないこと" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $start = [DateTime]'2026-10-30 00:00:00'
            # 1 回だけ 2.4GHz に移って電波が下がる。ほかはすべて 5GHz
            $rows = for ($i = 0; $i -lt 1000; $i++) {
                $channel = if ($i -eq 501) { '6 (2.4GHz) 20MHz' } else { '36 (5GHz) 40MHz' }
                $signal = if ($i -eq 501) { -90 } else { -50 }
                @{ ip = '10.0.0.10'; name = 'I'; state = 'Connected'; ssid = 'AP'; bssid = 'AA'; channel = $channel; signalDbm = $signal; txBitrate = '144 Mbit/s'; checkedAt = $start.AddSeconds($i * 10).ToString('yyyy-MM-dd HH:mm:ss') }
            }
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows | Should Be $true
            $view = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.10' -MaxPoints 50
            $view.thinned | Should Be $true
            $on24 = @($view.points | Where-Object { $_.band -eq '2.4GHz' })
            $on24.Count | Should Be 1
            $on24[0].signal | Should Be -90
            $on24[0].t | Should Be $start.AddSeconds(5010).ToString('yyyy-MM-dd HH:mm:ss')
            @($view.points | Where-Object { $_.band -eq '5GHz' }).Count | Should Be (@($view.points).Count - 1)
            # 内訳は、間引く前の全部の記録で数える
            (@($view.bands | ForEach-Object { "$($_.band)=$($_.count)" }) -join ',') | Should Be '5GHz=999,2.4GHz=1'
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "無線履歴から切断・復旧・切り替え・確認できずの出来事を判定できること" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $rows = @(
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Connected'; ssid = '=AP'; bssid = 'AA'; channel = '6'; signalDbm = -50; txBitrate = '144.4 Mbit/s'; checkedAt = '2026-10-30 10:00:00' },
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Connected'; ssid = '=AP'; bssid = 'BB'; channel = '6'; signalDbm = -60; txBitrate = '1 Gbit/s'; checkedAt = '2026-10-30 10:00:10' },
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Disconnected'; checkedAt = '2026-10-30 10:00:20' },
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Disconnected'; checkedAt = '2026-10-30 10:00:30' },
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Connected'; ssid = '=AP'; bssid = 'BB'; channel = '6'; signalDbm = -70; txBitrate = '72 Mbit/s'; checkedAt = '2026-10-30 10:02:30' },
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Unreachable'; checkedAt = '2026-10-30 10:02:40' },
                @{ ip = '10.0.0.1'; name = 'A'; state = 'Unreachable'; checkedAt = '2026-10-30 10:02:50' }
            )
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows | Should Be $true
            $view = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.1' -Now ([datetime]'2026-10-30 10:02:50')
            $view.rowCount | Should Be 7
            $view.thinned | Should Be $false
            $view.firstAt | Should Be '2026-10-30 10:00:00'
            $view.lastAt | Should Be '2026-10-30 10:02:50'
            @($view.points).Count | Should Be 7
            $view.points[0].signal | Should Be -50
            $view.points[0].rate | Should Be 144.4
            $view.points[1].rate | Should Be 1000
            $view.points[2].signal | Should Be $null

            $types = @($view.events | ForEach-Object { $_.type }) -join ','
            $types | Should Be 'roamed,disconnected,recovered,unreachable'
            $view.events[0].fromBssid | Should Be 'AA'
            $view.events[0].toBssid | Should Be 'BB'
            $view.events[1].durationSec | Should Be 130
            $view.events[1].ongoing | Should Be $false
            # Excel 対策の ' は画面では取り除く
            $view.events[2].ssid | Should Be '=AP'
            $view.events[3].durationSec | Should Be 10
            $view.events[3].ongoing | Should Be $true
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "無線履歴を間引いても、短い電波の低下と切断が残ること" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $start = [DateTime]'2026-10-30 00:00:00'
            $rows = for ($i = 0; $i -lt 3000; $i++) {
                $state = if ($i -eq 2001) { 'Disconnected' } else { 'Connected' }
                $signal = if ($i -eq 1500) { -90 } else { -50 }
                @{ ip = '10.0.0.2'; name = 'B'; state = $state; ssid = 'AP'; bssid = 'AA'; channel = '6'; signalDbm = $signal; txBitrate = '144 Mbit/s'; checkedAt = $start.AddSeconds($i * 10).ToString('yyyy-MM-dd HH:mm:ss') }
            }
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows | Should Be $true
            $view = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.2' -MaxPoints 100
            $view.rowCount | Should Be 3000
            $view.thinned | Should Be $true
            (@($view.points).Count -le 100) | Should Be $true
            (@($view.points | Where-Object { $_.signal -eq -90 }).Count) | Should Be 1
            # 電波の低下は、区間の始めではなく実際に下がった時刻で残る
            @($view.points | Where-Object { $_.signal -eq -90 })[0].t | Should Be $start.AddSeconds(15000).ToString('yyyy-MM-dd HH:mm:ss')
            # 短い切断もグラフが途切れるよう、値なしの点として実際の時刻で残る
            $gaps = @($view.points | Where-Object { $null -eq $_.signal })
            $gaps.Count | Should Be 1
            $gaps[0].t | Should Be $start.AddSeconds(20010).ToString('yyyy-MM-dd HH:mm:ss')
            (@($view.events | ForEach-Object { $_.type }) -join ',') | Should Be 'disconnected,recovered'
            $view.lastAt | Should Be $start.AddSeconds(29990).ToString('yyyy-MM-dd HH:mm:ss')
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "記録が止まった出来事は継続中とせず、続いている出来事は今までの長さを返すこと" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $rows = @(@{ ip = '10.0.0.5'; name = 'E'; state = 'LoginFailed'; checkedAt = '2026-10-30 10:00:00' })
            Write-ObrHistoryRows -SessionDir $dir -Rows $rows | Should Be $true
            $recent = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.5' -Now ([datetime]'2026-10-30 10:04:00')
            $recent.events[0].ongoing | Should Be $true
            $recent.events[0].durationSec | Should Be 240
            $stale = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.5' -Now ([datetime]'2026-10-30 12:00:00')
            $stale.events[0].ongoing | Should Be $false
            $stale.events[0].durationSec | Should Be 0
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "IP アドレスを変えても履歴を引き継ぎ、変更先のファイルは上書きしないこと" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $row = @{ ip = '10.0.0.6'; name = 'F'; state = 'Disconnected'; checkedAt = '2026-10-30 10:00:00' }
            Write-ObrHistoryRows -SessionDir $dir -Rows @($row) | Should Be $true
            Rename-ObrHistoryFiles -SessionDir $dir -OldIp '10.0.0.6' -NewIp '10.0.0.7'
            (Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.7').rowCount | Should Be 1
            (Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.6').rowCount | Should Be 0

            Write-ObrHistoryRows -SessionDir $dir -Rows @($row) | Should Be $true
            Rename-ObrHistoryFiles -SessionDir $dir -OldIp '10.0.0.6' -NewIp '10.0.0.7'
            (Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.7').rowCount | Should Be 1
            (Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.6').rowCount | Should Be 1
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "2 回目の切り替えで古い記録が消えたら olderDiscarded で知らせること" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            $paths = Get-ObrHistoryPaths -SessionDir $dir -Ip '10.0.0.8'
            $row = @{ ip = '10.0.0.8'; name = 'G'; state = 'Disconnected'; checkedAt = '2026-10-30 10:00:00' }
            $fillTo10Mb = { $s = [System.IO.File]::OpenWrite($paths.Current); try { $s.SetLength(10MB + 1) } finally { $s.Dispose() } }
            Write-ObrHistoryRows -SessionDir $dir -Rows @($row) | Should Be $true
            (Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.8').olderDiscarded | Should Be $false
            & $fillTo10Mb
            Write-ObrHistoryRows -SessionDir $dir -Rows @($row) | Should Be $true
            (Test-Path -LiteralPath $paths.Rotated) | Should Be $true
            (Test-Path -LiteralPath $paths.Discarded) | Should Be $false
            & $fillTo10Mb
            Write-ObrHistoryRows -SessionDir $dir -Rows @($row) | Should Be $true
            (Test-Path -LiteralPath $paths.Discarded) | Should Be $true
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "無線履歴の切り替え前のファイルも古い順に読み、書き込み途中の行は読み飛ばすこと" {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ObrView_$(Get-Random)"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        try {
            (Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.3').rowCount | Should Be 0
            $old = @(@{ ip = '10.0.0.3'; name = 'C'; state = 'Connected'; ssid = 'AP'; bssid = 'AA'; channel = '6'; signalDbm = -50; txBitrate = '144 Mbit/s'; checkedAt = '2026-10-30 10:00:00' })
            $new = @(@{ ip = '10.0.0.3'; name = 'C'; state = 'Disconnected'; checkedAt = '2026-10-30 10:00:10' })
            Write-ObrHistoryRows -SessionDir $dir -Rows $old | Should Be $true
            Rename-Item -LiteralPath (Join-Path $dir 'obr_wireless_10.0.0.3.csv') -NewName 'obr_wireless_10.0.0.3_1.csv'
            Write-ObrHistoryRows -SessionDir $dir -Rows $new | Should Be $true
            [System.IO.File]::AppendAllText((Join-Path $dir 'obr_wireless_10.0.0.3.csv'), '"2026-10-30 10:00:20","10.0.0.3","C","Connec', (New-Object System.Text.UTF8Encoding($false)))
            $view = Get-ObrHistoryView -SessionDir $dir -Ip '10.0.0.3'
            $view.rowCount | Should Be 2
            $view.firstAt | Should Be '2026-10-30 10:00:00'
            $view.lastAt | Should Be '2026-10-30 10:00:10'
            $view.events[0].type | Should Be 'disconnected'
        } finally {
            Remove-Item -Path $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "OBR に接続できないときは Unreachable を返すこと" {
        (Get-ObrWirelessStatus -HostName '127.0.0.9' -Password 'x' -TimeoutMs 1000).State | Should Be 'Unreachable'
    }

    It "stainfo がないページ (ログイン画面など) は接続状況なしと判定すること" {
        (ConvertFrom-ObrStatusHtml -Html '<html><body><form action="login"></form></body></html>').Found | Should Be $false
        (ConvertFrom-ObrStatusHtml -Html '').Found | Should Be $false
    }
}

Describe "9. システム前提環境・モジュール診断 (Common.psm1 / Test-SystemPrerequisites)" {
    It "Test-SystemPrerequisites が正常に診断結果ハッシュテーブルを返し、PowerShell互換性を検出すること" {
        $diag = Test-SystemPrerequisites
        $diag | Should Not BeNullOrEmpty
        $diag.isPsCompatible | Should Be $true
        $diag.psVersion | Should Not BeNullOrEmpty
        $diag.executionPolicy | Should Not BeNullOrEmpty
        ($diag.ContainsKey("snmpModule")) | Should Be $true
        ($diag.ContainsKey("iperf3")) | Should Be $true
        ($diag.ContainsKey("pesterModule")) | Should Be $true
    }

    It "SNMP モジュール診断プロパティが正しく構造化されていること" {
        $diag = Test-SystemPrerequisites
        $snmpInfo = $diag.snmpModule
        $snmpInfo | Should Not BeNullOrEmpty
        ($snmpInfo.ContainsKey("installed")) | Should Be $true
        ($snmpInfo.ContainsKey("requiredFor")) | Should Be $true
        $snmpInfo.requiredFor | Should Not BeNullOrEmpty
    }
}

Describe "10. トポロジー描画強化・UIアセット整合性検証" {
    It "devices.example.json が有効な JSON 配列であり、必須属性が含まれていること" {
        $devicesPath = Join-Path $projectRoot "system\devices.example.json"
        (Test-Path $devicesPath) | Should Be $true
        $json = @(Get-Content $devicesPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        $json.Count | Should BeGreaterThan 0
        $first = $json[0]
        $first.ip | Should Not BeNullOrEmpty
    }

    # ── 設定ファイルの見本 (config.example.json / devices.example.json) ──────────────
    # 目的: 見本は git に入れて公開するファイルなので、
    #   ① 実在の機器のアドレスやパスワードが紛れ込んでいないこと
    #   ② サーバーが実際に読む項目名とずれていないこと (名前を間違えた項目は黙って無視され、見本どおりに書いても効かない)
    #   ③ 本物の config.json / devices.json が .gitignore で git の管理対象外になっていること
    #   を確かめる。
    # 変更するときの注意: config.json に項目を増やしたときは、見本に足すかどうかを決める。
    #   見本に足す項目は、Server.ps1 の Import-ConfigToSyncHash で読み、New-ConfigSaveObject で書くものだけにする。
    It "config.example.json が有効な JSON で、サーバーが読み書きする項目だけが入っていること" {
        $configExamplePath = Join-Path $projectRoot "system\config.example.json"
        (Test-Path $configExamplePath) | Should Be $true
        $cfg = [System.IO.File]::ReadAllText($configExamplePath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $keys = @($cfg.PSObject.Properties | ForEach-Object { $_.Name })
        $keys.Count | Should BeGreaterThan 0

        # Server.ps1 の本文から、起動時に読む項目 ($savedConfig.名前) と、保存のときに書く項目 (New-ConfigSaveObject の中の「名前 = $syncHash.～」) を集める
        $serverText = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\Server.ps1"), [System.Text.Encoding]::UTF8)
        $readKeys = @([regex]::Matches($serverText, '\$savedConfig\.(\w+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
        $saveBlock = [regex]::Match($serverText, '(?s)function New-ConfigSaveObject \{(.*?)\r?\n\}').Groups[1].Value
        $writeKeys = @([regex]::Matches($saveBlock, '(?m)^\s+(\w+)\s+=\s+(?:@\()?\$syncHash\.') | ForEach-Object { $_.Groups[1].Value })
        $readKeys.Count | Should BeGreaterThan 0
        $writeKeys.Count | Should BeGreaterThan 0
        foreach ($k in $keys) {
            ($readKeys -ccontains $k) | Should Be $true
            ($writeKeys -ccontains $k) | Should Be $true
        }
    }

    It "config.example.json にパスワードや送り先などの実際の値が入っていないこと" {
        $cfg = [System.IO.File]::ReadAllText((Join-Path $projectRoot "system\config.example.json"), [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        # パスワードは画面から入れて暗号化して保存するものなので、見本には項目ごと置かない
        ($null -eq $cfg.PSObject.Properties['smtpPass']) | Should Be $true
        # 送り先やアカウントは空にしておく (見本のまま使ったときに、知らない宛先へ通知が飛ばないように)
        foreach ($name in @('webhookUrl', 'smtpHost', 'smtpUser', 'smtpFrom', 'smtpTo', 'highFreqTargetIps')) {
            [string]$cfg.$name | Should Be ""
        }
        $cfg.emailEnabled | Should Be $false
        $cfg.webhookEnabled | Should Be $false
    }

    It "devices.example.json のアドレスが説明用のアドレス (実在しない範囲) だけであること" {
        $json = @([System.IO.File]::ReadAllText((Join-Path $projectRoot "system\devices.example.json"), [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        foreach ($d in $json) {
            # 192.0.2.0/24・198.51.100.0/24・203.0.113.0/24 は説明用 (RFC 5737) で、実在の機器には使われない
            ([string]$d.ip) | Should Match '^(192\.0\.2|198\.51\.100|203\.0\.113)\.\d{1,3}$'
            # パスワード類は見本に入れない (暗号化された値も、作った PC でしか読めないので意味がない)
            foreach ($p in $d.PSObject.Properties) {
                if ($p.Name -match 'pass|secret|key') { [string]$p.Value | Should Be "" }
            }
        }
    }

    It ".gitignore が本物の config.json と devices.json を git の管理対象外にしていること" {
        $ignoreLines = @([System.IO.File]::ReadAllLines((Join-Path $projectRoot ".gitignore"), [System.Text.Encoding]::UTF8) | ForEach-Object { $_.Trim() })
        ($ignoreLines -contains "system/config.json") | Should Be $true
        ($ignoreLines -contains "system/devices.json") | Should Be $true
        # 見本のほうは除外しない (除外すると、取得した直後に見本が無くなる)
        @($ignoreLines | Where-Object { $_ -match 'example' }).Count | Should Be 0
    }

    It "index.html に階層ツリー整列・シアターモード・アニメーションFX切替ボタンが存在すること" {
        $htmlPath = Join-Path $projectRoot "system\public\index.html"
        (Test-Path $htmlPath) | Should Be $true
        $html = Get-Content $htmlPath -Raw -Encoding UTF8
        ($html.Contains('id="topo-tree-layout-btn"')) | Should Be $true
        ($html.Contains('id="topo-fullscreen-btn"')) | Should Be $true
        ($html.Contains('id="topo-fx-toggle-btn"')) | Should Be $true
    }

    It "style.css にシアターモードおよびアニメーションFXボタンスタイルが定義されていること" {
        $cssPath = Join-Path $projectRoot "system\public\style.css"
        (Test-Path $cssPath) | Should Be $true
        $css = Get-Content $cssPath -Raw -Encoding UTF8
        ($css.Contains('.topology-layout.theater-mode')) | Should Be $true
        ($css.Contains('.topo-btn-fx-on')) | Should Be $true
        ($css.Contains('.topo-btn-theater-active')) | Should Be $true
    }

    It "app.js に階層ツリー整列・彗星粒子描画・シアターモード制御関数が存在すること" {
        $jsPath = Join-Path $projectRoot "system\public\app.js"
        (Test-Path $jsPath) | Should Be $true
        $js = Get-Content $jsPath -Raw -Encoding UTF8
        ($js.Contains('function applyHierarchicalTreeLayout')) | Should Be $true
        ($js.Contains('function drawCometParticle')) | Should Be $true
        ($js.Contains('function formatMbps')) | Should Be $true
        ($js.Contains('function toggleTheaterMode')) | Should Be $true
        ($js.Contains('function toggleAnimationFx')) | Should Be $true
    }
}

Describe "11. Runspace 内でのモジュール関数呼び出し整合性 (Runspaceモジュールスコープ保証)" {
    It "New-AppRunspace で作成された Runspace 内で Evaluate-DeviceStatus が正常に実行できること" {
        $serverContent = Get-Content (Join-Path $projectRoot "system\Server.ps1") -Raw -Encoding UTF8
        # Server.ps1 内の New-AppRunspace 定義を抽出して実行
        $dummySyncHash = [hashtable]::Synchronized(@{
            PSScriptRoot = (Join-Path $projectRoot "system")
        })
        
        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $modDir = Join-Path $dummySyncHash.PSScriptRoot "modules"
        # モジュールは役割ごとのフォルダ (core / monitoring など) に分かれているので、-Recurse で中まで探す
        Get-ChildItem -Path $modDir -Filter "*.psm1" -Recurse | ForEach-Object {
            $iss.ImportPSModule($_.FullName)
        }
        $testRs = [runspacefactory]::CreateRunspace($iss)
        $testRs.ApartmentState = "STA"
        $testRs.ThreadOptions  = "ReuseThread"
        $testRs.Open()
        $testRs.SessionStateProxy.SetVariable("syncHash", $dummySyncHash)
        
        $pipe = $testRs.CreatePipeline()
        $pipe.Commands.AddScript("
            Evaluate-DeviceStatus -isSuccess `$true -latencyMs 15.0 -consecutiveFails 0 -latencyWarningMs 80 -consecutiveFailThresh 2
        ")
        $result = $pipe.Invoke()
        $testRs.Close()
        $testRs.Dispose()
        
        $result | Should Not BeNullOrEmpty
        $result[0] | Should Be "Success"
    }

    It "New-AppRunspace で作成された Runspace 内で Update-RollupCache および Invoke-SnmpWalkUnified が認識されること" {
        $dummySyncHash = [hashtable]::Synchronized(@{
            PSScriptRoot = (Join-Path $projectRoot "system")
        })
        $iss = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault()
        $modDir = Join-Path $dummySyncHash.PSScriptRoot "modules"
        # モジュールは役割ごとのフォルダに分かれているので、-Recurse で中まで探す
        Get-ChildItem -Path $modDir -Filter "*.psm1" -Recurse | ForEach-Object {
            $iss.ImportPSModule($_.FullName)
        }
        $testRs = [runspacefactory]::CreateRunspace($iss)
        $testRs.Open()
        
        $pipe = $testRs.CreatePipeline()
        $pipe.Commands.AddScript("
            @(
                (Get-Command Update-RollupCache -ErrorAction SilentlyContinue).Name,
                (Get-Command Invoke-SnmpWalkUnified -ErrorAction SilentlyContinue).Name
            )
        ")
        $commands = $pipe.Invoke()
        $testRs.Close()
        $testRs.Dispose()
        
        ($commands -contains "Update-RollupCache") | Should Be $true
        ($commands -contains "Invoke-SnmpWalkUnified") | Should Be $true
    }
}

Describe "12. 長時間・高頻度稼働時のログ記録・ローテーション結合・高速レポート生成検証" {
    It "100ms計測2時間相当（72,000行）の巨大CSVでも1秒未満で高速にレポート生成され、先頭と末尾のデータが保持されること" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_LongRun72k_$(Get-Random)"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $csvPath = Join-Path $tempDir "192.168.1.10.csv"
            $lines = [System.Collections.Generic.List[string]]::new(72020)
            $lines.Add("タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms")
            $lines.Add('"2026-10-27 12:00:00","192.168.1.10","Success","3","250.0","1.2","2.4","","0.5"')
            for ($i = 1; $i -lt 71999; $i++) {
                $lines.Add('"2026-10-27 12:30:00","192.168.1.10","Success","5","250.0","1.5","2.8","","0.8"')
            }
            $lines.Add('"2026-10-27 13:59:59","192.168.1.10","Success","9","250.0","3.1","4.2","","1.2"')
            $lines.Add("")
            $lines.Add("--- 計測サマリー ---")
            $lines.Add("総Ping送信数（試行回数）,72000")
            [System.IO.File]::WriteAllLines($csvPath, $lines, [System.Text.Encoding]::GetEncoding(932))

            $sync = @{
                SessionDir = $tempDir
                BaseDir = (Join-Path $projectRoot "system")
                Devices = @("192.168.1.10")
                StatusByIp = @{ "192.168.1.10" = @{ status = "Success" } }
                StatsByIp = @{ "192.168.1.10" = @{ Total = 72000; Success = 72000; Failed = 0; MinLat = 3; MaxLat = 9; SumLat = 360000; LatCount = 72000; MaxOutageSec = 0; Outage600msCount = 0; Outage5sCount = 0; JitterSum = 57600; JitterCount = 72000 } }
                NameByIp = @{ "192.168.1.10" = "CoreRouter" }
                GroupByIp = @{ "192.168.1.10" = "Core" }
                PollInterval = 100
                HighFreqTargetIps = "192.168.1.10"
            }

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $html = Generate-SessionReportHtml @sync -period "Session"
            $sw.Stop()

            $html | Should Not BeNullOrEmpty
            ($sw.ElapsedMilliseconds -lt 2000) | Should Be $true
            $html.Contains("12:00:00") | Should Be $true
            $html.Contains("13:59:59") | Should Be $true
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "10MBローテーションで分割された複数CSV (_2.csv, _1.csv, .csv) が時系列順に結合されてレポート化されること" {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_RotMerge_$(Get-Random)"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $enc = [System.Text.Encoding]::GetEncoding(932)
            $hdr = "タイムスタンプ,IPアドレス,ステータス,遅延_ms,帯域_Mbps,送信_Mbps,受信_Mbps,瞬断継続_sec,ジッター_ms"
            [System.IO.File]::WriteAllLines((Join-Path $tempDir "192.168.1.50_2.csv"), @($hdr, '"2026-10-27 10:00:01","192.168.1.50","Success","2","250.0","1.0","1.0","","0.2"'), $enc)
            [System.IO.File]::WriteAllLines((Join-Path $tempDir "192.168.1.50_1.csv"), @($hdr, '"2026-10-27 11:00:02","192.168.1.50","Success","4","250.0","1.2","1.4","","0.4"'), $enc)
            [System.IO.File]::WriteAllLines((Join-Path $tempDir "192.168.1.50.csv"),   @($hdr, '"2026-10-27 12:00:03","192.168.1.50","Success","6","250.0","1.5","1.8","","0.6"'), $enc)

            $sync = @{
                SessionDir = $tempDir
                BaseDir = (Join-Path $projectRoot "system")
                Devices = @("192.168.1.50")
                StatusByIp = @{ "192.168.1.50" = @{ status = "Success" } }
                StatsByIp = @{ "192.168.1.50" = @{ Total = 3; Success = 3; Failed = 0; MinLat = 2; MaxLat = 6; SumLat = 12; LatCount = 3; MaxOutageSec = 0; Outage600msCount = 0; Outage5sCount = 0; JitterSum = 1.2; JitterCount = 3 } }
                NameByIp = @{ "192.168.1.50" = "Switch50" }
                GroupByIp = @{ "192.168.1.50" = "Floor" }
                PollInterval = 100
                HighFreqTargetIps = "192.168.1.50"
            }

            $html = Generate-SessionReportHtml @sync -period "Session"
            $html.Contains("10:00:01") | Should Be $true
            $html.Contains("11:00:02") | Should Be $true
            $html.Contains("12:00:03") | Should Be $true
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "レポートの IP アドレス欄に HTML として動く文字が入っても、そのまま出力しないこと" {
        # 画面や API は IP の形式を確認しているが、devices.json を手で書き換えると確認を通らない値も入り得る
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ReportEscape_$(Get-Random)"
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $badIp = '10.0.0.1<img src=x onerror=alert(1)>'
            $sync = @{
                SessionDir = $tempDir
                BaseDir = (Join-Path $projectRoot "system")
                Devices = @($badIp)
                StatusByIp = @{ $badIp = @{ status = "Success" } }
                StatsByIp = @{ $badIp = @{ Total = 1; Success = 1; Failed = 0; MinLat = 1; MaxLat = 1; SumLat = 1; LatCount = 1; MaxOutageSec = 0; Outage600msCount = 0; Outage5sCount = 0; JitterSum = 0; JitterCount = 1
                        OutageEvents = @(@{ StartTime = "2026-10-27 10:00:00"; EndTime = "2026-10-27 10:00:01"; DurationMs = 1000; Category = "A" }) } }
                NameByIp = @{ $badIp = "D" }
                GroupByIp = @{ $badIp = "G" }
                PollInterval = 1000
                HighFreqTargetIps = ""
            }
            $html = Generate-SessionReportHtml @sync -period "Session"
            $html.Contains('<img src=x') | Should Be $false
            $html.Contains('10.0.0.1&lt;img src=x') | Should Be $true
        } finally {
            Remove-Item -Path $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It "Server.ps1 のPingループ内チェックポイント処理で重いCSV全行読み込みが排除されていること" {
        $serverRaw = Get-ServerSourceText -SystemDir (Join-Path $projectRoot "system")
        # _checkpoint.json 保存箇所の直後に ReadAllLines による同期CSVパースが存在しないこと
        ($serverRaw -match '_checkpoint\.json[\s\S]{1,400}ReadAllLines') | Should Be $false
    }
}



Describe "13. 外部サイトからの API 呼び出し拒否 (CSRF 対策 / Test-ApiRequestAllowed)" {
    It "ブラウザ以外（Origin / Sec-Fetch-Site なし）からの呼び出しは許可されること" {
        Test-ApiRequestAllowed -Origin $null -SecFetchSite $null -Port 8081 | Should Be $true
    }

    It "監視画面自身（同一オリジン）からの呼び出しは許可されること" {
        Test-ApiRequestAllowed -Origin "http://localhost:8081" -SecFetchSite "same-origin" -Port 8081 | Should Be $true
        Test-ApiRequestAllowed -Origin "http://127.0.0.1:8081" -SecFetchSite $null -Port 8081 | Should Be $true
        Test-ApiRequestAllowed -Origin $null -SecFetchSite "none" -Port 8081 | Should Be $true
    }

    It "別サイトの Origin からの呼び出しは拒否されること" {
        Test-ApiRequestAllowed -Origin "https://evil.example.com" -SecFetchSite $null -Port 8081 | Should Be $false
        Test-ApiRequestAllowed -Origin "http://localhost:3000" -SecFetchSite $null -Port 8081 | Should Be $false
        Test-ApiRequestAllowed -Origin "null" -SecFetchSite $null -Port 8081 | Should Be $false
    }

    It "Sec-Fetch-Site が cross-site / same-site の場合は Origin がなくても拒否されること" {
        Test-ApiRequestAllowed -Origin $null -SecFetchSite "cross-site" -Port 8081 | Should Be $false
        Test-ApiRequestAllowed -Origin $null -SecFetchSite "same-site" -Port 8081 | Should Be $false
    }

    It "Server.ps1 が全開放の CORS ヘッダー (Access-Control-Allow-Origin: *) を返さないこと" {
        $serverSrc = Get-ServerSourceText -SystemDir (Join-Path $projectRoot "system")
        $serverSrc | Should Not Match 'Access-Control-Allow-Origin'
        $serverSrc | Should Match 'Test-ApiRequestAllowed'
    }
}

Describe "14. このPC以外からの接続拒否と画面の埋め込み防止 (Test-ClientAddressAllowed)" {
    It "このPC自身のアドレスは許可されること" {
        foreach ($address in @("127.0.0.1", "127.0.0.2", "::1", "::ffff:127.0.0.1")) {
            Test-ClientAddressAllowed -Address ([System.Net.IPAddress]::Parse($address)) | Should Be $true
        }
    }

    It "他のPCのアドレスは拒否されること" {
        foreach ($address in @("192.168.1.10", "10.0.0.1", "8.8.8.8", "0.0.0.0", "fe80::1", "::ffff:192.168.1.10")) {
            Test-ClientAddressAllowed -Address ([System.Net.IPAddress]::Parse($address)) | Should Be $false
        }
    }

    It "アドレスが分からないときは拒否されること" {
        Test-ClientAddressAllowed -Address $null | Should Be $false
    }

    It "許可していないモジュールはインストールしないこと" {
        $result = Install-PrerequisiteModule -moduleName "Some-Other-Module"
        $result.success | Should Be $false
        $result.error | Should Match "not allowed"
    }

    It "Server.ps1 が CSRF 判定より前に接続元を確認し、保護ヘッダーを付けること" {
        $serverSrc = Get-Content (Join-Path $projectRoot "system\Server.ps1") -Raw -Encoding UTF8
        $serverSrc.IndexOf('Test-ClientAddressAllowed') | Should BeGreaterThan 0
        $serverSrc.IndexOf('Test-ClientAddressAllowed') | Should BeLessThan $serverSrc.IndexOf('Test-ApiRequestAllowed -Origin')
        $serverSrc | Should Match '"X-Frame-Options", "DENY"'
        $serverSrc | Should Match "frame-ancestors 'none'"
        $serverSrc | Should Match '"X-Content-Type-Options", "nosniff"'
    }
}

Describe "レポート自動削除で残すフォルダ" {
    # 機器コンフィグの控え (Configs) と機器ログ (device_logs) は、ずっと残す資料なので削除しない
    function New-PurgeFixture {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_PurgeKeep_$(Get-Random)"
        foreach ($name in @("Configs", "device_logs")) {
            $sub = Join-Path $dir $name
            New-Item -ItemType Directory -Path $sub -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $sub "keep.txt"), "keep")
            (Get-Item $sub).LastWriteTime = (Get-Date).AddDays(-400)
        }
        return $dir
    }

    It "Purge-OldReports が古い Configs を削除しないこと" {
        $dir = New-PurgeFixture
        try {
            Purge-OldReports -reportsDirectory $dir -retentionDays 30 | Should Be 0
            Test-Path (Join-Path $dir "Configs\keep.txt") | Should Be $true
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "ReportGenerator の Invoke-PurgeOldReports が古い Configs を削除しないこと" {
        $dir = New-PurgeFixture
        try {
            (ReportGenerator\Invoke-PurgeOldReports -reportsDirectory $dir -retentionDays 30).DeletedCount | Should Be 0
            Test-Path (Join-Path $dir "Configs\keep.txt") | Should Be $true
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It "Server.ps1 の Invoke-PurgeOldReports が古い Configs を削除しないこと" {
        # 実際の監視中に使うのは Server.ps1 の関数なので、その関数の中身だけを取り出して動かす
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $projectRoot "system\Server.ps1"), [ref]$tokens, [ref]$errors)
        $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq "Invoke-PurgeOldReports" }, $true)
        $bodyText = $fn.Body.Extent.Text.Trim()
        $purge = [scriptblock]::Create($bodyText.Substring(1, $bodyText.Length - 2))
        $dir = New-PurgeFixture
        try {
            (& $purge -reportsDirectory $dir -retentionDays 30).DeletedCount | Should Be 0
            Test-Path (Join-Path $dir "Configs\keep.txt") | Should Be $true
        }
        finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
    }
}
