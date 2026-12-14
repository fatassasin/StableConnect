using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 给 App 更新用的 https 下载地址。
///
/// iPhone 上的 AltStore 只肯从 https 地址下载安装包（iOS 的 ATS 安全规定），而遥控器本身是 http。
/// Tailscale 能给这台电脑一个正规的 https 证书（名字是 "电脑名.xxx.ts.net"），
/// 这里用 "tailscale serve" 只把下载安装包的 /dl/ 这一段用 https 开放出来（端口 18766），
/// 还是只有自己 Tailscale 里的设备能访问；遥控器的其他接口不走这里。
///
/// 前提：Tailscale 管理页面（DNS 那一页）里打开了 "HTTPS Certificates"。没打开时这里每 5 分钟看一次，
/// 打开后不用重启遥控器，几分钟内自动生效。
/// </summary>
static class TailscaleHttps
{
    public const int Port = 18766;

    /// <summary>https://电脑名.xxx.ts.net:18766；还不能用 = null</summary>
    public static string? BaseUrl { get; private set; }

    /// <summary>为什么还不能用（给手机显示）</summary>
    public static string? Problem { get; private set; } = "正在检查 Tailscale 的 https 证书…";

    static readonly SemaphoreSlim Gate = new(1, 1);
    static Action<string> log = _ => { };
    static int localPort;
    static DateTime lastCheck = DateTime.MinValue;
    static string? lastLogged;

    public static void Init(int port, Action<string> logger)
    {
        localPort = port;
        log = logger;
        _ = Task.Run(async () =>
        {
            await Task.Delay(TimeSpan.FromSeconds(10));
            while (true)
            {
                await EnsureAsync();
                // 好了之后每小时确认一次（Tailscale 重装、配置被清掉时能自己补回来）
                await Task.Delay(BaseUrl == null ? TimeSpan.FromMinutes(5) : TimeSpan.FromHours(1));
            }
        });
    }

    /// <summary>手机来问更新时：还不能用、而且一分钟没查过，就再查一次（不等结果）</summary>
    public static void Poke()
    {
        if (BaseUrl == null && DateTime.UtcNow - lastCheck > TimeSpan.FromMinutes(1)) _ = Task.Run(EnsureAsync);
    }

    static async Task EnsureAsync()
    {
        if (!await Gate.WaitAsync(0)) return;
        try
        {
            lastCheck = DateTime.UtcNow;
            var (url, problem) = await TryAsync();
            BaseUrl = url;
            Problem = problem;
            var line = url != null ? $"App 更新：安装包用 https 下载（{url}/dl/…）" : "App 更新：" + problem;
            if (line != lastLogged) log(line);
            lastLogged = line;
        }
        catch (Exception e)
        {
            BaseUrl = null;
            Problem = "检查 Tailscale 出错：" + e.Message;
        }
        finally { Gate.Release(); }
    }

    static async Task<(string? Url, string? Problem)> TryAsync()
    {
        var exe = FindTailscale();
        if (exe == null) return (null, "找不到 tailscale.exe");

        var (code, output) = await AppUpdates.RunAsync(exe, ["status", "--json"], TimeSpan.FromSeconds(20));
        if (code != 0) return (null, "读取 Tailscale 状态失败：" + AppUpdates.FirstLine(output));
        string? name;
        bool certOk;
        using (var doc = JsonDocument.Parse(output))
        {
            var root = doc.RootElement;
            name = root.TryGetProperty("Self", out var self) && self.TryGetProperty("DNSName", out var dn)
                ? dn.GetString()?.TrimEnd('.')
                : null;
            certOk = name != null && root.TryGetProperty("CertDomains", out var cd) && cd.ValueKind == JsonValueKind.Array
                     && cd.EnumerateArray().Any(d => string.Equals(d.GetString(), name, StringComparison.OrdinalIgnoreCase));
        }
        if (string.IsNullOrEmpty(name)) return (null, "Tailscale 没有开 MagicDNS，没法用 https");
        if (!certOk)
            return (null, "还没开 Tailscale 的 HTTPS 证书（Tailscale 管理页面 → DNS → HTTPS Certificates → Enable），AltStore 只能从 https 下载");

        // 已经配好就不再动
        (code, output) = await AppUpdates.RunAsync(exe, ["serve", "status", "--json"], TimeSpan.FromSeconds(20));
        bool configured = code == 0 && output.Contains($":{Port}") && output.Contains($"127.0.0.1:{localPort}/dl");
        if (!configured)
        {
            (code, output) = await AppUpdates.RunAsync(exe,
                ["serve", "--bg", "--yes", $"--https={Port}", "--set-path=/dl", $"http://127.0.0.1:{localPort}/dl"],
                TimeSpan.FromSeconds(60));
            if (code != 0) return (null, "设置 Tailscale https 失败：" + AppUpdates.FirstLine(output));
            log($"App 更新：已让 Tailscale 在 https://{name}:{Port}/dl 提供安装包下载（只有自己 Tailscale 里的设备能访问）");
        }
        return ($"https://{name}:{Port}", null);
    }

    internal static string? FindTailscale()
    {
        foreach (var dir in new[]
                 {
                     Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                     Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86),
                 })
        {
            var f = Path.Combine(dir, "Tailscale", "tailscale.exe");
            if (File.Exists(f)) return f;
        }
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
        {
            try
            {
                var f = Path.Combine(dir.Trim(), "tailscale.exe");
                if (File.Exists(f)) return f;
            }
            catch (ArgumentException) { }
        }
        return null;
    }
}
