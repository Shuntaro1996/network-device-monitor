# ==============================================================================
# NtpServer.Tests.ps1 - この PC を NTP サーバーにする機能のテスト
# ==============================================================================
# 【初心者向けの簡単な解説】
# NTP サーバー (機器に時刻を配るしくみ) の、状態の読み取りと設定の変更の部品を確かめます。
#
# 【このテストの範囲】
# 設定の変更 (Enable / Disable) は Windows の設定 (レジストリ・サービス・ファイアウォール) を変えるので、
# テストでは本当には変えません。-WhatIf (変える内容を表示するだけ) で動かし、何も変わらないことを確かめます。
# 実際に時刻を配れるかどうか (機器からの問い合わせ) は、このテストでは確かめていません。
#
# 【変更するときの注意】
# - このテストで、-WhatIf を外して Enable-NtpServerSetting / Disable-NtpServerSetting を呼ばないでください。
#   テストを流した PC の Windows の設定が変わってしまいます。
# ==============================================================================

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$systemDir = Split-Path -Parent $here
Import-Module (Join-Path $systemDir "modules\operations\NtpServer.psm1") -Force -DisableNameChecking

Describe "ConvertFrom-W32tmStatusText (w32tm の表示の読み取り)" {
    It "日本語の表示から、最後に合わせた日時と合わせ先を取り出すこと" {
        $lines = @(
            "閏インジケーター: 0 (警告なし)", "階層: 5 (二次参照 - (S)NTP で同期)", "精度: -23 (ティックごとに 119.209ns)",
            "ルート遅延: 0.0103587s", "ルート分散: 0.3760716s", "参照 ID: 0x142B5EC7 (ソース IP:  20.43.94.199)",
            "最終正常同期時刻: 2026/11/22 13:33:28", "ソース: time.windows.com,0x9 ", "ポーリング間隔: 11 (2048s)", ""
        )
        $r = ConvertFrom-W32tmStatusText -Lines $lines
        $r.lastSync | Should Be "2026/11/22 13:33:28"
        $r.source | Should Be "time.windows.com,0x9"
    }

    It "英語の表示でも、同じように取り出すこと (項目名ではなく順番で読むため)" {
        $lines = @(
            "Leap Indicator: 0(no warning)", "Stratum: 1 (primary reference - syncd by radio clock)", "Precision: -23 (119.209ns per tick)",
            "Root Delay: 0.0000000s", "Root Dispersion: 10.0000000s", "ReferenceId: 0x4C4F434C (source name:  ""LOCL"")",
            "Last Successful Sync Time: 11/22/2026 1:33:28 PM", "Source: Local CMOS Clock", "Poll Interval: 6 (64s)"
        )
        $r = ConvertFrom-W32tmStatusText -Lines $lines
        $r.lastSync | Should Be "11/22/2026 1:33:28 PM"
        $r.source | Should Be "Local CMOS Clock"
    }

    It "行が足りない表示 (サービスが止まっているときのエラーなど) では、取り出さずに空を返すこと" {
        $r = ConvertFrom-W32tmStatusText -Lines @("次のエラーが発生しました。サービスは開始されていません。 (0x80070426)")
        $r.lastSync | Should BeNullOrEmpty
        $r.source | Should BeNullOrEmpty
    }
}

Describe "Get-NtpServerStatus (状態の読み取り)" {
    It "画面に出す項目をそろえて返すこと (管理者の権限が無くても読めること)" {
        $s = Get-NtpServerStatus
        foreach ($key in @('ntpServerEnabled', 'announceFlags', 'localClockDispersion', 'serviceStatus', 'serviceStartType', 'firewallRule', 'source', 'lastSync', 'addresses', 'active')) {
            $s.ContainsKey($key) | Should Be $true
        }
        $s.active -is [bool] | Should Be $true
    }

    It "機器に設定するアドレスに、自分自身 (127.x) と未接続のときの自動のアドレス (169.254.x) を入れないこと" {
        $addresses = @(Get-NtpLocalAddressList)
        @($addresses | Where-Object { $_ -like '127.*' -or $_ -like '169.254.*' }).Count | Should Be 0
    }
}

