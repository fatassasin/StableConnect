using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 窗口叠放顺序：手机"画面"页里排好一串程序（越上面越在最前），存在 data\prefs-winorder.json：
///   {"order": ["chrome", "Code", ...]}（程序名，不带 .exe）
/// 每次进入实时画面时，按这个顺序把这些程序的窗口叠好（只改前后，不挪位置、不抢焦点）；
/// 列表里没有的程序不动。
/// </summary>
public static class WindowOrder
{
    public sealed record AppWindow(string App, string Name, string Title, int Count);

    static string? prefsPath;

    public static void Init(string dataDir) => prefsPath = Path.Combine(dataDir, "prefs-winorder.json");

    /// <summary>现在开着的程序窗口，按程序归在一起，从最前到最后</summary>
    public static List<AppWindow> List()
    {
        var result = new List<AppWindow>();
        var index = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var h in WindowMover.ZOrder())
        {
            if (!WindowMover.IsCandidate(h)) continue;
            var (app, name) = AppOf(h);
            if (app == null) continue;
            if (index.TryGetValue(app, out int i)) { result[i] = result[i] with { Count = result[i].Count + 1 }; continue; }
            index[app] = result.Count;
            result.Add(new AppWindow(app, name, Title(h), 1));
        }
        return result;
    }

    /// <summary>按保存的顺序叠好窗口（进入实时画面时调用）</summary>
    public static void Apply(Action<string> log)
    {
        var order = Saved();
        if (order.Count == 0) return;
        var rank = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < order.Count; i++) rank.TryAdd(order[i], i);

        // 现在的前后顺序（最前在前）里挑出列表里的窗口；按列表排好，同一个程序的几个窗口保持原来的前后
        var hits = new List<(IntPtr H, int Rank, int Z)>();
        int z = 0;
        foreach (var h in WindowMover.ZOrder())
        {
            z++;
            if (!WindowMover.IsCandidate(h)) continue;
            var (app, _) = AppOf(h);
            if (app != null && rank.TryGetValue(app, out int r)) hits.Add((h, r, z));
        }
        if (hits.Count == 0) return;
        // 从最后面那个开始一个个放到最前：最后放的（列表第一个程序的最前那个窗口）就在最上面
        int n = 0;
        foreach (var (h, _, _) in hits.OrderByDescending(x => x.Rank).ThenByDescending(x => x.Z))
            if (SetWindowPos(h, IntPtr.Zero /* HWND_TOP */, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER)) n++;
        log($"窗口：按保存的顺序叠好 {n} 个");
    }

    static List<string> Saved()
    {
        try
        {
            if (prefsPath == null || !File.Exists(prefsPath)) return [];
            using var doc = JsonDocument.Parse(File.ReadAllText(prefsPath));
            if (!doc.RootElement.TryGetProperty("order", out var o) || o.ValueKind != JsonValueKind.Array) return [];
            return o.EnumerateArray().Where(e => e.ValueKind == JsonValueKind.String).Select(e => e.GetString()!).ToList();
        }
        catch { return []; }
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
