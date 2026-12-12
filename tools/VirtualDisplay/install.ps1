# 安装虚拟屏幕驱动（Virtual Display Driver，MIT 开源，SignPath 签名）。需要管理员身份运行。
# 用法：install.ps1 -DriverDir <装有 MttVDD.inf/.cat/.dll 的文件夹>
# 做的事：
#   1. 把驱动签名证书加进“受信任的发布者”，这样装驱动时不弹窗
#   2. 建一个 Root\MttVDD 设备并装上驱动
#   3. 准备 C:\VirtualDisplayDriver\vdd_settings.xml（分辨率表由遥控器之后改写）
#   4. 注册计划任务“StableConnect 虚拟屏幕”，让普通权限的遥控器可以开关/重启这块屏幕
#   5. 先把虚拟屏幕关掉（平时不多出一块屏）
# 卸载：uninstall.ps1
param([Parameter(Mandatory)][string]$DriverDir)
$ErrorActionPreference = 'Stop'
$inf = Join-Path $DriverDir 'MttVDD.inf'
$cat = Join-Path $DriverDir 'MttVDD.cat'
if (!(Test-Path $inf) -or !(Test-Path $cat)) { throw "找不到 $inf 或 $cat" }

$sig = Get-AuthenticodeSignature $cat
if ($sig.Status -ne 'Valid') { throw "驱动签名无效：$($sig.Status)" }
$cert = $sig.SignerCertificate
$store = New-Object System.Security.Cryptography.X509Certificates.X509Store('TrustedPublisher', 'LocalMachine')
$store.Open('ReadWrite'); $store.Add($cert); $store.Close()
"证书已加入受信任的发布者：$($cert.Subject) $($cert.Thumbprint)"

$conf = 'C:\VirtualDisplayDriver'
New-Item -ItemType Directory -Force $conf | Out-Null
$xmlPath = Join-Path $conf 'vdd_settings.xml'
if (!(Test-Path $xmlPath)) { Copy-Item (Join-Path $DriverDir 'vdd_settings.xml') $xmlPath }
[xml]$x = Get-Content $xmlPath -Raw -Encoding UTF8
$x.vdd_settings.monitors.count = '1'
# 只留 60Hz，避免模式太多（驱动最多接受 100 个）
$g = $x.vdd_settings.global
@($g.SelectNodes('g_refresh_rate')) | ? { $_.InnerText -ne '60' } | % { [void]$g.RemoveChild($_) }
$x.Save($xmlPath)

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class RootDev {
  [StructLayout(LayoutKind.Sequential)] public struct SP_DEVINFO_DATA { public int cbSize; public Guid ClassGuid; public int DevInst; public IntPtr Reserved; }
  [DllImport("setupapi.dll", SetLastError=true)] static extern IntPtr SetupDiCreateDeviceInfoList(ref Guid cls, IntPtr hwnd);
  [DllImport("setupapi.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool SetupDiCreateDeviceInfoW(IntPtr set, string name, ref Guid cls, string desc, IntPtr hwnd, int flags, ref SP_DEVINFO_DATA d);
  [DllImport("setupapi.dll", SetLastError=true)] static extern bool SetupDiSetDeviceRegistryPropertyW(IntPtr set, ref SP_DEVINFO_DATA d, int prop, byte[] buf, int size);
  [DllImport("setupapi.dll", SetLastError=true)] static extern bool SetupDiCallClassInstaller(int fn, IntPtr set, ref SP_DEVINFO_DATA d);
  [DllImport("setupapi.dll", SetLastError=true)] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
  [DllImport("newdev.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool UpdateDriverForPlugAndPlayDevicesW(IntPtr hwnd, string hwid, string inf, int flags, out bool reboot);
  public static string Create(string hwid, string inf) {
    var cls = new Guid("4d36e968-e325-11ce-bfc1-08002be10318");
    IntPtr set = SetupDiCreateDeviceInfoList(ref cls, IntPtr.Zero);
    if (set == new IntPtr(-1)) return "CreateDeviceInfoList 失败 " + Marshal.GetLastWin32Error();
    try {
      var d = new SP_DEVINFO_DATA(); d.cbSize = Marshal.SizeOf(d);
      if (!SetupDiCreateDeviceInfoW(set, "Display", ref cls, null, IntPtr.Zero, 1, ref d)) return "CreateDeviceInfo 失败 " + Marshal.GetLastWin32Error();
      byte[] ids = System.Text.Encoding.Unicode.GetBytes(hwid + "\0\0");
      if (!SetupDiSetDeviceRegistryPropertyW(set, ref d, 1, ids, ids.Length)) return "SetHardwareId 失败 " + Marshal.GetLastWin32Error();
      if (!SetupDiCallClassInstaller(0x19, set, ref d)) return "RegisterDevice 失败 " + Marshal.GetLastWin32Error();
    } finally { SetupDiDestroyDeviceInfoList(set); }
    bool reboot;
    if (!UpdateDriverForPlugAndPlayDevicesW(IntPtr.Zero, hwid, inf, 1, out reboot)) return "UpdateDriver 失败 " + Marshal.GetLastWin32Error();
    return reboot ? "OK（需要重启电脑）" : "OK";
  }
}
'@

$existing = Get-PnpDevice -Class Display -EA 0 | ? { $_.HardwareID -contains 'Root\MttVDD' }
if ($existing) {
  "设备已存在：$($existing.InstanceId)，只更新驱动"
  pnputil /add-driver $inf /install | Out-String
} else {
  "创建设备：" + [RootDev]::Create('Root\MttVDD', (Resolve-Path $inf).Path)
}
Start-Sleep 3
$dev = Get-PnpDevice -Class Display -EA 0 | ? { $_.HardwareID -contains 'Root\MttVDD' }
"设备：$($dev.InstanceId) 状态 $($dev.Status) $($dev.FriendlyName)"

# 让遥控器（普通权限）能开关这块屏幕：注册一个只做固定几件事的管理员计划任务
$helper = Join-Path $PSScriptRoot 'helper.ps1'
$act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$helper`""
$pr = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
$set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 2) -MultipleInstances Queue
Register-ScheduledTask -TaskName 'StableConnect 虚拟屏幕' -Action $act -Principal $pr -Settings $set -Force | Out-Null
"计划任务已注册"
