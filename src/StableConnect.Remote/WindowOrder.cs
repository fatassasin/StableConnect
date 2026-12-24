using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows.Automation;

namespace StableConnect.Remote;

/// <summary>
/// 窗口叠放顺序：手机"画面"页里排好一串程序（越上面越在最前），存在 data\prefs-winorder-设备.json（每种设备各一份，见 DevicePrefs）：
///   {"order": ["chrome#某个网页", "Code", ...], "tabs": {"chrome#某个网页": ["标签页1", "标签页2"]}}
/// 普通程序一个程序一条（程序名，不带 .exe）；浏览器（Chrome、Edge…）每个窗口单独一条，
/// "程序名#当时的网页标题"，用窗口里有哪些标签页来认（切了标签页、换了网页也认得出来，只要还有一个标签页对得上）。
/// 每次进入实时画面时，按这个顺序把这些窗口叠好（只改前后，不挪位置、不抢焦点、不切标签页）；
/// 列表里没有的不动。
/// "free" 是勾了"不改变"的几条：它们占着列表里自己的那几个位置，但谁在前谁在后不动，按上次用的来
/// （比如 ST 和 Claude 都勾上、YouTube 排最后：YouTube 总在最底下，ST 和 Claude 谁在上面看上次用的是谁）。
/// </summary>
public static class WindowOrder
{
    /// <param name="App">保存顺序时用的名字：普通程序 = 程序名；浏览器窗口 = "程序名#网页标题"</param>
    /// <param name="Tabs">浏览器窗口里的标签页标题（别的程序是 null）</param>
    public sealed record AppWindow(string App, string Name, string Title, int Count, string[]? Tabs = null);

    /// <summary>这些程序每个窗口单独一条，用标签页来认</summary>
    static readonly HashSet<string> Browsers = new(StringComparer.OrdinalIgnoreCase)
        { "chrome", "msedge", "brave", "vivaldi", "opera", "firefox" };

    /// <summary>这台设备的窗口设置文件（phone / ipad / pc 各一份）</summary>
    static string PrefsPath(string? dev) => DevicePrefs.ReadPath("winorder", dev);

