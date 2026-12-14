// AltServer 启动器
//
// 电脑上的旧版 Bonjour 服务（3.0.0.10）一启动就崩溃，AltServer 因此没法在 Wi-Fi 上被 iPhone 发现。
// iTunes 里自带一份新版 Bonjour（mDNSResponderDLL.dll 3.1.0.2），它不是系统服务，而是由程序自己加载：
//   1. 本程序加载 mDNSResponderDLL.dll 并调用 DNSServiceStart，Bonjour 就在本进程里运行；
//   2. 它会把通信端口写进环境变量 MDNS_TCP_SERVERPORT_CENTENNIAL；
//   3. AltServer 是 32 位程序，只能用系统里旧版 32 位的 dnssd.dll，它固定去连 127.0.0.1:5354，
//      所以本程序在 127.0.0.1:5354 上监听，把连接转给新版 Bonjour 的随机端口；
//   4. 重启 Apple Mobile Device Service（开机时它比本程序先启动，连不上 Bonjour 就不会再试；
//      重启后它也通过 5354 用上新版 Bonjour，才能在 Wi-Fi 上找到 iPhone，AltStore 才能无线续签）；
//   5. 最后启动 AltServer，它就能在 Wi-Fi 上登记自己（_altserver._tcp）。
//
// 部署结构：
//   AltServer\AltServer.exe
//   AltServer\StableConnect\AltServerLauncher.exe（本程序）
//   AltServer\StableConnect\mDNSResponderDLL.dll（从 iTunes 安装包取出，苹果签名）
using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Threading.Tasks;
using System.Runtime.InteropServices;
using System.Threading;

static class Program
{
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr LoadLibraryW(string path);
    [DllImport("kernel32", CharSet = CharSet.Ansi)] static extern IntPtr GetProcAddress(IntPtr module, string name);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int StartFn();

    static string logPath = "";

    static void Log(string message)
    {
        var line = $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {message}";
        try { File.AppendAllText(logPath, line + Environment.NewLine); } catch { }
    }

    static int Main()
    {
        var here = AppContext.BaseDirectory;
        logPath = Path.Combine(here, "launcher.log");
        var altServerDir = Directory.GetParent(here.TrimEnd('\\'))!.FullName;
        var altServer = Path.Combine(altServerDir, "AltServer.exe");

        // 同一时间只运行一份：关掉之前的启动器（连带它的 Bonjour 和 5354 端口）
        var me = Environment.ProcessId;
        foreach (var p in Process.GetProcessesByName("AltServerLauncher"))
        {
            if (p.Id == me) continue;
            try { p.Kill(); p.WaitForExit(5000); Log($"关闭了之前的启动器（{p.Id}）"); } catch (Exception e) { Log("关闭之前的启动器失败：" + e.Message); }
        }

        // 之前单独开着的 AltServer 没有新版 Bonjour，先关掉
        foreach (var p in Process.GetProcessesByName("AltServer"))
        {
            try { p.Kill(); p.WaitForExit(5000); Log($"关闭了旧的 AltServer（{p.Id}）"); } catch (Exception e) { Log("关闭旧 AltServer 失败：" + e.Message); }
        }

        var dll = Path.Combine(here, "mDNSResponderDLL.dll");
        var module = LoadLibraryW(dll);
        if (module == IntPtr.Zero) { Log($"无法加载 {dll}（错误 {Marshal.GetLastWin32Error()}）"); return 1; }
        var start = Marshal.GetDelegateForFunctionPointer<StartFn>(GetProcAddress(module, "DNSServiceStart"));
        Log("Bonjour 启动结果：" + start());

        string? port = null;
        for (int i = 0; i < 100 && string.IsNullOrEmpty(port); i++)
        {
            Thread.Sleep(100);
            port = Environment.GetEnvironmentVariable("MDNS_TCP_SERVERPORT_CENTENNIAL");
        }
        if (string.IsNullOrEmpty(port)) { Log("Bonjour 没有就绪"); return 2; }
        Log("Bonjour 已就绪，端口 " + port);

        TcpListener listener;
        try { listener = new TcpListener(IPAddress.Loopback, 5354); listener.Start(); }
        catch (Exception e) { Log("无法占用 127.0.0.1:5354（" + e.Message + "）"); return 3; }
        var target = int.Parse(port);
        _ = Task.Run(() => Forward(listener, target));
        Log("转发 127.0.0.1:5354 → " + target);

        RestartAppleMobileDeviceService();

        // AltServer 退出（比如从托盘菜单点了退出）时本程序也退出，Bonjour 随之停止
        using var child = Process.Start(new ProcessStartInfo(altServer) { UseShellExecute = false, WorkingDirectory = altServerDir })!;
        Log($"已启动 AltServer（{child.Id}）");
        _ = Task.Run(() => CloseExtraAltServers(child.Id));
        child.WaitForExit();
        Log($"AltServer 已退出（{child.ExitCode}）");
        return 0;
    }

