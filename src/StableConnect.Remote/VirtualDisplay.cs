using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Xml;

namespace StableConnect.Remote;

/// <summary>
/// 虚拟屏幕：一块"假的"显示器，分辨率可以随便设（比如和手机一样的竖屏 1179×2556）。
///
/// 用的是开源的 Virtual Display Driver（tools\VirtualDisplay\install.ps1 安装）。
///   - 驱动只在启动时读 C:\VirtualDisplayDriver\vdd_settings.xml 里的分辨率表；
///   - 要用表里没有的分辨率：先写进表，再让驱动重启（约 5 秒）；
///   - 表里已有的分辨率：直接切换（约 1 秒）。
/// 开关 / 重启驱动需要管理员权限，遥控器本身是普通权限，所以交给计划任务"StableConnect 虚拟屏幕"去做，
/// 它只认 on / off 两个词（写在 request.txt 里）。
/// 不看画面时虚拟屏幕会自动关掉，电脑上不会一直多出一块屏。
/// </summary>
public static class VirtualDisplay
{
    public sealed record Screen(string DeviceName, IntPtr HMonitor, int X, int Y, int Width, int Height);

    const string ConfDir = @"C:\VirtualDisplayDriver";
    const string TaskName = "StableConnect 虚拟屏幕";
    const string AdapterName = "Virtual Display Driver";
    static string XmlPath => Path.Combine(ConfDir, "vdd_settings.xml");

    /// <summary>预先放进分辨率表的常用尺寸（横竖两个方向都会放），切换它们不用重启驱动</summary>
    static readonly (int W, int H)[] Presets =
    [
        (1280, 720), (1600, 900), (1920, 1080), (2560, 1440), (3840, 2160),
        (1280, 800), (1920, 1200), (2560, 1600),
    ];

    /// <summary>分辨率表最多放多少条（驱动上限 100）。超过时丢掉最早加入的自定义尺寸</summary>
    const int MaxModes = 60;

    static readonly SemaphoreSlim Gate = new(1, 1);
    static CancellationTokenSource? offTimer;
    static CancellationTokenSource? driverOffTimer;
    static int strayGen;
    static volatile bool stuck; // 分辨率一直换不动（见 SwitchModeAsync）

    /// 看完后虚拟屏幕马上从桌面拿掉，驱动再留这么久：这段时间里再看，直接接回桌面（一瞬间），
    /// 不用等管理员小帮手开驱动（要 3–5 秒，偶尔更久）
    static readonly TimeSpan Standby = TimeSpan.FromMinutes(15);

    public static bool IsInstalled => File.Exists(XmlPath);

    /// <summary>"虚拟屏驱动常驻"开关文件（遥控器启动时设好路径）</summary>
    public static string KeepPath = "";

    /// <summary>常驻：看完只从桌面拿掉，驱动一直开着（下次看不用等开驱动）</summary>
    public static bool KeepOn
    {
        get
        {
            try
            {
                if (KeepPath.Length == 0 || !File.Exists(KeepPath)) return false;
                using var doc = System.Text.Json.JsonDocument.Parse(File.ReadAllText(KeepPath));
                return doc.RootElement.TryGetProperty("vkeep", out var v) && v.ValueKind == System.Text.Json.JsonValueKind.True;
            }
            catch { return false; }
        }
    }

    /// <summary>驱动开着（不管有没有接到桌面）</summary>
    public static bool DriverOn => IsInstalled && FindAdapter(attachedOnly: false) != null;

    /// <summary>常驻关了：驱动开着又没在用的话，按平常的规矩过一会儿关掉</summary>
    public static void KeepOff(Action<string> log)
    {
        if (DriverOn && Find() == null) ScheduleDriverOff(log);
    }

