using System.Runtime.InteropServices;
using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 临时改显示器布局（看完恢复）：
///   - MakePrimary：看虚拟屏幕时把它设成主屏（任务栏、系统菜单跟过去）；
///   - Solo（"只用虚拟屏"，现在不用了）：把电脑的其他显示器（主屏、副屏）暂时关掉，
/// Windows 就会把所有窗口都挪到虚拟屏幕上；停止看之后恢复原来的显示器布局，窗口也会回去。
///
/// 安全设计：
///   - 用 SetDisplayConfig 切换，但不写进系统设置（不带 SDC_SAVE_TO_DATABASE），
///     所以万一遥控器崩了，重启电脑或按 Win+P 就能恢复；
///   - 关之前把原来的布局记在 data\display-layout.json，恢复后删掉；
///     遥控器下次启动发现这个文件还在（上次没来得及恢复），会先恢复。
/// </summary>
public static class DisplayTopology
{
    sealed record Saved(int Paths, string PathData, int Modes, string ModeData);

    const int PathSize = 72, ModeSize = 64;

    static readonly object Lock = new();
    static Saved? saved;
    static string? statePath;
    static CancellationTokenSource? restoreTimer;
    static int shiftX, shiftY;

    /// <summary>
    /// 换主屏后整个桌面比原来挪了多少（取反）：原来的坐标 = 现在的坐标 + Shift。没换主屏时是 (0,0)。
    /// Windows 放合成触摸的手指时还按原来的布局算，所以触摸坐标要加上它
    /// </summary>
    public static (int X, int Y) Shift { get { lock (Lock) return saved != null ? (shiftX, shiftY) : (0, 0); } }

    /// <summary>现在是不是"只用虚拟屏"</summary>
    public static bool IsSolo => saved != null;

    public static void Init(string dataDir, Action<string> log)
    {
        statePath = Path.Combine(dataDir, "display-layout.json");
        try
        {
            if (!File.Exists(statePath)) return;
            saved = JsonSerializer.Deserialize<Saved>(File.ReadAllText(statePath));
            log("显示器：上次关掉的显示器还没恢复，现在恢复");
            RestoreNow(log);
        }
        catch (Exception e) { log("显示器：恢复失败 " + e.Message); }
    }

    public enum SoloResult { Failed, AlreadyAlone, Switched }

