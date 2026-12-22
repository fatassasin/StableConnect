# 看手机安装包打包进度（GitHub Actions），打完再等电脑把安装包下载好。
# 用法：powershell -ExecutionPolicy Bypass -File .\tools\watch-ci.ps1   （不填就看最新一次打包）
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

$esc = [char]27

# 画进度条：已完成的部分绿色，没完成的灰色（同一行刷新，不换行）
function Bar([double]$pct, [string]$tail, [string]$color = "Green", [int]$width = 30) {
    $pct = [Math]::Max(0, [Math]::Min(1, $pct))
    $done = [int][Math]::Round($pct * $width)
    Write-Host "$esc[2K`r  " -NoNewline
    Write-Host ("█" * $done) -NoNewline -ForegroundColor $color
    Write-Host ("─" * ($width - $done)) -NoNewline -ForegroundColor DarkGray
    Write-Host ("  " + $tail) -NoNewline
}

function Fmt([TimeSpan]$t) { "{0}:{1:00}" -f [int][Math]::Floor($t.TotalMinutes), $t.Seconds }

# 同一行刷新一段文字（中文字宽，留足余量免得折行）
function Line([string]$text) {
    $max = [Math]::Max(10, [int](([Console]::WindowWidth - 2) / 2))
    if ($text.Length -gt $max) { $text = $text.Substring(0, $max) }
    Write-Host "$esc[2K`r$text" -NoNewline
}

# 问 GitHub（经过代理偶尔会断一下）：失败就过几秒再问，最多问 20 次
function GhRetry([string[]]$ghArgs) {
    for ($i = 1; $i -le 20; $i++) {
        try {
            $out = & gh.exe @ghArgs 2>$null
            if ($LASTEXITCODE -eq 0 -and $out) { return ($out | Out-String) }
        } catch { }
        Line ("  连不上 GitHub，过几秒再试（第 $i 次）")
        Start-Sleep -Seconds 5
    }
    Write-Host ""
    Write-Host "  一直连不上 GitHub：看看网络 / 代理，再重新运行这个脚本。" -ForegroundColor Red
    exit 1
}

if (-not $RunId) {
    $RunId = (GhRetry @("run", "list", "--workflow", "ios.yml", "--limit", "1", "--json", "databaseId", "--jq", ".[0].databaseId")).Trim()
}
$info = GhRetry @("run", "view", $RunId, "--json", "number,displayTitle,createdAt") | ConvertFrom-Json
$number = $info.number
$started = ([DateTime]$info.createdAt).ToUniversalTime()

# 上一次成功打包用了多久，当作这次的预计时间
$expected = [TimeSpan]::FromMinutes(6.5)
try {
    $prev = GhRetry @("run", "list", "--workflow", "ios.yml", "--status", "success", "--limit", "1", "--json", "createdAt,updatedAt") | ConvertFrom-Json
    if ($prev) { $expected = ([DateTime]$prev[0].updatedAt) - ([DateTime]$prev[0].createdAt) }
} catch { }

Write-Host ""
Write-Host "  手机安装包 第 $number 版" -ForegroundColor Cyan
Write-Host ("  " + $info.displayTitle.Substring(0, [Math]::Min(60, $info.displayTitle.Length)) + "…") -ForegroundColor DarkGray
Write-Host ("  预计 " + (Fmt $expected) + "（按上一次的时间算）")
Write-Host ""

