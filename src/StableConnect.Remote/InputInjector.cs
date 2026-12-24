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
    Timer? cursorCheck;               // 手指都抬起后看一眼光标停在哪
    int lastUpX, lastUpY;             // 最后抬起的手指在哪（桌面坐标）
    int cursorLogs;                   // 最多记几条，免得刷屏
    CursorShield? shield;             // 触摸时垫在光标下面
    (int X, int Y)? beforePark;       // 触摸时把光标挪开之前它在哪
    (int X, int Y) parked;

    sealed class Contact { public uint Slot; public int X, Y; public bool Primary; public bool Updated; }

    // 排查"点了没反应"用：这一段收到几条什么操作、电脑拒收了几次（只记次数，不记内容、不记打的字）
    readonly Dictionary<string, int> received = new();
    int rejected;

    public InputInjector(VirtualDisplay.Screen target, Action<string> log)
    {
        this.target = target;
        this.log = log;
        LogTarget();
    }

    public void SetTarget(VirtualDisplay.Screen screen)
    {
        lock (gate)
        {
            ReleaseAllTouches();
            Unpark(back: false);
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
                if (kind is "move" or "moveTo" or "btn" or "wheel") Unpark(back: kind != "moveTo");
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
            if (points.GetArrayLength() > 0 && points[0] is var first && first.GetProperty("s").GetString() == "down")
                Park(at.X + Num(first, "x") * at.Width, at.Y + Num(first, "y") * at.Height);
        }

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
            cursorCheck ??= new Timer(_ => CheckCursor());
            cursorCheck.Change(150, Timeout.Infinite);
        }
    }

    // 触摸时光标是藏着的，但它的位置还在，会惹两种麻烦：
    //   停在屏幕最上沿：网页 / 全屏程序以为鼠标移到了顶上，一直把顶部的栏放下来；
    //   停在网页上：Windows 补发的"鼠标动了"会让 Chrome 收起触摸菜单（见 CursorShield）。
    // 所以每次按下手指前在光标下面垫个小窗；光标离手指近（菜单会弹在它下面）或者在最上沿时，先挪到屏幕的另一半。
    // 之后用鼠标、滚轮时再放回原来的地方。

    void Park(double touchX, double touchY)
    {
        if (!GetCursorPos(out var p) || !Inside(p.X, p.Y)) { shield?.Hide(); return; }
        shield ??= new CursorShield();
        if (Math.Abs(p.Y - touchY) >= target.Height * 0.2 && p.Y > target.Y + 1) { shield.Cover(p.X, p.Y); return; }
        if (beforePark == null || !AtParked(p)) beforePark = (p.X, p.Y);
        bool lower = touchY >= target.Y + target.Height / 2.0, right = touchX >= target.X + target.Width / 2.0;
        int x = target.X + (int)(target.Width * (right ? 0.06 : 0.94)), y = target.Y + (int)(target.Height * (lower ? 0.2 : 0.8));
        shield.MoveCursor(x, y, () => SetCursorPos(x, y)); // 不用 MoveTo：那是排队的，撤旧的小窗时光标可能还没走
        parked = (x, y);
    }

    bool AtParked(POINT p) => Math.Abs(p.X - parked.X) <= 1 && Math.Abs(p.Y - parked.Y) <= 1;

    /// <summary>要用鼠标了：撤掉垫的小窗；back = 光标还在挪开的地方就放回原处（滚轮滚的是光标下面的窗口）</summary>
    void Unpark(bool back)
    {
        shield?.Hide();
        if (beforePark is not { } was) return;
        beforePark = null;
        if (back && GetCursorPos(out var p) && AtParked(p) && was.Y > target.Y + 1) MoveTo(was.X, was.Y);
    }

    void CheckCursor()
    {
        lock (gate)
        {
            if (contacts.Count > 0 || !GetCursorPos(out var p)) return;
            if (cursorLogs++ > 0) return;
            log($"触摸：手指抬起后光标在 ({p.X},{p.Y})，点的地方 ({lastUpX},{lastUpY})");
        }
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
            touchKeepAlive?.Dispose();
            touchKeepAlive = null;
            cursorCheck?.Dispose();
            cursorCheck = null;
            Unpark(back: true);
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
    [DllImport("user32")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32")] static extern int GetSystemMetrics(int index);
    [DllImport("user32")] static extern uint MapVirtualKeyW(uint code, uint type);
    [DllImport("user32", SetLastError = true)] static extern IntPtr CreateSyntheticPointerDevice(uint type, uint maxCount, uint feedback);
    [DllImport("user32", SetLastError = true)] static extern bool InjectSyntheticPointerInput(IntPtr device, [In] POINTER_TYPE_INFO[] info, uint count);
    [DllImport("user32")] static extern void DestroySyntheticPointerDevice(IntPtr device);
}
