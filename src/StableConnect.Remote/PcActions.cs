using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace StableConnect.Remote;

/// <summary>
/// 所有"对电脑做的事"都在这里。每个功能都是调用 Windows 自带的系统接口（Win32 API）。
/// 注意：这些操作都要求程序运行在"你登录的桌面"里，不能做成后台服务，
/// 否则锁屏、剪贴板、截图都会失效（服务运行在看不见的 Session 0）。
/// </summary>
static class PcActions
{
    // ── 锁屏 / 睡眠 / 关显示器 / 关机 ─────────────────────────────────────

    public static void Lock()
    {
        if (!Native.LockWorkStation())
            throw new Win32Exception(Marshal.GetLastWin32Error());
    }

    /// <summary>延迟一秒再睡，先让 HTTP 响应发回手机，否则手机会一直转圈等到超时</summary>
    public static void SleepSoon() => Task.Run(async () =>
    {
        await Task.Delay(1000);
        Native.SetSuspendState(hibernate: false, forceCritical: false, disableWakeEvent: false);
    });

    public static void MonitorOff() =>
        Native.PostMessage(Native.HWND_BROADCAST, Native.WM_SYSCOMMAND, Native.SC_MONITORPOWER, 2);

    /// <summary>
    /// 关机 / 重启。倒计时由遥控器自己默默计（不用 Windows 的 shutdown /t：那个会在电脑上再弹一次提示），
    /// 倒计时显示在手机上，到点直接强制关。已经在倒计时了（手机又按了一次）就不再等，马上关。
    /// 返回 true = 马上关
    /// </summary>
    public static bool Shutdown(int delaySeconds) => PowerOff("/s", "关机", delaySeconds);

    public static bool Restart(int delaySeconds) => PowerOff("/r", "重启", delaySeconds);

    static readonly object powerGate = new();
    static CancellationTokenSource? pendingPower; // 正在倒计时的关机 / 重启

    static bool PowerOff(string kind, string name, int delaySeconds)
    {
        lock (powerGate)
        {
            RunHidden("shutdown.exe", "/a"); // 老版本留下的 Windows 倒计时（会在电脑上弹提示）先取消
            if (pendingPower != null || delaySeconds <= 0)
            {
                pendingPower?.Cancel();
                pendingPower = null;
                PowerOffNow(kind);
                return true;
            }
            var cts = pendingPower = new CancellationTokenSource();
            _ = Task.Run(async () =>
            {
                var end = DateTime.UtcNow.AddSeconds(delaySeconds);
                try
                {
                    // 秒数不设上限：Task.Delay 一次最多等 24 天多，分段等
                    for (var left = end - DateTime.UtcNow; left > TimeSpan.Zero; left = end - DateTime.UtcNow)
                        await Task.Delay(left > TimeSpan.FromDays(1) ? TimeSpan.FromDays(1) : left, cts.Token);
                }
                catch (OperationCanceledException) { return; }
                lock (powerGate)
                {
                    if (pendingPower != cts) return;
                    pendingPower = null;
                }
                PowerOffNow(kind);
            });
            return false;
        }
    }

    // /t 0 不会自动带 /f：加上，没保存的程序也不拦着
    static void PowerOffNow(string kind) => RunHidden("shutdown.exe", $"{kind} /f /t 0");

    /// <summary>注销当前用户（遥控器也跟着退出，要在电脑上重新登录）</summary>
    public static void Logoff() => RunHidden("shutdown.exe", "/l");

    /// <summary>shutdown /a 在没有待执行的关机时会返回错误码，这里用返回值告诉调用方</summary>
    public static bool CancelShutdown()
    {
        bool had;
        lock (powerGate)
        {
            had = pendingPower != null;
            pendingPower?.Cancel();
            pendingPower = null;
        }
        return RunHidden("shutdown.exe", "/a") == 0 || had; // 老版本留下的 Windows 倒计时也取消
    }

    static int RunHidden(string file, string args)
    {
        using var p = Process.Start(new ProcessStartInfo(file, args)
        {
            CreateNoWindow = true,
            UseShellExecute = false,
        })!;
        p.WaitForExit(5000);
        return p.HasExited ? p.ExitCode : -1;
    }

