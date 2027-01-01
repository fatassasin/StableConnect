using System.ComponentModel;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using StableConnect.Remote;

// ═══════════════════════════════════════════════════════════════════════════
// StableConnect 遥控器
//
// 工作方式：电脑上运行一个小型网页服务器（HTTP 服务），
//   手机通过 Tailscale 访问 http://电脑的Tailscale地址:18765
//   → 打开网页点按钮，或用"快捷指令"直接调用 /api/... 接口
//   → 程序收到请求后执行锁屏、调音量等操作
//
// 安全：
//   1. 只监听 Tailscale 地址和本机 127.0.0.1，家里局域网、公网都访问不到
//   2. 每个 /api 请求都必须带正确的令牌（X-Token 请求头）
//   3. Tailscale 本身对传输做了端到端加密，所以这里用 http 也不会被窃听
// ═══════════════════════════════════════════════════════════════════════════

// 没有命令行窗口时（平时都是这样）设置编码会出错，忽略
try { Console.OutputEncoding = Encoding.UTF8; } catch (IOException) { }
Native.SetProcessDpiAwarenessContext(Native.DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

// ── 命令行参数 ──────────────────────────────────────────────────────────
//   --autostart          开机自启时用（不弹"已在后台运行"的提示）
//   --quit               让正在运行的遥控器退出（会先把屏幕设置改回原样），等它退完
//   --enable-autostart   把"现在这个" exe 设成开机自启，然后直接结束（安装脚本用）
//   --disable-autostart  取消开机自启，然后直接结束
if (args.Contains("--enable-autostart") || args.Contains("--disable-autostart"))
{
    AutoStart.Set(args.Contains("--enable-autostart"));
    Console.WriteLine(AutoStart.IsOn ? "已设为开机自动启动" : "已取消开机自动启动");
    return;
}
bool autostarted = args.Contains("--autostart");

// 同一时间只能运行一个遥控器（端口只有一个）
// 遥控器是管理员身份时，普通身份的 --quit / 再开一个 也要能打开这几个"信号"，所以显式允许你自己的账号
using var instance = Elevation.SharedMutex(@"Local\StableConnect.Remote", out bool firstInstance);
using var showSignal = Elevation.SharedEvent(@"Local\StableConnect.Remote.Show");
using var quitSignal = Elevation.SharedEvent(@"Local\StableConnect.Remote.Quit");
if (args.Contains("--quit"))
{
    if (firstInstance) return; // 本来就没在运行
    quitSignal.Set();
    try { instance.WaitOne(TimeSpan.FromSeconds(30)); }
    catch (AbandonedMutexException) { } // 它退出了（没来得及"交还"也算）
    Console.WriteLine("遥控器已退出");
    return;
}
if (!firstInstance)
{
    // 已经有一个在运行：让它把运行记录窗口打开，告诉你它在哪
    showSignal.Set();
    return;
}

string configPath = Path.Combine(AppContext.BaseDirectory, "data", "config.json");
string dataDir = Path.GetDirectoryName(configPath)!;
Directory.CreateDirectory(dataDir);
Logger.Init(dataDir);
var config = AppConfig.LoadOrCreate(configPath);

WebApplication? app = null;
Tray.Start(configPath, onQuit: () =>
{
    if (app != null) app.Lifetime.StopApplication();
    else Environment.Exit(0);
});
Tray.SetStatus("正在启动……");
ThreadPool.RegisterWaitForSingleObject(showSignal, (_, _) => Tray.ShowLog(), null, -1, false);
ThreadPool.RegisterWaitForSingleObject(quitSignal, (_, _) =>
{
    if (app != null) app.Lifetime.StopApplication();
    else Environment.Exit(0);
}, null, -1, true);

// 上次看主屏时改过分辨率/缩放、没来得及改回来（比如遥控器被强行关掉）：先改回原样
MainDisplay.Init(dataDir, Log);
DisplayTopology.Init(dataDir, Log);
VirtualDisplay.KeepPath = Path.Combine(dataDir, "prefs-pc.json"); // 界面编辑器里的电脑设置（虚拟屏驱动常驻）
DevicePrefs.Init(dataDir);
// 手机 App 的新版：自动从 GitHub 下载打包好的安装包
AppUpdates.Init(dataDir, config.UpdateRepo, Log);
PcMute.Init(dataDir, Log); // 手机放声音时电脑静音；上次没恢复的先恢复
DefaultDevice.InUse = () => ScreenStream.Active; // 实时画面开着时自己选的 Reach speaker / Reach mic 不换掉
DefaultDevice.Init(dataDir, Log); // 默认麦克风 / 扬声器停在虚拟声卡上的话换回真设备
TailscaleHttps.Init(config.Port, Log);
PhoneFiles.Init(config, configPath);

Tray.SetStatus("正在等待 Tailscale 连接……");
IPAddress? tailscaleIp = await TailscaleNet.WaitForIpAsync(TimeSpan.FromSeconds(120));

var builder = WebApplication.CreateBuilder(new WebApplicationOptions
{
    Args = args,
    // 从任何目录启动都能找到 wwwroot 里的网页
    ContentRootPath = AppContext.BaseDirectory,
});
builder.Logging.SetMinimumLevel(LogLevel.Warning);
builder.WebHost.ConfigureKestrel(kestrel =>
{
    // 只在这两个地址上"开门"。监听 0.0.0.0 等于对所有网络开门，遥控电脑的程序绝对不能这样
    kestrel.Listen(IPAddress.Loopback, config.Port);
    if (tailscaleIp != null) kestrel.Listen(tailscaleIp, config.Port);
});

app = builder.Build();

// ── 0. 任何接口出错时，返回一句能看懂的话，并在运行记录里写下详细原因 ──────
app.UseExceptionHandler(errApp => errApp.Run(async ctx =>
{
    var error = ctx.Features.Get<Microsoft.AspNetCore.Diagnostics.IExceptionHandlerFeature>()?.Error;
    Log($"出错 {ctx.Request.Path}：{error?.GetType().Name} {error?.Message}");
    ctx.Response.StatusCode = 500;
    await ctx.Response.WriteAsJsonAsync(new { error = "电脑端执行失败，详情见电脑上的运行记录" });
}));

// ── 1. 访问日志 + 令牌检查（"中间件"：每个请求进来都先经过这里）──────────
app.Use(async (ctx, next) =>
{
    var path = ctx.Request.Path;
    if (!path.StartsWithSegments("/api"))
    {
        await next();
        return;
    }

    string from = ctx.Connection.RemoteIpAddress?.ToString() ?? "?";
    if (!config.TokenMatches(ctx.Request.Headers["X-Token"].FirstOrDefault()))
    {
        Log($"拒绝 {from} {ctx.Request.Method} {path}（令牌错误）");
        await Task.Delay(1000); // 故意慢一秒，让暴力猜令牌变得不可行
        ctx.Response.StatusCode = StatusCodes.Status401Unauthorized;
        await ctx.Response.WriteAsJsonAsync(new { error = "令牌错误" });
        return;
    }

    // 手机每 5 秒查一次状态（界面编辑器的侧栏也会一直问剪贴板取走没有），不记，免得运行记录全是这个
    if (!(HttpMethods.IsGet(ctx.Request.Method) && (path.Equals("/api/status") || path.Equals("/api/clipboard/phone"))))
        Log($"{from} {ctx.Request.Method} {path}");
    await next();
});

// ── 2. 手机上看到的网页（wwwroot/index.html）────────────────────────────
app.UseDefaultFiles();
app.UseStaticFiles();

// ── 3. 接口 ─────────────────────────────────────────────────────────────
// AltStore 下载手机 App 安装包（不走 /api，带不了令牌；用配置里的下载密钥，只能下载这一个文件）
app.MapGet("/dl/{key}/{file}", async (HttpContext ctx, string key, string file) =>
{
    string from = ctx.Connection.RemoteIpAddress?.ToString() ?? "?";
    // AltStore 里添加的"来源"：它会自己定时来看有没有新版
    if (config.DownloadKeyMatches(key) && TailscaleHttps.BaseUrl is { } https)
    {
        if (file == "source.json" && AppUpdates.SourceJson($"{https}/dl/{config.DownloadKey}") is { } source)
        {
            AppUpdates.Poke();
            Log($"AltStore 来看有没有新版（第 {AppUpdates.Current?.Number} 版）");
            return Results.Text(source, "application/json");
        }
        if (file == "icon.png" && AppUpdates.IconFile() is { } icon) return Results.File(icon, "image/png");
    }
    var ipa = AppUpdates.CurrentFile();
    if (!config.DownloadKeyMatches(key) || ipa == null || !string.Equals(file, ipa.Name, StringComparison.OrdinalIgnoreCase))
    {
        Log($"拒绝 {from} 下载安装包（地址不对或已过期）");
        await Task.Delay(1000);
        return Results.NotFound();
    }
    Log($"{from} 下载安装包 {ipa.Name}（{ipa.Length / 1024 / 1024.0:F1} MB）");
    return Results.File(ipa.FullName, "application/octet-stream", "Reach.ipa", enableRangeProcessing: true);
});

var api = app.MapGroup("/api");

api.MapGet("/status", async () => Results.Ok(await PcActions.StatusAsync()));

api.MapPost("/lock", () => { PcActions.Lock(); return Ok("已锁屏"); });

api.MapPost("/sleep", () => { PcActions.SleepSoon(); return Ok("1 秒后进入睡眠"); });

api.MapPost("/monitor-off", () => { PcActions.MonitorOff(); return Ok("已关闭显示器"); });

api.MapPost("/shutdown", (int? delay) =>
{
    // 倒计时显示在手机上，秒数手机上自己填、不设上限；倒计时中再按一次 = 马上关
    int seconds = Math.Max(delay ?? 5, 0);
    return Ok(PcActions.Shutdown(seconds) ? "马上关机" : $"{seconds} 秒后关机，可以取消");
});

api.MapPost("/shutdown/cancel", () =>
    PcActions.CancelShutdown() ? Ok("已取消关机") : Ok("当前没有待执行的关机"));

api.MapPost("/restart", (int? delay) =>
{
    int seconds = Math.Max(delay ?? 5, 0);
    return Ok(PcActions.Restart(seconds) ? "马上重启" : $"{seconds} 秒后重启，可以取消");
});

// 注销：先回话再注销（注销会把遥控器自己也关掉）
api.MapPost("/logoff", () =>
{
    _ = Task.Run(async () => { await Task.Delay(800); PcActions.Logoff(); });
    return Ok("马上注销");
});

// /api/key/up、/api/key/down?times=5、/api/key/mute、/api/key/playpause ……
api.MapPost("/key/{name}", (string name, int? times) =>
{
    if (!PcActions.MediaKeys.TryGetValue(name.ToLowerInvariant(), out byte vk))
        return Results.BadRequest(new { error = $"不支持的按键：{name}" });
    PcActions.PressKey(vk, Math.Clamp(times ?? 1, 1, 50));
    return Ok("好");
});

// 按一组键：POST /api/combo?k=ctrl,shift,esc（实时画面的快捷键菜单在没有画面连接时用，比如界面编辑器里）
api.MapPost("/combo", (string? k) =>
{
    var keys = (k ?? "").Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
    if (keys.Length is 0 or > 6) return Results.BadRequest(new { error = "按键不对" });
    var error = InputInjector.PressCombo(keys);
    return error == null ? Ok("好") : Results.BadRequest(new { error });
});

// 主音量：GET 读 {level:0~100, muted}；PUT /api/volume?level=40（&muted=1/0）设好后返回同样的东西
api.MapGet("/volume", () =>
{
    try
    {
        var (level, muted) = SystemVolume.Get();
        return Results.Ok(new { level, muted });
    }
    catch (Exception e) when (e is InvalidOperationException or COMException)
    {
        return Results.Conflict(new { error = e is InvalidOperationException ? e.Message : "读不到电脑音量" });
    }
});

api.MapPut("/volume", (int? level, int? muted) =>
{
    try
    {
        var (l, m) = SystemVolume.Set(level, muted is null ? null : muted != 0);
        return Results.Ok(new { level = l, muted = m });
    }
    catch (Exception e) when (e is InvalidOperationException or COMException)
    {
        return Results.Conflict(new { error = e is InvalidOperationException ? e.Message : "改不了电脑音量" });
    }
});

// 读剪贴板：直接返回纯文本，快捷指令拿到后可以直接"拷贝至剪贴板"
api.MapGet("/clipboard", () => Results.Text(PcActions.GetClipboardText(), "text/plain", Encoding.UTF8));

// 写剪贴板：支持两种格式
//   纯文本请求体（快捷指令选"文件"）或 JSON {"text": "..."}（快捷指令选"JSON"）
api.MapPost("/clipboard", async (HttpRequest req) =>
{
    string text;
    if (req.HasJsonContentType())
    {
        using var doc = await JsonDocument.ParseAsync(req.Body);
        text = doc.RootElement.TryGetProperty("text", out var t) ? t.GetString() ?? "" : "";
    }
    else
    {
        using var reader = new StreamReader(req.Body, Encoding.UTF8);
        text = await reader.ReadToEndAsync();
    }
    if (text.Length == 0) return Results.BadRequest(new { error = "内容为空" });

    PcActions.SetClipboardText(text);
    return Ok($"已复制到电脑剪贴板（{text.Length} 个字）");
});

// /api/screenshot?scale=0.5&quality=70
api.MapGet("/screenshot", (double? scale, long? quality) =>
{
    try
    {
        byte[] jpg = PcActions.ScreenshotJpeg(scale ?? 0.5, quality ?? 70);
        return Results.File(jpg, "image/jpeg");
    }
    catch (Win32Exception)
    {
        return Results.Conflict(new { error = "电脑处于锁屏状态，Windows 不允许截图" });
    }
});

api.MapGet("/apps", () => { lock (config.Apps) return Results.Ok(config.Apps.Keys.ToList()); });

// 电脑上装了哪些程序（开始菜单里的快捷方式）：手机 / 界面编辑器"添加程序"时从这里挑
api.MapGet("/apps/installed", () => Results.Json(new { apps = InstalledApps.List() }));

// 加一个（或改一个）能从手机打开的程序：{"command": "C:\\...\\xxx.exe 或 .lnk"}
api.MapPut("/apps/{name}", async (string name, HttpRequest req) =>
{
    name = name.Trim();
    if (name.Length is 0 or > 20 || name.IndexOfAny(['/', '\\', '?', '#']) >= 0)
        return Results.BadRequest(new { error = "名字要 1–20 个字，不能有 / \\ ? #" });
    string? command;
    try
    {
        using var doc = await JsonDocument.ParseAsync(req.Body);
        command = doc.RootElement.TryGetProperty("command", out var c) ? c.GetString()?.Trim().Trim('"') : null;
    }
    catch (JsonException) { return Results.BadRequest(new { error = "格式不对" }); }
    if (!InstalledApps.IsLaunchable(command))
        return Results.BadRequest(new { error = "找不到这个程序：要填 .exe / .lnk 的完整路径（或者从列表里选）" });
    lock (config.Apps)
    {
        config.Apps[name] = command!;
        AppConfig.SaveApps(configPath, config.Apps);
    }
    Log($"程序：加了「{name}」");
    return Ok($"加好了「{name}」");
});

api.MapDelete("/apps/{name}", (string name) =>
{
    lock (config.Apps)
    {
        if (!config.Apps.Remove(name)) return Results.NotFound(new { error = $"没有「{name}」" });
        AppConfig.SaveApps(configPath, config.Apps);
    }
    Log($"程序：删了「{name}」");
    return Ok($"删掉了「{name}」");
});

api.MapPost("/apps/{name}", (string name) =>
{
    string? command;
    lock (config.Apps) config.Apps.TryGetValue(name, out command);
    if (command == null)
        return Results.NotFound(new { error = $"没有名为「{name}」的程序，请在 config.json 的 Apps 里添加" });
    PcActions.Launch(command);
    return Ok($"已打开 {name}");
});

// 主页布局（哪些按钮、什么顺序、叫什么名字）：手机和界面编辑器里改，存在电脑的 data\layout.json，
// 这样改一次，所有设备下次打开都一样。没有保存过 = 204，App 用默认布局
string layoutPath = Path.Combine(dataDir, "layout.json");

api.MapGet("/layout", () => File.Exists(layoutPath)
    ? Results.Text(File.ReadAllText(layoutPath, Encoding.UTF8), "application/json", Encoding.UTF8)
    : Results.NoContent());

api.MapPut("/layout", async (HttpRequest req) =>
{
    const int maxBytes = 256 * 1024;
    using var buffer = new MemoryStream();
    await req.Body.CopyToAsync(buffer);
    if (buffer.Length > maxBytes) return Results.BadRequest(new { error = "布局太大了" });
    try
    {
        using var doc = JsonDocument.Parse(buffer.ToArray());
        if (doc.RootElement.ValueKind != JsonValueKind.Object
            || !doc.RootElement.TryGetProperty("sections", out var sections)
            || sections.ValueKind != JsonValueKind.Array)
            return Results.BadRequest(new { error = "布局格式不对" });
    }
    catch (JsonException)
    {
        return Results.BadRequest(new { error = "布局格式不对" });
    }
    // 先写临时文件再替换，写到一半断电也不会留下半个文件
    string tmp = layoutPath + ".tmp";
    await File.WriteAllBytesAsync(tmp, buffer.ToArray());
    File.Move(tmp, layoutPath, overwrite: true);
    return Ok("布局已保存");
});

api.MapDelete("/layout", () =>
{
    File.Delete(layoutPath);
    return Ok("已恢复默认布局");
});

// 现在开着的程序窗口（按程序归在一起，从最前到最后）：手机"画面"页排窗口顺序用
api.MapGet("/windows", () => Results.Json(new { windows = WindowOrder.List() }));

// 存在电脑上的一组设置（比如 live = 实时画面设置）。&dev=phone / ipad / pc：每种设备各存各的（见 DevicePrefs）
static bool PrefsName(string name) => name.Length is > 0 and <= 20 && name.All(c => c is >= 'a' and <= 'z');
api.MapGet("/prefs/{name}", (string name, string? dev) =>
{
    if (!PrefsName(name)) return Results.NotFound(new { error = "没有这组设置" });
    string path = DevicePrefs.ReadPath(name, dev);
    return File.Exists(path) ? Results.Text(File.ReadAllText(path), "application/json") : Results.NoContent();
});
api.MapPut("/prefs/{name}", async (string name, string? dev, HttpRequest req) =>
{
    if (!PrefsName(name)) return Results.NotFound(new { error = "没有这组设置" });
    using var buffer = new MemoryStream();
    await req.Body.CopyToAsync(buffer);
    if (buffer.Length > 64 * 1024) return Results.BadRequest(new { error = "设置太大了" });
    bool pauseMusic;
    try
    {
        using var doc = JsonDocument.Parse(buffer.ToArray());
        if (doc.RootElement.ValueKind != JsonValueKind.Object) return Results.BadRequest(new { error = "设置格式不对" });
        pauseMusic = doc.RootElement.TryGetProperty("pausebg", out var pb) && pb.ValueKind == JsonValueKind.True;
    }
    catch (JsonException)
    {
        return Results.BadRequest(new { error = "设置格式不对" });
    }
    string path = DevicePrefs.WritePath(name, dev);
    await File.WriteAllBytesAsync(path + ".tmp", buffer.ToArray());
    File.Move(path + ".tmp", path, overwrite: true);
    if (name == "pc") ScreenStream.KeepChanged(Log); // 虚拟屏驱动常驻开关可能改了
    if (name == "live") ScreenStream.PauseMusicChanged(dev, pauseMusic, Log);
    return Ok("设置已保存");
});

// 手机 ↔ 电脑传照片、视频
PhoneFiles.Map(api, Log);

// 手机 App 有没有新版：build = 电脑上备好的最新版本号（0 = 还没有），
// url = 给 AltStore 的下载地址（不用令牌，用下载密钥；地址按手机连进来的方式拼，保证手机能访问）
api.MapGet("/update", (HttpRequest req) =>
{
    AppUpdates.Poke();
    TailscaleHttps.Poke();
    var b = AppUpdates.Current;
    var file = AppUpdates.CurrentFile();
    if (b == null || file == null) return Results.Ok(new { build = 0, problem = AppUpdates.Problem });
    return Results.Ok(new
    {
        build = b.Number,
        title = b.Title,
        time = b.Time,
        size = file.Length,
        // AltStore 只肯从 https 下载：Tailscale 的 https 能用就给 https 地址，不然给 http（AltStore 会报错，App 会提示原因）
        url = TailscaleHttps.BaseUrl is { } https
            ? $"{https}/dl/{config.DownloadKey}/{b.File}"
            : $"http://{req.Host}/dl/{config.DownloadKey}/{b.File}",
        secure = TailscaleHttps.BaseUrl != null,
        // 在 AltStore 里添加的"来源"地址
        source = TailscaleHttps.BaseUrl is { } b2 && AppUpdates.HasSource ? $"{b2}/dl/{config.DownloadKey}/source.json" : null,
        problem = AppUpdates.Problem ?? TailscaleHttps.Problem,
    });
});

// 手机 App 的安装包：tools\ios-build.ps1 会把最新的 ipa 下载到项目的 publish\ios 里，
// 手机用网页下载后交给 AltStore 安装
api.MapGet("/ipa", () =>
{
    var ipa = AppUpdates.CurrentFile() ?? FindIpa();
    if (ipa == null)
        return Results.NotFound(new { error = "电脑上还没有安装包，请先运行 tools\\ios-build.ps1 下载" });
    Log($"下载安装包 {ipa.Name}（{ipa.Length / 1024 / 1024.0:F1} MB，{ipa.LastWriteTime:MM-dd HH:mm}）");
    return Results.File(ipa.FullName, "application/octet-stream", "Reach.ipa");
});

// 实时看屏幕（WebRTC）。请求体 {"sdp": "..."}（手机生成的 offer），返回 {"type":"answer","sdp":"..."}
// /api/stream/offer?fps=60&mbps=12                       看电脑主屏（分辨率、缩放保持原样）
// /api/stream/offer?fps=60&mbps=12&w=1920&h=1080&scale=150 看电脑主屏，临时换成 1920×1080、缩放 150%（停止后自动改回）
// /api/stream/offer?fps=60&mbps=12&virtual=1&w=1179&h=2556 看虚拟屏幕（分辨率由手机定；scale 不填 = 自动）
//   加 &solo=1：看虚拟屏幕时把电脑上的窗口都挪过去（显示器都不动），停止后放回原处
//   加 &cursor=0：画面里不画电脑的鼠标指针（手机用"模拟指针"时）
//   加 &remember=0：不按线路记住画质（每次从手机选的画质开始）
//   加 &codec=h265：用 H.265（手机不支持时自动退回 H.264）
//   加 &kf=1：每秒一个完整画面（丢包后恢复更快，画面稍糊）
//   加 &fec=15：多发 15% 的纠错包（丢了包手机自己补，不用等电脑重发；手机不支持 FlexFEC 时不发）
//   加 &fec=auto：纠错包自动（按路上丢包、延迟、线路、码率在 0 / 15 / 30 / 50% 之间调）
//   加 &adapt=0：网差时也不自动降低清晰度（一直按 mbps 发）
//   加 &primary=1：看虚拟屏幕时把它设成主屏（看完恢复）。不带 = 不设：老版本 App 不知道这个设置，按老样子来
//   加 &qauto=1：画质"自动"——在家（局域网）最高按 mbps，不在家最高 6 Mbps（省流量），具体按网速自动调
//   加 &fpsfix=1：一直按 fps 发（网差自动降画质时只降码率，不降帧数）。不带 = 码率低的档帧数跟着降
//   加 &audio=1：带声音，电脑正在放的声音传给手机（Opus，约 96 kbps）；&audio=2：带声音但先不放电脑声音。
//     两种都能收手机的麦克风（放进虚拟麦克风 VB-CABLE）。之后手机点喇叭 / 麦克风按钮时用数据通道 {"t":"sound",...} 开关
//   加 &muteall=1：静音被控端——手机喇叭开没开，电脑自己都不出声（看完恢复）
//   加 &pausebg=1：进来时暂停电脑上正在放的 YouTube、音乐，完全退出后接着放
api.MapPost("/stream/offer", async (HttpRequest req, int? fps, int? fpsfix, int? qauto, int? mbps, int? @virtual, int? w, int? h, int? scale, int? solo, int? cursor, int? remember, string? codec, int? kf, string? fec, int? adapt, int? primary, int? audio, string? dev, int? muteall, int? pausebg) =>
{
    var body = await JsonSerializer.DeserializeAsync<Dictionary<string, string>>(req.Body);
    if (body == null || !body.TryGetValue("sdp", out var offer) || string.IsNullOrWhiteSpace(offer))
        return Results.BadRequest(new { error = "缺少 sdp" });

    bool isVirtual = @virtual == 1;
    var (width, height) = isVirtual
        ? VirtualDisplay.Normalize(w ?? 1920, h ?? 1080)
        : (w is > 0 && h is > 0 ? (w.Value, h.Value) : (0, 0));
    var options = new ScreenStream.Options(
        Fps: Math.Clamp(fps ?? 60, 5, 60),
        Mbps: Math.Clamp(mbps ?? 12, 1, 50),
        Virtual: isVirtual,
        Width: width,
        Height: height,
        Scale: Math.Clamp(scale ?? 0, 0, 500),
        Solo: isVirtual && solo == 1,
        Cursor: cursor != 0,
        Remember: remember != 0,
        Codec: codec == "h265" ? "h265" : "h264",
        FastRecover: kf == 1,
        Fec: fec == "auto" ? -1 : int.TryParse(fec, out var fp) ? Math.Clamp(fp, 0, 50) : 0, // &fec=15 = 多发 15%；&fec=auto = 自动
        Adapt: adapt != 0, // &adapt=0 = 网差时也不自动降低清晰度
        // &primary=1 = 虚拟屏幕设成主屏（换主屏后触摸坐标的换算见 InputInjector.CheckShift）
        Primary: primary == 1,
        Audio: audio is 1 or 2 ? audio.Value : 0,
        FixedFps: fpsfix == 1,
        AutoTop: qauto == 1,
        MuteAll: muteall == 1,
        PauseMusic: pausebg == 1,
        Device: dev); // &dev=phone / ipad / pc：按这台设备自己的设置排窗口
    try
    {
        var answer = await ScreenStream.StartAsync(offer, tailscaleIp, req.HttpContext.Connection.RemoteIpAddress, options, Log);
        return Results.Ok(new { type = "answer", sdp = answer });
    }
    catch (InvalidOperationException e)
    {
        return Results.BadRequest(new { error = e.Message });
    }
});

// 手机据此决定显示哪些选项：虚拟屏幕驱动装了没有、能选的缩放、主屏现在/原来的分辨率和缩放、主屏支持的分辨率
api.MapGet("/stream/info", () => Results.Ok(new
{
    virtualDisplay = VirtualDisplay.IsInstalled,
    virtualScales = new[] { 100, 125, 150, 175, 200, 225, 250, 300 },
    main = MainDisplay.Info(),
}));

// 手机刚点进实时画面：先把虚拟屏幕开好（和建连接同时做）。/api/stream/warm?w=1179&h=2556
api.MapPost("/stream/warm", (int? w, int? h) =>
{
    var (width, height) = VirtualDisplay.Normalize(w ?? 1920, h ?? 1080);
    ScreenStream.Warm(width, height, Log);
    return Ok("好");
});

// 视频卡死时手机拿截图保底：/api/stream/snapshot?max=1280&quality=55（截正在看的那块屏幕）
api.MapGet("/stream/snapshot", (int? max, long? quality) =>
{
    try
    {
        var jpg = ScreenStream.Snapshot(Math.Clamp(max ?? 1280, 320, 3840), quality ?? 55);
        return jpg == null ? Results.NotFound(new { error = "现在没有在看实时画面" }) : Results.File(jpg, "image/jpeg");
    }
    catch (Win32Exception)
    {
        return Results.Conflict(new { error = "电脑处于锁屏状态，Windows 不允许截图" });
    }
});

// 手机看实时画面时一直连着这个（几乎不传东西）。App 被划掉时手机系统会马上断开它，电脑据此马上
// 放回窗口、关虚拟屏幕，比等心跳超时（4 秒）快。每 15 秒写一个空行，免得路上的设备当它闲着掐掉
api.MapGet("/stream/alive", async Task<IResult> (HttpContext ctx) =>
{
    var abort = ctx.RequestAborted;
    ctx.Response.ContentType = "text/plain; charset=utf-8";
    ctx.Response.Headers.CacheControl = "no-store";
    try
    {
        while (true)
        {
            await ctx.Response.WriteAsync("\n", abort);
            await ctx.Response.Body.FlushAsync(abort);
            await Task.Delay(TimeSpan.FromSeconds(15), abort);
        }
    }
    catch (OperationCanceledException) { }
    catch (IOException) { }
    if (!app.Lifetime.ApplicationStopping.IsCancellationRequested) await ScreenStream.AliveClosedAsync();
    return Results.Empty;
});

// now=1：手机退出实时画面，窗口马上放回原处、虚拟屏幕马上关；不带 = 过几秒再收拾（方便重连）
api.MapPost("/stream/stop", (int? now) => { ScreenStream.StopAll(now == 1); return Ok("已停止"); });

// ── 4. 启动 ─────────────────────────────────────────────────────────────
Logger.Plain("");
Logger.Plain("Reach 遥控器已启动（在任务栏右下角的图标里）");
Logger.Plain($"  本机测试： http://127.0.0.1:{config.Port}");
if (tailscaleIp != null)
    Logger.Plain($"  手机访问： http://{tailscaleIp}:{config.Port}");
else
    Logger.Plain("  警告：没找到 Tailscale 地址，手机暂时连不上。请确认 Tailscale 已连接后重启本程序");
Logger.Plain($"  访问令牌在配置文件里：{configPath}");
Logger.Plain("");

// 遥控器关闭时：停止看屏幕，关掉虚拟屏幕（不留一块多余的屏），主屏改回原样。
// 正常退出、注销、关机都走这里（只做一次）
int cleanedUp = 0;
void CleanUp()
{
    if (Interlocked.Exchange(ref cleanedUp, 1) == 1) return;
    ScreenStream.StopAll();
    MainDisplay.RestoreNow(Log);
    DisplayTopology.RestoreNow(Log);
    WindowMover.RestoreNow(Log);
    WindowOrder.RestoreNow(null, Log);
    VirtualDisplay.TurnOffNow(Log);
}
app.Lifetime.ApplicationStopping.Register(CleanUp);
// 注销 / 关机时 Windows 不会好好通知后台程序退出，这里先把屏幕设置改回去
Microsoft.Win32.SystemEvents.SessionEnding += (_, _) => CleanUp();

try
{
    await app.StartAsync();
    ScreenStream.KeepChanged(Log); // 虚拟屏驱动常驻：开机后先把驱动开好
    ScreenStream.WatchStray(Log);
}
catch (Exception e)
{
    // 最常见：端口被别的程序占了
    Log($"启动失败：{e.Message}");
    Tray.SetStatus("启动失败，详情见运行记录");
    System.Windows.Forms.MessageBox.Show($"遥控器启动失败：{e.Message}\n\n详情见运行记录。", "Reach 遥控器");
    CleanUp();
    Tray.Stop();
    return;
}

if (tailscaleIp != null)
{
    Tray.SetStatus($"手机访问：http://{tailscaleIp}:{config.Port}");
    if (!autostarted)
        Tray.Balloon("遥控器已在后台运行", "图标在这里。点一下打开界面编辑器；右键可以查看运行记录、退出。");
}
else
{
    Tray.SetStatus("没找到 Tailscale，手机暂时连不上");
    Tray.Balloon("手机暂时连不上", "没找到 Tailscale 地址。请确认 Tailscale 已连接，然后退出并重新打开遥控器。",
        System.Windows.Forms.ToolTipIcon.Warning);
}

await app.WaitForShutdownAsync();
Tray.Stop();

static IResult Ok(string message) => Results.Ok(new { ok = true, message });

static void Log(string message) => Logger.Log(message);

// 从程序所在文件夹往上找 publish\ios\StableConnect.ipa（程序在项目里的 bin 下运行）
static FileInfo? FindIpa()
{
    for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
    {
        var file = new FileInfo(Path.Combine(dir.FullName, "publish", "ios", "StableConnect.ipa"));
        if (file.Exists) return file;
    }
    return null;
}