    /// <summary>现在开着的程序窗口（普通程序按程序归在一起，浏览器每个窗口一条），从最前到最后</summary>
    public static List<AppWindow> List()
    {
        var result = new List<AppWindow>();
        var index = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var h in WindowMover.ZOrder())
        {
            if (!WindowMover.IsCandidate(h)) continue;
            var (app, name) = AppOf(h);
            if (app == null) continue;
            if (Browsers.Contains(app))
            {
                var tabs = Tabs(h);
                var label = PageTitle(Title(h), tabs);
                var key = $"{app}#{label}";
                for (int k = 2; index.ContainsKey(key); k++) key = $"{app}#{label} ({k})";
                index[key] = result.Count;
                result.Add(new AppWindow(key, name, label, 1, tabs));
                continue;
            }
            if (index.TryGetValue(app, out int i)) { result[i] = result[i] with { Count = result[i].Count + 1 }; continue; }
            index[app] = result.Count;
            result.Add(new AppWindow(app, name, Title(h), 1));
        }
        return result;
    }

    // ── 退出实时画面后，前后顺序放回进画面前的样子 ──────────────────────────
    // 开关存在 prefs-winorder-设备.json 的 "restore"（手机"画面"页里，默认开）。
    // 位置由 WindowMover 放回；这里管前后顺序和前台窗口，只管还开着的窗口。

    sealed record Snapshot(List<IntPtr> Order, IntPtr Foreground, string? Device);
    static readonly object snapLock = new();
    static Snapshot? remembered;
    static object? snapOwner;              // 哪一次实时画面在用这份记录（换了新连接，旧的就不放回了）
    static CancellationTokenSource? snapTimer;

    // 上次退出实时画面时的前后顺序（Live）和放回后的顺序（After）。"不改变"的窗口按"上次用的"来：
    // 退出后电脑上没再动过它们（还是 After 的样子），就接着用 Live；动过就按电脑上现在的
    static (List<IntPtr> Live, List<IntPtr> After)? lastSession;

    /// <summary>进入实时画面、动窗口之前记下现在的前后顺序。几秒内重连（上次的还没放回）就接着用上次进画面前的</summary>
    public static void Remember(object owner, string? dev, Action<string> log)
    {
        lock (snapLock)
        {
            Interlocked.Exchange(ref snapTimer, null)?.Cancel();
            snapOwner = owner;
            if (remembered != null) return;
            var order = WindowMover.ZOrder().Where(WindowMover.IsCandidate).ToList();
            remembered = new Snapshot(order, GetForegroundWindow(), dev);
            log($"窗口：记下进画面前的前后顺序（{order.Count} 个窗口）");
        }
    }

    /// <summary>过一会儿再放回（这几秒内重连就接着用）。owner 不是现在这一次实时画面就不管</summary>
    public static void ScheduleRestore(object owner, TimeSpan delay, Action<string> log)
    {
        var cts = new CancellationTokenSource();
        lock (snapLock)
        {
            if (remembered == null || !ReferenceEquals(owner, snapOwner)) return;
            Interlocked.Exchange(ref snapTimer, cts)?.Cancel();
        }
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(delay, cts.Token); } catch { return; }
            if (!cts.IsCancellationRequested) RestoreNow(owner, log);
        });
    }

    /// <summary>把前后顺序、前台窗口放回进画面前的样子（关掉了的窗口不管）。owner = null：不管是哪一次，都放回（遥控器退出时）</summary>
    public static void RestoreNow(object? owner, Action<string> log)
    {
        Snapshot? s;
        lock (snapLock)
        {
            if (owner != null && !ReferenceEquals(owner, snapOwner)) return;
            Interlocked.Exchange(ref snapTimer, null)?.Cancel();
            s = remembered;
            remembered = null;
            snapOwner = null;
        }
        if (s == null) return;
        if (!RestoreEnabled(s.Device))
        {
            log("窗口：前后顺序保持实时画面里的样子（\"退出后窗口放回原样\"关着）");
            return;
        }
        try
        {
            var alive = s.Order.Where(h => IsWindow(h) && WindowMover.IsCandidate(h)).ToList();
            var live = WindowMover.ZOrder().Where(WindowMover.IsCandidate).ToList();
            // 原来的前台窗口先设成前台：Windows 不让后台程序把窗口压到前台窗口上面，
            // 先换好前台，剩下的从最下面开始一个个放到最上（都在它下面），最后再把它提到最上
            var fg = s.Foreground;
            bool fgOk = fg != IntPtr.Zero && IsWindow(fg) && !IsIconic(fg) && WindowMover.IsCandidate(fg);
            if (fgOk) BringToFront(fg);
            int n = 0;
            for (int i = alive.Count - 1; i >= 0; i--)
            {
                if (fgOk && alive[i] == fg) continue;
                if (SetWindowPos(alive[i], IntPtr.Zero /* HWND_TOP */, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER)) n++;
            }
            if (fgOk) SetWindowPos(fg, IntPtr.Zero, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER);
            var after = WindowMover.ZOrder().Where(WindowMover.IsCandidate).ToList();
            lock (snapLock) lastSession = (live, after);
            int gone = s.Order.Count - alive.Count;
            log($"窗口：前后顺序放回进画面前的样子（{n + (fgOk ? 1 : 0)} 个" + (gone > 0 ? $"，关掉了的 {gone} 个不管" : "") +
                (fgOk ? "，原来正在用的窗口放回前台" : "") + "）");
        }
        catch (Exception e) { log($"窗口：前后顺序没放回（{e.Message}）"); }
    }

    /// <summary>"退出后窗口放回原样"开着没有（没设过 = 开）</summary>
    static bool RestoreEnabled(string? dev) => Flag(dev, "restore");

    /// <summary>"显示器重新通电后窗口放回原处"开着没有（没设过 = 开）</summary>
    public static bool MonitorBackEnabled(string? dev) => Flag(dev, "monitorBack");

    /// <summary>"画面"页里按设备存的开关（没设过 = 开）</summary>
    static bool Flag(string? dev, string key)
    {
        try
        {
            var path = PrefsPath(dev);
            if (!File.Exists(path)) return true;
            using var doc = JsonDocument.Parse(File.ReadAllText(path));
            return !(doc.RootElement.TryGetProperty(key, out var r) && r.ValueKind == JsonValueKind.False);
        }
        catch { return true; }
    }

    /// <summary>按保存的顺序叠好窗口（进入实时画面时调用）</summary>
    public static void Apply(string? dev, Action<string> log)
    {
        (List<IntPtr> Live, List<IntPtr> After)? last;
        lock (snapLock) { last = lastSession; lastSession = null; }
        var (order, savedTabs, free) = Saved(dev);
        if (order.Count == 0) return;
        var rank = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < order.Count; i++) rank.TryAdd(order[i], i);

        // 现在的前后顺序（最前在前）里挑出要排的窗口
        var wins = new List<(IntPtr H, string App, int Z)>();
        int z = 0;
        foreach (var h in WindowMover.ZOrder())
        {
            z++;
            if (!WindowMover.IsCandidate(h)) continue;
            var (app, _) = AppOf(h);
            if (app != null) wins.Add((h, app, z));
        }

        // 浏览器窗口：和保存的每一条比标签页，对上最多的配成一对（一条只配一个窗口）
        var winRank = new Dictionary<IntPtr, int>();
        var pairs = new List<(IntPtr H, int Rank, int Score)>();
        foreach (var (h, app, _) in wins)
        {
            if (!Browsers.Contains(app)) continue;
            var prefix = app + "#";
            string[]? tabs = null;
            for (int r = 0; r < order.Count; r++)
            {
                if (!order[r].StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) continue;
                tabs ??= [.. Tabs(h), PageTitle(Title(h), [])];
                var want = savedTabs.TryGetValue(order[r], out var t) && t.Length > 0 ? t : [order[r][prefix.Length..]];
                int score = want.Count(w => tabs.Any(x => SameTitle(w, x)));
                if (score > 0) pairs.Add((h, r, score));
            }
        }
        var usedRanks = new HashSet<int>();
        foreach (var (h, r, _) in pairs.OrderByDescending(p => p.Score).ThenBy(p => p.Rank))
            if (!winRank.ContainsKey(h) && usedRanks.Add(r)) winRank[h] = r;

        var hits = new List<(IntPtr H, int Rank, int Z)>();
        foreach (var (h, app, wz) in wins)
        {
            if (winRank.TryGetValue(h, out int r)) hits.Add((h, r, wz));
            else if (rank.TryGetValue(app, out r)) hits.Add((h, r, wz)); // 整个程序一条（同一个程序的几个窗口保持原来的前后）
        }
        if (hits.Count == 0) return;
        hits = KeepFree(hits, r => free.Contains(order[r]), last?.Live, last?.After);
        // 从最后面那个开始一个个放到最前：最后放的（列表第一个的最前那个窗口）就在最上面
        int n = 0;
        foreach (var (h, _, _) in hits.OrderByDescending(x => x.Rank).ThenByDescending(x => x.Z))
            if (SetWindowPos(h, IntPtr.Zero /* HWND_TOP */, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER)) n++;
        // Windows 不让后台程序把别的窗口压到"正在用的窗口"（前台窗口）上面：进画面前电脑上正在用的那个
        // 会一直盖在最上面。所以叠好后把排第一的（没最小化的）窗口设成前台
        var first = hits.Where(x => !IsIconic(x.H)).OrderBy(x => x.Rank).ThenBy(x => x.Z).Select(x => x.H).FirstOrDefault();
        bool front = first != IntPtr.Zero && BringToFront(first);
        log($"窗口：按保存的顺序叠好 {n} 个" + (first == IntPtr.Zero ? "" : front ? "，排第一的设为前台" : "，排第一的没能设为前台"));
        // 过一会儿核对一下实际的前后（窗口挪屏、换缩放后程序会自己调整，看看有没有被打乱）
        Thread.Sleep(1500);
        var mine = hits.Select(x => x.H).ToHashSet();
        var now = WindowMover.ZOrder().Where(mine.Contains).Select(Label).ToList();
        log("窗口：现在从上到下 " + string.Join("、", now));
    }

    /// <summary>
    /// 勾了"不改变"的窗口：它们一共占着哪几个位置不变，位置按"上次用的"先后重新分。
    /// 现在的先后和上次退出放回后的（after）一样 = 电脑上没动过，按退出时画面里的（live）；不一样就按现在的
    /// </summary>
    internal static List<(IntPtr H, int Rank, int Z)> KeepFree(
        List<(IntPtr H, int Rank, int Z)> hits, Func<int, bool> isFree, List<IntPtr>? live, List<IntPtr>? after)
    {
        var mine = hits.Where(x => isFree(x.Rank)).OrderBy(x => x.Z).ToList();
        if (mine.Count < 2) return hits;
        var now = mine.Select(x => x.H).ToList();
        if (live != null && after != null && now.All(live.Contains) && now.SequenceEqual(after.Where(now.Contains)))
            now = live.Where(now.Contains).ToList();
        var ranks = mine.Select(x => x.Rank).Order().ToList();
        // Z 也重排：同一个程序的几个窗口名次一样，靠 Z 分先后
        var zs = mine.Select(x => x.Z).ToList();
        return [.. hits.Where(x => !isFree(x.Rank)), .. now.Select((h, i) => (h, ranks[i], zs[i]))];
    }

    /// <summary>运行记录里怎么称呼一个窗口：浏览器写网页标题，别的写程序名</summary>
    static string Label(IntPtr h)
    {
        var (app, _) = AppOf(h);
        var text = app != null && Browsers.Contains(app) ? PageTitle(Title(h), []) : app ?? "?";
        return text.Length > 30 ? text[..30] + "…" : text;
    }

    /// <summary>把窗口设成前台（借用当前前台窗口的输入队列，Windows 才允许后台程序这样做）</summary>
    internal static bool BringToFront(IntPtr h)
    {
        var fg = GetForegroundWindow();
        if (fg == h) return true;
        uint me = GetCurrentThreadId();
        uint other = fg == IntPtr.Zero ? 0 : GetWindowThreadProcessId(fg, out _);
        bool attached = other != 0 && other != me && AttachThreadInput(me, other, true);
        try
        {
            BringWindowToTop(h);
            return SetForegroundWindow(h);
        }
        finally
        {
            if (attached) AttachThreadInput(me, other, false);
        }
    }

    /// <summary>两个网页标题算不算同一个：一样，或者长的那个以短的开头（浏览器有时在后面加"- 正在播放音频"之类）</summary>
    static bool SameTitle(string a, string b)
    {
        a = a.Trim(); b = b.Trim();
        if (a.Length == 0 || b.Length == 0) return false;
        if (string.Equals(a, b, StringComparison.OrdinalIgnoreCase)) return true;
        return Math.Min(a.Length, b.Length) >= 6
            && (a.StartsWith(b, StringComparison.OrdinalIgnoreCase) || b.StartsWith(a, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>浏览器窗口现在显示的网页标题：窗口标题去掉后面的" - Google Chrome"</summary>
    static string PageTitle(string windowTitle, string[] tabs)
    {
        foreach (var t in tabs)
            if (t.Length > 0 && windowTitle.StartsWith(t, StringComparison.Ordinal)) return t;
        int i = windowTitle.LastIndexOf(" - ", StringComparison.Ordinal);
        var s = i > 0 ? windowTitle[..i] : windowTitle;
        return s.Length > 80 ? s[..80] : s;
    }

    /// <summary>
    /// 浏览器窗口里有哪些标签页：用 Windows 自带的"界面自动化"读标签栏（只读名字，不点、不切换）。
    /// 只在浏览器自己的界面里找，不进网页内容；最多看 800 个界面元素、1.5 秒，读不到就当没有。
    /// </summary>
    static string[] Tabs(IntPtr h)
    {
        var found = new List<string>();
        try
        {
            var task = Task.Run(() =>
            {
                var walker = TreeWalker.ControlViewWalker;
                var q = new Queue<(AutomationElement E, int D)>();
                q.Enqueue((AutomationElement.FromHandle(h), 0));
                int nodes = 0;
                while (q.Count > 0 && nodes < 800)
                {
                    var (e, d) = q.Dequeue();
                    nodes++;
                    var type = e.Current.ControlType;
                    if (type == ControlType.TabItem)
                    {
                        var name = e.Current.Name?.Trim();
                        if (!string.IsNullOrEmpty(name)) lock (found) found.Add(name.Length > 120 ? name[..120] : name);
                        continue;
                    }
                    if (type == ControlType.Document || d >= 16) continue; // 网页内容不看
                    for (var c = walker.GetFirstChild(e); c != null; c = walker.GetNextSibling(c)) q.Enqueue((c, d + 1));
                }
            });
            task.Wait(TimeSpan.FromSeconds(1.5));
        }
        catch { }
        lock (found) return [.. found];
    }

    static (List<string> Order, Dictionary<string, string[]> Tabs, HashSet<string> Free) Saved(string? dev)
    {
        var free = new HashSet<string>(StringComparer.Ordinal);
        var tabs = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);
        try
        {
            var path = PrefsPath(dev);
            if (!File.Exists(path)) return ([], tabs, free);
            using var doc = JsonDocument.Parse(File.ReadAllText(path));
            if (!doc.RootElement.TryGetProperty("order", out var o) || o.ValueKind != JsonValueKind.Array) return ([], tabs, free);
            var order = o.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).ToList();
            if (doc.RootElement.TryGetProperty("tabs", out var t) && t.ValueKind == JsonValueKind.Object)
                foreach (var p in t.EnumerateObject())
                    if (p.Value.ValueKind == JsonValueKind.Array)
                        tabs[p.Name] = p.Value.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).ToArray();
            if (doc.RootElement.TryGetProperty("free", out var f) && f.ValueKind == JsonValueKind.Array)
                foreach (var e in f.EnumerateArray())
                    if (e.ValueKind == JsonValueKind.String) free.Add(e.GetString()!);
            return (order, tabs, free);
        }
        catch { return ([], tabs, free); }
    }

    static readonly Dictionary<uint, (string?, string)> appCache = new();

    /// <summary>窗口属于哪个程序：(程序名, 好看的名字)</summary>
    static (string? App, string Name) AppOf(IntPtr h)
    {
        GetWindowThreadProcessId(h, out uint pid);
        lock (appCache)
        {
            if (appCache.TryGetValue(pid, out var c)) return c;
            (string?, string) v = (null, "");
            try
            {
                using var p = Process.GetProcessById((int)pid);
                string app = p.ProcessName, name = app;
                try { name = p.MainModule?.FileVersionInfo.FileDescription is { Length: > 0 } d ? d : app; } catch { } // 管理员程序读不到
                v = (app, name);
            }
            catch { }
            if (appCache.Count > 500) appCache.Clear();
            appCache[pid] = v;
            return v;
        }
    }

    static string Title(IntPtr h)
    {
        int len = GetWindowTextLength(h);
        var sb = new StringBuilder(Math.Min(len, 300) + 1);
        GetWindowText(h, sb, sb.Capacity);
        return sb.ToString();
    }

    const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_NOOWNERZORDER = 0x200;
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int w, int hgt, uint flags);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint attach, uint to, bool on);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int max);
}
