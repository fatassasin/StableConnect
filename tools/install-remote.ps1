# 安装 / 更新电脑端遥控器（任务栏右下角的后台程序）和界面编辑器
#
# 用法（在项目文件夹里）：
#   powershell -ExecutionPolicy Bypass -File .\tools\install-remote.ps1
#
# 做的事：
#   1. 编译遥控器，放到 publish\remote（以后开机自启的就是这个）
#   2. 打包界面编辑器（电脑上的手机模拟器），放到 publish\editor
#   3. 停掉正在运行的遥控器（会先把屏幕设置改回原样），换成新版本
#   4. 第一次安装时，把开发版遥控器的配置（令牌）搬过来，手机不用重新填
#   5. 设为开机自动启动（计划任务，登录后以管理员身份运行；第一次会弹一次 Windows 确认框），然后在后台启动它
#
# 可选参数：
#   -NoEditor   不打包界面编辑器（只更新遥控器，快很多）
#   -NoStart    装好后不启动
param(
    [switch]$NoEditor,
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$Root = Split-Path $PSScriptRoot -Parent
$Project = Join-Path $Root 'src\StableConnect.Remote'
$RemoteDir = Join-Path $Root 'publish\remote'
$Staging = Join-Path $Root 'publish\remote.new'
$EditorDir = Join-Path $Root 'publish\editor'
$Exe = Join-Path $RemoteDir 'StableConnect.Remote.exe'
$TaskName = 'StableConnect 遥控器'

# 计划任务在、启动的是这个 exe、以管理员身份运行
function TaskReady {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    return $t -and $t.State -ne 'Disabled' -and $t.Principal.RunLevel -eq 'Highest' -and
        @($t.Actions | Where-Object { $_.Execute -ieq $Exe }).Count -gt 0
}

function Step([string]$text) { Write-Host ""; Write-Host "== $text" -ForegroundColor Cyan }

function Mirror([string]$from, [string]$to, [switch]$KeepData) {
    # /MIR 完全同步。遥控器的 data 文件夹里是令牌和设置，不能动（/XD data）；
    # 编辑器的 data 文件夹是它自己的程序文件，要一起复制
    $extra = if ($KeepData) { @('/XD', 'data') } else { @() }
    robocopy $from $to /MIR @extra /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "复制文件失败（robocopy 返回 $LASTEXITCODE）" }
    $global:LASTEXITCODE = 0
}

# ── 1. 编译遥控器（先放到临时文件夹，旧的还在运行也不影响）─────────────────
Step '编译遥控器'
if (Test-Path $Staging) { Remove-Item $Staging -Recurse -Force }
dotnet publish $Project -c Release -o $Staging --nologo -v quiet
if ($LASTEXITCODE -ne 0) { throw '遥控器编译失败' }

# ── 2. 打包界面编辑器 ───────────────────────────────────────────────────────
$EditorBuilt = $null
if (-not $NoEditor) {
    Step '打包界面编辑器（第一次要几分钟）'
    if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
        Write-Warning '找不到 flutter，跳过界面编辑器'
    } else {
        Push-Location (Join-Path $Root 'app')
        try {
            # 先确保 App 用到的组件都下载好了（换了电脑、换了用户时缓存里可能没有）
            flutter pub get
            if ($LASTEXITCODE -ne 0) { throw '下载 App 组件失败' }
            flutter build windows --release -t tool/simulator.dart
            if ($LASTEXITCODE -ne 0) { throw '界面编辑器打包失败' }
            $EditorBuilt = Join-Path $Root 'app\build\windows\x64\runner\Release'
        } finally {
            Pop-Location
        }
    }
}

# ── 3. 停掉正在运行的遥控器 ─────────────────────────────────────────────────
Step '停掉正在运行的遥控器'
$running = @(Get-Process StableConnect.Remote -ErrorAction SilentlyContinue)
if ($running.Count -eq 0) {
    Write-Host '没有在运行'
} else {
    # 新版本认识 --quit：会先停掉看屏幕、把分辨率和显示器改回原样再退出
    Start-Process -FilePath (Join-Path $Staging 'StableConnect.Remote.exe') -ArgumentList '--quit' -Wait -WindowStyle Hidden
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Process StableConnect.Remote -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 300
    }
    # 老版本（有黑色窗口的那种）不认识 --quit，只能直接关掉；管理员身份的这里关不掉，交给计划任务去停
    $left = @(Get-Process StableConnect.Remote -ErrorAction SilentlyContinue)
    if ($left.Count -gt 0) {
        $left | Stop-Process -Force -ErrorAction SilentlyContinue
        schtasks /end /tn $TaskName 2>&1 | Out-Null
        Start-Sleep -Milliseconds 800
        if (Get-Process StableConnect.Remote -ErrorAction SilentlyContinue) { throw '旧的遥控器关不掉（它是管理员身份）：请在任务栏右下角它的图标上点"退出"，再运行一次' }
    }
    Write-Host '已停止'
}

