using System.Runtime.InteropServices;
using System.Text.Json;

namespace StableConnect.Remote;

/// <summary>
/// 把手机发来的操作变成电脑上的鼠标、触摸和键盘输入。
///
/// 手机发的是 JSON 小消息（经 WebRTC 数据通道，和视频一样加密）：
///   {"t":"move","dx":3.5,"dy":-1}               鼠标相对移动（单位：被看的那块屏幕的像素）
///   {"t":"moveTo","x":0.5,"y":0.5}              鼠标移到某处（0~1，按屏幕宽高的比例）
///   {"t":"btn","b":"left","d":true}             按下 / 松开鼠标键（left / right / middle）
///   {"t":"wheel","dx":0,"dy":-120}              滚轮（120 = 一格）
///   {"t":"touch","p":[{"id":1,"x":0.3,"y":0.6,"s":"down"}]}
///                                               触摸：当前所有手指，s = down / move / up / cancel
///                                               （cancel：这根手指作废，Windows 不当成点击 / 长按；手机上"按住再拖"改用鼠标拖时发）
///                                               还带 "ms"：手指当时的时间，几条挤在一起到时按它放（见 TouchPacer）
///   {"t":"press","x":0.3,"y":0.6}               在这里长按（没有拖）：点鼠标右键
///   {"t":"text","s":"你好"}                     打字
///   {"t":"key","k":["ctrl","c"]}                按键 / 组合键
///   {"t":"app","d":1}                          切换程序（底部胶囊条往右滑 1、往左滑 -1；带 "back":true = 没松手又拖回来，见 AppSwitcher）
///
/// 鼠标和触摸都只落在"被看的那块屏幕"里，不会跑到别的屏幕上去。
/// 限制：遥控器是普通权限，以管理员身份运行的窗口（比如任务管理器）收不到这些输入（Windows 的安全规定）。
/// </summary>
public sealed class InputInjector : IDisposable
{
    readonly Action<string> log;
    readonly object gate = new();
    VirtualDisplay.Screen target;
    double cursorX, cursorY;          // 自己记的光标位置（带小数，慢慢移动也不会丢）
    double wheelX, wheelY;            // 攒着的滚轮量

    IntPtr touchDevice;
    readonly Dictionary<long, Contact> contacts = new();
    long lastTouchTick;
    Timer? touchKeepAlive;
    int lastUpX, lastUpY;             // 最后抬起的手指在哪（桌面坐标）
    Timer? watch;                     // 手指都抬起后看一会儿（见 Watch）
    long watchStart;                  // 0 = 没在看
    bool edgeChecked;                 // 这次抬起后看过光标是不是停在最上沿了
    uint menuThread;                  // 点的那个浏览器窗口的线程（0 = 点的不是浏览器）
    HashSet<IntPtr> menusBefore = []; // 抬起时就有的小窗，不算
    readonly HashSet<IntPtr> oddWindows = []; // 像小菜单又对不上的置顶小窗，每个只记一次
    IntPtr touchMenu;                 // 正开着的"复制、粘贴"小菜单
    long menuShown;                   // 它什么时候弹出来的
    bool menuTapped;                  // 这一下点在小菜单上
    uint clipboardBefore;             // 点之前剪贴板的序号（只看变没变，不看内容）
    CursorShield? shield;             // 小菜单开着时垫在光标下面
    bool disposed;
    int edgeLogs, menuLogs;           // 最多记几条，免得刷屏

    sealed class Contact { public uint Slot; public int X, Y; public bool Primary; public bool Updated; }

    // 排查"点了没反应"用：这一段收到几条什么操作、电脑拒收了几次（只记次数，不记内容、不记打的字）
    readonly Dictionary<string, int> received = new();
    readonly AppSwitcher apps;
    int rejected;
    Task appQueue = Task.CompletedTask; // 切换程序一个一个来

    public InputInjector(VirtualDisplay.Screen target, Action<string> log)
    {
        this.target = target;
        this.log = log;
        apps = new AppSwitcher(log);
        LogTarget();
    }

    public void SetTarget(VirtualDisplay.Screen screen)
    {
        lock (gate)
        {
            pressTurn++;
            held = null;
            pacer.Clear();
            ReleaseAllTouches();
            EndWatch();
            target = screen;
        }
        LogTarget();
    }

