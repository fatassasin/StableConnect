using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 电脑主屏的分辨率和缩放：看主屏时可以临时改，停止看之后自动改回原样。
///
///   - 分辨率用"临时切换"（不写进系统设置），所以就算遥控器被强行关掉、电脑重启，也会回到原来的分辨率；
///   - 缩放没有临时的说法，改了就会记住，所以第一次改之前把原样记在 data\main-display.json 里，
///     恢复后删掉；遥控器下次启动时发现这个文件还在（上次没来得及恢复），会先恢复。
/// </summary>
public static class MainDisplay
{
    sealed record Saved(string Device, int Width, int Height, int Hz, int Scale);

    static readonly object Lock = new();
    static Saved? saved;
    static string? statePath;
    static CancellationTokenSource? restoreTimer;

    /// <summary>遥控器启动时调用：上次改过没恢复的话，先恢复</summary>
    public static void Init(string dataDir, Action<string> log)
    {
        statePath = Path.Combine(dataDir, "main-display.json");
        try
        {
            if (!File.Exists(statePath)) return;
            saved = JsonSerializer.Deserialize<Saved>(File.ReadAllText(statePath));
            log("主屏：上次改过分辨率/缩放还没恢复，现在恢复原样");
            RestoreNow(log);
        }
        catch (Exception e) { log("主屏：恢复失败 " + e.Message); }
    }

    /// <summary>主屏支持的分辨率（大的在前）</summary>
    public static List<(int W, int H)> Modes()
    {
        var dev = VirtualDisplay.PrimaryScreen().DeviceName;
        var list = new List<(int W, int H)>();
        var dm = VirtualDisplay.NewDevMode();
        for (int i = 0; VirtualDisplay.EnumDisplaySettingsW(dev, i, ref dm); i++)
        {
            if (dm.dmBitsPerPel == 32 && dm.dmPelsWidth >= 1024 && dm.dmPelsHeight >= 600 && !list.Contains((dm.dmPelsWidth, dm.dmPelsHeight)))
                list.Add((dm.dmPelsWidth, dm.dmPelsHeight));
            dm = VirtualDisplay.NewDevMode();
        }
        return list.OrderByDescending(m => m.W * m.H).ThenByDescending(m => m.W).ToList();
    }

    /// <summary>给手机看的主屏信息（现在的、原样的、能选的）</summary>
    public static object Info()
    {
        var s = VirtualDisplay.PrimaryScreen();
        var scale = DisplayScale.Get(s.DeviceName);
        var o = saved;
        return new
        {
            width = s.Width,
            height = s.Height,
            scale = scale?.Current ?? 0,
            scales = scale?.Allowed ?? [],
            modes = Modes().Select(m => new[] { m.W, m.H }),
            changed = o != null,
            originalWidth = o?.Width ?? s.Width,
            originalHeight = o?.Height ?? s.Height,
            originalScale = o?.Scale ?? scale?.Current ?? 0,
        };
    }

    /// <summary>w/h 为 0 表示"原样"，换成真正的尺寸</summary>
    public static (int W, int H) Resolve(int w, int h)
    {
        if (w > 0 && h > 0) return (w, h);
        var o = saved;
        if (o != null) return (o.Width, o.Height);
        var s = VirtualDisplay.PrimaryScreen();
        return (s.Width, s.Height);
    }

