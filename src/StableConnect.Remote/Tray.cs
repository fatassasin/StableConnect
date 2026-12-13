using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using Microsoft.Win32;

namespace StableConnect.Remote;

/// <summary>
/// 任务栏右下角的图标和菜单。遥控器没有窗口了，平时只在这里露个脸。
/// WinForms 的东西必须在自己的"界面线程"上操作，所以单独开一个线程跑消息循环，
/// 别的线程要改图标/弹提示，都通过 Post 交给它。
/// </summary>
static class Tray
{
    static NotifyIcon? icon;
    static ToolStripMenuItem? statusItem, autoStartItem;
    static Control? ui;
    static LogWindow? logWindow;
    static Action quit = () => { };
    static string configPath = "";

    public static void Start(string configFile, Action onQuit)
    {
        configPath = configFile;
        quit = onQuit;
        using var ready = new ManualResetEventSlim();
        var thread = new Thread(() =>
        {
            Application.EnableVisualStyles();
            ui = new Control();
            ui.CreateControl(); // 有了窗口句柄，别的线程才能 BeginInvoke 过来
            icon = new NotifyIcon
            {
                Icon = LoadIcon(),
                Text = "StableConnect 遥控器",
                ContextMenuStrip = BuildMenu(),
                Visible = true,
            };
            // 左键点图标：直接打开界面编辑器（进"编辑主页"）；右键是菜单
            icon.MouseClick += (_, e) => { if (e.Button == MouseButtons.Left) Editor.Open(configPath); };
            ready.Set();
            Application.Run();
        })
        {
            IsBackground = true,
            Name = "托盘",
        };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        ready.Wait();
    }

    static Icon LoadIcon()
    {
        using var stream = typeof(Tray).Assembly.GetManifestResourceStream("StableConnect.Remote.app.ico");
        return stream != null ? new Icon(stream, SystemInformation.SmallIconSize) : SystemIcons.Application;
    }

    static ContextMenuStrip BuildMenu()
    {
        var menu = new ContextMenuStrip { ShowImageMargin = false };
        var title = new ToolStripMenuItem("StableConnect 遥控器") { Enabled = false };
        title.Font = new Font(title.Font, FontStyle.Bold);
        statusItem = new ToolStripMenuItem("正在启动……") { Enabled = false };
        autoStartItem = new ToolStripMenuItem("开机自动启动", null, (_, _) => ToggleAutoStart());

        menu.Items.Add(title);
        menu.Items.Add(statusItem);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(new ToolStripMenuItem("打开界面编辑器（左键点图标也行）", null, (_, _) => Editor.Open(configPath)));
        menu.Items.Add(new ToolStripMenuItem("查看运行记录", null, (_, _) => ShowLog()));
        menu.Items.Add(new ToolStripMenuItem("打开配置文件夹", null,
            (_, _) => OpenFolder(Path.GetDirectoryName(configPath)!)));
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(autoStartItem);
        menu.Items.Add(new ToolStripSeparator());
        menu.Items.Add(new ToolStripMenuItem("退出遥控器", null, (_, _) => quit()));
        // 每次打开菜单时重新读一下注册表，别处改了也能显示对
        menu.Opening += (_, _) => autoStartItem.Checked = AutoStart.IsOn;
        return menu;
    }

    static void ToggleAutoStart()
    {
        try
        {
            AutoStart.Set(!AutoStart.IsOn);
            Balloon("开机自动启动", AutoStart.IsOn ? "已打开：登录 Windows 后遥控器会自己在后台运行" : "已关闭");
        }
        catch (Exception e)
        {
            MessageBox.Show($"改不了开机启动设置：{e.Message}", "StableConnect 遥控器");
        }
    }

    public static void Post(Action action)
    {
        var c = ui;
        if (c == null || !c.IsHandleCreated) return;
        try { c.BeginInvoke(action); }
        catch (InvalidOperationException) { }
    }

    /// <summary>菜单第二行的状态，以及鼠标停在图标上时显示的文字（最多 127 个字）</summary>
    public static void SetStatus(string text) => Post(() =>
    {
        if (statusItem != null) statusItem.Text = text;
        if (icon != null)
        {
            var tip = $"StableConnect 遥控器\n{text}";
            icon.Text = tip.Length > 127 ? tip[..127] : tip;
        }
    });

    public static void Balloon(string title, string text, ToolTipIcon kind = ToolTipIcon.Info) => Post(() =>
        icon?.ShowBalloonTip(5000, title, text, kind));

    public static void ShowLog() => Post(() =>
    {
        if (logWindow == null || logWindow.IsDisposed) logWindow = new LogWindow();
        logWindow.Show();
        if (logWindow.WindowState == FormWindowState.Minimized) logWindow.WindowState = FormWindowState.Normal;
        logWindow.Activate();
    });

    public static void Stop() => Post(() =>
    {
        if (icon != null)
        {
            icon.Visible = false;
            icon.Dispose();
        }
        Application.ExitThread();
    });

    public static void OpenFolder(string path)
    {
        try { Process.Start(new ProcessStartInfo("explorer.exe", $"\"{path}\"") { UseShellExecute = true }); }
        catch (Exception e) { Logger.Log($"打不开文件夹 {path}：{e.Message}"); }
    }
}

