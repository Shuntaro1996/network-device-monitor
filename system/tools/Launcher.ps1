<#
.SYNOPSIS
    対象IPごとに個別の監視ウィンドウを立ち上げるランチャー（system\tools フォルダ配下用）
#>
# 入力ファイル（devices.txt または system/devices.json）
$rootDir = (Resolve-Path "$PSScriptRoot\..\..").Path
$InputFile = Join-Path $rootDir "devices.txt"
$devicesJson = Join-Path $rootDir "system\devices.json"

$addresses = @()
if (Test-Path $InputFile) {
    $rawLines = [System.IO.File]::ReadAllLines($InputFile)
    $addrSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in $rawLines) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -gt 0) {
            [void]$addrSet.Add($trimmed)
        }
    }
    $addresses = @($addrSet)
}
elseif (Test-Path $devicesJson) {
    try {
        $rawJson = [System.IO.File]::ReadAllText($devicesJson, [System.Text.Encoding]::UTF8)
        $jsonObj = $rawJson | ConvertFrom-Json
        $list = [System.Collections.Generic.List[string]]::new()
        foreach ($d in @($jsonObj)) {
            if ($d.enabled -ne $false -and $d.ip) {
                $list.Add([string]$d.ip)
            }
        }
        $addresses = @($list)
    } catch {}
}

if ($addresses.Count -eq 0) {
    Write-Warning "監視対象のIPアドレスが devices.txt または system/devices.json に見つかりません。"
    Start-Sleep -Seconds 3
    exit
}

# このフォルダの停止シグナル (Stop-All.bat が置く) を削除
$stopSignal = Join-Path $PSScriptRoot ".stop_signal"
if (Test-Path $stopSignal) {
    Remove-Item $stopSignal -Force
}

Write-Host "合計 $($addresses.Count) 個のアドレスの監視ウィンドウを立ち上げます..." -ForegroundColor Cyan

# 現在のディレクトリー（system\tools）のスクリプトを呼び出し、
# 新ウィンドウの作業ディレクトリはルートディレクトリにする

foreach ($addr in $addresses) {
    Write-Host "[$addr] の監視プロセスを起動中..."
    Start-Process powershell -WorkingDirectory $rootDir -ArgumentList "-NoExit", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "system\tools\Monitor-SingleDevice.ps1", "-TargetAddress", $addr
    Start-Sleep -Milliseconds 200
}

Write-Host "すべての監視プロセスの起動が完了しました。ランチャーはまもなく自動で閉じます。" -ForegroundColor Green
Start-Sleep -Seconds 2