    // ── 音量和媒体键：模拟按下键盘上的多媒体键，和你按键盘上的音量键效果一样 ──

    public static readonly Dictionary<string, byte> MediaKeys = new()
    {
        ["up"] = 0xAF,        // VK_VOLUME_UP，每按一次 +2
        ["down"] = 0xAE,      // VK_VOLUME_DOWN
        ["mute"] = 0xAD,      // VK_VOLUME_MUTE
        ["playpause"] = 0xB3, // VK_MEDIA_PLAY_PAUSE
        ["next"] = 0xB0,      // VK_MEDIA_NEXT_TRACK
        ["prev"] = 0xB1,      // VK_MEDIA_PREV_TRACK
    };

    public static void PressKey(byte vk, int times)
    {
        for (int i = 0; i < times; i++)
        {
            Native.keybd_event(vk, 0, Native.KEYEVENTF_EXTENDEDKEY, 0);
            Native.keybd_event(vk, 0, Native.KEYEVENTF_EXTENDEDKEY | Native.KEYEVENTF_KEYUP, 0);
        }
    }

    // ── 剪贴板：Windows 要求必须在 STA 线程里操作剪贴板，所以单独开一个线程 ──

    public static string GetClipboardText() => RunSta(() => Clipboard.ContainsText() ? Clipboard.GetText() : "");

    public static void SetClipboardText(string text) =>
        RunSta(() => { Clipboard.SetDataObject(text, copy: true, retryTimes: 5, retryDelay: 100); return 0; });

    static T RunSta<T>(Func<T> func)
    {
        T result = default!;
        Exception? error = null;
        var thread = new Thread(() =>
        {
            try { result = func(); }
            catch (Exception e) { error = e; }
        });
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        thread.Join();
        if (error != null) throw error;
        return result;
    }

    // ── 截图：截下所有显示器拼成的整块区域，按比例缩小后压成 JPEG ────────

    /// <exception cref="Win32Exception">电脑锁屏时 Windows 不允许截屏</exception>
    public static byte[] ScreenshotJpeg(double scale, long quality) =>
        ScreenshotJpeg(SystemInformation.VirtualScreen, scale, quality);

    /// <summary>截一块区域，缩到长边不超过 maxLong（不放大）</summary>
    /// <exception cref="Win32Exception">电脑锁屏时 Windows 不允许截屏</exception>
    public static byte[] ScreenshotJpeg(Rectangle area, int maxLong, long quality) =>
        ScreenshotJpeg(area, Math.Min(1.0, maxLong / (double)Math.Max(area.Width, area.Height)), quality);

    static byte[] ScreenshotJpeg(Rectangle area, double scale, long quality)
    {
        using var full = new Bitmap(area.Width, area.Height);
        using (var g = Graphics.FromImage(full))
            g.CopyFromScreen(area.Left, area.Top, 0, 0, area.Size);

        scale = Math.Clamp(scale, 0.1, 1.0);
        int w = Math.Max(1, (int)(area.Width * scale));
        int h = Math.Max(1, (int)(area.Height * scale));

        using var output = new Bitmap(w, h);
        using (var g = Graphics.FromImage(output))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.DrawImage(full, 0, 0, w, h);
        }