Describe "設定の変更 (-WhatIf で、何も変えないことの確認)" {
    It "Enable / Disable を -WhatIf で呼んでも、レジストリと控えのファイルが変わらないこと" {
        $before = Get-NtpServerConfig
        $backup = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ntp_test_$([Guid]::NewGuid().ToString('N')).json"
        try {
            Enable-NtpServerSetting -BackupPath $backup -WhatIf
            Disable-NtpServerSetting -BackupPath $backup -WhatIf
            Test-Path -LiteralPath $backup | Should Be $false
            $after = Get-NtpServerConfig
            $after.ntpServerEnabled | Should Be $before.ntpServerEnabled
            $after.announceFlags | Should Be $before.announceFlags
            $after.localClockDispersion | Should Be $before.localClockDispersion
            $after.firewallRule | Should Be $before.firewallRule
        }
        finally { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
    }

    It "古い控えのファイル (LocalClockDispersion が無い) があるとき、-WhatIf では控えのファイルを書き換えないこと" {
        $backup = Join-Path ([System.IO.Path]::GetTempPath()) "NDM_ntp_test_$([Guid]::NewGuid().ToString('N')).json"
        $oldJson = '{"ntpServerEnabled":0,"announceFlags":10,"serviceStartType":"Manual"}'
        [System.IO.File]::WriteAllText($backup, $oldJson)
        try {
            $output = Enable-NtpServerSetting -BackupPath $backup -WhatIf 4>&1 | Out-String
            [System.IO.File]::ReadAllText($backup) | Should Be $oldJson
        }
        finally { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
    }

    # 以前は、元の起動のしかたが「無効」のとき、起動のしかただけを戻してサービスを止めておらず、
    # 動いているサービスが NTP サーバーの設定のまま、再起動するまで時刻を配り続けていた
    It "やめるとき、元が「無効」ならサービスを止め、それ以外は起動し直すこと" {
        Get-NtpServiceRestoreAction -StartType 'Disabled' | Should Be 'Stop'
        Get-NtpServiceRestoreAction -StartType 'Manual' | Should Be 'Restart'
        Get-NtpServiceRestoreAction -StartType 'Automatic' | Should Be 'Restart'
        # Disable-NtpServerSetting が、この判定を使ってサービスを止めること (関数の本体の文字で確かめる)
        $body = (Get-Command Disable-NtpServerSetting).ScriptBlock.ToString()
        $body | Should Match 'Get-NtpServiceRestoreAction -StartType \$restore\.serviceStartType'
        $body | Should Match "Stop-Service -Name W32Time"
    }

    It "設定用のスクリプトの -Preview は、管理者の権限が無くても何も変えずに終わること" {
        $before = Get-NtpServerConfig
        # 控えのファイルが、確認だけの実行で新しく作られないこと (前からあるかどうかを覚えて、あとで比べる)
        $backupPath = Join-Path $systemDir "backups\ntp_server_backup.json"
        $backupExisted = Test-Path -LiteralPath $backupPath
        $null = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $systemDir "tools\Set-NtpServer.ps1") -Mode Enable -Preview 2>&1
        $LASTEXITCODE | Should Be 0
        (Get-NtpServerConfig).ntpServerEnabled | Should Be $before.ntpServerEnabled
        Test-Path -LiteralPath $backupPath | Should Be $backupExisted
    }
}

Describe "画面と API の決まり" {
    It "API (api\Ntp.ps1) は状態を読むだけで、設定を変える関数を呼ばないこと" {
        $api = [System.IO.File]::ReadAllText((Join-Path $systemDir "api\Ntp.ps1"), [System.Text.Encoding]::UTF8)
        # 説明のコメントには名前が出てくるので、コメント (# から行の終わり) を除いてから調べる
        $code = ($api -split "`r?`n" | ForEach-Object { $_ -replace '#.*$', '' }) -join "`n"
        $code | Should Not Match 'Enable-NtpServerSetting|Disable-NtpServerSetting|Set-ItemProperty|New-NetFirewallRule'
        $code | Should Match 'Get-NtpServerStatus'
    }

    It "設定用の .bat が Shift_JIS で、chcp 932 を実行し、Set-NtpServer.ps1 を呼ぶこと" {
        foreach ($pair in @(@('Enable-NtpServer.bat', 'Enable'), @('Disable-NtpServer.bat', 'Disable'))) {
            $bytes = [System.IO.File]::ReadAllBytes((Join-Path $systemDir "tools\$($pair[0])"))
            # UTF-8 の BOM (EF BB BF) が付いていないこと
            ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB) | Should Be $false
            $text = [System.Text.Encoding]::GetEncoding(932).GetString($bytes)
            $text | Should Match 'chcp 932'
            $text | Should Match "Set-NtpServer\.ps1`" -Mode $($pair[1])"
            $text | Should Match '初心者向け'
        }
    }
}
