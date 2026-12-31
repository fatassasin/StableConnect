using System.Runtime.InteropServices;
using System.Text;

namespace StableConnect.Remote;

/// <summary>
/// "窗口都挪到虚拟屏幕"：看虚拟屏幕时，把电脑上的窗口都挪到虚拟屏幕上（主屏、副屏都不动、不关），
/// 停止看之后把这些窗口放回原来的位置。
///
/// 为什么不再"关掉其他显示器"：关掉后 Windows 有时会自己把显示器开回来，
/// 显示器布局一变，抓屏就断了（手机上表现为时不时断线）。只挪窗口不动显示器，就没有这个问题。
///
/// 看的期间每秒检查一次：新打开的窗口、自己跑回主屏的窗口，也挪过去（同一个窗口老往回跑的话越挪越慢，免得和程序"打架"）；
/// 跑到屏幕外、比屏幕还大（标题栏点不到）的窗口摆回屏幕中间；最大化了却比屏幕还大的，按这块屏重新摆满。
/// 以管理员身份运行的程序（比如任务管理器）普通程序挪不动，会跳过。
/// </summary>
public static class WindowMover
{
    sealed class Moved
    {
        public required Spot Original; // 挪之前的位置（还原用）
        public int Count;              // 最近挪过几次
        public DateTime Last;          // 上次挪的时间
    }

    /// <summary>
    /// 窗口原来在哪。Base 是屏幕坐标，按"虚拟屏幕没当主屏"时的桌面算：虚拟屏幕当主屏时整个桌面会平移几千像素，
    /// 直接记当时的坐标，换主屏前后拿出来用就差了一整块屏。
    /// Max 是最大化时窗口实际占的地方（同样的算法，没最大化就是 null）：Base 是它缩小后的位置，可能还留在别的屏上，
    /// 光看 Base 会把主屏上最大化的窗口放到侧屏去
    /// </summary>
    sealed record Spot(WINDOWPLACEMENT Wp, RECT Base, RECT? Max);

    static readonly object Lock = new();
    static readonly Dictionary<IntPtr, Moved> moved = new();
    static IntPtr target;          // 虚拟屏幕（HMONITOR）
    static CancellationTokenSource? loop, restoreTimer;
    static readonly int ownPid = Environment.ProcessId;

    // 看完放回时有显示器不在（断电 / 拔掉了）：窗口原来在它上面的话放不回去，Windows 会把它们挤到别的屏上。
    // 记下原来的位置，那块显示器接回来后再放一次（一直等到它回来；"画面"页里的"显示器重新通电后窗口放回原处"关了就不等）
    static string[] monitorsAtStart = [];
    static readonly Dictionary<IntPtr, Spot> waiting = new();
    static string[] waitingFor = [];
    static bool watching;

    // 刚放回原处、还没核对过的窗口：放回之后主屏还要换回来、虚拟屏幕还要拿掉，Windows 和程序自己会再动窗口。
    // 等桌面定下来再核对一遍；这中间又进了画面，"原来的位置"就用这里记的，不用现在这个半路上的位置
    static readonly Dictionary<IntPtr, Spot> settling = new();
    static CancellationTokenSource? settle;

    // 虚拟屏幕上每个窗口上一秒在哪（在动就先不管），和已经摆过一次还是放不下的位置（程序不肯缩小，不反复摆）
    static readonly Dictionary<IntPtr, RECT> lastSeen = new(), gaveUp = new();
    static Action<string>? sessionLog;

    static string? device; // 正在看的是哪台设备（iPhone / iPad / 界面编辑器，开关按设备存）

    // 看画面时显示器断电 / 插拔：Windows 会重排桌面，虚拟屏幕上的窗口被挪、前后顺序也乱了。
    // 所以每秒记一次虚拟屏幕上的窗口（位置、是不是最大化、前后顺序、前台是谁）；显示器一变就不再更新（留着变之前的样子），
    // 重新设好主屏后照着它放回去
    sealed record Kept(IntPtr H, RECT Rect, bool Max);
    static List<Kept> layout = [];
    static IntPtr layoutFg;
    static string[]? layoutMonitors;
    static DateTime frozenAt; // 显示器变了的时间；default = 没在等
    static Action<string>? waitLog;

    public static bool Active { get { lock (Lock) return loop != null; } }

