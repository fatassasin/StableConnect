using System.Diagnostics;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace StableConnect.Remote;

/// <summary>
/// 手机 App 自动更新（电脑这边的部分）：
///   1. 每隔一段时间用 GitHub 命令行（gh，电脑上已经登录过）查一下有没有新打包好的 iOS 安装包；
///   2. 有就下载到 data\updates\StableConnect-第几版.ipa（只留最新的一个）；
///   3. 手机 App 打开时问 /api/update，发现比自己新，就显示"更新"按钮，
///      点了让 AltStore 从 /dl/下载密钥/文件名 下载安装。
///
/// 下载地址不带访问令牌（AltStore 没法加请求头），所以用一个单独的随机"下载密钥"，
/// 只能下载安装包，不能遥控电脑；而且遥控器本来就只在 Tailscale 和本机上能访问。
/// </summary>
public static class AppUpdates
{
    const string Workflow = "ios.yml";
    const string Artifact = "StableConnect-ipa";
    static readonly TimeSpan Every = TimeSpan.FromMinutes(5); // 查一次只是问一下 GitHub，很便宜
    static readonly TimeSpan MinGap = TimeSpan.FromMinutes(2);
    static readonly TimeSpan Soon = TimeSpan.FromSeconds(30); // 云端正在打包、或者刚才没连上 GitHub：半分钟后再查
    static TimeSpan next = TimeSpan.FromMinutes(5);

    public sealed record Build(int Number, string Title, DateTimeOffset Time, string Sha, string File, long Size);

    static string folder = "";
    static string? repoRoot;
    static string? repo;
    static Action<string> log = _ => { };
    static readonly SemaphoreSlim Gate = new(1, 1);
    static DateTime lastCheck = DateTime.MinValue;
    static bool ghMissingLogged;

    /// <summary>电脑上备好的最新安装包（没有就是 null）</summary>
    public static Build? Current { get; private set; }

    /// <summary>上次检查出的问题（没问题就是 null）</summary>
    public static string? Problem { get; private set; }

    public static void Init(string dataDir, string? repoName, Action<string> logger)
    {
        log = logger;
        repo = string.IsNullOrWhiteSpace(repoName) ? null : repoName.Trim();
        folder = Path.Combine(dataDir, "updates");
        Directory.CreateDirectory(folder);
        repoRoot = FindRepoRoot();
        Current = LoadInfo();

        _ = Task.Run(async () =>
        {
            await Task.Delay(TimeSpan.FromSeconds(20)); // 开机时先让别的东西启动好
            while (true)
            {
                await CheckAsync();
                await Task.Delay(next);
            }
        });
    }

    /// <summary>手机来问的时候顺便查一下（距离上次检查不到 2 分钟就不查）。不等结果</summary>
    public static void Poke()
    {
        if (DateTime.UtcNow - lastCheck > MinGap) _ = Task.Run(CheckAsync);
    }

    /// <summary>云端是不是正在打包新版（是的话半分钟后再查，打包完很快就能下载）</summary>
    static async Task<bool> BuildingAsync(string gh)
    {
        var (code, output) = await RunAsync(gh, ["run", "list", .. RepoArgs(), "--workflow", Workflow, "--branch", "main",
            "--limit", "1", "--json", "status"], TimeSpan.FromSeconds(60));
        if (code != 0) return true; // 没查到：当作可能在打包，半分钟后再试
        try
        {
            using var doc = JsonDocument.Parse(output);
            return doc.RootElement.GetArrayLength() > 0 && doc.RootElement[0].GetProperty("status").GetString() != "completed";
        }
        catch (JsonException) { return false; }
    }

    public static FileInfo? CurrentFile()
    {
        var c = Current;
        if (c == null) return null;
        var f = new FileInfo(Path.Combine(folder, c.File));
        return f.Exists ? f : null;
    }

    /// <summary>
    /// AltStore 的"来源"：内容是打包时生成的，这里只把下载地址换成这台电脑的（<paramref name="dlBase"/> 下面）。
    /// 手机不走代理时常常连不上 GitHub 的文件服务器，从电脑拿更稳。还没有、或者和安装包不是同一版 = null
    /// </summary>
    public static string? SourceJson(string dlBase)
    {
        var c = Current;
        if (c == null || CurrentFile() == null || !File.Exists(SourcePath)) return null;
        return LocalSource(File.ReadAllText(SourcePath), c.Number, $"{dlBase}/{c.File}", $"{dlBase}/icon.png");
    }

    internal static string? LocalSource(string json, int number, string ipaUrl, string iconUrl)
    {
        try
        {
            var root = JsonNode.Parse(json)!;
            var app = root["apps"]![0]!;
            var version = app["versions"]![0]!;
            if ((string?)version["buildVersion"] != number.ToString()) return null;
            version["downloadURL"] = ipaUrl;
            app["iconURL"] = iconUrl;
            root["iconURL"] = iconUrl;
            return root.ToJsonString();
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or NullReferenceException or ArgumentOutOfRangeException)
        {
            return null;
        }
    }

    public static bool HasSource => Current != null && SourceJson("") != null;

    public static string? IconFile() => File.Exists(IconPath) ? IconPath : null;

    static string SourcePath => Path.Combine(folder, "source.json");
    static string IconPath => Path.Combine(folder, "icon.png");

