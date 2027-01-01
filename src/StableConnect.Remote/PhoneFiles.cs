using System.Diagnostics;
using System.Net;
using System.Text.Json;
using Microsoft.AspNetCore.Http.Features;

namespace StableConnect.Remote;

/// <summary>
/// 手机 ↔ 电脑传照片、视频（也可以是别的文件）。
///   手机传来的 → 图片\StableConnect\来自手机（位置可以在界面编辑器里改，存进 config.json）
///   要发到手机的 → 不复制文件，只记下原文件在哪（data\outbox.json）。界面编辑器里拖进去或选文件；
///                 手机取走或点 × 后只是从列表里去掉，电脑上的原文件不动
///   发到手机的剪贴板 → 一次一段文字，只放在内存里（里面可能有密码，不写进硬盘、不记内容）
/// </summary>
static class PhoneFiles
{
    static AppConfig config = new();
    static string configPath = "";
    static string queuePath = "";
    static readonly object gate = new();
    static List<OutboxItem> queue = [];
    static ClipItem? clip;
    const int MaxClip = 200_000;

    static string DefaultRoot => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyPictures), "StableConnect");
    public static string DefaultInbox => Path.Combine(DefaultRoot, "来自手机");
    public static string Inbox => Resolve(config.InboxFolder, DefaultInbox);

    static string Resolve(string folder, string fallback) =>
        string.IsNullOrWhiteSpace(folder) ? fallback : Path.GetFullPath(Environment.ExpandEnvironmentVariables(folder));

    static readonly HashSet<string> ImageExt = new(StringComparer.OrdinalIgnoreCase)
        { ".jpg", ".jpeg", ".png", ".gif", ".heic", ".heif", ".webp", ".bmp", ".tif", ".tiff", ".dng" };
    static readonly HashSet<string> VideoExt = new(StringComparer.OrdinalIgnoreCase)
        { ".mp4", ".mov", ".m4v", ".3gp", ".avi", ".mkv", ".hevc" };

    static readonly JsonSerializerOptions QueueJson = new() { WriteIndented = true };

    /// <summary>等手机来取的一个文件：Id 给手机用（网址里不放路径），Path 是电脑上的原文件</summary>
    sealed record OutboxItem(string Id, string Path, long Added);

    /// <summary>等手机来取的一段文字</summary>
    sealed record ClipItem(string Id, string Text);

    /// <summary>有剪贴板等手机来取 = 它的 Id（放在 /api/status 里，手机不用另外来问）</summary>
    public static string? PendingClip => clip?.Id;

    public static void Init(AppConfig appConfig, string appConfigPath)
    {
        config = appConfig;
        configPath = appConfigPath;
        queuePath = Path.Combine(Path.GetDirectoryName(appConfigPath)!, "outbox.json");
        try
        {
            if (File.Exists(queuePath))
                queue = JsonSerializer.Deserialize<List<OutboxItem>>(File.ReadAllText(queuePath)) ?? [];
            else
                MigrateOldOutbox();
        }
        catch (Exception)
        {
            queue = [];
        }
    }

    /// <summary>旧版把要发的文件复制进"发到手机"文件夹：升级后第一次启动把里面剩下的放进列表，手机照样能收</summary>
    static void MigrateOldOutbox()
    {
        string old = Resolve(config.OutboxFolder, Path.Combine(DefaultRoot, "发到手机"));
        if (Directory.Exists(old))
        {
            foreach (var f in new DirectoryInfo(old).EnumerateFiles().Where(Visible).OrderBy(f => f.LastWriteTimeUtc))
                queue.Insert(0, new OutboxItem(NewId(), f.FullName, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()));
        }
        SaveQueue();
    }

    static bool Visible(FileInfo f) =>
        !f.Name.StartsWith('.') && !f.Name.EndsWith(".part", StringComparison.OrdinalIgnoreCase)
        && (f.Attributes & (FileAttributes.Hidden | FileAttributes.System)) == 0;

    static string NewId() => Guid.NewGuid().ToString("N")[..12];

    static void SaveQueue()
    {
        try
        {
            File.WriteAllText(queuePath + ".tmp", JsonSerializer.Serialize(queue, QueueJson));
            File.Move(queuePath + ".tmp", queuePath, overwrite: true);
        }
        catch (Exception) { } // 存不了只是重启后列表没了
    }

    /// <summary>请求是不是从这台电脑自己发来的（界面编辑器）。只有它能往"发到手机"里加文件</summary>
    static bool IsLocal(HttpContext ctx)
    {
        var remote = ctx.Connection.RemoteIpAddress;
        if (remote == null) return false;
        if (remote.IsIPv4MappedToIPv6) remote = remote.MapToIPv4();
        var local = ctx.Connection.LocalIpAddress;
        if (local is { IsIPv4MappedToIPv6: true }) local = local.MapToIPv4();
        return IPAddress.IsLoopback(remote) || remote.Equals(local);
    }

    static bool InsideProgramFolder(string full)
    {
        string program = Path.GetFullPath(AppContext.BaseDirectory).TrimEnd('\\');
        return full.Equals(program, StringComparison.OrdinalIgnoreCase) || full.StartsWith(program + "\\", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>检查一个要用来放照片的文件夹，不行返回原因</summary>
    static string? CheckFolder(string folder)
    {
        if (!Path.IsPathFullyQualified(folder)) return "要填完整的路径，比如 D:\\照片\\手机";
        string full = Path.GetFullPath(folder).TrimEnd('\\');
        if (InsideProgramFolder(full)) return "不能用遥控器程序所在的文件夹";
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
        api.MapPost("/files/inbox", (HttpContext ctx, string? name) => ReceiveAsync(ctx, Inbox, name, log));

        // 界面编辑器把电脑上的文件放进"发到手机"列表：JSON {"paths":["D:\\a.jpg", ...]}，文件夹 = 里面的文件（不往下层找）
        api.MapPost("/files/outbox/add", async (HttpContext ctx) =>
        {
            if (!IsLocal(ctx)) return Results.Json(new { error = "只能在这台电脑上的界面编辑器里添加" }, statusCode: 403);
            AddRequest? req;
            try { req = await ctx.Request.ReadFromJsonAsync<AddRequest>(); }
            catch (Exception) { return Results.BadRequest(new { error = "格式不对" }); }
            var files = new List<FileInfo>();
            foreach (var p in req?.Paths ?? [])
            {
                if (string.IsNullOrWhiteSpace(p) || !Path.IsPathFullyQualified(p)) continue;
                string full = Path.GetFullPath(p);
                // 遥控器自己的文件夹里有令牌，不许发
                if (InsideProgramFolder(full)) return Results.BadRequest(new { error = "不能发遥控器程序文件夹里的文件" });
                if (Directory.Exists(full)) files.AddRange(new DirectoryInfo(full).EnumerateFiles().Where(Visible).OrderBy(f => f.Name));
                else if (File.Exists(full)) files.Add(new FileInfo(full));
            }
            if (files.Count == 0) return Results.BadRequest(new { error = "没有找到能发的文件" });
            int added = 0;
            long now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
            lock (gate)
            {
                foreach (var f in files)
                {
                    if (queue.Any(q => q.Path.Equals(f.FullName, StringComparison.OrdinalIgnoreCase))) continue;
                    queue.Insert(0, new OutboxItem(NewId(), f.FullName, now));
                    added++;
                }
                SaveQueue();
            }
            log($"发到手机：加了 {added} 个文件");
            return Results.Ok(new { ok = true, added, message = added == files.Count ? $"放好了 {added} 个" : $"放好了 {added} 个（其余已经在列表里）" });
        });

        // 等手机来取的文件（新加的在前）。原文件被删了、挪走了的自动去掉
        api.MapGet("/files/outbox", (HttpContext ctx) =>
        {
            bool local = IsLocal(ctx);
            var list = new List<object>();
            lock (gate)
            {
                int before = queue.Count;
                queue.RemoveAll(q => !File.Exists(q.Path));
                if (queue.Count != before) SaveQueue();
                foreach (var q in queue)
                {
                    var f = new FileInfo(q.Path);
                    list.Add(new
                    {
                        id = q.Id,
                        name = f.Name,
                        size = f.Length,
                        time = new DateTimeOffset(f.LastWriteTimeUtc).ToUnixTimeMilliseconds(),
                        kind = Kind(f.Name),
                        path = local ? f.FullName : null, // 完整路径只给本机的界面编辑器看
                    });
                }
            }
            return Results.Ok(new { files = list });
        });

        api.MapGet("/files/outbox/{id}", (string id, HttpContext ctx) =>
        {
            var file = Find(id);
            if (file == null) return Results.NotFound(new { error = "电脑上没有这个文件了" });
            // 视频预览会一段一段地读（Range），只在从头读时记一次
            if (!ctx.Request.Headers.Range.Any()) log($"手机取 {file.Name}（{Mb(file.Length)}）");
            return Results.File(file.FullName, ContentType(file.Name), file.Name, enableRangeProcessing: true);
        });

        // 小图 / 大图预览（JPEG）。用 Windows 资源管理器同样的缩略图，视频也有画面
        api.MapGet("/files/outbox/{id}/thumb", async (string id, int? size) =>
        {
            var file = Find(id);
            if (file == null) return Results.NotFound(new { error = "电脑上没有这个文件了" });
            if (Kind(file.Name) == "other") return Results.NotFound(new { error = "这种文件没有预览" });
            var jpeg = await ShellThumbnail.GetJpegAsync(file, Math.Clamp(size ?? 300, 64, 2048));
            return jpeg == null
                ? Results.NotFound(new { error = "做不出预览图" })
                : Results.Bytes(jpeg, "image/jpeg");
        });

        // 从列表里去掉（电脑上的原文件不删）
        api.MapDelete("/files/outbox/{id}", (string id) =>
        {
            lock (gate)
            {
                int n = queue.RemoveAll(q => q.Id == id);
                if (n > 0) SaveQueue();
            }
            return Results.Ok(new { ok = true, message = "已从列表里去掉" });
        });

        api.MapDelete("/files/outbox", () =>
        {
            lock (gate)
            {
                queue.Clear();
                SaveQueue();
            }
            return Results.Ok(new { ok = true, message = "已清空" });
        });

        // 界面编辑器把电脑剪贴板里的文字发到手机：JSON {"text":"..."}，再发一次就换成新的
        api.MapPost("/clipboard/phone", async (HttpContext ctx) =>
        {
            if (!IsLocal(ctx)) return Results.Json(new { error = "只能在这台电脑上的界面编辑器里发" }, statusCode: 403);
            ClipRequest? req;
            try { req = await ctx.Request.ReadFromJsonAsync<ClipRequest>(); }
            catch (Exception) { return Results.BadRequest(new { error = "格式不对" }); }
            string text = req?.Text ?? "";
            if (text.Length == 0) return Results.BadRequest(new { error = "电脑剪贴板里没有文字" });
            if (text.Length > MaxClip) return Results.BadRequest(new { error = $"文字太长了（最多 {MaxClip / 10000} 万字）" });
            clip = new ClipItem(NewId(), text);
            log($"剪贴板发到手机：{text.Length} 个字，等手机来取");
            return Results.Ok(new { ok = true, message = "手机开着 Reach 就会收到" });
        });

        api.MapGet("/clipboard/phone", () =>
            clip is { } c ? Results.Ok(new { id = c.Id, text = c.Text }) : Results.NoContent());

        // 手机取走了，或者不发了。只去掉这一段：取的时候电脑又发了新的，新的留着
        api.MapDelete("/clipboard/phone/{id}", (string id, HttpContext ctx) =>
        {
            if (clip is { } c && c.Id == id && Interlocked.CompareExchange(ref clip, null, c) == c)
                log(IsLocal(ctx) ? "剪贴板不发了" : "剪贴板手机收到了");
            return Results.Ok(new { ok = true, message = "好" });
        });

        // 手机传来的存在哪（界面编辑器里显示和修改）
        api.MapGet("/files/folders", () => Results.Ok(new { inbox = Inbox, inboxDefault = DefaultInbox }));

        // 改文件夹：JSON {"inbox":"D:\\..."}；写空字符串 = 恢复默认
        api.MapPut("/files/folders", async (HttpRequest req) =>
        {
            FolderChange? change;
            try { change = await req.ReadFromJsonAsync<FolderChange>(); }
            catch (Exception) { return Results.BadRequest(new { error = "格式不对" }); }
            if (change?.Inbox == null) return Results.BadRequest(new { error = "格式不对" });
            string v = change.Inbox.Trim().Trim('"');
            if (v.Length > 0 && CheckFolder(v) is { } problem) return Results.BadRequest(new { error = problem });
            config.InboxFolder = v.Length > 0 ? Path.GetFullPath(v) : "";
            AppConfig.SaveValues(configPath, new Dictionary<string, string> { ["InboxFolder"] = config.InboxFolder });
            log($"手机传来的照片以后存到 {Inbox}");
            return Results.Ok(new { ok = true, message = "已保存", inbox = Inbox });
        });

        // 在电脑上打开"手机传来的"文件夹（界面编辑器用）
        api.MapPost("/files/open", () =>
        {
            string folder = Inbox;
            Directory.CreateDirectory(folder);
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\"") { UseShellExecute = true });
            return Results.Ok(new { ok = true, message = "已打开文件夹" });
        });
    }

    static async Task<IResult> ReceiveAsync(HttpContext ctx, string folder, string? name, Action<string> log)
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
            log($"手机传来 {clean} 没传完：{e.Message}");
            return Results.BadRequest(new { error = "没传完，连接断了" });
        }
        var info = new FileInfo(target);
        log($"手机传来 {info.Name}（{Mb(info.Length)}）→ {folder}");
        return Results.Ok(new { ok = true, message = $"已存到电脑：{info.Name}", name = info.Name, folder });
    }

    /// <summary>列表里的一个文件（只认 Id，手机给不了任意路径）</summary>
    static FileInfo? Find(string id)
    {
        string? path;
        lock (gate) path = queue.FirstOrDefault(q => q.Id == id)?.Path;
        if (path == null) return null;
        var file = new FileInfo(path);
        return file.Exists ? file : null;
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
        ".pdf" => "application/pdf",
        ".txt" => "text/plain; charset=utf-8",
        _ => "application/octet-stream",
    };

    static string Mb(long bytes) => $"{bytes / 1024.0 / 1024:F1} MB";

    static void TryDelete(string path)
    {
        try { File.Delete(path); } catch (Exception) { }
    }

    sealed record FolderChange(string? Inbox);
    sealed record AddRequest(List<string>? Paths);
    sealed record ClipRequest(string? Text);
}
