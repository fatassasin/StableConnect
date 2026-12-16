namespace StableConnect.Remote;

/// <summary>
/// 存在电脑上的设置（data\prefs-名字-设备.json），iPhone（phone）、iPad（ipad）、电脑上的界面编辑器（pc）各存各的，互不同步。
/// 这台设备还没存过 = 读以前大家共用的那份 prefs-名字.json（升级后第一次打开，原来的设置还在）。
/// "pc"（虚拟屏驱动常驻）是电脑本身的设置，不分设备。
/// </summary>
static class DevicePrefs
{
    static string? dataDir;

    public static void Init(string dir) => dataDir = dir;

    /// <summary>设备名只认小写字母（phone / ipad / pc），别的当没带</summary>
    static string? Clean(string? dev) => dev is { Length: > 0 and <= 10 } && dev.All(c => c is >= 'a' and <= 'z') ? dev : null;

    /// <summary>这台设备的这组设置存到哪</summary>
    public static string WritePath(string name, string? dev) =>
        Path.Combine(dataDir!, Clean(dev) is string d && name != "pc" ? $"prefs-{name}-{d}.json" : $"prefs-{name}.json");

    /// <summary>读哪一份：这台设备自己的；还没有就读以前共用的那份</summary>
    public static string ReadPath(string name, string? dev)
    {
        var own = WritePath(name, dev);
        return File.Exists(own) ? own : Path.Combine(dataDir!, $"prefs-{name}.json");
    }
}
