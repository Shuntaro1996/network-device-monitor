# ==============================================================================
# IperfRunner.psm1 - Iperf3 帯域計測実行・リアルタイム解析・ロールバックモジュール
# ==============================================================================
# 【初心者向けの簡単な解説】
# iperf3 は、2 台の間で実際にデータを流して通信速度を測るツールです。
# このファイルには、iperf3 に渡すオプションの組み立てと、失敗した計測のログを元に戻す部品があります。
#
# 【このファイルにないもの】
# iperf3 の起動と結果の読み取りは Server.ps1 の /api/iperf にあります。
# 画面で入力された追加オプションの安全確認 (ConvertTo-SafeIperfOptions) は、このファイルにあります。
#
# 【変更するときの注意】
# テストは tests/Tools.Tests.ps1 です。オプションの順番もテストで確かめています。
# ==============================================================================

$script:IperfBlockedLongNames = [string[]]@("file", "logfile", "pidfile")
# オプション文字列を「空白で区切られた単語」に分けるための正規表現。
# \s は半角スペース・タブ・改行だけでなく、日本語入力の全角スペース（U+3000）なども空白として扱う。
# 【注意】[char[]] で半角スペースなどを列挙する方法に変えると、全角スペースで区切った
# 「-u　-b　100M」が 1 つの単語のまま残り、UDP の判定や危険オプションの除外が効かなくなる。
$script:WhitespaceRegex = [System.Text.RegularExpressions.Regex]::new('\s+')
$script:IperfUdpShortRegex = [System.Text.RegularExpressions.Regex]::new('^-[a-zA-Z]*u')

function Get-IperfCommandLine {
    <#
    .SYNOPSIS
        Iperf3の実行コマンド引数を構築します。
    .PARAMETER target
        計測の相手 (iperf3 サーバーが動いている機器)。
    .PARAMETER proto
        tcp または udp。udp のときだけ udpBw (流す速さ) を使います。TCP は回線の限界まで流すので指定が不要です。
    .PARAMETER reverse
        $true にすると、相手からこちらへの方向を測ります (-R)。
    .OUTPUTS
        引数の文字列の配列。ここでは値の安全確認をしないので、画面の入力値は呼び出し側で確認してください。
    #>
    param(
        [string]$target,
        [int]$port = 5201,
        [int]$time = 10,
        [string]$proto = "tcp",
        [string]$udpBw = "10M",
        [bool]$reverse = $false
    )
    $argsList = [System.Collections.Generic.List[string]]::new(9)
    $argsList.Add("-c")
    $argsList.Add($target)
    $argsList.Add("-p")
    $argsList.Add($port.ToString())
    $argsList.Add("-t")
    $argsList.Add($time.ToString())
    if ($proto -ieq "udp") {
        $argsList.Add("-u")
        $argsList.Add("-b")
        $argsList.Add($udpBw)
    }
    if ($reverse) {
        $argsList.Add("-R")
    }
    return $argsList.ToArray()
}

function Test-IperfUdpOptions {
    <#
    .SYNOPSIS
        iperf3 の追加オプションが UDP の計測を指定しているかを判定します。
    .DESCRIPTION
        UDP の計測だけ --get-server-output を自動で付けるために使います。
        iperf3 は -uR のように短いオプションをまとめて書けて、--ud のように長い名前を省略して書くこともできるので、
        空白で区切った語ごとに判定します。
    .PARAMETER Options
        安全確認 (ConvertTo-SafeIperfOptions) を通したあとの文字列。
    .OUTPUTS
        UDP なら $true、それ以外は $false。
    .NOTES
        -cmatch で大文字と小文字を区別します (-u は UDP、-U は別のオプションです)。
        長い名前は 2 文字以上の省略で判定します (--u だけでは他のオプションと区別できません)。
    #>
    param([string]$Options)
    if ([string]::IsNullOrWhiteSpace($Options)) { return $false }

    # 先頭・末尾に空白があると空の単語ができるので、Where-Object で取り除く
    $words = @($script:WhitespaceRegex.Split($Options) | Where-Object { $_ })
    foreach ($word in $words) {
        if ($word.StartsWith("--")) {
            $longName = $word.Substring(2)
            if ($longName.Length -ge 2 -and "udp".StartsWith($longName, [System.StringComparison]::Ordinal)) { return $true }
        }
        elseif ($script:IperfUdpShortRegex.IsMatch($word)) {
            return $true
        }
    }
    return $false
}

function Get-IperfOutputRoute {
    <#
    .SYNOPSIS
        iperf3 の出力の 1 行を、クライアント側とサーバー側のどちらのログに書くかを判定します。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        --get-server-output を付けると、計測の終わりに次の形で出力されます。
            (クライアント側の結果)
            Server output:
            (サーバー側のログ)
            iperf Done.
        「Server output:」から「iperf Done.」の手前までがサーバー側のログです。
        サーバー側の行をクライアント側のログに混ぜると、統計サマリーが同じ計測を二重に数えるので分けます。
    .PARAMETER InServerOutput
        前の行までにサーバー側のログに入っているか。前回の結果の InServerOutput を渡します。
    .OUTPUTS
        Route ("client" / "server" / "marker") と InServerOutput を持つハッシュテーブル。
        "marker" は区切りの行で、どちらのログにも書きません。
    .NOTES
        iperf3 の出力の形が変わると判定を直す必要があります。テストは tests/Tools.Tests.ps1 と tests/IperfServerLog.Tests.ps1 です。
    #>
    param([string]$Line, [bool]$InServerOutput)
    if ($Line -match '^\s*Server output:\s*$') { return @{ Route = "marker"; InServerOutput = $true } }
    if ($InServerOutput -and $Line -match '^\s*iperf Done\.\s*$') { return @{ Route = "client"; InServerOutput = $false } }
    if ($InServerOutput) { return @{ Route = "server"; InServerOutput = $true } }
    return @{ Route = "client"; InServerOutput = $false }
}

