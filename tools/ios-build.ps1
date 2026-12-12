# iOS 安装包编译进度条
# 用法：
#   .\tools\ios-build.ps1          看最新一次编译的进度，成功后自动下载 ipa
#   .\tools\ios-build.ps1 -Start   手动开始一次新的编译，并显示进度
#   .\tools\ios-build.ps1 -RunId 123456   看指定的某次编译
param(
    [switch]$Start,
    [long]$RunId = 0,
    [switch]$NoDownload
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$Repo = 'fatassasin/StableConnect'
$Workflow = 'ios.yml'
$Artifact = 'StableConnect-ipa'
$OutDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'publish\ios'

function Gh-Json([string[]]$ArgList) {
    $text = & gh @ArgList 2>$null
    if ($LASTEXITCODE -ne 0) { return $null }
    return ($text | Out-String | ConvertFrom-Json)
}

function Parse-Time($s) {
    if (-not $s -or "$s".StartsWith('0001')) { return $null }
    return [DateTimeOffset]::Parse("$s", [Globalization.CultureInfo]::InvariantCulture)
}

function Fmt([double]$sec) {
    if ($sec -lt 0) { $sec = 0 }
    $t = [TimeSpan]::FromSeconds([math]::Round($sec))
    return ('{0}:{1:00}' -f [int][math]::Floor($t.TotalMinutes), $t.Seconds)
}

function Latest-RunId {
    # 用 @() 包起来：Windows 自带的 PowerShell 5.1 会把只有一项的列表拆开
    $runs = @(Gh-Json @('run', 'list', '-R', $Repo, '-w', $Workflow, '-L', '1', '--json', 'databaseId'))
    if ($runs.Count -gt 0 -and $runs[0]) { return [long]$runs[0].databaseId }
    return 0
}

# 各步骤大概要多久（秒）。有上一次成功的编译时，用它的真实耗时代替
$DefaultSeconds = [ordered]@{ 'Flutter|flutter-action' = 120; '依赖|pub get' = 25; '测试|flutter test' = 40; '编译 iOS|build ios' = 480; 'ipa' = 5; '上传|upload' = 10 }
function Step-Weights([long]$exclude) {
    $w = @{}
    $ok = @(Gh-Json @('run', 'list', '-R', $Repo, '-w', $Workflow, '-s', 'success', '-L', '5', '--json', 'databaseId'))
    $prev = $ok | Where-Object { [long]$_.databaseId -ne $exclude } | Select-Object -First 1
    if ($prev) {
        $r = Gh-Json @('run', 'view', "$($prev.databaseId)", '-R', $Repo, '--json', 'jobs')
        if ($r -and $r.jobs) {
            foreach ($s in $r.jobs[0].steps) {
                $a = Parse-Time $s.startedAt; $b = Parse-Time $s.completedAt
                if ($a -and $b) { $w[$s.name] = [math]::Max(2, ($b - $a).TotalSeconds) }
            }
        }
    }
    return $w
}
function Weight($weights, [string]$name) {
    if ($weights.ContainsKey($name)) { return $weights[$name] }
    foreach ($k in $DefaultSeconds.Keys) { if ($name -match $k) { return $DefaultSeconds[$k] } }
    return 3
}

function Draw([double]$pct, [string]$text) {
    $width = 30
    $filled = [int][math]::Round($width * $pct / 100)
    $bar = ('█' * $filled) + ('░' * ($width - $filled))
    $line = ' [{0}] {1,3}%  {2}' -f $bar, [int][math]::Floor($pct), $text
    $max = 100
    try { $max = [Console]::WindowWidth - 1 } catch { }
    if ($max -gt 10 -and $line.Length -gt $max) { $line = $line.Substring(0, $max) }
    Write-Host ("`r" + $line.PadRight([math]::Max($max, 0))) -NoNewline
}

# ---------- 开始 ----------
if ($Start) {
    $before = Latest-RunId
    & gh workflow run $Workflow -R $Repo --ref main | Out-Null
    if ($LASTEXITCODE -ne 0) { throw '无法开始编译（gh 登录失效？）' }
    Write-Host '已请求开始编译，等待 GitHub 创建任务…'
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Seconds 2
        $RunId = Latest-RunId
        if ($RunId -ne 0 -and $RunId -ne $before) { break }
    }
}
if ($RunId -eq 0) { $RunId = Latest-RunId }
if ($RunId -eq 0) { throw '还没有任何编译记录' }

