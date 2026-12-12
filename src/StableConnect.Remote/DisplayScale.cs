using System.Runtime.InteropServices;

namespace StableConnect.Remote;

/// <summary>
/// 显示器的"缩放"（Windows 设置 → 屏幕 → 缩放，100% / 125% / 150% …）。
///
/// Windows 没有公开的接口来改这个，系统设置页自己用的是 DisplayConfigGet/SetDeviceInfo 的两个未公开类型
/// （-3 读、-4 写），很多开源工具（比如 SetDpi）也是这样做的。不需要管理员权限，改完立刻生效。
/// 系统内部用"相对推荐值差几档"来表示：推荐值是 0，小一档 -1，大一档 +1。
/// </summary>
public static class DisplayScale
{
    /// <summary>Windows 的缩放档位（固定这几档）</summary>
    static readonly int[] Steps = [100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500];

    /// <summary>Current / Recommended 是百分比，Allowed 是这块屏能选的所有档位</summary>
    public sealed record Info(int Current, int Recommended, int[] Allowed);

    /// <summary>读某块屏（\\.\DISPLAY1 这种名字）的缩放；读不到返回 null</summary>
    public static Info? Get(string gdiDeviceName)
    {
        if (!FindSource(gdiDeviceName, out var header)) return null;
        var get = new DPI_GET { header = header };
        get.header.type = -3;
        get.header.size = Marshal.SizeOf<DPI_GET>();
        if (DisplayConfigGetDeviceInfo(ref get) != 0) return null;

        int rec = Math.Clamp(-get.min, 0, Steps.Length - 1);   // 推荐值在第几档
        int cur = Math.Clamp(rec + get.cur, 0, Steps.Length - 1);
        int maxIdx = Math.Clamp(rec + get.max, rec, Steps.Length - 1);
        return new Info(Steps[cur], Steps[rec], Steps[..(maxIdx + 1)]);
    }

    /// <summary>
    /// 把缩放改成 percent（0 = 用 Windows 推荐值）。不在可选范围里的会就近取一档。
    /// 返回真正设上的百分比；失败返回 null。
    /// </summary>
    public static int? Set(string gdiDeviceName, int percent)
    {
        var info = Get(gdiDeviceName);
        if (info == null || !FindSource(gdiDeviceName, out var header)) return null;
        int target = percent <= 0 ? info.Recommended : Nearest(info.Allowed, percent);
        if (target == info.Current) return target;

        var set = new DPI_SET
        {
            header = header,
            rel = Array.IndexOf(Steps, target) - Array.IndexOf(Steps, info.Recommended),
        };
        set.header.type = -4;
        set.header.size = Marshal.SizeOf<DPI_SET>();
        return DisplayConfigSetDeviceInfo(ref set) == 0 ? target : null;
    }

    static int Nearest(int[] allowed, int percent) => allowed.MinBy(a => Math.Abs(a - percent));

    /// <summary>根据 \\.\DISPLAYn 找到它在 DisplayConfig 里的编号（显卡 LUID + 输出源 id）</summary>
    static bool FindSource(string gdiDeviceName, out HEADER found)
    {
        found = default;
        if (GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out int numPaths, out int numModes) != 0) return false;
        var paths = new DISPLAYCONFIG_PATH_INFO[numPaths];
        var modes = new byte[numModes * 64];
        if (QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref numPaths, paths, ref numModes, modes, IntPtr.Zero) != 0) return false;

        for (int i = 0; i < numPaths; i++)
        {
            var name = new SOURCE_NAME();
            name.header.type = 1; // DISPLAYCONFIG_DEVICE_INFO_GET_SOURCE_NAME
            name.header.size = Marshal.SizeOf<SOURCE_NAME>();
            name.header.adapterLow = paths[i].sourceAdapterLow;
            name.header.adapterHigh = paths[i].sourceAdapterHigh;
            name.header.id = paths[i].sourceId;
            if (DisplayConfigGetDeviceInfo(ref name) != 0) continue;
            if (string.Equals(name.gdiName, gdiDeviceName, StringComparison.OrdinalIgnoreCase))
            {
                found = name.header;
                return true;
            }
        }
        return false;
    }

    // ── Win32 ───────────────────────────────────────────────────────────────

    const int QDC_ONLY_ACTIVE_PATHS = 2;

    [StructLayout(LayoutKind.Sequential)]
    struct HEADER
    {
        public int type;
        public int size;
        public uint adapterLow;
        public int adapterHigh;
        public uint id;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct SOURCE_NAME
    {
        public HEADER header;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string gdiName;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct DPI_GET
    {
        public HEADER header;
        public int min, cur, max;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct DPI_SET
    {
        public HEADER header;
        public int rel;
    }

    /// <summary>DISPLAYCONFIG_PATH_INFO（72 字节），这里只用到开头的输出源信息</summary>
    [StructLayout(LayoutKind.Sequential, Size = 72)]
    struct DISPLAYCONFIG_PATH_INFO
    {
        public uint sourceAdapterLow;
        public int sourceAdapterHigh;
        public uint sourceId;
    }

    [DllImport("user32")] static extern int GetDisplayConfigBufferSizes(int flags, out int numPaths, out int numModes);
    [DllImport("user32")] static extern int QueryDisplayConfig(int flags, ref int numPaths, [Out] DISPLAYCONFIG_PATH_INFO[] paths, ref int numModes, [Out] byte[] modes, IntPtr topologyId);
    [DllImport("user32")] static extern int DisplayConfigGetDeviceInfo(ref SOURCE_NAME info);
    [DllImport("user32")] static extern int DisplayConfigGetDeviceInfo(ref DPI_GET info);
    [DllImport("user32")] static extern int DisplayConfigSetDeviceInfo(ref DPI_SET info);
}