function Rollback-FailedIperfExecution {
    <#
    .SYNOPSIS
        Iperf3実行がコネクションエラー等で失敗した場合に、
        今回の試行ログブロックを自動的にロールバック（削除）します。
    .DESCRIPTION
        つながらなかった計測の記録が残ると、レポートに不要なエラーが並ぶために元へ戻します。
    .PARAMETER preExecLines
        計測を始める前のログの全行。空なら以前の記録がないので、ログファイルごと消します。
    .OUTPUTS
        処理できたら $true、書き込みに失敗したら $false。パスが空のときは何も返しません。
    #>
    param(
        [string]$logFilePath,
        [string[]]$preExecLines
    )
    if ([string]::IsNullOrWhiteSpace($logFilePath)) { return }
    try {
        if ($null -eq $preExecLines -or $preExecLines.Count -eq 0) {
            # 過去の正常ログが存在しない新規エラーファイルの場合はファイルごと削除
            if (Test-Path $logFilePath) {
                Remove-Item -Path $logFilePath -Force -ErrorAction SilentlyContinue
            }
        } else {
            # 過去の正常ログが存在する場合は今回の試行前状態にロールバック
            $restoredContent = ($preExecLines -join "`r`n") + "`r`n"
            [System.IO.File]::WriteAllText($logFilePath, $restoredContent, [System.Text.Encoding]::UTF8)
        }
        return $true
    } catch {
        return $false
    }
}

function ConvertTo-SafeIperfOptions {
    <#
    .SYNOPSIS
        画面で入力された iperf3 の追加オプションから、危険な記号と、PC 内のファイルを扱うオプションを取り除きます。
    .DESCRIPTION
        【初心者向けの簡単な解説】
        iperf3 には、ファイルの中身を相手へ送る (-F / --file) ものや、ファイルに書き込むもの
        (-I / --pidfile, --logfile) があります。計測には不要で、悪用すると情報が漏れるので使わせません。
        入力: 画面で入力された文字列。結果: 安全なオプションだけの文字列 (何も残らなければ空文字)。
    .NOTES
        【なぜ語ごとに判定するのか】
        iperf3 は -RF のように短いオプションをまとめて書けて、--log のように長い名前を省略して書くこともできます。
        決まった文字列を探すだけではこれらを見逃すので、空白で区切った語ごとに判定しています。
        【変更するときの注意】
        - -F と -I の大文字と小文字は別のオプションです (-f は単位、-i は間隔)。比較は大文字と小文字を区別してください。
        - 長い名前は 2 文字以上の省略で判定します。--l や --f だけでは他のオプションと区別できず、iperf3 も受け付けません。
        - 取り除いたオプションの値も、続く語が「-」で始まらなければ一緒に取り除きます。
    #>
    param([string]$Options)

    if ([string]::IsNullOrWhiteSpace($Options)) { return "" }

    # 英数字・空白・ハイフン以外を消すので、「;」「&」などでの別コマンドの実行や「.」「\」でのパス指定はできない
    $cleaned = $Options -replace '[^a-zA-Z0-9\s\-]', ''
    # 全角スペースなども区切りとして扱う（上の WhitespaceRegex の説明を参照）。空の単語は取り除く
    $words = @($script:WhitespaceRegex.Split($cleaned) | Where-Object { $_ })
    if ($words.Length -eq 0) { return "" }

    $kept = [System.Collections.Generic.List[string]]::new($words.Length)
    for ($index = 0; $index -lt $words.Length; $index++) {
        $word = $words[$index]
        $isBlocked = $false
        if ($word.StartsWith("--")) {
            $longName = $word.Substring(2)
            if ($longName.Length -ge 2) {
                foreach ($blocked in $script:IperfBlockedLongNames) {
                    if ($blocked.StartsWith($longName, [System.StringComparison]::Ordinal)) {
                        $isBlocked = $true
                        break
                    }
                }
            }
        }
        elseif ($word.StartsWith("-")) {
            # -cmatch は大文字と小文字を区別する
            $isBlocked = $word -cmatch '[FI]'
        }

        if ($isBlocked) {
            if (($index + 1) -lt $words.Length -and -not $words[$index + 1].StartsWith("-")) {
                $index++
            }
            continue
        }
        $kept.Add($word)
    }
    return ($kept -join " ")
}

Export-ModuleMember -Function Get-IperfCommandLine, Test-IperfUdpOptions, Get-IperfOutputRoute, Rollback-FailedIperfExecution, ConvertTo-SafeIperfOptions