    /// <summary>开始（或换一块目标屏幕）：现有窗口马上挪过去，之后每秒检查新窗口</summary>
    public static void Start(IntPtr monitor, string? dev, Action<string> log)
    {
        device = dev;
        CancelRestore();
        Interlocked.Exchange(ref settle, null)?.Cancel();
        int n;
        string from;
        lock (Lock)
        {
            // 刚开始看：记下电脑现在接着哪些显示器（上次还有窗口等着显示器回来的话，按那时候的算）
            if (loop == null && moved.Count == 0) monitorsAtStart = waiting.Count > 0 ? waitingFor : VirtualDisplay.RealMonitors();
            target = monitor;
            sessionLog = log;
            lastSeen.Clear();
            gaveUp.Clear();
            n = SweepLocked();
            from = moved.Count == 0 ? "" : "，原来在：" + string.Join("、", moved.Select(x => Describe(x.Key, x.Value.Original)));
            settling.Clear();
            if (loop == null)
            {
                var cts = new CancellationTokenSource();
                loop = cts;
                _ = Task.Run(async () =>
                {
                    while (!cts.IsCancellationRequested)
                    {
                        try { await Task.Delay(1000, cts.Token); } catch { return; }
                        lock (Lock)
                        {
                            if (cts.IsCancellationRequested) return;
                            try
                            {
                                if (!LayoutFrozenLocked())
                                {
                                    SweepLocked();
                                    BringBackLostLocked();
                                    RememberLayoutLocked();
                                }
                            }
                            catch { }
                        }
                    }
                });
            }
        }
        log($"窗口：挪了 {n} 个到虚拟屏幕（显示器都不动）{from}");
    }

