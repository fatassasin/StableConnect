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
using System.Collections.Generic;
using System.Linq;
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
        // 看门狗整个重启时，新的一份会继承旧的端口号：先清掉，等新版 Bonjour 写进新的
        Environment.SetEnvironmentVariable(PortVar, null);
        Log("Bonjour 启动结果：" + start());

        string? port = null;
        for (int i = 0; i < 100 && string.IsNullOrEmpty(port); i++)
        {
            Thread.Sleep(100);
            port = Environment.GetEnvironmentVariable(PortVar);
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

        // AltServer 退出（比如从托盘菜单点了退出）时本程序也退出，Bonjour 随之停止；
        // 只有"看门狗"为了重新找手机而关掉它时，才再开一份
        bool closeWatcherStarted = false;
        while (true)
        {
            using var child = Process.Start(new ProcessStartInfo(altServer) { UseShellExecute = false, WorkingDirectory = altServerDir })!;
            Interlocked.Exchange(ref childId, child.Id);
            Log($"已启动 AltServer（{child.Id}）");
            if (!closeWatcherStarted) { closeWatcherStarted = true; _ = Task.Run(() => CloseExtraAltServers()); _ = Task.Run(WatchPhone); }
            child.WaitForExit();
            if (Interlocked.Exchange(ref healing, 0) == 1) { Log("AltServer 已关掉，重新打开"); continue; }
            Log($"AltServer 已退出（{child.ExitCode}）");
            return 0;
        }
    }

    static int childId, healing;
    const string PortVar = "MDNS_TCP_SERVERPORT_CENTENNIAL";

    /// <summary>看门狗的记录（整个重启后新的一份接着用）：上次重启时间|间隔分钟|重启后还没检查（1/0）</summary>
    static string HealStatePath => Path.Combine(AppContext.BaseDirectory, "heal-state.txt");

    static (DateTime Last, TimeSpan Gap, bool Pending) LoadHealState()
    {
        try
        {
            var parts = File.ReadAllText(HealStatePath).Trim().Split('|');
            return (DateTime.Parse(parts[0]), TimeSpan.FromMinutes(double.Parse(parts[1])), parts[2] == "1");
        }
        catch { return (DateTime.MinValue, TimeSpan.FromMinutes(10), false); }
    }

    static void SaveHealState(DateTime last, TimeSpan gap, bool pending)
    {
        try { File.WriteAllText(HealStatePath, $"{last:O}|{gap.TotalMinutes}|{(pending ? 1 : 0)}"); } catch { }
    }

    /// <summary>
    /// 看门狗：苹果设备服务（Apple Mobile Device Service）用一阵子会把 Wi-Fi 上的 iPhone 弄丢——
    /// 手机明明在 Wi-Fi 上报着名（_apple-mobdev2），它的设备列表却是空的，AltStore 就续签 / 更新不了。
    /// 每 30 秒看一次：连着 1 分钟"配对过的设备在报名、列表里却没有它"（别的设备还在列表里也算），就把整个启动器重启一遍——
    /// 新版 Bonjour、设备服务、AltServer 全部重来（只重启设备服务和 AltServer 不够：本进程里的 Bonjour 会一直坏着）。
    /// 重启了也没找到（比如手机开了"私有 Wi-Fi 地址"）就越隔越久，从 10 分钟起，最多 4 小时。
    /// </summary>
    static async Task WatchPhone()
    {
        await Task.Delay(TimeSpan.FromMinutes(1)); // 刚启动时设备服务要一会儿才找到手机
        var (lastHeal, gap, pending) = LoadHealState();
        if (pending)
        {
            var still = MissingPhones();
            Log(still.Count == 0 ? "整个重启后设备服务找到了" : "整个重启后设备服务还是看不到 " + string.Join("、", still));
            gap = still.Count == 0 ? TimeSpan.FromMinutes(10) : TimeSpan.FromTicks(Math.Min(gap.Ticks * 2, TimeSpan.FromHours(4).Ticks));
            if (still.Count > 0) Log($"重启也没找到（看看那台设备 Wi-Fi 里的\"私有 Wi-Fi 地址\"是不是又开了），{gap.TotalMinutes:0} 分钟后再试");
            SaveHealState(lastHeal, gap, false);
        }
        int misses = 0;
        while (true)
        {
            try
            {
                var missing = MissingPhones();
                misses = missing.Count > 0 ? misses + 1 : 0;
                if (misses >= 3 && DateTime.Now - lastHeal > gap)
                {
                    misses = 0;
                    SaveHealState(DateTime.Now, gap, true);
                    Log($"{string.Join("、", missing)} 在 Wi-Fi 上，苹果设备服务却看不到它：整个重启（Bonjour、设备服务、AltServer）");
                    // 新开一份自己：它会关掉这一份和 AltServer，再全部重新启动（管理员权限跟着继承）
                    var psi = new ProcessStartInfo(Environment.ProcessPath!) { UseShellExecute = false, WorkingDirectory = AppContext.BaseDirectory };
                    psi.Environment.Remove(PortVar);
                    Process.Start(psi);
                    return;
                }
            }
            catch (Exception e) { Log("看门狗出错：" + e.Message); }
            await Task.Delay(TimeSpan.FromSeconds(30));
        }
    }

    /// <summary>
    /// 配对过、正在 Wi-Fi 上报名、苹果设备服务的列表里却没有的设备（用 Wi-Fi 地址表示）。
    /// 设备服务连不上时返回空（那是别的问题，重启 Bonjour 帮不上）。
    /// </summary>
    static List<string> MissingPhones()
    {
        if (UsbmuxDevices() is not { } listed) return new List<string>();
        var paired = PairedMacs();
        var have = new HashSet<string>(listed.Macs, StringComparer.OrdinalIgnoreCase);
        foreach (var serial in listed.Serials)
            if (paired.TryGetValue(serial, out var mac)) have.Add(mac);
        var pairedMacs = new HashSet<string>(paired.Values, StringComparer.OrdinalIgnoreCase);
        return AdvertisedMacs()
            .Where(m => (pairedMacs.Count == 0 || pairedMacs.Contains(m)) && !have.Contains(m))
            .Select(m => paired.FirstOrDefault(kv => string.Equals(kv.Value, m, StringComparison.OrdinalIgnoreCase)).Key is { } s ? $"{s}（{m}）" : m)
            .ToList();
    }

    static readonly System.Text.RegularExpressions.Regex MacAt =
        new(@"([0-9a-fA-F]{2}(?::[0-9a-fA-F]{2}){5})@", System.Text.RegularExpressions.RegexOptions.Compiled);

    /// <summary>这台电脑配对过的设备：序列号 → Wi-Fi 地址（来自 C:\ProgramData\Apple\Lockdown 里的配对记录）</summary>
    static Dictionary<string, string> PairedMacs()
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        try
        {
            var dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "Apple", "Lockdown");
            foreach (var f in Directory.GetFiles(dir, "*.plist"))
            {
                try
                {
                    var m = System.Text.RegularExpressions.Regex.Match(File.ReadAllText(f), @"<key>WiFiMACAddress</key>\s*<string>([^<]+)</string>");
                    if (m.Success) map[Path.GetFileNameWithoutExtension(f)] = m.Groups[1].Value.Trim().ToLowerInvariant();
                }
                catch { }
            }
        }
        catch { }
        return map;
    }

    /// <summary>问苹果设备服务（127.0.0.1:27015）现在列出了哪些设备：Wi-Fi 连着的带 Wi-Fi 地址，所有的带序列号；连不上返回 null</summary>
    static (List<string> Macs, List<string> Serials)? UsbmuxDevices()
    {
        try
        {
            using var c = new TcpClient();
            c.ReceiveTimeout = 5000; c.SendTimeout = 5000;
            c.Connect(IPAddress.Loopback, 27015);
            var s = c.GetStream();
            var body = System.Text.Encoding.UTF8.GetBytes(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n" +
                "<plist version=\"1.0\"><dict><key>MessageType</key><string>ListDevices</string>" +
                "<key>ClientVersionString</key><string>sc</string><key>ProgName</key><string>sc</string></dict></plist>\n");
            var head = new byte[16];
            BitConverter.GetBytes(16 + body.Length).CopyTo(head, 0);
            BitConverter.GetBytes(1).CopyTo(head, 4);  // 版本
            BitConverter.GetBytes(8).CopyTo(head, 8);  // plist 消息
            BitConverter.GetBytes(1).CopyTo(head, 12); // 编号
            s.Write(head); s.Write(body);
            ReadExactly(s, head);
            var reply = new byte[BitConverter.ToInt32(head, 0) - 16];
            ReadExactly(s, reply);
            var text = System.Text.Encoding.UTF8.GetString(reply);
            var macs = MacAt.Matches(text).Select(m => m.Groups[1].Value.ToLowerInvariant()).ToList();
            var serials = System.Text.RegularExpressions.Regex.Matches(text, @"<key>SerialNumber</key>\s*<string>([^<]+)</string>")
                .Select(m => m.Groups[1].Value.Trim()).ToList();
            return (macs, serials);
        }
        catch { return null; }
    }

    static void ReadExactly(Stream s, byte[] buf)
    {
        int got = 0;
        while (got < buf.Length) { int r = s.Read(buf, got, buf.Length - got); if (r <= 0) throw new IOException("断开"); got += r; }
    }

    /// <summary>
    /// 局域网里在报"可以无线同步"（_apple-mobdev2._tcp）的设备的 Wi-Fi 地址（报名的名字是"Wi-Fi 地址@…"）。
    /// 从每个局域网地址发一次 mDNS 查询（从临时端口发，对方直接回给我们，不占 5353）。
    /// </summary>
    static HashSet<string> AdvertisedMacs()
    {
        var found = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var query = new byte[] { 0x12, 0x34, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0 }
            .Concat(EncodeName("_apple-mobdev2._tcp.local")).Concat(new byte[] { 0, 12, 0, 1 }).ToArray();
        foreach (var addr in LanAddresses())
        {
            try
            {
                using var u = new UdpClient(new IPEndPoint(addr, 0));
                u.Client.SetSocketOption(SocketOptionLevel.IP, SocketOptionName.MulticastInterface, addr.GetAddressBytes());
                u.Client.ReceiveTimeout = 700;
                var group = new IPEndPoint(IPAddress.Parse("224.0.0.251"), 5353);
                u.Send(query, query.Length, group);
                var end = DateTime.Now.AddSeconds(2);
                while (DateTime.Now < end)
                {
                    try
                    {
                        var from = new IPEndPoint(IPAddress.Any, 0);
                        var data = u.Receive(ref from);
                        var text = System.Text.Encoding.ASCII.GetString(data);
                        if (data.Length > 12 && text.Contains("apple-mobdev2") && !from.Address.Equals(addr))
                            foreach (System.Text.RegularExpressions.Match m in MacAt.Matches(text)) found.Add(m.Groups[1].Value.ToLowerInvariant());
                    }
                    catch (SocketException) { }
                }
            }
            catch { }
        }
        return found;
    }

    static byte[] EncodeName(string name) =>
        name.Split('.').SelectMany(p => new[] { (byte)p.Length }.Concat(System.Text.Encoding.ASCII.GetBytes(p))).Append((byte)0).ToArray();

    /// <summary>本机的局域网 IPv4 地址（不含 Tailscale 100.64/10、Clash 198.18/15、自动分配的 169.254）</summary>
    static IEnumerable<IPAddress> LanAddresses()
    {
        foreach (var ni in System.Net.NetworkInformation.NetworkInterface.GetAllNetworkInterfaces())
        {
            if (ni.OperationalStatus != System.Net.NetworkInformation.OperationalStatus.Up) continue;
            foreach (var ua in ni.GetIPProperties().UnicastAddresses)
            {
                var a = ua.Address;
                if (a.AddressFamily != AddressFamily.InterNetwork) continue;
                var b = a.GetAddressBytes();
                bool lan = b[0] == 10 || (b[0] == 172 && b[1] >= 16 && b[1] < 32) || (b[0] == 192 && b[1] == 168);
                if (lan) yield return a;
            }
        }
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
    static async Task CloseExtraAltServers()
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
                if (p.Id == Volatile.Read(ref childId)) continue;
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