$info = Gh-Json @('run', 'view', "$RunId", '-R', $Repo, '--json', 'displayTitle,url,createdAt')
Write-Host ''
Write-Host "  iOS 安装包编译  #$RunId"
Write-Host "  $($info.displayTitle)"
Write-Host "  $($info.url)"
Write-Host ''

$weights = Step-Weights $RunId
$created = Parse-Time $info.createdAt
$lastPct = 0.0
while ($true) {
    $r = Gh-Json @('run', 'view', "$RunId", '-R', $Repo, '--json', 'status,conclusion,jobs')
    if (-not $r) { Draw $lastPct '网络不稳，重试中…'; Start-Sleep -Seconds 8; continue }
    $now = [DateTimeOffset]::UtcNow
    $elapsed = ($now - $created).TotalSeconds

    if ($r.status -eq 'completed') { break }

    $job = $null
    if ($r.jobs) { $job = $r.jobs[0] }
    $steps = @()
    if ($job) { $steps = @($job.steps | Where-Object { $_.name -ne 'Set up job' -and $_.name -ne 'Complete job' -and -not $_.name.StartsWith('Post ') }) }

    if (-not $job -or $job.status -eq 'queued' -or $steps.Count -eq 0) {
        Draw 0 ("排队等待 GitHub 的苹果电脑…  已等 " + (Fmt $elapsed))
    } else {
        $total = 0.0; $done = 0.0; $current = '收尾中'; $remain = 0.0
        foreach ($s in $steps) {
            $w = Weight $weights $s.name
            $total += $w
            if ($s.status -eq 'completed') { $done += $w }
            elseif ($s.status -eq 'in_progress') {
                $a = Parse-Time $s.startedAt
                $spent = 0.0
                if ($a) { $spent = ($now - $a).TotalSeconds }
                $done += [math]::Min($spent, $w * 0.95)
                $remain += [math]::Max($w - $spent, $w * 0.05)
                $current = $s.name
            } else { $remain += $w }
        }
        $pct = [math]::Min(99, 100 * $done / [math]::Max($total, 1))
        if ($pct -lt $lastPct) { $pct = $lastPct }   # 进度条只前进不后退
        $lastPct = $pct
        Draw $pct ("正在：$current  已用 " + (Fmt $elapsed) + "  约剩 " + (Fmt $remain))
    }
    Start-Sleep -Seconds 6
}

Write-Host ''
$final = Gh-Json @('run', 'view', "$RunId", '-R', $Repo, '--json', 'conclusion,jobs')
$total = Fmt (([DateTimeOffset]::UtcNow) - $created).TotalSeconds
if ($final.conclusion -ne 'success') {
    Draw $lastPct "失败"
    Write-Host ''
    $bad = $final.jobs[0].steps | Where-Object { $_.conclusion -eq 'failure' } | Select-Object -First 1
    Write-Host ''
    Write-Host "  ✗ 编译失败（$($final.conclusion)）" -ForegroundColor Red
    if ($bad) { Write-Host "    出错的步骤：$($bad.name)" -ForegroundColor Red }
    Write-Host "    详细日志：$($info.url)"
    exit 1
}

Draw 100 "完成，总用时 $total"
Write-Host ''
Write-Host ''
Write-Host "  ✓ 编译成功" -ForegroundColor Green
if ($NoDownload) { exit 0 }

$dest = Join-Path $OutDir "$RunId"
if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
New-Item -ItemType Directory -Path $dest -Force | Out-Null
Write-Host '  正在下载安装包…'
& gh run download $RunId -R $Repo -n $Artifact -D $dest
if ($LASTEXITCODE -ne 0) { Write-Host '  下载失败，可以在网页上手动下载' -ForegroundColor Yellow; exit 1 }
$ipa = Join-Path $dest 'StableConnect.ipa'
Copy-Item $ipa (Join-Path $OutDir 'StableConnect.ipa') -Force
$size = [math]::Round((Get-Item $ipa).Length / 1MB, 1)
Write-Host "  ✓ 已下载：$(Join-Path $OutDir 'StableConnect.ipa')  ($size MB)" -ForegroundColor Green
Start-Process explorer.exe "/select,`"$(Join-Path $OutDir 'StableConnect.ipa')`""