# ── 第一段：GitHub 上打包 ──
$conclusion = ""
$buildStart = $null
$retries = 0
$maxRetries = 12
$retriedAttempt = 0
while ($true) {
    $run = GhRetry @("run", "view", $RunId, "--json", "status,conclusion,attempt,jobs") | ConvertFrom-Json
    # 重打过的话，从这一次排队开始算
    $jobStart = @($run.jobs | Where-Object { $_.startedAt } | Select-Object -First 1).startedAt
    if ($jobStart) { $started = ([DateTime]$jobStart).ToUniversalTime() }
    $steps = @($run.jobs | ForEach-Object { $_.steps } | Where-Object { $_.name -notlike "Post *" -and $_.name -ne "Complete job" })
    $doneSteps = @($steps | Where-Object { $_.status -eq "completed" }).Count
    $current = ($steps | Where-Object { $_.status -eq "in_progress" } | Select-Object -First 1).name
    if (-not $current) { $current = if ($run.status -eq "completed") { "完成" } elseif ($doneSteps -gt 0) { "收尾中" } else { "排队中" } }
    if ($run.status -eq "completed") {
        # 一步都没开始就结束 = GitHub 15 分钟内没分到 Mac，不是代码的问题：自动重新排队
        if ($run.conclusion -eq "failure" -and $steps.Count -eq 0 -and $retries -lt $maxRetries) {
            if ($run.attempt -ne $retriedAttempt) {
                Line "  没分到 Mac，自动重新排队（第 $($retries + 1) 次）"
                try { & gh.exe run rerun $RunId 2>$null | Out-Null } catch { }
                if ($LASTEXITCODE -eq 0) { $retriedAttempt = $run.attempt; $retries++ }
            }
            Start-Sleep -Seconds 10
            continue
        }
        $conclusion = $run.conclusion
        break
    }

    # 还在排队（GitHub 还没分到 Mac 电脑，一步都没开始）：不算进度，单独显示等了多久
    if ($run.status -in @("queued", "waiting", "pending", "requested") -or ($doneSteps -eq 0 -and -not ($steps | Where-Object { $_.status -eq "in_progress" }))) {
        $queued = [DateTime]::UtcNow - $started
        Bar 0 ("排队中，等 GitHub 分一台 Mac 电脑  已等 " + (Fmt $queued) + $(if ($run.attempt -gt 1) { "（第 $($run.attempt) 次排队）" })) "Yellow"
        $buildStart = $null
        Start-Sleep -Seconds 5
        continue
    }
    if (-not $buildStart) { $buildStart = [DateTime]::UtcNow }
    # 从真正开始打包算时间（排队的时间不算）
    $elapsed = [DateTime]::UtcNow - $buildStart

    # 进度：按时间估算，但不低于已完成的步骤数，没完成前最多显示 99%
    $byTime = $elapsed.TotalSeconds / [Math]::Max(1, $expected.TotalSeconds)
    $bySteps = if ($steps.Count) { $doneSteps / $steps.Count } else { 0 }
    $pct = [Math]::Min(0.99, [Math]::Max($byTime, $bySteps))
    Bar $pct (("{0,3:0}%" -f ($pct * 100)) + "  " + (Fmt $elapsed) + "  $doneSteps/$($steps.Count) $current")
    Start-Sleep -Seconds 3
}

$elapsed = if ($buildStart) { [DateTime]::UtcNow - $buildStart } else { [DateTime]::UtcNow - $started }
if ($conclusion -ne "success") {
    Bar 1 ("失败（$conclusion）  " + (Fmt $elapsed)) "Red"
    Write-Host ""
    Write-Host ""
    Write-Host "  打包没成功：运行 tools\retry-ci.ps1 重打一次；还不行就告诉 Claude。" -ForegroundColor Red
    exit 1
}
Bar 1 ("100%  " + (Fmt $elapsed) + "  打包完成")
Write-Host ""
Write-Host ""

# ── 第二段：等电脑把安装包下载好（手机 App 才会提示更新）──
$token = ""
try { $token = (Get-Content "publish\remote\data\config.json" -Raw -Encoding UTF8 | ConvertFrom-Json).Token } catch { }
$waitStart = [DateTime]::UtcNow
$got = 0
while (([DateTime]::UtcNow - $waitStart).TotalMinutes -lt 10) {
    try {
        # 问一下遥控器：顺便提醒它去 GitHub 看新版（最多每 2 分钟真的去查一次）
        $r = Invoke-RestMethod -Uri "http://127.0.0.1:18765/api/update" -Headers @{ "X-Token" = $token } -TimeoutSec 10
        $got = [int]$r.build
    } catch { }
    if ($got -ge $number) { break }
    $t = [DateTime]::UtcNow - $waitStart
    $dots = "." * (1 + ([int]$t.TotalSeconds / 2) % 3)
    Line ("  电脑在下载安装包$dots " + (Fmt $t) + "（现有第 $got 版）")
    Start-Sleep -Seconds 10
}
if ($got -ge $number) {
    Line "  电脑已备好第 $number 版"
    Write-Host ""
    Write-Host "  打开手机上的 Reach，主页会提示更新。" -ForegroundColor Green
} else {
    Line "  电脑 10 分钟还没下载到"
    Write-Host ""
    Write-Host "  打开手机上的 Reach 也会让电脑再去查一次。"
}
