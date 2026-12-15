using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Windows.Automation;

namespace StableConnect.Remote;

/// <summary>
/// 窗口叠放顺序：手机"画面"页里排好一串程序（越上面越在最前），存在 data\prefs-winorder.json：
///   {"order": ["chrome#某个网页", "Code", ...], "tabs": {"chrome#某个网页": ["标签页1", "标签页2"]}}
/// 普通程序一个程序一条（程序名，不带 .exe）；浏览器（Chrome、Edge…）每个窗口单独一条，
/// "程序名#当时的网页标题"，用窗口里有哪些标签页来认（切了标签页、换了网页也认得出来，只要还有一个标签页对得上）。
/// 每次进入实时画面时，按这个顺序把这些窗口叠好（只改前后，不挪位置、不抢焦点、不切标签页）；
/// 列表里没有的不动。
/// </summary>
public static class WindowOrder
{
    /// <param name="App">保存顺序时用的名字：普通程序 = 程序名；浏览器窗口 = "程序名#网页标题"</param>
    /// <param name="Tabs">浏览器窗口里的标签页标题（别的程序是 null）</param>
    public sealed record AppWindow(string App, string Name, string Title, int Count, string[]? Tabs = null);

    /// <summary>这些程序每个窗口单独一条，用标签页来认</summary>
    static readonly HashSet<string> Browsers = new(StringComparer.OrdinalIgnoreCase)
        { "chrome", "msedge", "brave", "vivaldi", "opera", "firefox" };

    static string? prefsPath;

    public static void Init(string dataDir) => prefsPath = Path.Combine(dataDir, "prefs-winorder.json");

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

    /// <summary>按保存的顺序叠好窗口（进入实时画面时调用）</summary>
    public static void Apply(Action<string> log)
    {
        var (order, savedTabs) = Saved();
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
        // 从最后面那个开始一个个放到最前：最后放的（列表第一个的最前那个窗口）就在最上面
        int n = 0;
        foreach (var (h, _, _) in hits.OrderByDescending(x => x.Rank).ThenByDescending(x => x.Z))
            if (SetWindowPos(h, IntPtr.Zero /* HWND_TOP */, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER)) n++;
        log($"窗口：按保存的顺序叠好 {n} 个");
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

    static (List<string> Order, Dictionary<string, string[]> Tabs) Saved()
    {
        var tabs = new Dictionary<string, string[]>(StringComparer.OrdinalIgnoreCase);
        try
        {
            if (prefsPath == null || !File.Exists(prefsPath)) return ([], tabs);
            using var doc = JsonDocument.Parse(File.ReadAllText(prefsPath));
            if (!doc.RootElement.TryGetProperty("order", out var o) || o.ValueKind != JsonValueKind.Array) return ([], tabs);
            var order = o.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).ToList();
            if (doc.RootElement.TryGetProperty("tabs", out var t) && t.ValueKind == JsonValueKind.Object)
                foreach (var p in t.EnumerateObject())
                    if (p.Value.ValueKind == JsonValueKind.Array)
                        tabs[p.Name] = p.Value.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).ToArray();
            return (order, tabs);
        }
        catch { return ([], tabs); }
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
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int max);
}