/// <summary>"查看运行记录"窗口：显示最近的记录，新记录自动加到最下面</summary>
sealed class LogWindow : Form
{
    readonly TextBox box;

    public LogWindow()
    {
        Text = "StableConnect 遥控器 · 运行记录";
        Width = 900;
        Height = 560;
        StartPosition = FormStartPosition.CenterScreen;
        Icon = SystemIcons.Application;
        try { Icon = Icon.ExtractAssociatedIcon(Environment.ProcessPath!) ?? Icon; } catch { }

        box = new TextBox
        {
            Multiline = true,
            ReadOnly = true,
            ScrollBars = ScrollBars.Both,
            WordWrap = false,
            Dock = DockStyle.Fill,
            Font = new Font("Microsoft YaHei UI", 10),
            BackColor = Color.White,
        };
        var openFolder = new Button { Text = "打开日志文件夹", AutoSize = true, Padding = new Padding(8, 2, 8, 2) };
        openFolder.Click += (_, _) => { if (Logger.Folder != null) Tray.OpenFolder(Logger.Folder); };
        var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, Padding = new Padding(6) };
        bar.Controls.Add(openFolder);

        Controls.Add(box);
        Controls.Add(bar);

        box.Text = string.Join(Environment.NewLine, Logger.Recent()) + Environment.NewLine;
        Logger.LineAdded += OnLine;
        Shown += (_, _) => ScrollToEnd();
    }

    void OnLine(string line)
    {
        if (!IsHandleCreated || IsDisposed) return;
        try
        {
            BeginInvoke(() =>
            {
                box.AppendText(line + Environment.NewLine);
                // 太长了就删掉最前面的，免得越用越慢
                if (box.TextLength > 400_000) box.Text = box.Text[^200_000..];
                ScrollToEnd();
            });
        }
        catch (InvalidOperationException) { }
    }

    void ScrollToEnd()
    {
        box.SelectionStart = box.TextLength;
        box.ScrollToCaret();
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        Logger.LineAdded -= OnLine;
        base.OnFormClosed(e);
    }
}

/// <summary>
/// 开机自启：在"当前用户"的启动项（注册表 HKCU\...\Run）里写一条。
/// 只对你自己的账号生效、不需要管理员权限，登录 Windows 后自动运行（遥控器必须在登录后运行）。
/// 任务管理器的"启动应用"页里也能看到、关掉它。
/// </summary>
static class AutoStart
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string Name = "StableConnect";

    static string Command => $"\"{Environment.ProcessPath}\" --autostart";

    /// <summary>开机启动的是不是"现在这个"遥控器</summary>
    public static bool IsOn
    {
        get
        {
            using var key = Registry.CurrentUser.OpenSubKey(RunKey);
            return string.Equals(key?.GetValue(Name) as string, Command, StringComparison.OrdinalIgnoreCase);
        }
    }

    public static void Set(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (on) key.SetValue(Name, Command);
        else key.DeleteValue(Name, throwOnMissingValue: false);
    }
}

/// <summary>
/// 界面编辑器 = 打包好的"电脑上的手机模拟器"（publish\editor\stableconnect.exe）。
/// 打开时把配置文件的位置告诉它，它自己读令牌连上来。
/// </summary>
static class Editor
{
    const string ExeName = "stableconnect.exe";

    public static string? Find()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
        {
            foreach (var candidate in new[]
                     {
                         Path.Combine(dir.FullName, "editor", ExeName),
                         Path.Combine(dir.FullName, "publish", "editor", ExeName),
                     })
            {
                if (File.Exists(candidate)) return candidate;
            }
        }
        return null;
    }

    public static void Open(string configPath)
    {
        var exe = Find();
        if (exe == null)
        {
            MessageBox.Show("还没有打包界面编辑器。\n在项目文件夹运行 tools\\install-remote.ps1 会一起打包。",
                "StableConnect 遥控器");
            return;
        }

        // 已经开着：把它的窗口拿到最前面，不再开第二个
        foreach (var p in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(ExeName)))
        {
            try
            {
                if (string.Equals(p.MainModule?.FileName, exe, StringComparison.OrdinalIgnoreCase)
                    && p.MainWindowHandle != IntPtr.Zero)
                {
                    ShowWindow(p.MainWindowHandle, SW_RESTORE);
                    SetForegroundWindow(p.MainWindowHandle);
                    return;
                }
            }
            catch
            {
                // 别的程序的进程读不了路径，跳过
            }
        }

        try
        {
            var psi = new ProcessStartInfo(exe)
            {
                UseShellExecute = false,
                WorkingDirectory = Path.GetDirectoryName(exe)!,
            };
            psi.Environment["SC_REMOTE_CONFIG"] = configPath;
            Process.Start(psi);
            Logger.Log("打开界面编辑器");
        }
        catch (Exception e)
        {
            MessageBox.Show($"打不开界面编辑器：{e.Message}", "StableConnect 遥控器");
        }
    }

    const int SW_RESTORE = 9;

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hWnd);
}
