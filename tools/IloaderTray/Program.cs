using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace IloaderTray;

/// <summary>
/// 让 iloader 能缩到托盘。它的登录状态只在开着的时候有，关掉就没了，所以：
///   叉       不退出，缩到托盘；点托盘图标再出来，要退出用托盘菜单
///   减号     照常最小化，留在任务栏
/// iloader 本身不改，它自己更新重启后会接着管新开的那个。
/// 用法：IloaderTray.exe [iloader.exe 的位置] [--new]（--new 只用来测试：另开一个，不碰已经开着的）
/// </summary>
internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        var fresh = args.Contains("--new");
        var exe = args.FirstOrDefault(a => !a.StartsWith("--")) ?? Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "iloader", "iloader.exe");
        ApplicationConfiguration.Initialize();
        if (!File.Exists(exe))
        {
            MessageBox.Show("没找到 iloader：\n" + exe, "iloader", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }

        var name = @"Local\IloaderTray" + (fresh ? ".test" : "");
        using var show = new EventWaitHandle(false, EventResetMode.AutoReset, name, out var first);
        if (!first)
        {
            Native.AllowSetForegroundWindow(-1); // 不然它拿出来的窗口会压在别的窗口下面
            show.Set(); // 已经在托盘里：叫它把窗口拿出来
            return;
        }
        Application.Run(new Tray(exe, fresh, show));
    }
}

internal sealed class Tray : ApplicationContext
{
    /// <summary>iloader 自己关了（更新重启、崩溃）以后，等新的这么久，没等到就收掉托盘图标</summary>
    private static readonly TimeSpan WaitForNew = TimeSpan.FromMinutes(2);

    private readonly string _exe;
    private readonly bool _fresh;
    private readonly EventWaitHandle _show;
    private readonly NotifyIcon _icon;
    private readonly System.Windows.Forms.Timer _timer;
    private Process? _proc;
    private nint _window;
    private DateTime _goneAt;
    private bool _quitting;
    private readonly CloseClick _closeClick;

    public Tray(string exe, bool fresh, EventWaitHandle show)
    {
        (_exe, _fresh, _show) = (exe, fresh, show);
        var menu = new ContextMenuStrip();
        menu.Items.Add("打开 iloader", null, (_, _) => Open());
        menu.Items.Add("退出 iloader", null, (_, _) => Quit());
        _icon = new NotifyIcon
        {
            Icon = Icon.ExtractAssociatedIcon(exe) ?? SystemIcons.Application,
            Text = "iloader",
            ContextMenuStrip = menu,
            Visible = true,
        };
        _icon.MouseClick += (_, e) =>
        {
            if (e.Button == MouseButtons.Left) Open();
        };

        _closeClick = new CloseClick(() => _window);

        if (!fresh) _proc = FindRunning();
        if (_proc == null) Start();
        else Open();

        _timer = new System.Windows.Forms.Timer { Interval = 250 };
        _timer.Tick += (_, _) => Tick();
        _timer.Start();
    }

    private void Tick()
    {
        if (_show.WaitOne(0)) Open();
        if (_proc is not { HasExited: false })
        {
            _window = 0;
            _closeClick.Watch(false);
            if (_quitting) { ExitThread(); return; }
            if (_goneAt == default) _goneAt = DateTime.UtcNow;
            _proc = _fresh ? null : FindRunning();
            if (_proc == null)
            {
                if (_fresh || DateTime.UtcNow - _goneAt > WaitForNew) ExitThread();
                return;
            }
        }
        _goneAt = default;

        if (_window == 0 || !Native.IsWindow(_window)) _window = Native.MainWindow(_proc.Id);
        if (_window == 0) return;
        Native.EnableClose(_window);
        _closeClick.Watch(Native.IsWindowVisible(_window) && !Native.IsIconic(_window));
    }

    private void Open()
    {
        if (_proc is not { HasExited: false })
        {
            _proc = _fresh ? null : FindRunning();
            if (_proc == null) { Start(); return; }
        }
        if (_window == 0 || !Native.IsWindow(_window)) _window = Native.MainWindow(_proc.Id);
        if (_window == 0) return;
        Native.ShowWindow(_window, Native.IsIconic(_window) ? Native.SW_RESTORE : Native.SW_SHOW);
        Native.SetForegroundWindow(_window);
    }

    private void Start()
    {
        _window = 0;
        _goneAt = default;
        _proc = Process.Start(new ProcessStartInfo(_exe) { WorkingDirectory = Path.GetDirectoryName(_exe)! });
    }

    private void Quit()
    {
        _quitting = true;
        if (_proc is { HasExited: false } && _window != 0) Native.PostMessage(_window, Native.WM_CLOSE, 0, 0);
        else ExitThread();
    }

    protected override void ExitThreadCore()
    {
        _timer.Stop();
        _closeClick.Watch(false);
        _icon.Visible = false;
        _icon.Dispose();
        base.ExitThreadCore();
    }

    private Process? FindRunning() =>
        Process.GetProcessesByName(Path.GetFileNameWithoutExtension(_exe)).FirstOrDefault(p =>
        {
            try { return string.Equals(p.MainModule?.FileName, _exe, StringComparison.OrdinalIgnoreCase); }
            catch { return false; } // 刚好退出了，或者没权限看
        });
}