# 界面编辑器开着的话也关掉（它只是个界面，关掉没有影响）
$editorExe = Join-Path $EditorDir 'stableconnect.exe'
Get-Process stableconnect -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and ($_.Path -ieq $editorExe) } |
    Stop-Process -Force

# ── 4. 换成新版本 ───────────────────────────────────────────────────────────
Step '安装到 publish\remote'
Mirror $Staging $RemoteDir -KeepData
Remove-Item $Staging -Recurse -Force
if ($EditorBuilt) {
    Mirror $EditorBuilt $EditorDir
    Write-Host "界面编辑器：$EditorDir"
}

# 第一次安装：把开发版的配置（令牌、端口、程序列表）搬过来
$data = Join-Path $RemoteDir 'data'
if (-not (Test-Path (Join-Path $data 'config.json'))) {
    $devData = Get-ChildItem (Join-Path $Project 'bin') -Recurse -Filter config.json -ErrorAction SilentlyContinue |
        Where-Object { $_.Directory.Name -eq 'data' } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    New-Item -ItemType Directory -Force $data | Out-Null
    if ($devData) {
        Get-ChildItem $devData.Directory -File | Copy-Item -Destination $data
        Write-Host '已搬来开发版的配置（令牌不变，手机不用重新填）'
    } else {
        Write-Host '没有旧配置：第一次启动时会生成新令牌，手机上要填新的'
    }
}

# ── 5. 开机自启 + 启动 ──────────────────────────────────────────────────────
Step '设为开机自动启动'
if (-not (TaskReady)) {
    # 建计划任务要管理员身份：弹一次 Windows 确认框（以后再装就不用了）
    Write-Host '要以管理员身份运行遥控器，Windows 会弹一个确认框，请点"是"'
    try {
        Start-Process -FilePath $Exe -ArgumentList '--enable-autostart' -Verb RunAs -Wait -WindowStyle Hidden
    } catch {
        Write-Warning '没有同意：遥控器还是普通身份运行（手机点不了任务管理器这类管理员窗口）'
    }
}
if (TaskReady) {
    Remove-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name StableConnect -ErrorAction SilentlyContinue
    Write-Host '已设好（登录 Windows 后以管理员身份在后台运行，不弹确认框；计划任务里叫"StableConnect 遥控器"）'
} else {
    $p = Start-Process -FilePath $Exe -ArgumentList '--enable-autostart' -Wait -WindowStyle Hidden -PassThru
    $run = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name StableConnect -ErrorAction SilentlyContinue
    if ($p.ExitCode -ne 0 -or -not $run -or $run.StableConnect -notlike "*$Exe*") { throw '设置开机自动启动失败' }
    Write-Host '已设好（登录 Windows 后自动在后台运行，普通身份；任务管理器的"启动应用"里可以关掉）'
}

if (-not $NoStart) {
    Step '启动遥控器'
    # 有计划任务就用它启动（管理员身份、不弹确认框）；没有就用资源管理器启动，
    # 这样关掉这个命令行窗口也不会把遥控器一起关掉
    if (TaskReady) {
        schtasks /run /tn $TaskName | Out-Null
    } else {
        Start-Process explorer.exe -ArgumentList "`"$Exe`""
    }
    $deadline = (Get-Date).AddSeconds(20)
    do { Start-Sleep -Milliseconds 500 } until ((Get-Process StableConnect.Remote -ErrorAction SilentlyContinue) -or (Get-Date) -gt $deadline)
    Start-Sleep -Seconds 2
    if (-not (Get-Process StableConnect.Remote -ErrorAction SilentlyContinue)) {
        throw '遥控器没能启动，请看 Windows 事件查看器里的"应用程序"日志'
    }
    Write-Host '已在后台启动，图标在任务栏右下角（可能藏在 ^ 里面）'
}

Write-Host ""
Write-Host '完成。' -ForegroundColor Green
