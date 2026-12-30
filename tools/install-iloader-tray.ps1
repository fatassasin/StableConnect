# 装 iloader 托盘小工具：编译到 publish\IloaderTray，桌面和开始菜单的 iloader 图标改成打开它。
# 图标指回 iloader.exe 就是还原：加 -Undo
param([switch]$Undo)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$iloader = Join-Path $env:LOCALAPPDATA 'iloader\iloader.exe'
$tray = Join-Path $root 'publish\IloaderTray\IloaderTray.exe'

if (-not $Undo) {
    Get-Process IloaderTray -ErrorAction SilentlyContinue | Stop-Process
    dotnet publish (Join-Path $root 'tools\IloaderTray') -c Release -o (Split-Path $tray) --self-contained false -v q
    if ($LASTEXITCODE) { throw '编译失败' }
}

$shell = New-Object -ComObject WScript.Shell
foreach ($dir in [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs')) {
    $path = Join-Path $dir 'iloader.lnk'
    if (-not (Test-Path $path)) { continue }
    $link = $shell.CreateShortcut($path)
    $link.TargetPath = if ($Undo) { $iloader } else { $tray }
    $link.WorkingDirectory = Split-Path $link.TargetPath
    $link.IconLocation = "$iloader,0"
    $link.Save()
    Write-Host "$path -> $($link.TargetPath)"
}
if (-not $Undo) { explorer.exe (Join-Path ([Environment]::GetFolderPath('Desktop')) 'iloader.lnk') }
Write-Host '完成'
