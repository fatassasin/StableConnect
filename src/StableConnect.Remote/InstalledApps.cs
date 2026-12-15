namespace StableConnect.Remote;

/// <summary>电脑上装的程序：从开始菜单里的快捷方式读出来，给"添加程序"挑</summary>
static class InstalledApps
{
    public sealed record App(string Name, string Path);

    static readonly string[] Skip = ["uninstall", "卸载", "help", "帮助", "readme", "website", "官网", "manual", "release notes", "documentation"];

    public static List<App> List()
    {
        var found = new Dictionary<string, App>(StringComparer.OrdinalIgnoreCase);
        foreach (var root in new[]
        {
            Environment.GetFolderPath(Environment.SpecialFolder.CommonStartMenu),
            Environment.GetFolderPath(Environment.SpecialFolder.StartMenu),
        })
        {
            try
            {
                var dir = Path.Combine(root, "Programs");
                if (!Directory.Exists(dir)) continue;
                foreach (var f in Directory.EnumerateFiles(dir, "*.lnk", SearchOption.AllDirectories))
                {
                    var name = Path.GetFileNameWithoutExtension(f);
                    if (Skip.Any(s => name.Contains(s, StringComparison.OrdinalIgnoreCase))) continue;
                    found.TryAdd(name, new App(name, f));
                }
            }
            catch { }
        }
        return found.Values.OrderBy(a => a.Name, StringComparer.CurrentCulture).ToList();
    }

    /// <summary>能不能打开：存在的 .exe / .lnk / .bat / .cmd / .url 文件，或者像 notepad.exe 这样系统认识的程序名</summary>
    public static bool IsLaunchable(string? command)
    {
        if (string.IsNullOrWhiteSpace(command) || command.Length > 400) return false;
        var ext = Path.GetExtension(command).ToLowerInvariant();
        if (ext is not (".exe" or ".lnk" or ".bat" or ".cmd" or ".url" or ".appref-ms")) return false;
        if (!command.Contains('\\') && !command.Contains('/')) return ext == ".exe"; // 只有程序名：交给系统去找
        return File.Exists(command);
    }
}