/// <summary>
/// 点在 iloader 右上角的叉上时，把这一下截下来，改成藏窗口。别的程序的按钮改不了，只能在鼠标点下去、还没送到它那里时拦。
/// 只在它的窗口露在外面时才听鼠标
/// </summary>
internal sealed class CloseClick
{
    private readonly Func<nint> _window;
    private readonly Native.HookProc _proc; // 留着引用，不然会被回收
    private nint _hook;
    private bool _pressed;

    public CloseClick(Func<nint> window)
    {
        _window = window;
        _proc = OnMouse;
    }

    public void Watch(bool on)
    {
        if (on == (_hook != 0)) return;
        if (on)
        {
            _pressed = false;
            _hook = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, _proc, Native.GetModuleHandle(null), 0);
        }
        else if (!_pressed) // 正按着叉：等松开再停
        {
            Native.UnhookWindowsHookEx(_hook);
            _hook = 0;
        }
    }

    private nint OnMouse(int code, nint msg, nint data) =>
        code >= 0 && msg is Native.WM_LBUTTONDOWN or Native.WM_LBUTTONUP
            && Handle(msg, Marshal.PtrToStructure<Point>(data))
            ? 1
            : Native.CallNextHookEx(_hook, code, msg, data);

    /// <summary>这一下要不要截下来。和平时的按钮一样：在叉上按下、也在叉上松开才算</summary>
    internal bool Handle(nint msg, Point at)
    {
        if (msg == Native.WM_LBUTTONDOWN) return _pressed = OnClose(at);
        if (!_pressed) return false;
        _pressed = false;
        if (OnClose(at)) Native.ShowWindowAsync(_window(), Native.SW_HIDE);
        return true;
    }

    private bool OnClose(Point at)
    {
        var w = _window();
        return w != 0 && Native.GetAncestor(Native.WindowFromPoint(at), 2) == w
            && Native.SendMessageTimeout(w, Native.WM_NCHITTEST, 0, (at.Y << 16) | (at.X & 0xFFFF), 2, 100, out var hit) != 0
            && hit == Native.HTCLOSE;
    }
}

internal static class Native
{
    public const int SW_HIDE = 0, SW_SHOW = 5, SW_RESTORE = 9, WM_CLOSE = 0x10;
    public const int WH_MOUSE_LL = 14, WM_NCHITTEST = 0x84, WM_LBUTTONDOWN = 0x201, WM_LBUTTONUP = 0x202, HTCLOSE = 20;
    private const uint SC_CLOSE = 0xF060, MF_GRAYED = 1;

    /// <summary>iloader 的主窗口，藏着的也找得到</summary>
    public static nint MainWindow(int pid)
    {
        nint found = 0;
        EnumWindows((h, _) =>
        {
            GetWindowThreadProcessId(h, out var p);
            if (p != pid) return true;
            var cls = new StringBuilder(64);
            GetClassName(h, cls, cls.Capacity);
            if (cls.ToString() != "Tauri Window") return true;
            found = h;
            return false;
        }, 0);
        return found;
    }

    /// <summary>这个小工具的上一版把叉变灰了：恢复</summary>
    public static void EnableClose(nint window)
    {
        var menu = GetSystemMenu(window, false);
        var state = GetMenuState(menu, SC_CLOSE, 0);
        if (state == uint.MaxValue || (state & MF_GRAYED) == 0) return;
        EnableMenuItem(menu, SC_CLOSE, 0);
        DrawMenuBar(window);
    }

    private delegate bool EnumProc(nint window, nint arg);
    public delegate nint HookProc(int code, nint msg, nint data);

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc proc, nint arg);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out int pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(nint window, StringBuilder text, int max);
    [DllImport("user32.dll")] private static extern nint GetSystemMenu(nint window, bool revert);
    [DllImport("user32.dll")] private static extern uint GetMenuState(nint menu, uint id, uint flags);
    [DllImport("user32.dll")] private static extern bool EnableMenuItem(nint menu, uint id, uint flags);
    [DllImport("user32.dll")] private static extern bool DrawMenuBar(nint window);
    [DllImport("user32.dll")] public static extern nint SetWindowsHookEx(int kind, HookProc proc, nint module, uint thread);
    [DllImport("user32.dll")] public static extern bool UnhookWindowsHookEx(nint hook);
    [DllImport("user32.dll")] public static extern nint CallNextHookEx(nint hook, int code, nint msg, nint data);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern nint GetModuleHandle(string? name);
    [DllImport("user32.dll")] public static extern nint WindowFromPoint(Point at);
    [DllImport("user32.dll")] public static extern nint GetAncestor(nint window, uint kind);
    [DllImport("user32.dll")] public static extern nint SendMessageTimeout(nint window, int msg, nint w, nint l, uint flags, uint ms, out nint result);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(nint window, int how);
    [DllImport("user32.dll")] public static extern bool IsWindow(nint window);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll")] public static extern bool IsIconic(nint window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(nint window, int how);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool PostMessage(nint window, uint msg, nint w, nint l);
}
