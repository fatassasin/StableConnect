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
///                                               触摸：当前所有手指，s = down / move / up
///   {"t":"text","s":"你好"}                     打字
///   {"t":"key","k":["ctrl","c"]}                按键 / 组合键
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

    sealed class Contact { public uint Slot; public int X, Y; public bool Primary; public bool Updated; }

    // 排查"点了没反应"用：这一段收到几条什么操作、电脑拒收了几次（只记次数，不记内容、不记打的字）
    readonly Dictionary<string, int> received = new();
    int rejected;

    public InputInjector(VirtualDisplay.Screen target, Action<string> log, VirtualDisplay.Screen? beforePrimary = null)
    {
        this.target = target;
        this.log = log;
        SetTest(beforePrimary);
        LogTarget();
    }

    public void SetTarget(VirtualDisplay.Screen screen, VirtualDisplay.Screen? beforePrimary = null)
    {
        lock (gate)
        {
            ReleaseAllTouches();
            ReleaseMouseFinger();
            target = screen;
            SetTest(beforePrimary);
        }
        LogTarget();
    }

    void LogTarget()
    {
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);
        log($"操作：点击范围 {target.Width}×{target.Height}，左上角在 ({target.X},{target.Y})；整个桌面 ({vx},{vy}) {vw}×{vh}");
        if (oldTarget != null)
            log($"操作：主屏触摸试验 = {touchMode}（换主屏前虚拟屏幕左上角在 ({oldTarget.X},{oldTarget.Y})）");
    }

    // ── 主屏触摸试验 ──────────────────────────────────────────────────────────
    // 虚拟屏幕被设成主屏后，Windows 的合成触摸会落到别的显示器上。data\touch-test.txt 存在时
    // 才允许换主屏，并按文件里写的方式送触摸：
    //   abs   = 按现在的位置（原来的做法）
    //   old   = 按换主屏之前虚拟屏幕的位置
    //   mouse = 不用合成触摸，单指当鼠标（按下 = 左键按下，拖动 = 移动，抬起 = 松开）

    /// <summary>试验开关文件（遥控器启动时设好路径）</summary>
    public static string TestFile = "";

    public static bool TestOn => TestFile.Length > 0 && File.Exists(TestFile);

    VirtualDisplay.Screen? oldTarget; // 换主屏前虚拟屏幕的位置；null = 没换主屏
    string touchMode = "abs";
    long? mouseFinger;                // mouse 方式下当鼠标用的那根手指

    void SetTest(VirtualDisplay.Screen? beforePrimary)
    {
        oldTarget = beforePrimary;
        touchMode = "abs";
        if (beforePrimary == null || !TestOn) return;
        try
        {
            var m = File.ReadAllText(TestFile).Trim().ToLowerInvariant();
            if (m is "abs" or "old" or "mouse") touchMode = m;
        }
        catch (IOException) { }
    }

    void ReleaseMouseFinger()
    {
        if (mouseFinger == null) return;
        Button("left", false);
        mouseFinger = null;
    }

    void TouchAsMouse(JsonElement points)
    {
        foreach (var p in points.EnumerateArray())
        {
            long id = p.GetProperty("id").GetInt64();
            string s = p.GetProperty("s").GetString() ?? "move";
            if (mouseFinger != null && id != mouseFinger) continue; // 只认第一根手指
            if (mouseFinger == null && s != "down") continue;
            MoveTo(target.X + Num(p, "x") * target.Width, target.Y + Num(p, "y") * target.Height);
            if (s == "down") { mouseFinger = id; Button("left", true); }
            else if (s == "up") { Button("left", false); mouseFinger = null; }
        }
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
                ["touch"] = "触摸", ["text"] = "打字", ["key"] = "按键",
            };
            var parts = received.Select(kv => $"{(names.TryGetValue(kv.Key, out var n) ? n : kv.Key)} {kv.Value}");
            return "操作：这一段收到 " + string.Join("、", parts) + (rejected > 0 ? $"；电脑拒收 {rejected} 次（被点的窗口可能是管理员身份运行的）" : "");
        }
    }

    /// <summary>设环境变量 SC_DEBUG_INPUT=1 时，把收到的每条操作打印出来（排查问题用）</summary>
    static readonly bool Debug = Environment.GetEnvironmentVariable("SC_DEBUG_INPUT") == "1";

    public void Handle(string json)
    {
        if (Debug) log("操作：" + json);
        try
        {
            using var doc = JsonDocument.Parse(json);
            var m = doc.RootElement;
            lock (gate)
            {
                var kind = m.GetProperty("t").GetString() ?? "";
                if (kind is "move" or "moveTo" or "btn" or "wheel" or "touch" or "text" or "key")
                    received[kind] = received.GetValueOrDefault(kind) + 1;
                switch (kind)
                {
                    case "move": MoveBy(Num(m, "dx"), Num(m, "dy")); break;
                    case "moveTo": MoveTo(target.X + Num(m, "x") * target.Width, target.Y + Num(m, "y") * target.Height); break;
                    case "btn": Button(m.GetProperty("b").GetString(), m.GetProperty("d").GetBoolean()); break;
                    case "wheel": Wheel(Num(m, "dx"), Num(m, "dy")); break;
                    case "touch": Touch(m.GetProperty("p")); break;
                    case "text": Text(m.GetProperty("s").GetString() ?? ""); break;
                    case "key": Keys(m.GetProperty("k")); break;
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

    void Touch(JsonElement points)
    {
        if (touchMode == "mouse") { TouchAsMouse(points); return; }
        // old 方式：按换主屏之前虚拟屏幕的位置算
        var at = touchMode == "old" && oldTarget != null ? oldTarget : target;
        if (touchDevice == IntPtr.Zero)
        {
            touchDevice = CreateSyntheticPointerDevice(PT_TOUCH, MaxContacts, 1 /* POINTER_FEEDBACK_DEFAULT */);
            if (touchDevice == IntPtr.Zero) { log("触摸：系统不支持合成触摸 " + Marshal.GetLastWin32Error()); return; }
            touchKeepAlive = new Timer(_ => KeepAlive(), null, 100, 100);
        }
        if (contacts.Count == 0 && touchMode == "abs") CheckDevice(); // 每次新的一下（没有手指按着时）核对一次

        var frame = new List<(Contact C, uint Flags)>();
        var seen = new HashSet<long>();
        foreach (var p in points.EnumerateArray())
        {
            long id = p.GetProperty("id").GetInt64();
            string s = p.GetProperty("s").GetString() ?? "move";
            int x = (int)Math.Clamp(at.X + Num(p, "x") * at.Width, at.X, at.X + at.Width - 1);
            int y = (int)Math.Clamp(at.Y + Num(p, "y") * at.Height, at.Y, at.Y + at.Height - 1);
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
            if (s == "up")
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
    }

    const uint MaxContacts = 10;

    // ── 触摸设备对应桌面的哪一块 ──────────────────────────────────────────────
    // Windows 把合成触摸的坐标先按"这个触摸设备对应的桌面范围"换算，再放到现在的桌面上。
    // 换主屏后整个桌面挪了位置，这个范围有时还是旧的（甚至落后好几步），手指就落到别的显示器上。
    // 所以每次手指按下前核对：对不上就重建触摸设备；重建后还对不上，就按它记着的范围换算坐标。

    RECT devRect, deskRect; // Windows 记着的范围、现在的整个桌面
    bool remap;             // 两者对不上：坐标要换算
    RECT? rebuiltFor;       // 已经为这个桌面重建过一次（还对不上就不再重建，只换算）

    void CheckDevice()
    {
        var desk = Desktop();
        var r = DeviceRect();
        if (r is { } bad && !Same(bad, desk) && !(rebuiltFor is { } done && Same(done, desk)))
        {
            rebuiltFor = desk;
            log($"触摸：Windows 记着的桌面是 {Fmt(bad)}，现在是 {Fmt(desk)}，重建触摸设备");
            DestroySyntheticPointerDevice(touchDevice);
            touchDevice = CreateSyntheticPointerDevice(PT_TOUCH, MaxContacts, 1);
            if (touchDevice == IntPtr.Zero) { log("触摸：重建失败 " + Marshal.GetLastWin32Error()); return; }
            r = DeviceRect();
            log(r is { } again && !Same(again, desk) ? $"触摸：重建后还是 {Fmt(again)}，按它换算坐标" : "触摸：重建后对上了");
        }
        var dev = r ?? desk;
        bool need = !Same(dev, desk);
        if (need && (!remap || !Same(dev, devRect) || !Same(desk, deskRect)))
            log($"触摸：按 Windows 记着的 {Fmt(dev)} 换算坐标（现在桌面 {Fmt(desk)}）");
        else if (!need && remap) log("触摸：Windows 记着的桌面已和现在一致，不再换算");
        deskRect = desk;
        devRect = dev;
        remap = need;
    }

    /// <summary>现在的整个桌面（所有显示器拼起来）</summary>
    static RECT Desktop()
    {
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77);
        return new RECT { Left = vx, Top = vy, Right = vx + GetSystemMetrics(78), Bottom = vy + GetSystemMetrics(79) };
    }

    static bool Same(RECT a, RECT b) => a.Left == b.Left && a.Top == b.Top && a.Right == b.Right && a.Bottom == b.Bottom;
    static string Fmt(RECT r) => $"({r.Left},{r.Top}) {r.Right - r.Left}×{r.Bottom - r.Top}";

    /// <summary>
    /// 我们的合成触摸设备在 Windows 眼里对应桌面的哪一块。系统列表里它叫"Microsoft HID RID\…\编号"（建一次编号加一，
    /// 取编号最大的那个 = 最新建的）；找不到就看系统的虚拟触摸板（VIRTUAL_DIGITIZER）
    /// </summary>
    static RECT? DeviceRect()
    {
        uint n = 0;
        if (!GetPointerDevices(ref n, null) || n == 0) return null;
        var all = new POINTER_DEVICE_INFO[n];
        if (!GetPointerDevices(ref n, all)) return null;
        IntPtr best = IntPtr.Zero, fallback = IntPtr.Zero;
        long bestNo = -1;
        foreach (var d in all.Take((int)n))
        {
            if (d.pointerDeviceType != 3 /* 触摸 */ || d.maxActiveContacts != MaxContacts) continue;
            var name = d.productString ?? "";
            if (name.Contains("VIRTUAL_DIGITIZER")) { fallback = d.device; continue; }
            if (!name.Contains("HID RID")) continue;
            var tail = name[(name.LastIndexOf('\\') + 1)..];
            if (long.TryParse(tail, out var no) && no > bestNo) { bestNo = no; best = d.device; }
        }
        var h = best != IntPtr.Zero ? best : fallback;
        if (h == IntPtr.Zero || !GetPointerDeviceRects(h, out _, out var disp)) return null;
        return disp;
    }

    /// <summary>桌面坐标 → 送给 Windows 的坐标（范围对得上时原样）</summary>
    POINT Map(int x, int y)
    {
        if (!remap) return new POINT { X = x, Y = y };
        double sx = (double)(devRect.Right - devRect.Left) / Math.Max(1, deskRect.Right - deskRect.Left);
        double sy = (double)(devRect.Bottom - devRect.Top) / Math.Max(1, deskRect.Bottom - deskRect.Top);
        return new POINT
        {
            X = devRect.Left + (int)Math.Round((x - deskRect.Left) * sx),
            Y = devRect.Top + (int)Math.Round((y - deskRect.Top) * sy),
        };
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct POINTER_DEVICE_INFO
    {
        public uint displayOrientation;
        public IntPtr device;
        public uint pointerDeviceType;
        public IntPtr monitor;
        public uint startingCursorId;
        public ushort maxActiveContacts;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 520)] public string productString;
    }

    [DllImport("user32", SetLastError = true)] static extern bool GetPointerDevices(ref uint count, [Out] POINTER_DEVICE_INFO[]? devices);
    [DllImport("user32", SetLastError = true)] static extern bool GetPointerDeviceRects(IntPtr device, out RECT deviceRect, out RECT displayRect);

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
        var vks = new List<ushort>();
        foreach (var k in keys.EnumerateArray())
        {
            var name = (k.GetString() ?? "").ToLowerInvariant();
            if (KeyNames.TryGetValue(name, out var vk)) vks.Add(vk);
            else if (name.Length == 1 && char.IsAsciiLetterOrDigit(name[0])) vks.Add(char.ToUpperInvariant(name[0]));
            else if (name.Length >= 2 && name[0] == 'f' && int.TryParse(name[1..], out int fn) && fn is >= 1 and <= 12) vks.Add((ushort)(0x6F + fn));
            else { log("不认识的按键：" + name); return; }
        }
        var inputs = new List<INPUT>();
        foreach (var vk in vks) inputs.Add(Key(vk, false));
        for (int i = vks.Count - 1; i >= 0; i--) inputs.Add(Key(vks[i], true));
        if (inputs.Count > 0) SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<INPUT>());
    }

    static readonly Dictionary<string, ushort> KeyNames = new()
    {
        ["enter"] = 0x0D, ["backspace"] = 0x08, ["tab"] = 0x09, ["esc"] = 0x1B, ["space"] = 0x20,
        ["left"] = 0x25, ["up"] = 0x26, ["right"] = 0x27, ["down"] = 0x28,
        ["delete"] = 0x2E, ["home"] = 0x24, ["end"] = 0x23, ["pageup"] = 0x21, ["pagedown"] = 0x22,
        ["win"] = 0x5B, ["ctrl"] = 0x11, ["shift"] = 0x10, ["alt"] = 0x12,
    };

    static readonly HashSet<ushort> Extended = [0x25, 0x26, 0x27, 0x28, 0x2E, 0x24, 0x23, 0x21, 0x22, 0x5B];

    static INPUT Key(ushort vk, bool up) => new()
    {
        type = INPUT_KEYBOARD,
        ki = new KEYBDINPUT
        {
            wVk = vk,
            wScan = (ushort)MapVirtualKeyW(vk, 0),
            dwFlags = (up ? KEYEVENTF_KEYUP : 0) | (Extended.Contains(vk) ? KEYEVENTF_EXTENDEDKEY : 0),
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
            touchKeepAlive?.Dispose();
            touchKeepAlive = null;
            ReleaseAllTouches();
            ReleaseMouseFinger(); // mouse 试验方式下拖到一半断开：别让左键一直按着
            if (touchDevice != IntPtr.Zero) { DestroySyntheticPointerDevice(touchDevice); touchDevice = IntPtr.Zero; }
        }
    }

    // ── Win32 ───────────────────────────────────────────────────────────────

    const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    const uint MOUSEEVENTF_MOVE = 0x1, MOUSEEVENTF_ABSOLUTE = 0x8000, MOUSEEVENTF_VIRTUALDESK = 0x4000;
    const uint KEYEVENTF_EXTENDEDKEY = 0x1, KEYEVENTF_KEYUP = 0x2, KEYEVENTF_UNICODE = 0x4;
    const uint PT_TOUCH = 2;
    const uint POINTER_FLAG_INRANGE = 0x2, POINTER_FLAG_INCONTACT = 0x4, POINTER_FLAG_PRIMARY = 0x2000,
        POINTER_FLAG_DOWN = 0x10000, POINTER_FLAG_UPDATE = 0x20000, POINTER_FLAG_UP = 0x40000;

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
    [DllImport("user32")] static extern int GetSystemMetrics(int index);
    [DllImport("user32")] static extern uint MapVirtualKeyW(uint code, uint type);
    [DllImport("user32", SetLastError = true)] static extern IntPtr CreateSyntheticPointerDevice(uint type, uint maxCount, uint feedback);
    [DllImport("user32", SetLastError = true)] static extern bool InjectSyntheticPointerInput(IntPtr device, [In] POINTER_TYPE_INFO[] info, uint count);
    [DllImport("user32")] static extern void DestroySyntheticPointerDevice(IntPtr device);
}
