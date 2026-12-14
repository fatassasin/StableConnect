using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 按线路记住画质：在家 WiFi、用流量直连、走香港中转……各自上次稳定在哪一档。
/// 下次走同一条线路就从那一档开始，不用每次从最高档往下试（每换一档画面都要顿一下、重发一张完整画面）。
/// 存在 data\rate-memory.json：{"局域网直连": 12000, "直连（IPv6）": 4000, ...}（单位 kbps）
/// </summary>
public static class RateMemory
{
    static readonly object Gate = new();
    static string Path => System.IO.Path.Combine(AppContext.BaseDirectory, "data", "rate-memory.json");

    public static int? Get(string path)
    {
        lock (Gate) return Load().TryGetValue(path, out var k) ? k : null;
    }

    public static void Set(string path, int kbps)
    {
        lock (Gate)
        {
            try
            {
                var all = Load();
                all[path] = kbps;
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
                File.WriteAllText(Path, JsonSerializer.Serialize(all, new JsonSerializerOptions { WriteIndented = true }));
            }
            catch { }
        }
    }

    static Dictionary<string, int> Load()
    {
        try
        {
            if (File.Exists(Path))
                return JsonSerializer.Deserialize<Dictionary<string, int>>(File.ReadAllText(Path)) ?? [];
        }
        catch { }
        return [];
    }
}