    /// <summary>确保虚拟屏幕开着，并且是 width×height。返回这块屏幕的位置和大小（物理像素）</summary>
    public static async Task<Screen> EnsureAsync(int width, int height, Action<string> log, Action<string>? progress = null)
    {
        if (!IsInstalled) throw new InvalidOperationException("没装虚拟屏幕驱动（tools\\VirtualDisplay\\install.ps1）");
        CancelOff();
        HiddenGuard.Arm(log);
        (width, height) = Normalize(width, height);

        await Gate.WaitAsync();
        try
        {
            CancelOff(); // 排队时可能有人（提前准备那边）又定了"过一会儿关"，这里有人要用，取消掉
            bool tableChanged = UpdateModeTable(width, height);
            var screen = Find();
            if (screen == null && !tableChanged && FindAdapter(attachedOnly: false) is { } standby && SetMode(standby, width, height) == 0)
            {
                // 驱动还开着（上次看完只是从桌面拿掉了）：直接接回桌面，不用等管理员小帮手
                try
                {
                    screen = await WaitForScreenAsync(TimeSpan.FromSeconds(3));
                    log("虚拟屏幕：接回桌面（驱动还开着，不用等）");
                }
                catch (TimeoutException) { }
            }
            if (screen == null || tableChanged)
            {
                log(screen == null ? "虚拟屏幕：打开" : $"虚拟屏幕：新分辨率 {width}×{height}，重启驱动");
                await RunHelperAsync("on");
                try
                {
                    screen = await WaitForScreenAsync(TimeSpan.FromSeconds(15));
                }
                catch (TimeoutException)
                {
                    // 驱动偶尔开了却不出屏幕：重启一次驱动再等
                    log("虚拟屏幕：15 秒没出现，重启驱动再试一次");
                    progress?.Invoke("虚拟屏幕没出来，正在重启驱动再试一次…");
                    await RunHelperAsync("restart");
                    screen = await WaitForScreenAsync(TimeSpan.FromSeconds(20));
                }
            }
            if (screen.Width != width || screen.Height != height)
            {
                screen = await SwitchModeAsync(screen, width, height, log);
                // 系统报告已切换后，桌面还要一小会儿才真正按新尺寸画好（以前等 0.8 秒，转方向时嫌慢；
                // 万一第一帧没排好，后面的帧马上就是好的）
                await Task.Delay(300);
                log($"虚拟屏幕：{width}×{height}");
            }
            return screen;
        }
        finally { Gate.Release(); }
    }

    /// <summary>
    /// 把已经接在桌面上的虚拟屏幕换成 width×height。驱动刚关就重开时，Windows 有时一阵子（几十秒）怎么也不让换（-1），
    /// 马上重启驱动也没用，但屏幕本身是好的：试几次还不行就先用现在的尺寸，由看画面那边接着换（TryResizeAsync）
    /// </summary>
    static async Task<Screen> SwitchModeAsync(Screen screen, int width, int height, Action<string> log)
    {
        string why = "";
        for (int attempt = 0; attempt < 3; attempt++)
        {
            if (attempt > 0) await Task.Delay(400 * attempt);
            var (ok, reason) = await SwitchOnceAsync(screen.DeviceName, width, height);
            if (ok != null)
            {
                stuck = false;
                return ok;
            }
            why = reason;
        }
        stuck = true;
        var now = Find() ?? screen;
        log($"虚拟屏幕：换不成 {width}×{height}（{why}），先用 {now.Width}×{now.Height}，过几秒再换；" +
            $"驱动{(HasMode(now.DeviceName, width, height) ? "有" : "没有")}这个尺寸，电脑的显示器 {RealMonitors().Length} 块");
        return now;
    }

    static async Task<(Screen? Screen, string Why)> SwitchOnceAsync(string device, int width, int height)
    {
        int r = SetMode(device, width, height);
        int r2 = 0;
        if (r != 0 && (r2 = DisplayTopology.Resize(device, width, height)) != 0) return (null, $"{r} / {r2}");
        try { return (await WaitForScreenAsync(TimeSpan.FromSeconds(3), s => s.Width == width && s.Height == height), ""); }
        catch (TimeoutException) { return (null, $"{r} / {r2}，换了没生效"); }
    }

    /// <summary>虚拟屏幕还不是要的尺寸：再换一次。true = 换成了</summary>
    public static async Task<bool> TryResizeAsync(int width, int height)
    {
        await Gate.WaitAsync();
        try
        {
            if (Find() is not { } s) return false;
            if (s.Width != width || s.Height != height)
            {
                if ((await SwitchOnceAsync(s.DeviceName, width, height)).Screen == null) return false;
            }
            stuck = false;
            return true;
        }
        finally { Gate.Release(); }
    }