    void LogTarget()
    {
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);
        log($"操作：点击范围 {target.Width}×{target.Height}，左上角在 ({target.X},{target.Y})；整个桌面 ({vx},{vy}) {vw}×{vh}");
        var sh = DisplayTopology.Shift;
        if (sh != (0, 0))
            log($"操作：虚拟屏幕当主屏中（整个桌面比原来挪了 ({-sh.X},{-sh.Y})），触摸坐标按原来的布局换算");
    }

    /// <summary>这一段收到的操作次数，例如"触摸 12、鼠标移动 30"；一条都没有时说明消息没到电脑</summary>
    public string Summary()
    {
        lock (gate)
        {
            if (received.Count == 0) return "操作：这一段一条操作都没收到（手机上的点击没传到电脑）";
            var names = new Dictionary<string, string>
            {
                ["move"] = "鼠标移动", ["moveTo"] = "鼠标定位", ["btn"] = "鼠标按键", ["wheel"] = "滚轮",
                ["touch"] = "触摸", ["press"] = "长按", ["text"] = "打字", ["key"] = "按键", ["app"] = "切换程序",
            };
            var parts = received.Select(kv => $"{(names.TryGetValue(kv.Key, out var n) ? n : kv.Key)} {kv.Value}");
            string bursts = pacer.Bursts > 0 ? $"；网络卡一下、触摸挤在一起到 {pacer.Bursts} 回，按原来的快慢放（最久晚 {pacer.MaxLate:F0} 毫秒）" : "";
            return "操作：这一段收到 " + string.Join("、", parts) + bursts + (rejected > 0 ? $"；电脑拒收 {rejected} 次（被点的窗口可能是管理员身份运行的）" : "");
        }
    }

    /// <summary>设环境变量 SC_DEBUG_INPUT=1 时，把收到的每条操作打印出来（排查问题用）</summary>
    static readonly bool Debug = Environment.GetEnvironmentVariable("SC_DEBUG_INPUT") == "1";

    readonly TouchPacer pacer = new();
    readonly System.Diagnostics.Stopwatch clock = System.Diagnostics.Stopwatch.StartNew();
    Thread? replay; // 放挤在一起到的触摸，第一次用到才开

    public void Handle(string json)
    {
        if (Debug) log("操作：" + json);
        var (ms, up) = Timing(json);
        lock (gate)
        {
            if (disposed) return;
            pacer.Add(json, ms, up, clock.Elapsed.TotalMilliseconds);
            RunDue();
            if (pacer.Count == 0) return;
            if (replay == null)
            {
                replay = new Thread(Replay) { IsBackground = true, Name = "TouchReplay", Priority = ThreadPriority.AboveNormal };
                replay.Start();
            }
            Monitor.PulseAll(gate);
        }
    }

    /// <summary>触摸消息里手指当时的时间、有没有手指抬起。别的消息、老版本 App 没有时间</summary>
    static (double? Ms, bool Up) Timing(string json)
    {
        if (!json.Contains("\"ms\"")) return (null, false);
        try
        {
            using var doc = JsonDocument.Parse(json);
            var m = doc.RootElement;
            if (!m.TryGetProperty("ms", out var v) || !v.TryGetDouble(out double ms) || !double.IsFinite(ms)) return (null, false);
            return (ms, m.GetProperty("p").EnumerateArray().Any(p => p.GetProperty("s").GetString() == "up"));
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException) { return (null, false); }
    }

    /// <summary>把到时间的都执行掉。返回最前面那条还要等几毫秒</summary>
    double RunDue()
    {
        while (!disposed && pacer.Count > 0)
        {
            double now = clock.Elapsed.TotalMilliseconds, wait = pacer.Wait(now);
            if (wait > 0) return wait;
            Run(pacer.Take(now));
        }
        return 0;
    }

    void Replay()
    {
        lock (gate)
        {
            while (!disposed)
            {
                double wait = 0;
                try { wait = RunDue(); }
                catch (Exception e) { log("操作出错：" + e.Message); } // 这条线程上没人接，漏出去整个遥控器会退出
                if (disposed) return;
                if (pacer.Count == 0) Monitor.Wait(gate);
                else Monitor.Wait(gate, Math.Max(1, (int)wait));
            }
        }
    }

    void Run(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var m = doc.RootElement;
            lock (gate)
            {
                var kind = m.GetProperty("t").GetString() ?? "";
                if (kind is "move" or "moveTo" or "btn" or "wheel" or "touch" or "press" or "text" or "key" or "app")
                    received[kind] = received.GetValueOrDefault(kind) + 1;
                if (kind is "move" or "moveTo" or "btn" or "wheel") EndWatch();
                if (kind != "touch") { held = null; pressTurn++; }
                if (kind is "btn" or "text" or "key") pcMenuShown = false;
                if (kind is "btn" or "touch" or "press" or "text" or "key") apps.Used();
                switch (kind)
                {
                    case "move": MoveBy(Num(m, "dx"), Num(m, "dy")); break;
                    case "moveTo": MoveTo(target.X + Num(m, "x") * target.Width, target.Y + Num(m, "y") * target.Height); break;
                    case "btn":
                        string? which = m.GetProperty("b").GetString();
                        bool down = m.GetProperty("d").GetBoolean();
                        Button(which, down);
                        MouseTap(which, down);
                        break;
                    case "wheel": Wheel(Num(m, "dx"), Num(m, "dy")); break;
                    case "touch":
                        var points = m.GetProperty("p").EnumerateArray()
                            .Select(p => new Finger(p.GetProperty("id").GetInt64(), Num(p, "x"), Num(p, "y"), p.GetProperty("s").GetString() ?? "move")).ToList();
                        if (points.Any(p => p.State == "down")) pressTurn++;
                        bool tapped = FingerTap(points);
                        Deliver(points);
                        if (tapped && taps == 3) SelectField();
                        break;
                    case "press": Press(Num(m, "x"), Num(m, "y")); break;
                    case "text": Text(m.GetProperty("s").GetString() ?? ""); break;
                    case "key": Keys(m.GetProperty("k")); break;
                    case "app":
                        // 别的程序卡住时会等它一下，不能占着后面的操作
                        int way = Num(m, "d") < 0 ? -1 : 1;
                        bool back = m.TryGetProperty("back", out var b) && b.ValueKind == JsonValueKind.True;
                        var screen = target;
                        appQueue = appQueue.ContinueWith(_ => apps.Step(way, screen, back), TaskScheduler.Default);
                        break;
                }
            }
        }
        catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException or FormatException)
        {
            log("操作消息看不懂：" + e.Message);
        }
    }

    static double Num(JsonElement m, string name) =>
        m.TryGetProperty(name, out var v) && v.TryGetDouble(out var d) && double.IsFinite(d) ? d : 0;

    // ── 鼠标 ────────────────────────────────────────────────────────────────

    void MoveBy(double dx, double dy)
    {
        // 光标被电脑上的真鼠标挪走了（或者第一次用）：从屏幕中间开始
        if (GetCursorPos(out var p) && Inside(p.X, p.Y))
        {
            if (Math.Abs(p.X - Math.Floor(cursorX)) > 1 || Math.Abs(p.Y - Math.Floor(cursorY)) > 1) { cursorX = p.X; cursorY = p.Y; }
        }
        else { cursorX = target.X + target.Width / 2.0; cursorY = target.Y + target.Height / 2.0; }
        MoveTo(cursorX + dx, cursorY + dy);
    }

    bool Inside(int x, int y) => x >= target.X && y >= target.Y && x < target.X + target.Width && y < target.Y + target.Height;

    void MoveTo(double x, double y)
    {
        cursorX = Math.Clamp(x, target.X, target.X + target.Width - 1);
        cursorY = Math.Clamp(y, target.Y, target.Y + target.Height - 1);
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);
        var input = new INPUT { type = INPUT_MOUSE };
        input.mi.dx = (int)Math.Round((Math.Floor(cursorX) - vx) * 65535.0 / Math.Max(1, vw - 1));
        input.mi.dy = (int)Math.Round((Math.Floor(cursorY) - vy) * 65535.0 / Math.Max(1, vh - 1));
        input.mi.dwFlags = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
        Send(input);
    }

    void Button(string? which, bool down)
    {
        uint flag = (which, down) switch
        {
            ("left", true) => 0x0002, ("left", false) => 0x0004,
            ("right", true) => 0x0008, ("right", false) => 0x0010,
            ("middle", true) => 0x0020, ("middle", false) => 0x0040,
            _ => 0,
        };
        if (flag == 0) return;
        var input = new INPUT { type = INPUT_MOUSE };
        input.mi.dwFlags = flag;
        Send(input);
    }

    void Wheel(double dx, double dy)
    {
        wheelX += dx;
        wheelY += dy;
        // 精确滚动：攒够 1 个单位就发（触控板式的平滑滚动，大多数程序都支持）
        int sy = (int)wheelY, sx = (int)wheelX;
        if (sy != 0)
        {
            wheelY -= sy;
            var input = new INPUT { type = INPUT_MOUSE };
            input.mi.dwFlags = 0x0800; // MOUSEEVENTF_WHEEL
            input.mi.mouseData = sy;
            Send(input);
        }
        if (sx != 0)
        {
            wheelX -= sx;
            var input = new INPUT { type = INPUT_MOUSE };
            input.mi.dwFlags = 0x1000; // MOUSEEVENTF_HWHEEL
            input.mi.mouseData = sx;
            Send(input);
        }
    }

    // ── 触摸（Windows 的"合成触摸"，像真的触摸屏一样：拖动、双指缩放、长按右键都由 Windows 自己识别） ──

    /// <summary>手机发来的一根手指：X、Y 是 0~1 的比例，State = down / move / up / cancel</summary>
    readonly record struct Finger(long Id, double X, double Y, string State);

    // ── 长按 = 鼠标右键 ─────────────────────────────────────────────────────────
    // 手机上按住半秒内就取消了触摸（免得浏览器先选中一个词，接着拖就选不了字），抬起时没有拖过才发 press 过来。

    // Chrome（Claude 这类程序也是它的内核）收到触摸后 500 毫秒内，会把同一位置的鼠标消息当成触摸附带的，直接丢掉
    const int MouseAfterTouchMs = 600;
    int pressTurn;            // 每来一个新操作加一：排着的右键对不上就作废
    IntPtr selectedAll;       // 刚全选过、弹过右键菜单（里面可能点了"全选"）的浏览器：下一次点在选中的字上要用鼠标点，才能取消选中

    /// <summary>
    /// 点击、长按都换成真鼠标的程序。Claude 是浏览器的内核，但触摸点在选中的字上时它会弹完整的右键菜单，
    /// 触摸小菜单又一闪而过，所以干脆不让它知道有触摸（滑动、双指缩放还是触摸）。
    /// 点在选中的字上改点右键，弹它自己的菜单；菜单弹过了，再点就是左键，取消选中
    /// </summary>
    static readonly HashSet<string> MouseApps = new(StringComparer.OrdinalIgnoreCase) { "claude" };
    (IntPtr Root, bool Mouse) lastApp;
    const int SelectionWaitMs = 300; // 平时几毫秒就有结果；程序卡住就不等，当成普通点击
    bool pcMenuShown;                // 给选中的字弹过菜单了
    Task<bool>? onSelection;         // 按下时就去问"是不是按在选中的字上"，抬起时多半已经有结果

    bool UsesMouse(IntPtr root)
    {
        if (lastApp.Root == root) return lastApp.Mouse;
        GetWindowThreadProcessId(root, out uint pid);
        bool mouse = false;
        try { using var p = System.Diagnostics.Process.GetProcessById((int)pid); mouse = MouseApps.Contains(p.ProcessName); }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException) { }
        lastApp = (root, mouse);
        return mouse;
    }

    /// <summary>还要等多少毫秒，鼠标消息才不会被当成触摸附带的丢掉</summary>
    int MouseWait() => (int)Math.Clamp(lastTouchTick + MouseAfterTouchMs - Environment.TickCount64, 0, MouseAfterTouchMs);

    void Press(double x, double y)
    {
        if (contacts.Count > 0) return;
        int px = (int)(target.X + x * target.Width), py = (int)(target.Y + y * target.Height);
        if (shield?.Covers(px, py) == true) shield.Hide();
        var root = GetAncestor(WindowFromPoint(new POINT { X = px, Y = py }), 2 /* 最外层 */);
        bool chromium = ClassOf(root).StartsWith("Chrome_WidgetWin_");
        pcMenuShown = true;
        if (chromium) selectedAll = root;
        RightClickAfter(px, py, chromium ? MouseWait() : 0);
    }

    void RightClickAfter(int x, int y, int wait)
    {
        if (wait == 0) { RightClick(x, y); return; }
        int turn = pressTurn;
        Task.Run(async () =>
        {
            await Task.Delay(wait);
            lock (gate) if (turn == pressTurn && contacts.Count == 0 && !disposed) RightClick(x, y);
        });
    }

    void RightClick(int x, int y) => Click(x, y, "right");

    void Click(int x, int y, string button)
    {
        EndWatch();
        MoveTo(x, y);
        Button(button, true);
        Button(button, false);
    }

    (int X, int Y) At(Finger f) => ((int)(target.X + f.X * target.Width), (int)(target.Y + f.Y * target.Height));

    // ── 输入框里连点三下全选 ─────────────────────────────────────────────────────
    // 程序自己的连点三下只选一段（网页）或一行，这里等它处理完再按一次 Ctrl+A。不在输入框里就不管。

    const int TapGapMs = 500, TapSlop = 24; // 两下之间最多隔多久、最多偏多远（100% 缩放的像素）
    int taps;                               // 在同一个地方连着点了几下
    int tapX, tapY;                         // 第一下点的地方
    long tapTick;
    (long Id, int X, int Y, long Tick)? tapFinger;
    (int X, int Y)? tapButton;

    /// <summary>这一批触摸是不是刚好点完了一下（一根手指，没怎么动，不是长按）</summary>
    bool FingerTap(List<Finger> points)
    {
        if (points.Count != 1) { tapFinger = null; taps = 0; return false; }
        var (x, y) = At(points[0]);
        if (points[0].State == "down")
        {
            tapFinger = contacts.Count == 0 ? (points[0].Id, x, y, Environment.TickCount64) : null;
            return false;
        }
        if (tapFinger is not { } f) return false;
        double slop = HeldSlop * ScaleAt(f.X, f.Y);
        if (f.Id != points[0].Id || points[0].State == "cancel" || Math.Max(Math.Abs(x - f.X), Math.Abs(y - f.Y)) > slop)
        {
            tapFinger = null;
            taps = 0;
            return false;
        }
        if (points[0].State != "up") return false;
        tapFinger = null;
        CountTap(f.X, f.Y);
        return true;
    }

    void MouseTap(string? which, bool down)
    {
        if (which != "left") { taps = 0; tapButton = null; return; }
        int x = (int)Math.Floor(cursorX), y = (int)Math.Floor(cursorY);
        if (down) { tapButton = (x, y); return; }
        bool still = tapButton == (x, y);
        tapButton = null;
        if (!still) { taps = 0; return; }
        CountTap(x, y);
        if (taps == 3) SelectField();
    }

    void CountTap(int x, int y)
    {
        long now = Environment.TickCount64;
        bool again = taps > 0 && now - tapTick <= TapGapMs && Math.Max(Math.Abs(x - tapX), Math.Abs(y - tapY)) <= TapSlop * ScaleAt(x, y);
        if (again) taps++;
        else { taps = 1; tapX = x; tapY = y; }
        tapTick = now;
    }

    static double ScaleAt(int x, int y) => Math.Max(96, GetDpiForWindow(GetAncestor(WindowFromPoint(new POINT { X = x, Y = y }), 2))) / 96.0;

    void SelectField()
    {
        int x = tapX, y = tapY;
        long tick = tapTick;
        Task.Run(async () =>
        {
            await Task.Delay(80); // 等程序处理完第三下，不然它会盖掉全选
            var front = GetForegroundWindow();
            if (!FocusedText.FieldAt(x, y)) return;
            lock (gate)
            {
                // 这期间又点了别的、换了窗口：不按
                if (disposed || tick != tapTick || contacts.Count > 0 || held != null || GetForegroundWindow() != front) return;
                var error = PressCombo(["ctrl", "a"]);
                log("连点三下：全选输入框" + (error != null ? "，" + error : ""));
                pcMenuShown = false;
                // 触摸点在选中的字上不会取消选中，下一次点击换成鼠标
                if (ClassOf(front).StartsWith("Chrome_WidgetWin_")) selectedAll = front;
            }
        });
    }

    // ── 先扣住刚按下的那一下 ──────────────────────────────────────────────────
    // 手机按住 450 毫秒才取消触摸，浏览器内核的程序 500 毫秒就认成长按、弹自己的菜单，网络一抖就来不及。
    // 所以一根手指按在这类程序上时先不传，移动了、抬起了、来了第二根手指再补传；等来的是取消，程序就完全不知道有过这一下。

    const int HeldSlop = 12; // 挪动不到这么多（100% 缩放的像素）还扣着。程序自己也要挪过约 15 才开始滚动，不会觉得慢
    Finger? held;
    IntPtr heldRoot;
    double heldScale;

    void Deliver(List<Finger> points)
    {
        if (held is not { } h)
        {
            if (contacts.Count == 0 && points.Count == 1 && points[0].State == "down")
            {
                var (x, y) = At(points[0]);
                var root = GetAncestor(WindowFromPoint(new POINT { X = x, Y = y }), 2 /* 最外层 */);
                if (ClassOf(root).StartsWith("Chrome_WidgetWin_"))
                {
                    held = points[0];
                    heldRoot = root;
                    heldScale = Math.Max(96, GetDpiForWindow(root)) / 96.0;
                    // 菜单自己也是一个窗口，但不会到前台：点菜单里的项目不用问
                    onSelection = root == selectedAll || UsesMouse(root) && root == GetForegroundWindow() ? Task.Run(() => FocusedText.SelectionAt(x, y)) : null;
                    return;
                }
            }
            Touch(points);
            return;
        }
        if (points.Count == 1 && points[0].Id == h.Id)
        {
            if (points[0].State == "cancel") { held = null; return; }
            var (x0, y0) = At(h);
            var (x1, y1) = At(points[0]);
            if (points[0].State == "move" && Math.Max(Math.Abs(x1 - x0), Math.Abs(y1 - y0)) <= HeldSlop * heldScale) return;
            if (points[0].State == "up" && taps < 2 && onSelection is { } asked)
            {
                bool on = asked.Wait(SelectionWaitMs) && asked.Result;
                if (!on) { pcMenuShown = false; selectedAll = IntPtr.Zero; }
                else if (!pcMenuShown && UsesMouse(heldRoot))
                {
                    held = null;
                    selectedAll = IntPtr.Zero;
                    pcMenuShown = true;
                    int wait = MouseWait();
                    log($"触摸：点在选中的字上，弹程序自己的右键菜单{(wait > 0 ? $"（等 {wait} 毫秒）" : "")}");
                    RightClickAfter(x0, y0, wait);
                    return;
                }
            }
            // 点了一下。刚滑过就还用触摸：鼠标点击会被丢掉，而且多半是想让还在滑的页面停住
            if (points[0].State == "up" && MouseWait() == 0 && (heldRoot == selectedAll || UsesMouse(heldRoot)))
            {
                held = null;
                selectedAll = IntPtr.Zero;
                // 连点时手指每下都偏一点，差几个像素 Windows 就不认作双击：都点在第一下的地方
                if (taps >= 2) Click(tapX, tapY, "left"); else Click(x0, y0, "left");
                return;
            }
        }
        held = null;
        if (points.Any(p => p.Id == h.Id)) Touch([h]);
        Touch(points);
    }

    void Touch(List<Finger> points)
    {
        var at = target;
        if (touchDevice == IntPtr.Zero)
        {
            touchDevice = CreateSyntheticPointerDevice(PT_TOUCH, MaxContacts, 1 /* POINTER_FEEDBACK_DEFAULT */);
            if (touchDevice == IntPtr.Zero) { log("触摸：系统不支持合成触摸 " + Marshal.GetLastWin32Error()); return; }
            touchKeepAlive = new Timer(_ => KeepAlive(), null, 100, 100);
        }
        if (contacts.Count == 0)
        {
            CheckShift(); // 每次新的一下（没有手指按着时）看一下桌面有没有挪过
            if (points.Count > 0) BeforeTouch((int)(at.X + points[0].X * at.Width), (int)(at.Y + points[0].Y * at.Height));
        }

        var frame = new List<(Contact C, uint Flags)>();
        var seen = new HashSet<long>();
        foreach (var (id, fx, fy, s) in points)
        {
            int x = (int)Math.Clamp(at.X + fx * at.Width, at.X, at.X + at.Width - 1);
            int y = (int)Math.Clamp(at.Y + fy * at.Height, at.Y, at.Y + at.Height - 1);
            seen.Add(id);

            if (!contacts.TryGetValue(id, out var c))
            {
                if (s == "up") continue;
                var slot = FreeSlot();
                if (slot == null) continue; // 手指太多
                c = new Contact { Slot = slot.Value, Primary = contacts.Count == 0 };
                contacts[id] = c;
                c.X = x; c.Y = y;
                frame.Add((c, POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT));
                continue;
            }
            if (s == "cancel")
            {
                frame.Add((c, POINTER_FLAG_UP | POINTER_FLAG_CANCELED));
                contacts.Remove(id);
            }
            else if (s == "up")
            {
                if (!c.Updated)
                {
                    // 很快的轻点：手指按下后马上抬起。Windows 要先看到至少一次"还按着"才认作点击
                    Inject(contacts.Values.Select(k => (k, POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT)).ToList());
                    Thread.Sleep(15);
                }
                frame.Add((c, POINTER_FLAG_UP));
                contacts.Remove(id);
            }
            else
            {
                c.X = x; c.Y = y;
                frame.Add((c, POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT));
            }
        }
        // 手机没提到、但这边还按着的手指（消息丢了之类）：当作抬起
        foreach (var id in contacts.Keys.Where(k => !seen.Contains(k)).ToList())
        {
            frame.Add((contacts[id], POINTER_FLAG_UP));
            contacts.Remove(id);
        }
        if (frame.Count > 0) Inject(frame);
        if (contacts.Count == 0 && frame.Count > 0)
        {
            var last = frame[^1].C;
            lastUpX = last.X; lastUpY = last.Y;
            StartWatch();
        }
    }

    // ── 手指都抬起后看一会儿 ───────────────────────────────────────────────────
    // 触摸时光标是藏着的，但它的位置还在（点一下后 Windows 还会把它带到点的地方）。平时就让它待着：网页靠"鼠标停在这里"
    // 展开的东西才留得住。只有两种情况要管：
    //   停在屏幕最上沿：网页 / 全屏程序以为鼠标移到了顶上，一直把顶部的栏放下来 → 挪到最后点的地方；
    //   浏览器弹出了触摸的"复制、粘贴"小菜单：Windows 补发的"鼠标动了"会让它约 0.5 秒后收起 → 菜单开着时在光标下面垫个小窗。

    const int WatchMs = 1500;

    /// <summary>
    /// 手指要按下了。小菜单开着的话垫的小窗先不能撤：一撤，补发的"鼠标动了"就到了 Chrome，小菜单抢在这一下之前关掉，
    /// 点"复制"就点空了。等小菜单自己关了再撤（StartWatch、Watch）
    /// </summary>
    void BeforeTouch(int x, int y)
    {
        menuTapped = false;
        if (touchMenu == IntPtr.Zero) { EndWatch(); return; }
        if (shield?.Covers(x, y) == true) shield.Hide(); // 正好按在小窗上：让开，不然这一下就按给它了
        if (!IsWindowVisible(touchMenu) || !GetWindowRect(touchMenu, out var r) || x < r.Left || y < r.Top || x >= r.Right || y >= r.Bottom) return;
        menuTapped = true;
        clipboardBefore = GetClipboardSequenceNumber();
    }

    void StartWatch()
    {
        if (touchMenu != IntPtr.Zero && !IsWindowVisible(touchMenu)) MenuClosed();
        edgeChecked = false;
        var root = GetAncestor(WindowFromPoint(new POINT { X = lastUpX, Y = lastUpY }), 2 /* 最外层 */);
        menuThread = ClassOf(root).StartsWith("Chrome_WidgetWin_") ? GetWindowThreadProcessId(root, out _) : 0;
        menusBefore = TouchMenus();
        watchStart = Environment.TickCount64;
        watch ??= new Timer(_ => Watch());
        watch.Change(25, 25);
    }

    void Watch()
    {
        lock (gate)
        {
            if (watchStart == 0 || contacts.Count > 0) return;
            long t = Environment.TickCount64 - watchStart;
            if (!GetCursorPos(out var p)) return;
            if (!edgeChecked && t >= 150)
            {
                edgeChecked = true;
                if (Inside(p.X, p.Y) && p.Y <= target.Y + 1)
                {
                    if (edgeLogs++ < 5) log($"触摸：光标停在屏幕最上沿 ({p.X},{p.Y})，挪到点的地方 ({lastUpX},{lastUpY})");
                    MoveTo(lastUpX, lastUpY);
                    return;
                }
            }
            if (menuTapped && t >= 700)
            {
                menuTapped = false;
                if (menuLogs <= 8) log($"触摸：点了小菜单，剪贴板{(GetClipboardSequenceNumber() != clipboardBefore ? "变了" : "没变")}");
            }
            if (touchMenu != IntPtr.Zero && !IsWindowVisible(touchMenu)) MenuClosed();
            if (touchMenu == IntPtr.Zero && t < WatchMs)
            {
                touchMenu = TouchMenus().FirstOrDefault(h => !menusBefore.Contains(h));
                if (touchMenu != IntPtr.Zero)
                {
                    menuShown = Environment.TickCount64;
                    GetWindowRect(touchMenu, out var r);
                    if (menuLogs++ < 8) log($"触摸：浏览器弹出小菜单 {r.Right - r.Left}×{r.Bottom - r.Top}（抬起后第 {t} 毫秒），开着时在光标下面垫小窗");
                }
            }
            if (touchMenu != IntPtr.Zero)
            {
                if (shield?.Covers(p.X, p.Y) != true) (shield ??= new CursorShield()).Cover(p.X, p.Y);
            }
            else if (t >= WatchMs) EndWatch();
        }
    }

    void MenuClosed()
    {
        shield?.Hide();
        if (touchMenu != IntPtr.Zero && menuLogs <= 8) log($"触摸：小菜单开了 {Environment.TickCount64 - menuShown} 毫秒");
        touchMenu = IntPtr.Zero;
    }

    /// <summary>不看了：改用鼠标了，或者看够了时间也没有小菜单</summary>
    void EndWatch()
    {
        MenuClosed();
        if (watchStart == 0) return;
        watchStart = 0;
        watch?.Change(Timeout.Infinite, Timeout.Infinite);
    }

    /// <summary>
    /// 点的那个浏览器现在开着的触摸小菜单。它是单独一个小窗：置顶、不抢焦点、能点、扁扁一条（按钮高 40，加上边和阴影）。
    /// 鼠标悬停的提示条也是浏览器的置顶小窗，但鼠标会穿过去（WS_EX_TRANSPARENT），不算
    /// </summary>
    HashSet<IntPtr> TouchMenus()
    {
        var found = new HashSet<IntPtr>();
        if (menuThread == 0) return found;
        EnumThreadWindows(menuThread, (h, _) =>
        {
            const int Topmost = 0x8, Transparent = 0x20, NoActivate = 0x08000000;
            int ex = GetWindowLongW(h, -20);
            if (!IsWindowVisible(h) || (ex & Topmost) == 0 || !GetWindowRect(h, out var r)) return true;
            double scale = Math.Max(96, GetDpiForWindow(h)) / 96.0, w = (r.Right - r.Left) / scale, height = (r.Bottom - r.Top) / scale;
            bool menu = (ex & (Transparent | NoActivate)) == NoActivate && height is >= 36 and <= 110 && w is >= 36 and <= 700; // 只有"…"一个按钮时宽 49
            if (menu && ClassOf(h).StartsWith("Chrome_WidgetWin_")) found.Add(h);
            else if (oddWindows.Count < 6 && oddWindows.Add(h)) log($"触摸：浏览器有个置顶小窗，没当成小菜单：{ClassOf(h)} {w:0}×{height:0}，样式 {ex:X}");
            return true;
        }, 0);
        return found;
    }

    static string ClassOf(IntPtr h)
    {
        var name = new char[64];
        return new string(name, 0, h == IntPtr.Zero ? 0 : GetClassNameW(h, name, name.Length));
    }

    const uint MaxContacts = 10;

    // ── 换主屏后的坐标换算 ─────────────────────────────────────────────────────
    // 虚拟屏幕设成主屏 = 整个桌面挪了一下。Windows 查到的触摸范围是新的，但放合成触摸的手指时还按挪之前的
    // 布局算（不换算的话，点手机中央会落到原来主屏的左边）。所以坐标要加回挪走的那一段。
    // 每次新的一下都重新取（中途重连、恢复原来的显示器都会变），变了才写运行记录。

    (int X, int Y) shift;

    void CheckShift()
    {
        var now = DisplayTopology.Shift;
        if (now == shift) return;
        shift = now;
        log(now == (0, 0) ? "触摸：桌面已恢复，坐标不再换算" : $"触摸：坐标整体加 ({now.X},{now.Y})（按换主屏前的布局）");
    }

    /// <summary>桌面坐标 → 送给 Windows 的坐标</summary>
    POINT Map(int x, int y) => new() { X = x + shift.X, Y = y + shift.Y };

    uint? FreeSlot()
    {
        for (uint i = 0; i < MaxContacts; i++)
            if (!contacts.Values.Any(c => c.Slot == i)) return i;
        return null;
    }

    /// <summary>手指按着不动时也要不停地告诉 Windows "还按着"，否则它会认为手指消失了（长按就不灵了）</summary>
    void KeepAlive()
    {
        lock (gate)
        {
            if (contacts.Count == 0 || Environment.TickCount64 - lastTouchTick < 90) return;
            Inject(contacts.Values.Select(c => (c, POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT)).ToList());
        }
    }

    void ReleaseAllTouches()
    {
        if (contacts.Count == 0 || touchDevice == IntPtr.Zero) return;
        Inject(contacts.Values.Select(c => (c, POINTER_FLAG_UP)).ToList());
        contacts.Clear();
    }

    void Inject(List<(Contact C, uint Flags)> frame)
    {
        var arr = new POINTER_TYPE_INFO[frame.Count];
        for (int i = 0; i < frame.Count; i++)
        {
            var (c, flags) = frame[i];
            if (c.Primary) flags |= POINTER_FLAG_PRIMARY;
            if ((flags & POINTER_FLAG_UPDATE) != 0) c.Updated = true;
            ref var t = ref arr[i];
            t.type = PT_TOUCH;
            t.touch.pointerInfo.pointerType = PT_TOUCH;
            t.touch.pointerInfo.pointerId = c.Slot;
            t.touch.pointerInfo.pointerFlags = flags;
            var at = Map(c.X, c.Y);
            t.touch.pointerInfo.ptPixelLocation = at;
            t.touch.touchMask = 0x1 | 0x4; // 接触面积 + 压力
            t.touch.rcContact = new RECT { Left = at.X - 2, Top = at.Y - 2, Right = at.X + 2, Bottom = at.Y + 2 };
            t.touch.pressure = (flags & POINTER_FLAG_UP) != 0 ? 0u : 512u;
        }
        if (!InjectSyntheticPointerInput(touchDevice, arr, (uint)arr.Length))
        {
            rejected++;
            log("触摸：注入失败 " + Marshal.GetLastWin32Error());
        }
        lastTouchTick = Environment.TickCount64;
    }

    // ── 键盘 ────────────────────────────────────────────────────────────────

    void Text(string s)
    {
        var inputs = new List<INPUT>();
        foreach (char ch in s.Replace("\r\n", "\n"))
        {
            if (ch == '\n') { inputs.Add(Key(0x0D, false)); inputs.Add(Key(0x0D, true)); continue; }
            inputs.Add(new INPUT { type = INPUT_KEYBOARD, ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE } });
            inputs.Add(new INPUT { type = INPUT_KEYBOARD, ki = new KEYBDINPUT { wScan = ch, dwFlags = KEYEVENTF_UNICODE | KEYEVENTF_KEYUP } });
        }
        if (inputs.Count > 0) SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<INPUT>());
    }

    void Keys(JsonElement keys)
    {
        var error = PressCombo(keys.EnumerateArray().Select(k => k.GetString() ?? ""));
        if (error != null) log(error);
    }

    /// <summary>
    /// 按一下一组键（比如 ctrl、shift、esc）：按顺序按下，再倒着松开。
    /// 实时画面的数据通道和 /api/combo（界面编辑器里没有画面连接时用）都走这里。认不出的键返回原因，什么都不按
    /// </summary>
    public static string? PressCombo(IEnumerable<string> keys)
    {
        var vks = new List<ushort>();
        foreach (var k in keys)
        {
            var name = k.ToLowerInvariant();
            if (KeyNames.TryGetValue(name, out var vk)) vks.Add(vk);
            else if (name.Length == 1 && char.IsAsciiLetterOrDigit(name[0])) vks.Add(char.ToUpperInvariant(name[0]));
            else if (name.Length >= 2 && name[0] == 'f' && int.TryParse(name[1..], out int fn) && fn is >= 1 and <= 24) vks.Add((ushort)(0x6F + fn));
            // 符号键（快捷键里录的 Ctrl + / 、Ctrl + = 之类）：按现在的键盘布局找是哪个键
            else if (name.Length == 1 && VkKeyScanW(name[0]) is var scan && scan != -1)
            {
                // 单独按 + 这种要按住 Shift 才打得出来的：补上 Shift。前面已经按着 Ctrl 之类就不补（Ctrl + + 放大就是 Ctrl 和 = 那个键）
                if (vks.Count == 0 && (scan & 0x100) != 0) vks.Add(0x10);
                vks.Add((ushort)(scan & 0xFF));
            }
            else return "不认识的按键：" + name;
        }
        if (vks.Count == 0) return "没有要按的键";
        var inputs = new List<INPUT>();
        foreach (var vk in vks) inputs.Add(Key(vk, false));
        for (int i = vks.Count - 1; i >= 0; i--) inputs.Add(Key(vks[i], true));
        return SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<INPUT>()) == 0 ? "电脑没收下这组按键" : null;
    }

    static readonly Dictionary<string, ushort> KeyNames = new()
    {
        ["enter"] = 0x0D, ["backspace"] = 0x08, ["tab"] = 0x09, ["esc"] = 0x1B, ["space"] = 0x20,
        ["left"] = 0x25, ["up"] = 0x26, ["right"] = 0x27, ["down"] = 0x28,
        ["delete"] = 0x2E, ["home"] = 0x24, ["end"] = 0x23, ["pageup"] = 0x21, ["pagedown"] = 0x22,
        ["win"] = 0x5B, ["ctrl"] = 0x11, ["shift"] = 0x10, ["alt"] = 0x12,
        ["insert"] = 0x2D, ["prtsc"] = 0x2C, ["capslock"] = 0x14, ["menu"] = 0x5D, ["pause"] = 0x13, ["scrolllock"] = 0x91,
        ["rctrl"] = 0xA3, ["ralt"] = 0xA5, ["rshift"] = 0xA1, ["rwin"] = 0x5C,
        // 小键盘（小键盘的回车和主键盘的是同一个键码，靠 ForceExtended 区分）
        ["num0"] = 0x60, ["num1"] = 0x61, ["num2"] = 0x62, ["num3"] = 0x63, ["num4"] = 0x64,
        ["num5"] = 0x65, ["num6"] = 0x66, ["num7"] = 0x67, ["num8"] = 0x68, ["num9"] = 0x69,
        ["nummul"] = 0x6A, ["numadd"] = 0x6B, ["numsub"] = 0x6D, ["numdot"] = 0x6E, ["numdiv"] = 0x6F,
        ["numenter"] = ForceExtended | 0x0D, ["numlock"] = 0x90,
        // 多媒体键
        ["volmute"] = 0xAD, ["voldown"] = 0xAE, ["volup"] = 0xAF,
        ["medianext"] = 0xB0, ["mediaprev"] = 0xB1, ["mediastop"] = 0xB2, ["mediaplay"] = 0xB3,
        ["browserback"] = 0xA6, ["browserforward"] = 0xA7, ["browserrefresh"] = 0xA8,
        ["browsersearch"] = 0xAA, ["browserfav"] = 0xAB, ["browserhome"] = 0xAC, ["mail"] = 0xB4, ["calc"] = 0xB7,
    };

    /// <summary>键码上加这一位 = 一定带"扩展键"标记发</summary>
    const ushort ForceExtended = 0x100;

    static readonly HashSet<ushort> Extended =
    [
        0x25, 0x26, 0x27, 0x28, 0x2E, 0x24, 0x23, 0x21, 0x22, 0x5B, 0x5C, 0x2D, 0x5D, 0x6F, 0x90, 0xA3, 0xA5,
        0xA6, 0xA7, 0xA8, 0xAA, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF, 0xB0, 0xB1, 0xB2, 0xB3, 0xB4, 0xB7,
    ];

    [DllImport("user32", CharSet = CharSet.Unicode)] static extern short VkKeyScanW(char ch);

    static INPUT Key(ushort vk, bool up) => new()
    {
        type = INPUT_KEYBOARD,
        ki = new KEYBDINPUT
        {
            wVk = (ushort)(vk & 0xFF),
            wScan = (ushort)MapVirtualKeyW((uint)(vk & 0xFF), 0),
            dwFlags = (up ? KEYEVENTF_KEYUP : 0) |
                      ((vk & ForceExtended) != 0 || Extended.Contains(vk) ? KEYEVENTF_EXTENDEDKEY : 0),
        },
    };

    void Send(INPUT input)
    {
        if (SendInput(1, [input], Marshal.SizeOf<INPUT>()) == 0) rejected++;
    }

    public void Dispose()
    {
        lock (gate)
        {
            disposed = true;
            pacer.Clear();
            Monitor.PulseAll(gate);
            touchKeepAlive?.Dispose();
            touchKeepAlive = null;
            EndWatch();
            watch?.Dispose();
            watch = null;
            shield?.Dispose();
            shield = null;
            ReleaseAllTouches();
            if (touchDevice != IntPtr.Zero) { DestroySyntheticPointerDevice(touchDevice); touchDevice = IntPtr.Zero; }
        }
    }

    // ── Win32 ───────────────────────────────────────────────────────────────

    const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    const uint MOUSEEVENTF_MOVE = 0x1, MOUSEEVENTF_ABSOLUTE = 0x8000, MOUSEEVENTF_VIRTUALDESK = 0x4000;
    const uint KEYEVENTF_EXTENDEDKEY = 0x1, KEYEVENTF_KEYUP = 0x2, KEYEVENTF_UNICODE = 0x4;
    const uint PT_TOUCH = 2;
    const uint POINTER_FLAG_INRANGE = 0x2, POINTER_FLAG_INCONTACT = 0x4, POINTER_FLAG_PRIMARY = 0x2000,
        POINTER_FLAG_DOWN = 0x10000, POINTER_FLAG_UPDATE = 0x20000, POINTER_FLAG_UP = 0x40000, POINTER_FLAG_CANCELED = 0x8000;

    [StructLayout(LayoutKind.Sequential)]
    struct MOUSEINPUT { public int dx, dy; public int mouseData; public uint dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Explicit)]
    struct INPUT
    {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public MOUSEINPUT mi;
        [FieldOffset(8)] public KEYBDINPUT ki;
    }

    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    struct POINTER_INFO
    {
        public uint pointerType, pointerId, frameId, pointerFlags;
        public IntPtr sourceDevice, hwndTarget;
        public POINT ptPixelLocation, ptHimetricLocation, ptPixelLocationRaw, ptHimetricLocationRaw;
        public uint dwTime, historyCount;
        public int InputData;
        public uint dwKeyStates;
        public ulong PerformanceCount;
        public int ButtonChangeType;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct POINTER_TOUCH_INFO
    {
        public POINTER_INFO pointerInfo;
        public uint touchFlags, touchMask;
        public RECT rcContact, rcContactRaw;
        public uint orientation, pressure;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct POINTER_TYPE_INFO { public uint type; public POINTER_TOUCH_INFO touch; }

    [DllImport("user32", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("user32")] static extern bool GetCursorPos(out POINT p);
    [DllImport("user32")] static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr h, [Out] char[] name, int max);
    [DllImport("user32")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32")] static extern uint GetClipboardSequenceNumber();
    [DllImport("user32")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32")] static extern int GetWindowLongW(IntPtr h, int index);
    [DllImport("user32")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    delegate bool EnumWindowsProc(IntPtr h, nint l);
    [DllImport("user32")] static extern bool EnumThreadWindows(uint thread, EnumWindowsProc cb, nint l);
    [DllImport("user32")] static extern int GetSystemMetrics(int index);
    [DllImport("user32")] static extern uint MapVirtualKeyW(uint code, uint type);
    [DllImport("user32", SetLastError = true)] static extern IntPtr CreateSyntheticPointerDevice(uint type, uint maxCount, uint feedback);
    [DllImport("user32", SetLastError = true)] static extern bool InjectSyntheticPointerInput(IntPtr device, [In] POINTER_TYPE_INFO[] info, uint count);
    [DllImport("user32")] static extern void DestroySyntheticPointerDevice(IntPtr device);
}
