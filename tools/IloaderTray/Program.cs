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
///   最小化   缩到托盘，不占任务栏；点托盘图标再出来
///   叉       变灰、点不了，免得误关；要退出用托盘菜单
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
        Native.DisableClose(_window);
        if (Native.IsIconic(_window) && Native.IsWindowVisible(_window)) Native.ShowWindow(_window, Native.SW_HIDE);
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

internal static class Native
{
    public const int SW_HIDE = 0, SW_SHOW = 5, SW_RESTORE = 9, WM_CLOSE = 0x10;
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

    public static void DisableClose(nint window)
    {
        var menu = GetSystemMenu(window, false);
        var state = GetMenuState(menu, SC_CLOSE, 0);
        if (state == uint.MaxValue || (state & MF_GRAYED) != 0) return;
        EnableMenuItem(menu, SC_CLOSE, MF_GRAYED);
        DrawMenuBar(window);
    }

    private delegate bool EnumProc(nint window, nint arg);

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc proc, nint arg);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(nint window, out int pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(nint window, StringBuilder text, int max);
    [DllImport("user32.dll")] private static extern nint GetSystemMenu(nint window, bool revert);
    [DllImport("user32.dll")] private static extern uint GetMenuState(nint menu, uint id, uint flags);
    [DllImport("user32.dll")] private static extern bool EnableMenuItem(nint menu, uint id, uint flags);
    [DllImport("user32.dll")] private static extern bool DrawMenuBar(nint window);
    [DllImport("user32.dll")] public static extern bool IsWindow(nint window);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(nint window);
    [DllImport("user32.dll")] public static extern bool IsIconic(nint window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(nint window, int how);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(nint window);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool PostMessage(nint window, uint msg, nint w, nint l);
}
