using System.Diagnostics;
using Microsoft.AspNetCore.Http.Features;

namespace StableConnect.Remote;

/// <summary>
/// 手机 ↔ 电脑传照片、视频（也可以是别的文件）。
///   手机传来的 → 图片\StableConnect\来自手机
///   要发到手机的 → 图片\StableConnect\发到手机（界面编辑器里拖进去或选文件；手机上"从电脑收照片"能看到）
/// 两个文件夹都可以直接在资源管理器里往里放、往外拿；位置可以在界面编辑器里改（存进 config.json）。
/// </summary>
static class PhoneFiles
{
    static AppConfig config = new();
    static string configPath = "";

    static string DefaultRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "StableConnect");
    public static string DefaultInbox => Path.Combine(DefaultRoot, "来自手机");
    public static string DefaultOutbox => Path.Combine(DefaultRoot, "发到手机");
    public static string Inbox => Resolve(config.InboxFolder, DefaultInbox);
    public static string Outbox => Resolve(config.OutboxFolder, DefaultOutbox);

    static string Resolve(string folder, string fallback) =>
        string.IsNullOrWhiteSpace(folder) ? fallback : Path.GetFullPath(Environment.ExpandEnvironmentVariables(folder));

    static readonly HashSet<string> ImageExt = new(StringComparer.OrdinalIgnoreCase)
        { ".jpg", ".jpeg", ".png", ".gif", ".heic", ".heif", ".webp", ".bmp", ".tif", ".tiff", ".dng" };
    static readonly HashSet<string> VideoExt = new(StringComparer.OrdinalIgnoreCase)
        { ".mp4", ".mov", ".m4v", ".3gp", ".avi", ".mkv", ".hevc" };

    public static void Init(AppConfig appConfig, string appConfigPath)
    {
        config = appConfig;
        configPath = appConfigPath;
    }

    /// <summary>检查一个要用来放照片的文件夹，不行返回原因</summary>
    static string? CheckFolder(string folder)
    {
        if (!Path.IsPathFullyQualified(folder)) return "要填完整的路径，比如 D:\\照片\\手机";
        string full = Path.GetFullPath(folder).TrimEnd('\\');
        string program = Path.GetFullPath(AppContext.BaseDirectory).TrimEnd('\\');
        // 不能放在遥控器自己的文件夹里（"发到手机"会把里面的文件交给手机，配置文件里有令牌）
        if (full.Equals(program, StringComparison.OrdinalIgnoreCase) || full.StartsWith(program + "\\", StringComparison.OrdinalIgnoreCase))
            return "不能用遥控器程序所在的文件夹";
        if (File.Exists(full)) return "这是一个文件，不是文件夹";
        try
        {
            Directory.CreateDirectory(full);
            string probe = Path.Combine(full, $".sc-probe-{Guid.NewGuid():N}");
            File.WriteAllText(probe, "");
            File.Delete(probe);
        }
        catch (Exception e)
        {
            return $"这个文件夹用不了：{e.Message}";
        }
        return null;
    }

    public static void Map(RouteGroupBuilder api, Action<string> log)
    {
        // 手机传来一个文件：请求体就是文件内容。?name=原来的文件名
        api.MapPost("/files/inbox", (HttpContext ctx, string? name) => ReceiveAsync(ctx, Inbox, name, "手机传来", log));

        // 界面编辑器把一个文件放进"发到手机"
        api.MapPost("/files/outbox", (HttpContext ctx, string? name) => ReceiveAsync(ctx, Outbox, name, "要发到手机", log));

        // "发到手机"里有哪些文件（新的在前）
        api.MapGet("/files/outbox", () =>
        {
            Directory.CreateDirectory(Outbox);
            var files = new DirectoryInfo(Outbox).EnumerateFiles()
                .Where(f => !f.Name.StartsWith('.') && !f.Name.EndsWith(".part", StringComparison.OrdinalIgnoreCase)
                            && (f.Attributes & (FileAttributes.Hidden | FileAttributes.System)) == 0)
                .OrderByDescending(f => f.LastWriteTimeUtc)
                .Take(500)
                .Select(f => new
                {
                    name = f.Name,
                    size = f.Length,
                    time = new DateTimeOffset(f.LastWriteTimeUtc).ToUnixTimeMilliseconds(),
                    kind = Kind(f.Name),
                });
            return Results.Ok(new { folder = Outbox, files });
        });

        api.MapGet("/files/outbox/{name}", (string name) =>
        {
            var file = Find(name);
            if (file == null) return Results.NotFound(new { error = "电脑上没有这个文件了" });
            log($"手机取走 {file.Name}（{Mb(file.Length)}）");
            return Results.File(file.FullName, ContentType(file.Name), file.Name, enableRangeProcessing: true);
        });

        api.MapDelete("/files/outbox/{name}", (string name) =>
        {
            var file = Find(name);
            if (file == null) return Results.Ok(new { ok = true, message = "已经没有了" });
            file.Delete();
            return Results.Ok(new { ok = true, message = $"已从电脑上删掉 {file.Name}" });
        });

        // 两个文件夹在哪（界面编辑器里显示和修改）
        api.MapGet("/files/folders", () => Results.Ok(new
        {
            inbox = Inbox,
            outbox = Outbox,
            inboxDefault = DefaultInbox,
            outboxDefault = DefaultOutbox,
        }));

        // 改文件夹：JSON {"inbox":"D:\\...", "outbox":"..."}，哪个不改就不写；写空字符串 = 恢复默认
        api.MapPut("/files/folders", async (HttpRequest req) =>
        {
            FolderChange? change;
            try { change = await req.ReadFromJsonAsync<FolderChange>(); }
            catch (Exception) { return Results.BadRequest(new { error = "格式不对" }); }
            if (change == null) return Results.BadRequest(new { error = "格式不对" });
            var values = new Dictionary<string, string>();
            foreach (var (key, value, label) in new[] { ("InboxFolder", change.Inbox, "手机传来的"), ("OutboxFolder", change.Outbox, "发到手机的") })
            {
                if (value == null) continue;
                string v = value.Trim().Trim('"');
                if (v.Length > 0 && CheckFolder(v) is { } problem) return Results.BadRequest(new { error = $"{label}文件夹：{problem}" });
                values[key] = v.Length > 0 ? Path.GetFullPath(v) : "";
            }
            if (values.TryGetValue("InboxFolder", out var inbox)) config.InboxFolder = inbox;
            if (values.TryGetValue("OutboxFolder", out var outbox)) config.OutboxFolder = outbox;
            AppConfig.SaveValues(configPath, values);
            log($"照片文件夹：手机传来的存到 {Inbox}；发到手机的放在 {Outbox}");
            return Results.Ok(new { ok = true, message = "已保存", inbox = Inbox, outbox = Outbox });
        });

        // 在电脑上打开文件夹（界面编辑器用）。which = inbox / outbox
        api.MapPost("/files/open", (string? which) =>
        {
            string folder = which == "outbox" ? Outbox : Inbox;
            Directory.CreateDirectory(folder);
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
            return Results.Ok(new { ok = true, message = "已打开文件夹" });
        });
    }

    static async Task<IResult> ReceiveAsync(HttpContext ctx, string folder, string? name, string what, Action<string> log)
    {
        // 视频可能很大：这个接口不限大小（平时默认最多 30 MB）
        var limit = ctx.Features.Get<IHttpMaxRequestBodySizeFeature>();
        if (limit is { IsReadOnly: false }) limit.MaxRequestBodySize = null;

        string clean = CleanName(name);
        Directory.CreateDirectory(folder);
        long? length = ctx.Request.ContentLength;
        try
        {
            var drive = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(folder))!);
            if (length is long n && drive.AvailableFreeSpace < n + 512L * 1024 * 1024)
                return Results.BadRequest(new { error = $"电脑的 {drive.Name} 盘空间不够了" });
        }
        catch (Exception) { } // 网络盘之类查不到剩余空间：照传

        string target = Unique(folder, clean);
        string part = target + ".part";
        try
        {
            await using (var output = new FileStream(part, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20, useAsync: true))
                await ctx.Request.Body.CopyToAsync(output, 1 << 20, ctx.RequestAborted);
            if (length is long expected && new FileInfo(part).Length != expected)
                throw new IOException("没传完");
            if (File.Exists(target)) target = Unique(folder, clean); // 传的时候可能同名文件又来了一个
            File.Move(part, target);
        }
        catch (Exception e) when (e is IOException or OperationCanceledException or BadHttpRequestException)
        {
            TryDelete(part);
            log($"{what} {clean} 没传完：{e.Message}");
            return Results.BadRequest(new { error = "没传完，连接断了" });
        }
        var info = new FileInfo(target);
        log($"{what} {info.Name}（{Mb(info.Length)}）→ {folder}");
        return Results.Ok(new { ok = true, message = $"已存到电脑：{info.Name}", name = info.Name, folder });
    }

    /// <summary>"发到手机"里的文件。名字里带路径、不存在都算没有</summary>
    static FileInfo? Find(string name)
    {
        if (string.IsNullOrWhiteSpace(name) || name != Path.GetFileName(name) || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
            return null;
        var file = new FileInfo(Path.Combine(Outbox, name));
        return file.Exists && string.Equals(Path.TrimEndingDirectorySeparator(file.DirectoryName ?? ""),
                   Path.TrimEndingDirectorySeparator(Path.GetFullPath(Outbox)), StringComparison.OrdinalIgnoreCase)
            ? file
            : null;
    }

    /// <summary>只留文件名本身、去掉 Windows 不允许的字符</summary>
    static string CleanName(string? name)
    {
        string n = Path.GetFileName((name ?? "").Replace('/', '\\'));
        n = new string(n.Select(c => Path.GetInvalidFileNameChars().Contains(c) ? '_' : c).ToArray()).Trim().TrimEnd('.');
        if (n.Length == 0 || n.StartsWith('.')) n = $"文件_{DateTime.Now:yyyyMMdd_HHmmss}{n}";
        if (n.Length > 120) n = n[..(120 - Path.GetExtension(n).Length)] + Path.GetExtension(n);
        return n;
    }

    /// <summary>同名文件已经有了：加 (2)、(3)……</summary>
    static string Unique(string folder, string name)
    {
        string path = Path.Combine(folder, name);
        string stem = Path.GetFileNameWithoutExtension(name), ext = Path.GetExtension(name);
        for (int i = 2; File.Exists(path) || File.Exists(path + ".part"); i++)
            path = Path.Combine(folder, $"{stem} ({i}){ext}");
        return path;
    }

    static string Kind(string name)
    {
        string ext = Path.GetExtension(name);
        return ImageExt.Contains(ext) ? "image" : VideoExt.Contains(ext) ? "video" : "other";
    }

    static string ContentType(string name) => Path.GetExtension(name).ToLowerInvariant() switch
    {
        ".jpg" or ".jpeg" => "image/jpeg",
        ".png" => "image/png",
        ".gif" => "image/gif",
        ".heic" => "image/heic",
        ".webp" => "image/webp",
        ".mp4" or ".m4v" => "video/mp4",
        ".mov" => "video/quicktime",
        _ => "application/octet-stream",
    };

    static string Mb(long bytes) => $"{bytes / 1024.0 / 1024:F1} MB";

    static void TryDelete(string path)
    {
        try { File.Delete(path); } catch (Exception) { }
    }

    sealed record FolderChange(string? Inbox, string? Outbox);
}
