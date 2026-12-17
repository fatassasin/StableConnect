# 手机安装包没打成（排队太久被取消、GitHub 没分到 Mac 之类）：重新打一次，然后接着看进度条。
# 用法：powershell -ExecutionPolicy Bypass -File .\tools\retry-ci.ps1   （不填就重打最新一次）
param([string]$RunId = "")

$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

# 直连 GitHub 时好时坏：本机开着 Clash（7891）就走它，和推送代码一样
if (-not $env:HTTPS_PROXY) {
    $c = New-Object Net.Sockets.TcpClient
    try { if ($c.ConnectAsync("127.0.0.1", 7891).Wait(500)) { $env:HTTPS_PROXY = "http://127.0.0.1:7891" } } catch { } finally { $c.Dispose() }
}

if (-not $RunId) {
    $RunId = (gh run list --workflow ios.yml --limit 1 --json databaseId --jq ".[0].databaseId")
}
$info = gh run view $RunId --json number,status,conclusion | ConvertFrom-Json
if ($info.status -ne "completed") {
    Write-Host "  第 $($info.number) 版还在打包（$($info.status)），不用重打，接着看进度。"
} elseif ($info.conclusion -eq "success") {
    Write-Host "  第 $($info.number) 版已经打好了，不用重打。"
    exit 0
} else {
    Write-Host "  第 $($info.number) 版没打成（$($info.conclusion)），重新打一次…"
    gh run rerun $RunId | Out-Null
    Start-Sleep -Seconds 5
}
& (Join-Path $PSScriptRoot "watch-ci.ps1") -RunId $RunId