    public static async Task CheckAsync()
    {
        if (!await Gate.WaitAsync(0)) return; // 正在查
        try
        {
            lastCheck = DateTime.UtcNow;
            next = Soon; // 下面没走到最后（出错、正在打包）就半分钟后再查
            var gh = FindGh();
            if (gh == null)
            {
                Problem = "电脑上没有 GitHub 命令行（gh），没法自动下载新版";
                if (!ghMissingLogged) log("App 更新：" + Problem);
                ghMissingLogged = true;
                return;
            }

            var (code, output) = await RunAsync(gh, ["run", "list", .. RepoArgs(), "--workflow", Workflow, "--branch", "main",
                "--status", "success", "--limit", "1", "--json", "databaseId,number,headSha,createdAt,displayTitle"], TimeSpan.FromSeconds(60));
            if (code != 0)
            {
                Problem = "查 GitHub 失败：" + FirstLine(output);
                log("App 更新：" + Problem);
                return;
            }

            using var doc = JsonDocument.Parse(output);
            if (doc.RootElement.GetArrayLength() == 0) { Problem = null; next = await BuildingAsync(gh) ? Soon : Every; return; }
            var run = doc.RootElement[0];
            int number = run.GetProperty("number").GetInt32();
            if (Current != null && Current.Number >= number && CurrentFile() != null)
            {
                Problem = null;
                next = await BuildingAsync(gh) ? Soon : Every;
                return;
            }

            long runId = run.GetProperty("databaseId").GetInt64();
            log($"App 更新：发现第 {number} 版，正在下载…");
            string tmp = Path.Combine(folder, "download");
            if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
            (code, output) = await RunAsync(gh, ["run", "download", runId.ToString(), .. RepoArgs(), "--name", Artifact, "--dir", tmp],
                TimeSpan.FromMinutes(10));
            var ipa = Directory.Exists(tmp) ? Directory.GetFiles(tmp, "*.ipa", SearchOption.AllDirectories).FirstOrDefault() : null;
            if (code != 0 || ipa == null)
            {
                Problem = "下载新版失败：" + FirstLine(output);
                log("App 更新：" + Problem);
                return;
            }

            string name = $"StableConnect-{number}.ipa";
            File.Move(ipa, Path.Combine(folder, name), overwrite: true);
            foreach (var extra in new[] { SourcePath, IconPath })
            {
                var got = Path.Combine(tmp, Path.GetFileName(extra));
                if (File.Exists(got)) File.Move(got, extra, overwrite: true);
            }
            Directory.Delete(tmp, true);
            var build = new Build(number, run.GetProperty("displayTitle").GetString() ?? "",
                run.GetProperty("createdAt").GetDateTimeOffset(), run.GetProperty("headSha").GetString() ?? "",
                name, new FileInfo(Path.Combine(folder, name)).Length);
            SaveInfo(build);
            Current = build;
            Problem = null;
            foreach (var old in Directory.GetFiles(folder, "StableConnect-*.ipa"))
                if (!string.Equals(Path.GetFileName(old), name, StringComparison.OrdinalIgnoreCase))
                    try { File.Delete(old); } catch { }
            next = Every;
            log($"App 更新：第 {number} 版已备好（{build.Size / 1024 / 1024.0:F1} MB），手机打开 App 就会提示更新");
        }
        catch (Exception e)
        {
            Problem = "检查新版出错：" + e.Message;
            log("App 更新：" + Problem);
        }
        finally { Gate.Release(); }
    }

    static string[] RepoArgs() => repo != null ? ["--repo", repo] : [];

    static string InfoPath => Path.Combine(folder, "latest.json");

    static Build? LoadInfo()
    {
        try { return File.Exists(InfoPath) ? JsonSerializer.Deserialize<Build>(File.ReadAllText(InfoPath)) : null; }
        catch { return null; }
    }

    static void SaveInfo(Build b)
    {
        string tmp = InfoPath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(b));
        File.Move(tmp, InfoPath, overwrite: true);
    }

    /// <summary>遥控器装在项目文件夹里（publish\remote），往上找到有 .git 的那层，gh 就知道是哪个仓库</summary>
    static string? FindRepoRoot()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
            if (Directory.Exists(Path.Combine(dir.FullName, ".git"))) return dir.FullName;
        return null;
    }

    static string? FindGh()
    {
        var names = (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries)
            .Select(p => Path.Combine(p.Trim(), "gh.exe"))
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "GitHub CLI", "gh.exe"))
            .Append(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "GitHub CLI", "gh.exe"));
        return names.FirstOrDefault(File.Exists);
    }

    internal static async Task<(int Code, string Output)> RunAsync(string exe, string[] args, TimeSpan timeout)
    {
        var psi = new ProcessStartInfo(exe)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardOutputEncoding = Encoding.UTF8,
            StandardErrorEncoding = Encoding.UTF8,
            WorkingDirectory = repoRoot ?? folder,
        };
        foreach (var a in args) psi.ArgumentList.Add(a);
        psi.Environment["GH_PROMPT_DISABLED"] = "1";
        psi.Environment["NO_COLOR"] = "1";
        using var p = Process.Start(psi)!;
        var stdout = p.StandardOutput.ReadToEndAsync();
        var stderr = p.StandardError.ReadToEndAsync();
        using var cts = new CancellationTokenSource(timeout);
        try { await p.WaitForExitAsync(cts.Token); }
        catch (OperationCanceledException)
        {
            try { p.Kill(true); } catch { }
            return (-1, "超时");
        }
        string output = await stdout;
        return (p.ExitCode, p.ExitCode == 0 ? output : (await stderr) + output);
    }

    internal static string FirstLine(string s)
    {
        var line = s.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault() ?? "";
        return line.Length > 120 ? line[..120] : line;
    }
}