    static void RestartAppleMobileDeviceService()
    {
        const string name = "Apple Mobile Device Service";
        foreach (var verb in new[] { "stop", "start" })
        {
            try
            {
                using var p = Process.Start(new ProcessStartInfo("net.exe", $"{verb} \"{name}\"") { UseShellExecute = false, CreateNoWindow = true })!;
                if (!p.WaitForExit(60000)) { p.Kill(); Log($"net {verb} 超时"); }
            }
            catch (Exception e) { Log($"net {verb} 失败：" + e.Message); }
        }
        // 等它重新开始监听 27015（AltServer 要连这个端口找 iPhone）
        for (int i = 0; i < 30; i++)
        {
            try { using var c = new TcpClient(); c.Connect(IPAddress.Loopback, 27015); Log("已重启 Apple Mobile Device Service"); return; }
            catch { Thread.Sleep(1000); }
        }
        Log("Apple Mobile Device Service 重启后没有就绪");
    }

    // 把旧版客户端的连接原样转给新版 Bonjour
    /// 登录后 Windows 还会按"开机启动"列表再开一份 AltServer（那一份没有新版 Bonjour，
    /// 两份同时开着托盘里就有两个图标，手机也可能连到不好用的那一份）。
    /// 登录后 5 分钟里每 2 秒看一次：多出来的 AltServer 关掉，开机启动列表里的 AltServer 删掉。
    static async Task CloseExtraAltServers(int mine)
    {
        var until = DateTime.Now.AddMinutes(5);
        while (DateTime.Now < until)
        {
            try
            {
                using var run = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run", writable: true);
                if (run?.GetValue("AltServer") != null)
                {
                    run.DeleteValue("AltServer", throwOnMissingValue: false);
                    Log("从开机启动列表里删掉了 AltServer（由本启动器负责启动）");
                }
            }
            catch (Exception e) { Log("删开机启动项失败：" + e.Message); }
            foreach (var p in Process.GetProcessesByName("AltServer"))
            {
                if (p.Id == mine) continue;
                try { p.Kill(); p.WaitForExit(5000); Log($"关闭了多出来的 AltServer（{p.Id}）"); }
                catch (Exception e) { Log("关闭多出来的 AltServer 失败：" + e.Message); }
            }
            await Task.Delay(2000);
        }
    }

    static async Task Forward(TcpListener listener, int target)
    {
        while (true)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(); } catch { return; }
            _ = Task.Run(async () =>
            {
                using (client)
                using (var server = new TcpClient())
                {
                    try
                    {
                        client.NoDelay = true; server.NoDelay = true;
                        await server.ConnectAsync(IPAddress.Loopback, target);
                        var a = client.GetStream(); var b = server.GetStream();
                        await Task.WhenAny(Pump(a, b), Pump(b, a));
                    }
                    catch (Exception e) { Log("转发出错：" + e.Message); }
                }
            });
        }
    }

    static async Task Pump(Stream from, Stream to)
    {
        var buf = new byte[16384];
        int n;
        try { while ((n = await from.ReadAsync(buf)) > 0) await to.WriteAsync(buf.AsMemory(0, n)); } catch { }
    }
}
