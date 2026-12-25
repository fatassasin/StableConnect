# AltStore 报 -29004（environment mismatch）时用：换一份 AltServer 登录苹果用的"虚拟电脑身份"
$ErrorActionPreference = 'Stop'
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    $p = Start-Process powershell -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`""
    if ($p.ExitCode -eq 0) { Write-Host '好了：旧身份已挪开，AltServer 已重启。等一分钟，再去手机上更新。' -ForegroundColor Green }
    else { Write-Host '没成功：AltServer 没能重启，告诉 Claude。' -ForegroundColor Red }
    exit $p.ExitCode
}

$task = 'StableConnect AltServer'
$file = Join-Path $env:ProgramData 'AltServer\AnisetteIdentity.json'
Stop-ScheduledTask $task -ErrorAction SilentlyContinue
Get-Process AltServerLauncher, AltServer -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep 2
if (Test-Path $file) { Move-Item $file "$file.$(Get-Date -Format 'yyyyMMdd-HHmmss').old" }
Start-ScheduledTask $task
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep 1
    if (Get-Process AltServer -ErrorAction SilentlyContinue) { exit 0 }
}
exit 1
