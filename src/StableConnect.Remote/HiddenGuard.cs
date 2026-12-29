using System.Runtime.InteropServices;

namespace StableConnect.Remote;

/// <summary>
/// 点叉只是藏进托盘的程序（Codex、Claude、微信……），窗口其实还在，只是看不见。换主屏、接上 / 拿掉虚拟屏幕时
/// 整个桌面要重排，最大化着藏起来的窗口会被顶出来：程序自己还以为藏着，于是变成一个关不掉的窗口
/// （2026-12-29 对过 Codex 自己的运行记录：窗口已经在屏幕上了，它还记着"看不见"）。
/// 所以动显示器之前记下哪些窗口是藏着的，之后几秒里自己冒出来的马上藏回去；用户点开的不管。
/// </summary>
static class HiddenGuard
{
    static readonly TimeSpan Hold = TimeSpan.FromSeconds(6); // 最后一次动显示器之后再盯这么久
    const int PollMs = 50, MaxHides = 5;

    static readonly object Lock = new();
    static readonly Dictionary<IntPtr, int> hidden = new(); // 藏着的窗口 → 已经藏回去几次
    static DateTime until;
    static uint armedInput;
    static bool running;

    /// <summary>要动显示器了：现在藏着的窗口从这一刻起盯着</summary>
    public static void Arm(Action<string> log)
    {
        lock (Lock)
        {
            EnumWindows((h, _) => { if (IsHiddenApp(h)) hidden.TryAdd(h, 0); return true; }, IntPtr.Zero);
            until = DateTime.UtcNow + Hold;
            if (running) return;
            armedInput = LastInput();
            running = true;
        }
        _ = Task.Run(async () =>
        {
            while (true)
            {
                await Task.Delay(PollMs);
                lock (Lock)
                {
                    try { CheckLocked(log); } catch { }
                    if (DateTime.UtcNow < until) continue;
                    hidden.Clear();
                    running = false;
                    return;
                }
            }
        });
    }

    /// <summary>这个窗口本来藏着、刚被顶出来：别挪它、别把它放到最前</summary>
    public static bool IsGhost(IntPtr h) { lock (Lock) return hidden.ContainsKey(h); }

    static void CheckLocked(Action<string> log)
    {
        foreach (var (h, times) in hidden.ToList())
        {
            if (!IsWindow(h)) { hidden.Remove(h); continue; }
            if (!IsWindowVisible(h)) continue;
            // 用户点开的窗口会到前台，而且之前一定动过鼠标、键盘或屏幕；两样都有就是用户要看它
            if ((GetForegroundWindow() == h && LastInput() != armedInput) || times >= MaxHides) { hidden.Remove(h); continue; }
            ShowWindowAsync(h, 0 /* SW_HIDE */);
            hidden[h] = times + 1;
            if (times == 0) log($"窗口：{WindowMover.ProcessName(h)} 本来藏着，换屏幕时被顶了出来，藏回去");
        }
    }

    static bool IsHiddenApp(IntPtr h)
    {
        if (IsWindowVisible(h) || GetWindow(h, 4 /* GW_OWNER */) != IntPtr.Zero || GetWindowTextLength(h) == 0) return false;
        long ex = GetWindowLongPtr(h, -20).ToInt64(), style = GetWindowLongPtr(h, -16).ToInt64();
        if ((ex & 0x80 /* TOOLWINDOW */) != 0 || (ex & 0x8000000 /* NOACTIVATE */) != 0) return false;
        if ((style & 0x40000000 /* CHILD */) != 0 || (style & (0xC00000 | 0x40000) /* 标题栏或可拖的边框 */) == 0) return false;
        GetWindowThreadProcessId(h, out uint pid);
        return pid != Environment.ProcessId;
    }

    static uint LastInput()
    {
        var info = new LASTINPUTINFO { cbSize = 8 };
        return GetLastInputInfo(ref info) ? info.dwTime : 0;
    }

    [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize, dwTime; }
    delegate bool EnumWindowsProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumWindowsProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern IntPtr GetWindowLongPtr(IntPtr h, int index);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
}