    static bool HasMode(string device, int w, int h)
    {
        var dm = NewDevMode();
        for (int i = 0; EnumDisplaySettingsW(device, i, ref dm); i++)
        {
            if (dm.dmPelsWidth == w && dm.dmPelsHeight == h) return true;
            dm = NewDevMode();
        }
        return false;
    }

    /// <summary>过一会儿再关（中途重连 / 切画质时不用反复开关）</summary>
    public static void ScheduleOff(TimeSpan delay, Action<string> log)
    {
        var cts = new CancellationTokenSource();
        Interlocked.Exchange(ref offTimer, cts)?.Cancel();
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(delay, cts.Token); } catch { return; }
            await Gate.WaitAsync();
            try
            {
                if (cts.IsCancellationRequested || Find() == null) return;
                // 先把主屏换回来。4K 高刷显示器换完要一两秒重新对接信号，这时马上再改一次显示设置
                // （拿掉虚拟屏幕），显示器可能一直停在"无信号"（Windows 却以为它好好的，只能关电源重开）。所以等 2 秒再拿
                if (DisplayTopology.RestoreNow(log))
                {
                    await Task.Delay(2000);
                    if (cts.IsCancellationRequested) return; // 这 2 秒里又有人要看了
                }
                if (OnlyScreen() && !stuck) // 卡住了就照旧关掉驱动，下次重新开
                {
                    // 拿不掉（Windows 不让桌面一块屏都不剩）。以前改成关驱动，马上又进画面时驱动刚关就重开，
                    // 屏幕会卡住换不了分辨率。留着不碍事，显示器回来时 WatchStray 会拿掉
                    log("虚拟屏幕：没人看了，但电脑的显示器都没通电，先留着，等显示器回来再拿掉");
                    return;
                }
                log("虚拟屏幕：没人看了，关闭");
                // 先马上从桌面上拿掉（瞬间）；驱动留一会儿，期间再看不用重新开
                if (Detach(log)) ScheduleDriverOff(log);
                else await RunHelperAsync("off");
                stuck = false;
            }
            catch (Exception e) { log("虚拟屏幕：关闭失败 " + e.Message); }
            finally
            {
                Interlocked.CompareExchange(ref offTimer, null, cts); // 这次"过一会儿关"办完了
                Gate.Release();
            }
        });
    }

    /// <summary>
    /// 没人看时虚拟屏幕不该留在桌面上。但显示器断电再接回来（或插拔）时，Windows 会按它存的那份布局重排桌面，
    /// 那份布局里虚拟屏幕可能是接着的，于是它又回到桌面上，贴边小工具、新窗口都可能跑过去。
    /// 所以显示设置一变就看一眼：没人在看、也没有"过一会儿关"在等着，却还接在桌面上，就再拿掉。
    /// inUse = 现在有人在看实时画面
    /// </summary>
    public static void WatchStray(Func<bool> inUse, Action<string> log)
    {
        Microsoft.Win32.SystemEvents.DisplaySettingsChanged += (_, _) => Check();
        Check(); // 遥控器刚启动时也看一眼（上次退出后它可能已经被放回桌面了）

        void Check()
        {
            int gen = Interlocked.Increment(ref strayGen);
            _ = Task.Run(async () =>
            {
                await Task.Delay(3000); // 显示设置一会儿变好几次：等稳定下来，只看最后一次
                if (gen != Volatile.Read(ref strayGen) || !IsInstalled) return;
                if (!await Gate.WaitAsync(0)) return; // 正在开 / 关虚拟屏幕
                try
                {
                    if (inUse() || Volatile.Read(ref offTimer) != null || Find() == null || OnlyScreen()) return;
                    log("虚拟屏幕：没人在看却又回到了桌面上（显示器断电再接回来时 Windows 放回去的），拿掉");
                    if (Detach(log)) ScheduleDriverOff(log);
                    else await RunHelperAsync("off"); // 它成了主屏，拿不掉：关驱动，真显示器自己会变回主屏
                }
                catch (Exception e) { log("虚拟屏幕：拿掉失败 " + e.Message); }
                finally { Gate.Release(); }
            });
        }
    }

    /// <summary>从桌面拿掉之后，驱动过 Standby 再关（这期间又有人看就取消）</summary>
    static void ScheduleDriverOff(Action<string> log)
    {
        if (KeepOn) { Interlocked.Exchange(ref driverOffTimer, null)?.Cancel(); return; } // 常驻：驱动不关
        var cts = new CancellationTokenSource();
        Interlocked.Exchange(ref driverOffTimer, cts)?.Cancel();
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(Standby, cts.Token); } catch { return; }
            await Gate.WaitAsync();
            try
            {
                // 又接回桌面在用了 / 驱动已经关了：不用管
                if (cts.IsCancellationRequested || KeepOn || Find() != null || FindAdapter(attachedOnly: false) == null) return;
                log($"虚拟屏幕：{Standby.TotalMinutes:0} 分钟没人看，关掉驱动");
                await RunHelperAsync("off");
            }
            catch (Exception e) { log("虚拟屏幕：关驱动失败 " + e.Message); }
            finally { Gate.Release(); }
        });
    }

    /// <summary>马上关（遥控器退出时用，最多等 5 秒）</summary>
    public static void TurnOffNow(Action<string> log)
    {
        CancelOff();
        try
        {
            if (!IsInstalled || FindAdapter(attachedOnly: false) == null) return; // 驱动没开（只是从桌面拿掉的也要关驱动）
            if (DisplayTopology.RestoreNow(log)) Thread.Sleep(2000); // 同上：等显示器对接好信号再拿掉虚拟屏幕
            log("虚拟屏幕：遥控器要退出了，关闭");
            Detach(log);
            RunHelperAsync("off").Wait(TimeSpan.FromSeconds(5));
        }
        catch (Exception e) { log("虚拟屏幕：关闭失败 " + e.Message); }
    }

    /// <summary>
    /// 把虚拟屏幕从桌面上拿掉（相当于设置里"断开此显示器"），普通权限、一瞬间完成。
    /// 为什么要先做这一步：真正关驱动要靠管理员小帮手，它偶尔要半分钟才跑完（实测有一次 38 秒），
    /// 这段时间电脑上会一直多出一块屏、窗口和鼠标都可能跑过去。拿掉之后再关驱动，慢一点也看不出来。
    /// 只有还有别的显示器开着、虚拟屏幕又不是主屏时才拿（不能让电脑一块屏都不剩）。
    /// </summary>
    /// 返回 true = 拿掉了
    static bool Detach(Action<string> log)
    {
        HiddenGuard.Arm(log);
        try
        {
            var (virt, virtPrimary, otherAttached) = Attached();
            if (virt == null || virtPrimary || !otherAttached) return false;
            var dm = NewDevMode();
            dm.dmFields = DM_POSITION | DM_PELSWIDTH | DM_PELSHEIGHT; // 宽高都是 0 = 从桌面拿掉
            int r = ChangeDisplaySettingsExW(virt, ref dm, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
            if (r == 0) r = ChangeDisplaySettingsExW(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
            log(r == 0 ? "虚拟屏幕：已从桌面拿掉" : $"虚拟屏幕：从桌面拿掉失败（{r}），等驱动关掉");
            return r == 0;
        }
        catch (Exception e) { log("虚拟屏幕：从桌面拿掉失败 " + e.Message); return false; }
    }

    /// <summary>接在桌面上的虚拟屏幕（没有是 null）、它是不是主屏、还有没有别的显示器</summary>
    static (string? Virt, bool Primary, bool Others) Attached()
    {
        string? virt = null;
        bool primary = false, others = false;
        for (int i = 0; i < 128; i++)
        {
            var dd = new DISPLAY_DEVICE { cb = Marshal.SizeOf<DISPLAY_DEVICE>() };
            if (!EnumDisplayDevicesW(null, i, ref dd, 0)) break;
            if ((dd.StateFlags & 1) == 0) continue; // 没接到桌面
            if (dd.DeviceString == AdapterName) { virt = dd.DeviceName; primary = (dd.StateFlags & 4) != 0; }
            else if ((dd.StateFlags & 8) == 0) others = true; // 8 = 镜像用的假设备，不算
        }
        return (virt, primary, others);
    }

    /// <summary>桌面上只剩虚拟屏幕（电脑的显示器都断电 / 拔掉了）</summary>
    static bool OnlyScreen() => Attached() is { Virt: not null, Others: false };

    static void CancelOff()
    {
        Interlocked.Exchange(ref offTimer, null)?.Cancel();
        Interlocked.Exchange(ref driverOffTimer, null)?.Cancel();
    }

    /// <summary>宽高取偶数（视频编码要求），限制在合理范围</summary>
    public static (int W, int H) Normalize(int w, int h) =>
        (Math.Clamp(w, 320, 7680) & ~1, Math.Clamp(h, 320, 7680) & ~1);

    // ── 分辨率表 ────────────────────────────────────────────────────────────

    /// <summary>把需要的尺寸写进分辨率表，表有变化时返回 true（需要重启驱动）</summary>
    static bool UpdateModeTable(int w, int h)
    {
        var doc = new XmlDocument { PreserveWhitespace = false };
        doc.Load(XmlPath);
        var root = doc.DocumentElement!;
        bool changed = false;

        var count = root.SelectSingleNode("monitors/count");
        if (count != null && count.InnerText.Trim() != "1") { count.InnerText = "1"; changed = true; }

        var table = root.SelectSingleNode("resolutions") ?? root.AppendChild(doc.CreateElement("resolutions"))!;
        var existing = new List<(int W, int H, XmlNode Node)>();
        foreach (XmlNode n in table.SelectNodes("resolution")!)
        {
            if (int.TryParse(n.SelectSingleNode("width")?.InnerText, out int ew) &&
                int.TryParse(n.SelectSingleNode("height")?.InnerText, out int eh))
                existing.Add((ew, eh, n));
        }

        var wanted = new List<(int W, int H)>();
        foreach (var (pw, ph) in Presets) { wanted.Add((pw, ph)); wanted.Add((ph, pw)); }
        wanted.Add((w, h));
        wanted.Add((h, w));

        foreach (var (ww, wh) in wanted)
        {
            if (existing.Any(e => e.W == ww && e.H == wh)) continue;
            var node = doc.CreateElement("resolution");
            AddChild(doc, node, "width", ww.ToString());
            AddChild(doc, node, "height", wh.ToString());
            AddChild(doc, node, "refresh_rate", "60");
            table.AppendChild(node);
            existing.Add((ww, wh, node));
            changed = true;
        }

        // 太多了：从最早的自定义尺寸开始删（常用尺寸和这次要用的不删）
        for (int i = 0; existing.Count > MaxModes && i < existing.Count;)
        {
            var e = existing[i];
            if (wanted.Contains((e.W, e.H))) { i++; continue; }
            table.RemoveChild(e.Node);
            existing.RemoveAt(i);
            changed = true;
        }

        if (changed)
        {
            var tmp = XmlPath + ".new";
            doc.Save(tmp);
            File.Move(tmp, XmlPath, overwrite: true);
        }
        return changed;
    }

    static void AddChild(XmlDocument doc, XmlNode parent, string name, string value)
    {
        var e = doc.CreateElement(name);
        e.InnerText = value;
        parent.AppendChild(e);
    }

    // ── 管理员小帮手（计划任务） ───────────────────────────────────────────

    static async Task RunHelperAsync(string verb)
    {
        var result = Path.Combine(ConfDir, "result.txt");
        var started = DateTime.UtcNow.AddSeconds(-1);
        File.WriteAllText(Path.Combine(ConfDir, "request.txt"), verb);
        using (var p = Process.Start(new ProcessStartInfo("schtasks.exe")
        {
            ArgumentList = { "/run", "/tn", TaskName },
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        })!)
        {
            await p.WaitForExitAsync();
            if (p.ExitCode != 0)
                throw new InvalidOperationException("找不到计划任务“" + TaskName + "”，请重新运行 tools\\VirtualDisplay\\install.ps1");
        }

        // 不多等：等的时候别人要开屏得排队（关屏时屏幕已经先从桌面拿掉了，小帮手慢一点也看不出来）
        const int wait = 30;
        var deadline = DateTime.UtcNow.AddSeconds(wait);
        while (DateTime.UtcNow < deadline)
        {
            await Task.Delay(200);
            var info = new FileInfo(result);
            if (!info.Exists || info.LastWriteTimeUtc < started) continue;
            string text;
            try { text = File.ReadAllText(result).Trim(); } catch (IOException) { continue; }
            if (text.StartsWith("ok")) return;
            throw new InvalidOperationException("虚拟屏幕：" + text);
        }
        throw new TimeoutException($"虚拟屏幕：管理员小帮手 {wait} 秒没回应");
    }

    // ── 找到虚拟屏幕、切换分辨率 ──────────────────────────────────────────

    static async Task<Screen> WaitForScreenAsync(TimeSpan timeout, Func<Screen, bool>? ok = null)
    {
        var deadline = DateTime.UtcNow + timeout;
        var nextAttach = DateTime.UtcNow;
        while (true)
        {
            var s = Find();
            if (s != null && (ok == null || ok(s))) return s;
            if (s == null && DateTime.UtcNow >= nextAttach && FindAdapter(attachedOnly: false) is { } detached)
            {
                // 驱动开着但 Windows 没把它加进桌面（比如以前被设成"仅在 1 上显示"），手动接上。
                // 驱动刚开时可能还接不上，每 3 秒试一次
                nextAttach = DateTime.UtcNow.AddSeconds(3);
                SetMode(detached, 1920, 1080);
            }
            if (DateTime.UtcNow > deadline)
                throw new TimeoutException("虚拟屏幕没有出现");
            await Task.Delay(250);
        }
    }

    /// <summary>
    /// 接在桌面上的真显示器（不含虚拟屏幕），比如 \\.\DISPLAY1。显示器断电 / 拔掉时它就不在这里了，
    /// 拿来看"电脑的显示器有没有变"
    /// </summary>
    public static string[] RealMonitors()
    {
        var list = new List<string>();
        for (int i = 0; i < 128; i++)
        {
            var dd = new DISPLAY_DEVICE { cb = Marshal.SizeOf<DISPLAY_DEVICE>() };
            if (!EnumDisplayDevicesW(null, i, ref dd, 0)) break;
            if ((dd.StateFlags & 1) == 0 || (dd.StateFlags & 8) != 0 || dd.DeviceString == AdapterName) continue; // 没接到桌面 / 镜像用的假设备 / 虚拟屏幕
            list.Add(dd.DeviceName);
        }
        list.Sort(StringComparer.OrdinalIgnoreCase);
        return list.ToArray();
    }

    public static Screen? Find()
    {
        var name = FindAdapter(attachedOnly: true);
        if (name == null) return null;
        var dm = NewDevMode();
        if (!EnumDisplaySettingsW(name, ENUM_CURRENT_SETTINGS, ref dm) || dm.dmPelsWidth == 0) return null;
        var hmon = FindMonitorHandle(name);
        if (hmon == IntPtr.Zero) return null;
        return new Screen(name, hmon, dm.dmPositionX, dm.dmPositionY, dm.dmPelsWidth, dm.dmPelsHeight);
    }

    static string? FindAdapter(bool attachedOnly)
    {
        for (int i = 0; i < 128; i++)
        {
            var dd = new DISPLAY_DEVICE { cb = Marshal.SizeOf<DISPLAY_DEVICE>() };
            if (!EnumDisplayDevicesW(null, i, ref dd, 0)) break;
            if (dd.DeviceString != AdapterName) continue;
            bool attached = (dd.StateFlags & 1) != 0;
            if (attached || !attachedOnly) return dd.DeviceName;
        }
        return null;
    }

    static IntPtr FindMonitorHandle(string deviceName)
    {
        IntPtr found = IntPtr.Zero;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) =>
        {
            var mi = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
            if (GetMonitorInfoW(h, ref mi) && mi.szDevice == deviceName) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }

    /// <summary>设分辨率。屏幕还没接到桌面时，把它放在所有屏幕的最右边</summary>
    static int SetMode(string device, int w, int h)
    {
        var dm = NewDevMode();
        bool attached = EnumDisplaySettingsW(device, ENUM_CURRENT_SETTINGS, ref dm) && dm.dmPelsWidth > 0;
        if (!attached)
        {
            dm = NewDevMode();
            dm.dmPositionX = RightmostEdge();
            dm.dmPositionY = 0;
        }
        dm.dmPelsWidth = w;
        dm.dmPelsHeight = h;
        dm.dmDisplayFrequency = 60;
        dm.dmDisplayOrientation = 0;
        if (attached && DisplayTopology.IsSolo)
        {
            // "只用虚拟屏"时：只临时改这块屏，不写系统设置（写了会把关掉的显示器又开回来）
            dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY | DM_DISPLAYORIENTATION;
            return ChangeDisplaySettingsExW(device, ref dm, IntPtr.Zero, 0, IntPtr.Zero);
        }
        dm.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY | DM_POSITION | DM_DISPLAYORIENTATION;
        int r = ChangeDisplaySettingsExW(device, ref dm, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
        if (r != 0) return r;
        return ChangeDisplaySettingsExW(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
    }

    static int RightmostEdge()
    {
        int right = 0;
        EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, (h, _, _, _) =>
        {
            var mi = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
            if (GetMonitorInfoW(h, ref mi)) right = Math.Max(right, mi.rcMonitor.Right);
            return true;
        }, IntPtr.Zero);
        return right;
    }

    /// <summary>虚拟屏幕刚被设成主屏：等它挪到 (0,0) 再拿新的位置和句柄（最多 3 秒）</summary>
    public static async Task<Screen> RefreshAfterPrimaryAsync(Screen old)
    {
        Screen now;
        try { now = await WaitForScreenAsync(TimeSpan.FromSeconds(3), s => s.X == 0 && s.Y == 0); }
        catch (TimeoutException) { return Find() ?? old; }
        // 换主屏后 Windows 还要一会儿才全部换好（任务栏搬家、屏幕句柄重建），这时马上抓屏会失败一次、
        // 画面卡一下。等位置和句柄连着 0.6 秒不变再开始（最多再等 2 秒）
        var deadline = DateTime.UtcNow.AddSeconds(2);
        var stable = 0;
        while (stable < 2 && DateTime.UtcNow < deadline)
        {
            await Task.Delay(300);
            var s = Find();
            if (s == null) continue;
            stable = s == now ? stable + 1 : 0;
            now = s;
        }
        return now;
    }

    /// <summary>主显示器的位置和大小（看"电脑主屏"时用来把手机上的点换算成屏幕坐标）</summary>
    public static Screen PrimaryScreen()
    {
        var h = MonitorFromPoint(new POINT(), 1 /* MONITOR_DEFAULTTOPRIMARY */);
        var mi = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
        GetMonitorInfoW(h, ref mi);
        var r = mi.rcMonitor;
        return new Screen(mi.szDevice, h, r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top);
    }

    // ── Win32 ───────────────────────────────────────────────────────────────

    internal const int ENUM_CURRENT_SETTINGS = -1;
    internal const int DM_POSITION = 0x20, DM_DISPLAYORIENTATION = 0x80, DM_PELSWIDTH = 0x80000, DM_PELSHEIGHT = 0x100000, DM_DISPLAYFREQUENCY = 0x400000;
    internal const int CDS_UPDATEREGISTRY = 0x1, CDS_NORESET = 0x10000000;

    internal static DEVMODE NewDevMode() => new() { dmSize = (short)Marshal.SizeOf<DEVMODE>() };

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    internal struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields;
        public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
    }

    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX
    {
        public int cbSize;
        public RECT rcMonitor, rcWork;
        public int dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }

    delegate bool MonitorEnumProc(IntPtr hMonitor, IntPtr hdc, IntPtr rect, IntPtr data);

    [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevicesW(string? device, int index, ref DISPLAY_DEVICE dd, int flags);
    [DllImport("user32", CharSet = CharSet.Unicode)] internal static extern bool EnumDisplaySettingsW(string device, int mode, ref DEVMODE dm);
    [DllImport("user32", CharSet = CharSet.Unicode)] internal static extern int ChangeDisplaySettingsExW(string device, ref DEVMODE dm, IntPtr hwnd, int flags, IntPtr param);
    [DllImport("user32", CharSet = CharSet.Unicode)] internal static extern int ChangeDisplaySettingsExW(string? device, IntPtr dm, IntPtr hwnd, int flags, IntPtr param);
    [DllImport("user32")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc proc, IntPtr data);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfoW(IntPtr hMonitor, ref MONITORINFOEX mi);
    [DllImport("user32")] static extern IntPtr MonitorFromPoint(POINT pt, int flags);
}