    /// <summary>过一会儿再放回去（这几秒内重连就接着用，窗口不用来回挪）</summary>
    public static void ScheduleRestore(TimeSpan delay, Action<string> log)
    {
        lock (Lock) if (loop == null && moved.Count == 0) return;
        var cts = new CancellationTokenSource();
        Interlocked.Exchange(ref restoreTimer, cts)?.Cancel();
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(delay, cts.Token); } catch { return; }
            if (!cts.IsCancellationRequested) RestoreNow(log);
        });
    }

    /// <summary>停止检查，把挪过的窗口放回原处</summary>
    public static void RestoreNow(Action<string> log)
    {
        CancelRestore();
        int n = 0;
        lock (Lock)
        {
            loop?.Cancel();
            loop = null;
            if (moved.Count == 0) return;
            // 从下往上放，最后放的是最上面的窗口，前后顺序和原来一样
            var order = ZOrder().Where(moved.ContainsKey).Reverse().ToList();
            foreach (var h in order)
            {
                var m = moved[h];
                if (!IsWindow(h)) continue;
                // 位置用原来的；最小化/最大化用现在的（看的时候最小化了的，放回去还是最小化）
                if (PutBack(h, m.Original)) n++;
            }
            var missing = monitorsAtStart.Except(VirtualDisplay.RealMonitors(), StringComparer.OrdinalIgnoreCase).Any();
            if (missing && WindowOrder.MonitorBackEnabled(device))
            {
                foreach (var (h, m) in moved)
                    if (IsWindow(h)) waiting[h] = m.Original;
                waitingFor = monitorsAtStart;
                waitLog = log;
                if (!watching)
                {
                    watching = true;
                    Microsoft.Win32.SystemEvents.DisplaySettingsChanged += OnDisplayChanged;
                }
            }
            else if (!missing)
            {
                settling.Clear();
                foreach (var (h, m) in moved) settling[h] = m.Original;
                StartSettleLocked(log);
            }
            moved.Clear();
            layout = [];
            layoutMonitors = null;
            frozenAt = default;
        }
        log($"窗口：放回原处 {n} 个");
        if (waiting.Count > 0) log("窗口：有显示器不在（断电或拔掉了），等它接回来再把窗口放回原处");
    }

    /// <summary>显示器刚变过、还没放回（这时不挪窗口、不更新记下的样子）；等了 15 秒还没人来放就算了</summary>
    static bool LayoutFrozenLocked()
    {
        var now = VirtualDisplay.RealMonitors();
        if (frozenAt != default)
        {
            if (DateTime.UtcNow - frozenAt < TimeSpan.FromSeconds(15)) return true;
            frozenAt = default;
            layoutMonitors = now;
            return false;
        }
        if (layoutMonitors != null && !now.SequenceEqual(layoutMonitors, StringComparer.OrdinalIgnoreCase))
        {
            frozenAt = DateTime.UtcNow;
            return true;
        }
        layoutMonitors = now;
        return false;
    }

    static void RememberLayoutLocked()
    {
        if (target == IntPtr.Zero) return;
        var list = new List<Kept>();
        foreach (var h in ZOrder())
        {
            if (!IsCandidate(h) || IsIconic(h) || MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST) != target) continue;
            if (GetWindowRect(h, out var r)) list.Add(new Kept(h, r, IsZoomed(h)));
        }
        layout = list;
        layoutFg = GetForegroundWindow();
    }

    /// <summary>
    /// 显示器断电 / 插拔、重新设好主屏之后调用：虚拟屏幕上的窗口放回显示器变之前的位置和前后顺序，原来的前台窗口放回前台
    /// </summary>
    public static void RestoreLayout(Action<string> log)
    {
        int n = 0;
        IntPtr fg;
        lock (Lock)
        {
            if (frozenAt == default) return;
            frozenAt = default;
            layoutMonitors = VirtualDisplay.RealMonitors();
            var work = WorkArea(target);
            // 从下往上放，每个都放到最上面，放完前后顺序就和原来一样
            for (int i = layout.Count - 1; i >= 0; i--)
            {
                var k = layout[i];
                if (!IsWindow(k.H) || IsIconic(k.H)) continue;
                if (k.Max)
                {
                    if (MonitorFromWindow(k.H, MONITOR_DEFAULTTONEAREST) != target && work.Width > 0)
                        SetWindowPos(k.H, IntPtr.Zero, work.Left, work.Top, work.Width, work.Height, SWP_NOACTIVATE);
                    else
                        SetWindowPos(k.H, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
                }
                else
                {
                    var r = k.Rect;
                    SetWindowPos(k.H, IntPtr.Zero, r.Left, r.Top, r.Width, r.Height, SWP_NOACTIVATE);
                    // 缩放不一样的屏之间挪过时程序会自己改大小：再摆一次
                    if (GetWindowRect(k.H, out var now) && (now.Left != r.Left || now.Top != r.Top || now.Width != r.Width || now.Height != r.Height))
                        SetWindowPos(k.H, IntPtr.Zero, r.Left, r.Top, r.Width, r.Height, SWP_NOZORDER | SWP_NOACTIVATE);
                }
                n++;
            }
            fg = layoutFg;
        }
        if (fg != IntPtr.Zero && IsWindow(fg) && !IsIconic(fg)) WindowOrder.BringToFront(fg);
        log($"窗口：虚拟屏幕上的 {n} 个窗口放回显示器变之前的位置和前后顺序");
    }

    /// <summary>显示设置变了：等着的显示器都接回来了，就把窗口放回看画面之前的位置</summary>
    static void OnDisplayChanged(object? sender, EventArgs e)
    {
        _ = Task.Run(async () =>
        {
            await Task.Delay(3000); // 显示器刚接回来，等 Windows 把桌面排好
            int n = 0;
            Action<string>? log;
            lock (Lock)
            {
                log = waitLog;
                // 关掉的窗口不用等了；都关掉了就不用再看
                foreach (var dead in waiting.Keys.Where(k => !IsWindow(k)).ToList()) waiting.Remove(dead);
                if (waiting.Count == 0) { StopWatchingLocked(); return; }
                if (loop != null) return; // 正在看画面：看完放回时会用这些原来的位置
                if (waitingFor.Except(VirtualDisplay.RealMonitors(), StringComparer.OrdinalIgnoreCase).Any()) return;
                foreach (var h in ZOrder().Where(waiting.ContainsKey).Reverse().ToList())
                {
                    if (PutBack(h, waiting[h])) n++;
                }
                waiting.Clear();
                StopWatchingLocked();
            }
            log?.Invoke($"窗口：显示器接回来了，放回原处 {n} 个");
        });
    }

    static void StopWatchingLocked()
    {
        if (!watching) return;
        watching = false;
        Microsoft.Win32.SystemEvents.DisplaySettingsChanged -= OnDisplayChanged;
    }

    static void CancelRestore() => Interlocked.Exchange(ref restoreTimer, null)?.Cancel();

    /// <summary>把不在虚拟屏幕上的窗口挪过去，返回这次挪了几个</summary>
    static int SweepLocked()
    {
        if (target == IntPtr.Zero) return 0;
        var dst = WorkArea(target);
        if (dst.Width <= 0) return 0;
        int n = 0;
        // 从下往上挪，最后挪的是最上面的窗口，挪完前后顺序不变
        foreach (var h in ZOrder().Reverse())
        {
            if (!IsCandidate(h)) continue;
            if (MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST) == target) continue;
            var now = DateTime.UtcNow;
            if (moved.TryGetValue(h, out var m))
            {
                if (now - m.Last > TimeSpan.FromMinutes(5)) m.Count = 0;
                // 头 3 次马上挪，之后每次多等一倍（10、20、40 秒……最多 2 分钟）；正在用的（前台）窗口最多等 3 秒
                double wait = m.Count < 3 ? 0 : h == GetForegroundWindow() ? 3 : Math.Min(120, 10 * Math.Pow(2, Math.Min(m.Count - 3, 4)));
                if (now - m.Last < TimeSpan.FromSeconds(wait)) continue;
            }
            var wp = Placement(h);
            if (wp == null) continue;
            // 上次看完还在等显示器回来、或者刚放回还没核对的窗口：原来的位置用那时记下的（不是现在被挤过去的位置）
            bool again = m != null;
            if (m == null) moved[h] = m = new Moved { Original = waiting.Remove(h, out var old) || settling.Remove(h, out old) ? old : SpotOf(h, wp.Value) };
            m.Count++;
            m.Last = now;
            if (!MoveTo(h, wp.Value, dst)) continue;
            n++;
            if (again) sessionLog?.Invoke($"窗口：{ProcessName(h)} 又跑到别的屏上了，挪回虚拟屏幕（第 {m.Count} 次）");
        }
        // 已经关掉的窗口不用记了
        foreach (var dead in moved.Keys.Where(k => !IsWindow(k)).ToList()) moved.Remove(dead);
        return n;
    }

    static Spot SpotOf(IntPtr h, WINDOWPLACEMENT wp)
    {
        var off = WorkspaceOffset(h);
        var sh = DisplayTopology.Shift;
        RECT? max = IsZoomed(h) && GetWindowRect(h, out var r) ? r.Offset(sh.X, sh.Y) : null;
        return new Spot(wp, wp.rcNormalPosition.Offset(off.X + sh.X, off.Y + sh.Y), max);
    }

    /// <summary>放回原来的位置；最小化/最大化用现在的（看的时候最小化了的，放回去还是最小化）</summary>
    static bool PutBack(IntPtr h, Spot s)
    {
        var (normal, monitor) = Want(h, s);
        return Place(h, s.Wp, normal, monitor);
    }

    /// <summary>窗口该回到的普通位置（屏幕坐标）和哪块屏</summary>
    static (RECT Normal, IntPtr Monitor) Want(IntPtr h, Spot s)
    {
        var sh = DisplayTopology.Shift;
        var normal = s.Base.Offset(-sh.X, -sh.Y);
        var own = MonitorFromRect(ref normal, MONITOR_DEFAULTTONEAREST);
        if (s.Max is not { } max) return (normal, own);
        max = max.Offset(-sh.X, -sh.Y);
        var monitor = MonitorFromRect(ref max, MONITOR_DEFAULTTONEAREST);
        // 看的时候缩小了：缩小后的位置在别的屏上的话，换算到它原来最大化的那块屏
        if (monitor != own && !IsZoomed(h) && !IsIconic(h)) normal = Fit(normal, WorkArea(own), WorkArea(monitor));
        return (normal, monitor);
    }

    /// <summary>在哪块屏（写运行记录用）：DISPLAY2 写成"屏 2"</summary>
    static string ScreenName(IntPtr monitor)
    {
        var mi = new MONITORINFOEX { cbSize = Marshal.SizeOf<MONITORINFOEX>() };
        if (!GetMonitorInfoEx(monitor, ref mi)) return "?";
        var n = mi.szDevice.LastIndexOf("DISPLAY", StringComparison.OrdinalIgnoreCase);
        return n < 0 ? mi.szDevice : "屏 " + mi.szDevice[(n + 7)..];
    }

    static string Describe(IntPtr h, Spot s) =>
        $"{ProcessName(h)} {ScreenName(Want(h, s).Monitor)}{(s.Max != null ? "最大化" : "")}";

    /// <summary>放回之后：等主屏换回来、虚拟屏幕拿掉、桌面定下来，再核对两遍，歪了的重新放</summary>
    static void StartSettleLocked(Action<string> log)
    {
        var cts = new CancellationTokenSource();
        Interlocked.Exchange(ref settle, cts)?.Cancel();
        _ = Task.Run(async () =>
        {
            try
            {
                for (int i = 0; i < 80 && (DisplayTopology.IsSolo || VirtualDisplay.Find() != null); i++) await Task.Delay(500, cts.Token);
                for (int round = 0; round < 2; round++)
                {
                    await Task.Delay(1500, cts.Token);
                    var fixedNames = new List<string>();
                    lock (Lock)
                    {
                        if (cts.IsCancellationRequested) return;
                        foreach (var h in ZOrder().Where(settling.ContainsKey).Reverse().ToList())
                        {
                            if (IsWindowVisible(h) && !InPlace(h, settling[h]) && PutBack(h, settling[h])) fixedNames.Add(Describe(h, settling[h]));
                        }
                        if (round == 1) settling.Clear();
                    }
                    if (fixedNames.Count > 0) log($"窗口：桌面定下来后有 {fixedNames.Count} 个不在原处，重新放好（{string.Join("、", fixedNames)}）");
                }
            }
            catch (OperationCanceledException) { }
        });
    }

    static bool InPlace(IntPtr h, Spot s)
    {
        if (Placement(h) is not { } wp) return true;
        var (want, monitor) = Want(h, s);
        if (IsZoomed(h)) return MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST) == monitor;
        var off = WorkspaceOffset(h);
        var now = wp.rcNormalPosition.Offset(off.X, off.Y);
        return Math.Abs(now.Left - want.Left) <= 2 && Math.Abs(now.Top - want.Top) <= 2
            && Math.Abs(now.Width - want.Width) <= 2 && Math.Abs(now.Height - want.Height) <= 2;
    }

    /// <summary>
    /// 虚拟屏幕上标题栏在屏幕外、比屏幕还大、或者几乎整个在屏幕外的窗口，缩到放得下、摆到中间。
    /// 换主屏、换缩放时程序会按自己的算法改大小和位置，有的就跑到点不着的地方了。
    /// 最小化的改它"点开后在哪"；最大化的只管比屏幕还大的（藏着时屏幕换小了，再打开还是原来那么大，右上角的叉在屏幕外面）；
    /// 正在动的（上一秒不在这里）、正按着鼠标的先不管
    /// </summary>
    static void BringBackLostLocked()
    {
        if (target == IntPtr.Zero || GetAsyncKeyState(VK_LBUTTON) < 0) return;
        var mi = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
        if (!GetMonitorInfo(target, ref mi)) return;
        foreach (var h in ZOrder())
        {
            if (!IsCandidate(h) || MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST) != target) continue;
            if (Placement(h) is not { } wp) continue;
            var off = WorkspaceOffset(h);
            RECT r = wp.rcNormalPosition.Offset(off.X, off.Y);
            if (!IsIconic(h) && !GetWindowRect(h, out r)) continue;
            bool still = lastSeen.TryGetValue(h, out var before) && before.Equals(r);
            lastSeen[h] = r;
            if (!still || (gaveUp.TryGetValue(h, out var g) && g.Equals(r))) continue;
            long style = GetWindowLongPtr(h, GWL_STYLE).ToInt64();
            if (IsZoomed(h))
            {
                if (!Oversized(r, mi.rcMonitor)) continue;
                var full = (style & (WS_CAPTION | WS_THICKFRAME)) == 0 ? mi.rcMonitor : mi.rcWork; // 没有边框的是全屏
                SetWindowPos(h, IntPtr.Zero, full.Left, full.Top, full.Width, full.Height, SWP_NOZORDER | SWP_NOACTIVATE);
                GetWindowRect(h, out var filled);
                lastSeen[h] = filled;
                if (Oversized(filled, mi.rcMonitor)) gaveUp[h] = filled;
                sessionLog?.Invoke($"窗口：{ProcessName(h)} 最大化后比屏幕还大（{r.Width}×{r.Height}），摆成 {filled.Width}×{filled.Height}");
                continue;
            }
            bool framed = (style & (WS_CAPTION | WS_THICKFRAME)) == (WS_CAPTION | WS_THICKFRAME);
            if (FitInto(r, mi.rcMonitor, mi.rcWork, framed) is not { } fit) continue;
            bool ok = Place(h, wp, fit);
            var after = r;
            if (IsIconic(h)) after = fit;
            else GetWindowRect(h, out after);
            lastSeen[h] = after;
            if (FitInto(after, mi.rcMonitor, mi.rcWork, framed) != null) gaveUp[h] = after;
            if (ok) sessionLog?.Invoke($"窗口：{ProcessName(h)} 在屏幕上点不着（{r.Left},{r.Top} {r.Width}×{r.Height}），摆到中间 {after.Width}×{after.Height}");
        }
        foreach (var dead in lastSeen.Keys.Where(k => !IsWindow(k)).ToList()) { lastSeen.Remove(dead); gaveUp.Remove(dead); }
    }

    /// <summary>最大化的窗口本来就比屏幕大一圈（看不见的边框，200% 缩放时每边十几个像素），大出更多才算</summary>
    static bool Oversized(RECT r, RECT monitor) => r.Width > monitor.Width + 80 || r.Height > monitor.Height + 80;

    /// <summary>
    /// 窗口 r 在这块屏上能不能正常点到：能就返回 null，不能就返回缩到放得下、居中的位置。
    /// framed = 有标题栏和可拖的边框；没有边框又铺满整块屏的是全屏（看视频、游戏），不动
    /// </summary>
    internal static RECT? FitInto(RECT r, RECT monitor, RECT work, bool framed)
    {
        if (r.Width <= 0 || r.Height <= 0 || work.Width <= 0 || work.Height <= 0) return null;
        const int Edge = 16; // Windows 窗口四周有一圈看不见的边框，贴边时会伸出去十来个像素
        bool covers = r.Left <= monitor.Left && r.Top <= monitor.Top && r.Right >= monitor.Right && r.Bottom >= monitor.Bottom;
        if (covers && !framed) return null;
        int seen = Math.Min(r.Right, work.Right) - Math.Max(r.Left, work.Left);
        bool reachable = r.Top >= work.Top - Edge && r.Top <= work.Bottom - 40 && seen >= Math.Min(r.Width, 160);
        bool tooBig = r.Width > work.Width + 2 * Edge || r.Height > work.Height + 2 * Edge;
        if (reachable && !tooBig) return null;
        int w = r.Width > work.Width ? work.Width * 92 / 100 : r.Width;
        int h = r.Height > work.Height - 40 ? work.Height * 92 / 100 : r.Height;
        int x = work.Left + (work.Width - w) / 2, y = work.Top + (work.Height - h) / 2;
        return new RECT { Left = x, Top = y, Right = x + w, Bottom = y + h };
    }

    internal static string ProcessName(IntPtr h)
    {
        GetWindowThreadProcessId(h, out uint pid);
        try { using var p = System.Diagnostics.Process.GetProcessById((int)pid); return p.ProcessName; }
        catch { return "?"; }
    }

    static bool MoveTo(IntPtr h, WINDOWPLACEMENT wp, RECT dst)
    {
        // WINDOWPLACEMENT 里的坐标是"工作区坐标"（以主屏去掉任务栏后的左上角为原点），先换成屏幕坐标
        var off = WorkspaceOffset(h);
        var normal = wp.rcNormalPosition.Offset(off.X, off.Y);
        return Place(h, wp, Fit(normal, WorkArea(MonitorFromRect(ref normal, MONITOR_DEFAULTTONEAREST)), dst));
    }

    /// <summary>换到另一块屏上：大小不超过它，位置按在原屏幕上的相对位置放</summary>
    static RECT Fit(RECT normal, RECT src, RECT dst)
    {
        int w = Math.Min(normal.Width, dst.Width), hgt = Math.Min(normal.Height, dst.Height);
        static double Frac(int pos, int lo, int span, int size) =>
            span > size ? Math.Clamp((pos - lo) / (double)(span - size), 0, 1) : 0.5;
        int x = dst.Left + (int)Math.Round(Frac(normal.Left, src.Left, src.Width, normal.Width) * (dst.Width - w));
        int y = dst.Top + (int)Math.Round(Frac(normal.Top, src.Top, src.Height, normal.Height) * (dst.Height - hgt));
        return new RECT { Left = x, Top = y, Right = x + w, Bottom = y + hgt };
    }

    /// <summary>
    /// 把窗口的"普通大小时的位置"设成 normal（屏幕坐标），保持它现在是最小化 / 最大化 / 普通的状态，
    /// 而且不抢焦点、不改变前后顺序。最大化的摆满 monitor 那块屏（不给就是 normal 所在的）
    /// </summary>
    static bool Place(IntPtr h, WINDOWPLACEMENT wp, RECT normal, IntPtr monitor = default)
    {
        // 看画面时被关掉、只是藏起来了的窗口（比如关到托盘的 Claude）不碰：
        // 改它的位置会顺带把它重新显示出来，变成一个点不动的空窗口
        if (!IsWindowVisible(h) || HiddenGuard.IsGhost(h)) return false;
        var off = WorkspaceOffset(h);
        wp.length = Marshal.SizeOf<WINDOWPLACEMENT>();
        wp.rcNormalPosition = normal.Offset(-off.X, -off.Y);
        if (IsIconic(h))
        {
            // 最小化的：只改"还原后在哪"，不弹出来
            wp.showCmd = SW_SHOWMINNOACTIVE;
            return SetWindowPlacement(h, ref wp);
        }
        if (IsZoomed(h))
        {
            // 最大化的：先改还原位置（SW_SHOWNA = 保持现在的状态、不激活），再把它摆满该在的那块屏
            wp.showCmd = SW_SHOWNA;
            SetWindowPlacement(h, ref wp);
            var mon = monitor != IntPtr.Zero ? monitor : MonitorFromRect(ref normal, MONITOR_DEFAULTTONEAREST);
            var work = WorkArea(mon);
            if (MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST) == mon && !(GetWindowRect(h, out var big) && Oversized(big, work))) return true;
            return SetWindowPos(h, IntPtr.Zero, work.Left, work.Top, work.Width, work.Height, SWP_NOZORDER | SWP_NOACTIVATE);
        }
        if (!SetWindowPos(h, IntPtr.Zero, normal.Left, normal.Top, normal.Width, normal.Height, SWP_NOZORDER | SWP_NOACTIVATE))
            return false;
        // 两块屏缩放不一样时，窗口挪过去后程序会按新屏幕的缩放自己改大小（位置/大小就歪了）；
        // 这时它已经在新屏幕上了，再摆一次就准了
        if (GetWindowRect(h, out var now) &&
            (now.Left != normal.Left || now.Top != normal.Top || now.Width != normal.Width || now.Height != normal.Height))
            SetWindowPos(h, IntPtr.Zero, normal.Left, normal.Top, normal.Width, normal.Height, SWP_NOZORDER | SWP_NOACTIVATE);
        return true;
    }

    /// <summary>只给测试用：只挪这些窗口</summary>
    internal static Func<IntPtr, bool>? OnlyForTest { get; set; }

    /// <summary>要不要挪：用户能看到的普通程序窗口（不挪桌面、任务栏、弹出菜单、隐藏窗口、其他虚拟桌面上的窗口）</summary>
    internal static bool IsCandidate(IntPtr h)
    {
        if (OnlyForTest != null && !OnlyForTest(h)) return false;
        if (!IsWindowVisible(h) || HiddenGuard.IsGhost(h)) return false;
        if (GetWindow(h, GW_OWNER) != IntPtr.Zero) return false;
        long ex = GetWindowLongPtr(h, GWL_EXSTYLE).ToInt64();
        if ((ex & WS_EX_TOOLWINDOW) != 0 && (ex & WS_EX_APPWINDOW) == 0) return false;
        if ((ex & WS_EX_NOACTIVATE) != 0) return false;
        if (GetWindowTextLength(h) == 0) return false;
        if (DwmGetWindowAttribute(h, DWMWA_CLOAKED, out int cloaked, sizeof(int)) == 0 && cloaked != 0) return false;
        GetWindowThreadProcessId(h, out uint pid);
        if (pid == ownPid && OnlyForTest == null) return false;
        var cls = new StringBuilder(64);
        GetClassName(h, cls, cls.Capacity);
        return cls.ToString() is not ("Progman" or "WorkerW" or "Shell_TrayWnd" or "Shell_SecondaryTrayWnd");
    }

    internal static bool IsTaskbar(IntPtr h)
    {
        var cls = new StringBuilder(64);
        GetClassName(h, cls, cls.Capacity);
        return cls.ToString() is "Shell_TrayWnd" or "Shell_SecondaryTrayWnd";
    }

    /// <summary>所有顶层窗口，从最上面到最下面</summary>
    internal static IEnumerable<IntPtr> ZOrder()
    {
        var list = new List<IntPtr>();
        EnumWindows((h, _) => { list.Add(h); return true; }, IntPtr.Zero);
        return list;
    }

    static WINDOWPLACEMENT? Placement(IntPtr h)
    {
        var wp = new WINDOWPLACEMENT { length = Marshal.SizeOf<WINDOWPLACEMENT>() };
        return GetWindowPlacement(h, ref wp) ? wp : null;
    }

    static (int X, int Y) WorkspaceOffset(IntPtr h)
    {
        long ex = GetWindowLongPtr(h, GWL_EXSTYLE).ToInt64();
        if ((ex & WS_EX_TOOLWINDOW) != 0) return (0, 0); // 工具窗口用的就是屏幕坐标
        var primary = WorkArea(MonitorFromPoint(default, MONITOR_DEFAULTTOPRIMARY));
        return (primary.Left, primary.Top);
    }

    static RECT WorkArea(IntPtr monitor)
    {
        var mi = new MONITORINFO { cbSize = Marshal.SizeOf<MONITORINFO>() };
        return GetMonitorInfo(monitor, ref mi) ? mi.rcWork : default;
    }

    // ── Windows 接口 ──────────────────────────────────────────────
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT
    {
        public int Left, Top, Right, Bottom;
        public readonly int Width => Right - Left;
        public readonly int Height => Bottom - Top;
        public readonly RECT Offset(int dx, int dy) => new() { Left = Left + dx, Top = Top + dy, Right = Right + dx, Bottom = Bottom + dy };
    }

    [StructLayout(LayoutKind.Sequential)]
    public struct POINT { public int X, Y; }

    [StructLayout(LayoutKind.Sequential)]
    public struct WINDOWPLACEMENT
    {
        public int length, flags, showCmd;
        public POINT ptMinPosition, ptMaxPosition;
        public RECT rcNormalPosition;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct MONITORINFO { public int cbSize; public RECT rcMonitor, rcWork; public uint dwFlags; }

    delegate bool EnumWindowsProc(IntPtr h, IntPtr lParam);

    const int SW_SHOWMINNOACTIVE = 7, SW_SHOWNA = 8;
    const uint GW_OWNER = 4, MONITOR_DEFAULTTOPRIMARY = 1, MONITOR_DEFAULTTONEAREST = 2;
    const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10;
    const int GWL_EXSTYLE = -20, GWL_STYLE = -16, DWMWA_CLOAKED = 14, VK_LBUTTON = 1;
    const long WS_CAPTION = 0xC00000, WS_THICKFRAME = 0x40000;
    const long WS_EX_TOOLWINDOW = 0x80, WS_EX_APPWINDOW = 0x40000, WS_EX_NOACTIVATE = 0x8000000;

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern IntPtr GetWindowLongPtr(IntPtr h, int index);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int max);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool GetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
    [DllImport("user32.dll")] static extern bool SetWindowPlacement(IntPtr h, ref WINDOWPLACEMENT wp);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint flags);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromRect(ref RECT r, uint flags);
    [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(POINT p, uint flags);
    [DllImport("user32.dll")] static extern bool GetMonitorInfo(IntPtr m, ref MONITORINFO mi);
    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW")] static extern bool GetMonitorInfoEx(IntPtr m, ref MONITORINFOEX mi);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct MONITORINFOEX
    {
        public int cbSize;
        public RECT rcMonitor, rcWork;
        public uint dwFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice;
    }
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int value, int size);
}