    /// <summary>
    /// 只留 deviceName（\\.\DISPLAYn）这一块屏，其他显示器暂时关掉。
    /// validateOnly = true 时只让 Windows 检查这个布局行不行，不真的切换（测试用）
    /// </summary>
    public static SoloResult Solo(string deviceName, Action<string> log, bool validateOnly = false)
    {
        CancelRestore();
        lock (Lock)
        {
            if (!Query(out var paths, out int numPaths, out var modes, out int numModes)) return SoloResult.Failed;
            int keep = -1;
            for (int i = 0; i < numPaths; i++)
                if (string.Equals(SourceName(paths, i), deviceName, StringComparison.OrdinalIgnoreCase)) keep = i;
            if (keep < 0) { log("显示器：找不到虚拟屏幕"); return SoloResult.Failed; }
            if (numPaths == 1) return SoloResult.AlreadyAlone;

            bool firstTime = saved == null && !validateOnly;
            if (firstTime)
            {
                saved = new Saved(numPaths, Convert.ToBase64String(paths, 0, numPaths * PathSize),
                                  numModes, Convert.ToBase64String(modes, 0, numModes * ModeSize));
                Persist();
            }

            // 只保留这一条"显卡输出 → 屏幕"的线路，它用到的两个模式（输出模式、屏幕模式）重新编号成 0 和 1
            var path = paths.AsSpan(keep * PathSize, PathSize).ToArray();
            uint srcIdx = BitConverter.ToUInt32(path, 12), tgtIdx = BitConverter.ToUInt32(path, 32);
            var newModes = new List<byte>();
            if (srcIdx < numModes)
            {
                var m = modes.AsSpan((int)srcIdx * ModeSize, ModeSize).ToArray();
                BitConverter.GetBytes(0).CopyTo(m, 28); // 位置放到 (0,0)：它就是主屏
                BitConverter.GetBytes(0).CopyTo(m, 32);
                BitConverter.GetBytes(newModes.Count / ModeSize).CopyTo(path, 12);
                newModes.AddRange(m);
            }
            if (tgtIdx < numModes)
            {
                BitConverter.GetBytes(newModes.Count / ModeSize).CopyTo(path, 32);
                newModes.AddRange(modes.AsSpan((int)tgtIdx * ModeSize, ModeSize).ToArray());
            }

            int r = SetDisplayConfig(1, path, (uint)(newModes.Count / ModeSize), newModes.ToArray(),
                                     (validateOnly ? SDC_VALIDATE : SDC_APPLY) | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            if (validateOnly)
            {
                log($"显示器：检查“只用虚拟屏”布局 → {(r == 0 ? "可行" : $"不行（{r}）")}（共 {numPaths} 块，留第 {keep + 1} 块）");
                return r == 0 ? SoloResult.Switched : SoloResult.Failed;
            }
            if (r != 0)
            {
                log($"显示器：关其他显示器失败（{r}）");
                if (firstTime) Forget();
                return SoloResult.Failed;
            }
            log($"显示器：只用虚拟屏（暂时关掉其他 {numPaths - 1} 块显示器）");
            return SoloResult.Switched;
        }
    }

    /// <summary>
    /// 把 deviceName 设成主屏（显示器都开着，只是把整个桌面挪一下，让它的左上角在 (0,0)）。
    /// 任务栏、右下角的系统菜单、新开的窗口（比如 Quota Sidebar 这种贴边小工具）都会跑到这块屏上。
    /// 和"只用虚拟屏"一样不写进系统设置，原来的布局记在 data\display-layout.json，RestoreNow 恢复。
    /// 返回 true = 现在它就是主屏
    /// </summary>
    public static bool MakePrimary(string deviceName, Action<string> log)
    {
        CancelRestore();
        lock (Lock)
        {
            if (!Query(out var paths, out int numPaths, out var modes, out int numModes)) return false;
            int keep = -1;
            for (int i = 0; i < numPaths; i++)
                if (string.Equals(SourceName(paths, i), deviceName, StringComparison.OrdinalIgnoreCase)) keep = i;
            if (keep < 0) { log("显示器：找不到虚拟屏幕，没设成主屏"); return false; }
            uint srcIdx = BitConverter.ToUInt32(paths, keep * PathSize + 12);
            if (srcIdx >= numModes) return false;
            int dx = BitConverter.ToInt32(modes, (int)srcIdx * ModeSize + 28);
            int dy = BitConverter.ToInt32(modes, (int)srcIdx * ModeSize + 32);
            if (dx == 0 && dy == 0) return true; // 已经是主屏

            HiddenGuard.Arm(log);
            bool firstTime = saved == null;
            if (firstTime)
            {
                saved = new Saved(numPaths, Convert.ToBase64String(paths, 0, numPaths * PathSize),
                                  numModes, Convert.ToBase64String(modes, 0, numModes * ModeSize));
                Persist();
            }
            // 每个"显卡输出"模式（infoType 1）的位置都减去虚拟屏幕的位置：它到了 (0,0)，别的屏相对位置不变
            for (int m = 0; m < numModes; m++)
            {
                int o = m * ModeSize;
                if (BitConverter.ToInt32(modes, o) != 1) continue;
                BitConverter.GetBytes(BitConverter.ToInt32(modes, o + 28) - dx).CopyTo(modes, o + 28);
                BitConverter.GetBytes(BitConverter.ToInt32(modes, o + 32) - dy).CopyTo(modes, o + 32);
            }
            int r = SetDisplayConfig((uint)numPaths, paths, (uint)numModes, modes,
                                     SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            if (r != 0)
            {
                log($"显示器：设虚拟屏幕为主屏失败（{r}）");
                if (firstTime) Forget();
                return false;
            }
            if (firstTime) shiftX = shiftY = 0;
            shiftX += dx;
            shiftY += dy;
            log("显示器：虚拟屏幕设为主屏（任务栏和系统菜单跟过去，看完恢复）");
            return true;
        }
    }

    /// <summary>
    /// 换 deviceName 的分辨率，别的屏不动，不写进系统设置。普通的换法（ChangeDisplaySettingsEx）失败时用，
    /// 错误码也比它的 -1 说得清楚。返回 0 = 成功
    /// </summary>
    public static int Resize(string deviceName, int w, int h)
    {
        lock (Lock)
        {
            if (!Query(out var paths, out int numPaths, out var modes, out int numModes)) return -1;
            for (int i = 0; i < numPaths; i++)
            {
                if (!string.Equals(SourceName(paths, i), deviceName, StringComparison.OrdinalIgnoreCase)) continue;
                uint src = BitConverter.ToUInt32(paths, i * PathSize + 12);
                if (src >= numModes) return -2;
                BitConverter.GetBytes(w).CopyTo(modes, (int)src * ModeSize + 16);
                BitConverter.GetBytes(h).CopyTo(modes, (int)src * ModeSize + 20);
                BitConverter.GetBytes(uint.MaxValue).CopyTo(paths, i * PathSize + 32); // 屏幕那边的模式让 Windows 重新挑
                return SetDisplayConfig((uint)numPaths, paths, (uint)numModes, modes,
                                        SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
            }
            return -3;
        }
    }

    /// <summary>
    /// 显示器断电 / 拔掉 / 接回来：Windows 会按系统设置里存的布局把桌面重排一遍，坐标又和系统存的布局对上了，
    /// 之前攒下的"挪了多少"作废（不清掉的话点击会偏出去一整块屏）。重新设主屏时从 0 算。
    /// 进画面前记下的原来布局照旧留着，看完还按它恢复
    /// </summary>
    public static void ExternalChange()
    {
        lock (Lock) shiftX = shiftY = 0;
    }

    /// <summary>过一会儿恢复（中途重连时不用来回切）</summary>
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

    /// <returns>true = 刚才真的改回去了（显示器要重新对接信号）</returns>
    public static bool RestoreNow(Action<string> log)
    {
        CancelRestore();
        lock (Lock)
        {
            if (saved == null) return false;
            RestoreLocked(log);
            return true;
        }
    }

    static void CancelRestore() => Interlocked.Exchange(ref restoreTimer, null)?.Cancel();

    static void RestoreLocked(Action<string> log)
    {
        HiddenGuard.Arm(log);
        var s = saved!;
        // 先按记下的原样恢复；不行（比如虚拟屏幕中途重启过，编号变了）就用系统设置里记着的布局
        int r = SetDisplayConfig((uint)s.Paths, Convert.FromBase64String(s.PathData), (uint)s.Modes, Convert.FromBase64String(s.ModeData),
                                 SDC_APPLY | SDC_USE_SUPPLIED_DISPLAY_CONFIG | SDC_ALLOW_CHANGES);
        if (r != 0) r = SetDisplayConfig(0, null, 0, null, SDC_APPLY | SDC_USE_DATABASE_CURRENT);
        log(r == 0 ? "显示器：恢复原来的显示器" : $"显示器：恢复失败（{r}），可以按 Win+P 选“扩展”");
        Forget();
    }

    static void Forget()
    {
        saved = null;
        shiftX = shiftY = 0;
        try { if (statePath != null) File.Delete(statePath); } catch { }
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

    static bool Query(out byte[] paths, out int numPaths, out byte[] modes, out int numModes)
    {
        paths = modes = [];
        numPaths = numModes = 0;
        for (int attempt = 0; attempt < 3; attempt++)
        {
            if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out uint np, out uint nm) != 0) return false;
            paths = new byte[np * PathSize];
            modes = new byte[nm * ModeSize];
            int r = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref np, paths, ref nm, modes, IntPtr.Zero);
            if (r == 122) continue; // ERROR_INSUFFICIENT_BUFFER：刚好有屏幕变化，再来一次
            if (r != 0) return false;
            numPaths = (int)np;
            numModes = (int)nm;
            return true;
        }
        return false;
    }

    /// <summary>第 i 条线路的输出源叫什么（\\.\DISPLAYn）</summary>
    static string? SourceName(byte[] paths, int i)
    {
        var name = new SOURCE_NAME();
        name.header.type = 1; // DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME
        name.header.size = Marshal.SizeOf<SOURCE_NAME>();
        name.header.adapterLow = BitConverter.ToUInt32(paths, i * PathSize);
        name.header.adapterHigh = BitConverter.ToInt32(paths, i * PathSize + 4);
        name.header.id = BitConverter.ToUInt32(paths, i * PathSize + 8);
        return DisplayConfigGetDeviceInfo(ref name) == 0 ? name.gdiName : null;
    }

    const uint QDC_ONLY_ACTIVE_PATHS = 2;
    const uint SDC_USE_DATABASE_CURRENT = 0xF, SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x20, SDC_VALIDATE = 0x40, SDC_APPLY = 0x80, SDC_ALLOW_CHANGES = 0x400;

    [StructLayout(LayoutKind.Sequential)]
    struct HEADER { public int type, size; public uint adapterLow; public int adapterHigh; public uint id; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SOURCE_NAME
    {
        public HEADER header;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string gdiName;
    }

    [DllImport("user32")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPaths, out uint numModes);
    [DllImport("user32")] static extern int QueryDisplayConfig(uint flags, ref uint numPaths, byte[] paths, ref uint numModes, byte[] modes, IntPtr topologyId);
    [DllImport("user32")] static extern int SetDisplayConfig(uint numPaths, byte[]? paths, uint numModes, byte[]? modes, uint flags);
    [DllImport("user32")] static extern int DisplayConfigGetDeviceInfo(ref SOURCE_NAME packet);
}