        var jpeg = ImageCodecInfo.GetImageEncoders().First(c => c.FormatID == ImageFormat.Jpeg.Guid);
        using var args = new EncoderParameters(1);
        args.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, Math.Clamp(quality, 10L, 95L));
        using var ms = new MemoryStream();
        output.Save(ms, jpeg, args);
        return ms.ToArray();
    }

    // ── 状态：CPU、内存、开机时长 ──────────────────────────────────────

    public static async Task<object> StatusAsync()
    {
        double cpu = await CpuUsageAsync();
        var mem = new Native.MEMORYSTATUSEX();
        Native.GlobalMemoryStatusEx(mem);
        var uptime = TimeSpan.FromMilliseconds(Environment.TickCount64);

        return new
        {
            host = Environment.MachineName,
            user = Environment.UserName,
            time = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"),
            uptime = $"{(int)uptime.TotalDays}天 {uptime.Hours}小时 {uptime.Minutes}分",
            cpuPercent = Math.Round(cpu, 1),
            memoryPercent = mem.dwMemoryLoad,
            memoryTotalGB = Math.Round(mem.ullTotalPhys / 1024.0 / 1024 / 1024, 1),
            clip = PhoneFiles.PendingClip,
        };
    }

    /// <summary>隔 300ms 取两次系统累计时间，算出这段时间里 CPU 有多少比例不空闲</summary>
    static async Task<double> CpuUsageAsync()
    {
        Native.GetSystemTimes(out long idle1, out long kernel1, out long user1);
        await Task.Delay(300);
        Native.GetSystemTimes(out long idle2, out long kernel2, out long user2);
        long total = (kernel2 - kernel1) + (user2 - user1); // kernel 时间里已经包含 idle
        return total <= 0 ? 0 : 100.0 * (total - (idle2 - idle1)) / total;
    }

    // ── 打开程序：只允许打开 config.json 里 Apps 列出的程序 ──────────────

    // 遥控器是管理员身份时，打开的程序也会是管理员身份：改用"桌面"（资源管理器）的身份打开，和你在电脑上双击一样
    public static void Launch(string command)
    {
        if (!Elevation.IsElevated || command.Contains('"'))
        {
            Process.Start(new ProcessStartInfo(command) { UseShellExecute = true });
            return;
        }
        Elevation.StartAsDesktopUser($"cmd.exe /d /c start \"\" \"{command}\"");
    }
}

/// <summary>
/// 找到 Tailscale 分配给这台电脑的地址。
/// Tailscale 的地址都在 100.64.0.0/10 范围里（100.64.x.x ~ 100.127.x.x）。
/// </summary>
static class TailscaleNet
{
    public static IPAddress? FindIp()
    {
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces())
        {
            if (nic.OperationalStatus != OperationalStatus.Up) continue;
            foreach (var addr in nic.GetIPProperties().UnicastAddresses)
            {
                if (addr.Address.AddressFamily != AddressFamily.InterNetwork) continue;
                byte[] b = addr.Address.GetAddressBytes();
                if (b[0] == 100 && (b[1] & 0xC0) == 0x40) return addr.Address;
            }
        }
        return null;
    }

    /// <summary>开机自启时 Tailscale 可能还没连上，最多等一会儿</summary>
    public static async Task<IPAddress?> WaitForIpAsync(TimeSpan timeout)
    {
        var deadline = DateTime.UtcNow + timeout;
        bool told = false;
        while (true)
        {
            var ip = FindIp();
            if (ip != null || DateTime.UtcNow >= deadline) return ip;
            if (!told) { Logger.Log("等待 Tailscale 连接……"); told = true; }
            await Task.Delay(2000);
        }
    }
}

static class Native
{
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool LockWorkStation();

    [DllImport("powrprof.dll", SetLastError = true)]
    public static extern bool SetSuspendState(bool hibernate, bool forceCritical, bool disableWakeEvent);

    public static readonly IntPtr HWND_BROADCAST = new(0xFFFF);
    public const uint WM_SYSCOMMAND = 0x0112;
    public static readonly IntPtr SC_MONITORPOWER = new(0xF170);

    [DllImport("user32.dll")]
    public static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

    public const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
    public const uint KEYEVENTF_KEYUP = 0x0002;

    [DllImport("user32.dll")]
    public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);

    [DllImport("kernel32.dll")]
    public static extern bool GetSystemTimes(out long idleTime, out long kernelTime, out long userTime);

    [StructLayout(LayoutKind.Sequential)]
    public sealed class MEMORYSTATUSEX
    {
        public uint dwLength = (uint)Marshal.SizeOf<MEMORYSTATUSEX>();
        public uint dwMemoryLoad;
        public ulong ullTotalPhys, ullAvailPhys, ullTotalPageFile, ullAvailPageFile,
                     ullTotalVirtual, ullAvailVirtual, ullAvailExtendedVirtual;
    }

    [DllImport("kernel32.dll")]
    public static extern bool GlobalMemoryStatusEx([In, Out] MEMORYSTATUSEX buffer);

    /// <summary>
    /// 告诉 Windows 本程序能处理高分屏缩放。不设置的话，屏幕缩放 150% 时截图只能截到一部分、而且是模糊的
    /// </summary>
    [DllImport("user32.dll")]
    public static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    public static readonly IntPtr DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = new(-4);
}