    /// <summary>
    /// 把主屏调成 w×h、缩放 scale%（0 = 保持原样）。全都是原样时，等于恢复。
    /// 返回调好后的主屏。
    /// </summary>
    public static VirtualDisplay.Screen Apply(int w, int h, int scale, Action<string> log)
    {
        CancelRestore();
        lock (Lock)
        {
            var screen = VirtualDisplay.PrimaryScreen();
            var dev = screen.DeviceName;
            bool originalSize = w <= 0 || h <= 0, originalScale = scale <= 0;
            if (originalSize && originalScale)
            {
                if (saved != null) RestoreLocked(log);
                return VirtualDisplay.PrimaryScreen();
            }

            if (saved == null)
            {
                var cur = VirtualDisplay.NewDevMode();
                VirtualDisplay.EnumDisplaySettingsW(dev, VirtualDisplay.ENUM_CURRENT_SETTINGS, ref cur);
                saved = new Saved(dev, screen.Width, screen.Height, cur.dmDisplayFrequency, DisplayScale.Get(dev)?.Current ?? 0);
                Persist();
            }

            var (tw, th) = originalSize ? (saved.Width, saved.Height) : (w, h);
            if (tw != screen.Width || th != screen.Height)
            {
                int r;
                if (originalSize)
                {
                    r = ResetToSystemSettings(dev);
                }
                else
                {
                    if (!Modes().Contains((tw, th))) throw new InvalidOperationException($"主屏不支持 {tw}×{th}");
                    var dm = VirtualDisplay.NewDevMode();
                    dm.dmPelsWidth = tw;
                    dm.dmPelsHeight = th;
                    dm.dmDisplayFrequency = PickHz(dev, tw, th, saved.Hz);
                    dm.dmFields = VirtualDisplay.DM_PELSWIDTH | VirtualDisplay.DM_PELSHEIGHT | VirtualDisplay.DM_DISPLAYFREQUENCY;
                    // flags = 0：临时切换，不写进系统设置
                    r = VirtualDisplay.ChangeDisplaySettingsExW(dev, ref dm, IntPtr.Zero, 0, IntPtr.Zero);
                }
                if (r != 0) throw new InvalidOperationException($"主屏切换分辨率失败（{r}）");
                log($"主屏：分辨率 {tw}×{th}");
            }

            int targetScale = originalScale ? saved.Scale : scale;
            if (targetScale > 0 && DisplayScale.Get(dev)?.Current != targetScale)
            {
                var done = DisplayScale.Set(dev, targetScale);
                log(done != null ? $"主屏：缩放 {done}%" : "主屏：改缩放失败");
            }
            return VirtualDisplay.PrimaryScreen();
        }
    }

    /// <summary>过一会儿恢复原样（中途重连时不用来回切）</summary>
    public static void ScheduleRestore(TimeSpan delay, Action<string> log)
    {
        if (saved == null) return;
        var cts = new CancellationTokenSource();
        Interlocked.Exchange(ref restoreTimer, cts)?.Cancel();
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(delay, cts.Token); } catch { return; }
            lock (Lock)
            {
                if (cts.IsCancellationRequested || saved == null) return;
                RestoreLocked(log);
            }
        });
    }

    /// <summary>马上恢复原样（遥控器退出时用）</summary>
    public static void RestoreNow(Action<string> log)
    {
        CancelRestore();
        lock (Lock) { if (saved != null) RestoreLocked(log); }
    }

    static void CancelRestore() => Interlocked.Exchange(ref restoreTimer, null)?.Cancel();

    static void RestoreLocked(Action<string> log)
    {
        var o = saved!;
        try
        {
            ResetToSystemSettings(o.Device);
            if (o.Scale > 0) DisplayScale.Set(o.Device, o.Scale);
            log($"主屏：恢复原样（{o.Width}×{o.Height}{(o.Scale > 0 ? $"，缩放 {o.Scale}%" : "")}）");
        }
        catch (Exception e) { log("主屏：恢复失败 " + e.Message); }
        saved = null;
        try { if (statePath != null) File.Delete(statePath); } catch { }
    }

    /// <summary>这块屏回到系统设置里记着的分辨率（撤销临时切换；不碰虚拟屏幕）</summary>
    static int ResetToSystemSettings(string dev) => VirtualDisplay.ChangeDisplaySettingsExW(dev, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);

    static int PickHz(string dev, int w, int h, int preferred)
    {
        int best = 0;
        var dm = VirtualDisplay.NewDevMode();
        for (int i = 0; VirtualDisplay.EnumDisplaySettingsW(dev, i, ref dm); i++)
        {
            if (dm.dmPelsWidth == w && dm.dmPelsHeight == h && dm.dmBitsPerPel == 32)
            {
                if (dm.dmDisplayFrequency == preferred) return preferred;
                best = Math.Max(best, dm.dmDisplayFrequency);
            }
            dm = VirtualDisplay.NewDevMode();
        }
        return best > 0 ? best : 60;
    }

    static void Persist()
    {
        try
        {
            if (statePath == null || saved == null) return;
            Directory.CreateDirectory(Path.GetDirectoryName(statePath)!);
            File.WriteAllText(statePath, JsonSerializer.Serialize(saved));
        }
        catch { }
    }
}
