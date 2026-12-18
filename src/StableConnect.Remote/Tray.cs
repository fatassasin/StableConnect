using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Security.Principal;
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
                Text = "Reach 遥控器",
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
        // 和 App 一样的深色圆角菜单（不跟着 Windows 的浅色主题变）
        var menu = new ContextMenuStrip
        {
            ShowImageMargin = false,
            ShowCheckMargin = true, // "开机自动启动"前面的勾
            Renderer = new DarkMenuRenderer(),
            BackColor = DarkMenuRenderer.Bg,
            ForeColor = DarkMenuRenderer.Text,
            Padding = new Padding(0, 6, 0, 6),
        };
        menu.HandleCreated += (_, _) => DarkMenuRenderer.RoundCorners(menu.Handle);
        var title = new ToolStripMenuItem("Reach 遥控器") { Enabled = false };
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
        foreach (ToolStripItem item in menu.Items)
            if (item is ToolStripMenuItem) item.Padding = new Padding(4, 5, 12, 5);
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
            MessageBox.Show($"改不了开机启动设置：{e.Message}", "Reach 遥控器");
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
            var tip = $"Reach 遥控器\n{text}";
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

/// <summary>
/// 托盘菜单的样子：深色底（#1E1F23，和 App 的面板一样）、浅灰字、鼠标停的那一行一块圆角的浅一点的底，
/// 窗口四角由 Windows 11 画成圆角（老 Windows 不支持就还是方的，不影响用）
/// </summary>
sealed class DarkMenuRenderer : ToolStripProfessionalRenderer
{
    public static readonly Color Bg = Color.FromArgb(0x1E, 0x1F, 0x23);
    public static readonly Color Text = Color.FromArgb(0xE8, 0xE8, 0xEA);
    static readonly Color Sub = Color.FromArgb(0x8E, 0x8E, 0x96);
    static readonly Color Hover = Color.FromArgb(0x2D, 0x2E, 0x33);
    static readonly Color Line = Color.FromArgb(0x33, 0x34, 0x39);

    public DarkMenuRenderer() : base(new DarkColors()) => RoundedEdges = false;

    protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e)
    {
        using var b = new SolidBrush(Bg);
        e.Graphics.FillRectangle(b, e.AffectedBounds);
    }

    protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e) { } // 边框交给 Windows 画（圆角）

    protected override void OnRenderImageMargin(ToolStripRenderEventArgs e)
    {
        using var b = new SolidBrush(Bg);
        e.Graphics.FillRectangle(b, e.AffectedBounds);
    }

    protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e)
    {
        if (!e.Item.Selected || !e.Item.Enabled) return;
        var r = new Rectangle(4, 1, e.Item.Width - 8, e.Item.Height - 2);
        using var path = Rounded(r, 6);
        using var b = new SolidBrush(Hover);
        e.Graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        e.Graphics.FillPath(b, path);
    }

    protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e)
    {
        e.TextColor = e.Item.Enabled || e.Item.Font.Bold ? Text : Sub; // 最上面加粗的标题是白字
        base.OnRenderItemText(e);
    }

    protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e)
    {
        // 白色的勾，不要默认的蓝框
        var r = e.ImageRectangle;
        var g = e.Graphics;
        g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        using var pen = new Pen(Text, 1.8f) { StartCap = System.Drawing.Drawing2D.LineCap.Round, EndCap = System.Drawing.Drawing2D.LineCap.Round };
        float x = r.X + r.Width * 0.18f, y = r.Y + r.Height * 0.52f;
        g.DrawLines(pen, [new PointF(x, y), new PointF(r.X + r.Width * 0.42f, r.Y + r.Height * 0.76f), new PointF(r.X + r.Width * 0.84f, r.Y + r.Height * 0.26f)]);
    }

    protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e)
    {
        int y = e.Item.Height / 2;
        using var pen = new Pen(Line);
        e.Graphics.DrawLine(pen, 10, y, e.Item.Width - 10, y);
    }

    static System.Drawing.Drawing2D.GraphicsPath Rounded(Rectangle r, int radius)
    {
        int d = radius * 2;
        var p = new System.Drawing.Drawing2D.GraphicsPath();
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    /// <summary>Windows 11：菜单窗口画成圆角，边框用深灰（不是默认的浅色细线）</summary>
    public static void RoundCorners(IntPtr hwnd)
    {
        try
        {
            int round = 2; // DWMWCP_ROUND
            DwmSetWindowAttribute(hwnd, 33, ref round, sizeof(int)); // DWMWA_WINDOW_CORNER_PREFERENCE
            int border = Line.R | (Line.G << 8) | (Line.B << 16); // COLORREF = 0x00BBGGRR
            DwmSetWindowAttribute(hwnd, 34, ref border, sizeof(int)); // DWMWA_BORDER_COLOR
        }
        catch (Exception) { } // 老 Windows 没有这个功能
    }

    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    sealed class DarkColors : ProfessionalColorTable
    {
        public override Color ToolStripDropDownBackground => Bg;
        public override Color MenuBorder => Line;
        public override Color MenuItemBorder => Color.Transparent;
        public override Color MenuItemSelected => Hover;
        public override Color ImageMarginGradientBegin => Bg;
        public override Color ImageMarginGradientMiddle => Bg;
        public override Color ImageMarginGradientEnd => Bg;
        public override Color SeparatorDark => Line;
        public override Color SeparatorLight => Line;
        public override Color CheckBackground => Bg;
        public override Color CheckSelectedBackground => Hover;
        public override Color CheckPressedBackground => Hover;
    }
}

/// <summary>"查看运行记录"窗口：显示最近的记录，新记录自动加到最下面</summary>
sealed class LogWindow : Form
{
    readonly TextBox box;

    public LogWindow()
    {
        Text = "Reach 遥控器 · 运行记录";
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
/// 开机自启，两种方式：
///   - 计划任务"StableConnect 遥控器"：登录后以管理员身份运行（手机才能点任务管理器这类管理员窗口），
///     不弹确认框。建这个任务要管理员身份（安装脚本第一次会弹一次 Windows 确认框）。
///   - 老方式：当前用户的启动项（注册表 HKCU\...\Run），普通身份运行。
/// 有计划任务就用计划任务，同时删掉启动项（不然会开两遍）。
/// </summary>
static class AutoStart
{
    const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
    const string Name = "StableConnect";
    public const string TaskName = "StableConnect 遥控器";

    static string Command => $"\"{Environment.ProcessPath}\" --autostart";

    /// <summary>开机启动的是不是"现在这个"遥控器</summary>
    public static bool IsOn => TaskIsOn() || RunKeyIsOn();

    /// <summary>计划任务在、开着、启动的是现在这个 exe</summary>
    public static bool TaskIsOn()
    {
        var (code, xml) = Schtasks("/query", "/tn", TaskName, "/xml");
        if (code != 0) return false;
        // 输出按控制台代码页编码，路径里的中文可能读歪，只核对文件名
        return xml.Contains(Path.GetFileName(Environment.ProcessPath!), StringComparison.OrdinalIgnoreCase)
            && !xml.Contains("<Enabled>false</Enabled>", StringComparison.OrdinalIgnoreCase)
            && xml.Contains("HighestAvailable", StringComparison.OrdinalIgnoreCase);
    }

    static bool RunKeyIsOn()
    {
        using var key = Registry.CurrentUser.OpenSubKey(RunKey);
        return string.Equals(key?.GetValue(Name) as string, Command, StringComparison.OrdinalIgnoreCase);
    }

    public static void Set(bool on)
    {
        using var key = Registry.CurrentUser.CreateSubKey(RunKey);
        if (!on)
        {
            key.DeleteValue(Name, throwOnMissingValue: false);
            if (Elevation.IsElevated) Schtasks("/delete", "/tn", TaskName, "/f");
            else Schtasks("/change", "/tn", TaskName, "/disable");
            return;
        }
        if (Elevation.IsElevated && CreateTask())
        {
            key.DeleteValue(Name, throwOnMissingValue: false);
            return;
        }
        if (TaskIsOn()) { key.DeleteValue(Name, throwOnMissingValue: false); return; }
        key.SetValue(Name, Command);
    }

    static bool CreateTask()
    {
        string user = WindowsIdentity.GetCurrent().Name;
        string Esc(string v) => System.Security.SecurityElement.Escape(v)!;
        string exe = Environment.ProcessPath!;
        // 优先级 4 = 普通（计划任务默认 7 = 低于普通，看画面会卡）；不限运行时间；用电池也照常运行
        string xml = $"""
            <?xml version="1.0" encoding="UTF-16"?>
            <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
              <RegistrationInfo><Description>Reach 遥控器：登录 Windows 后以管理员身份在后台运行</Description></RegistrationInfo>
              <Triggers><LogonTrigger><Enabled>true</Enabled><UserId>{Esc(user)}</UserId></LogonTrigger></Triggers>
              <Principals><Principal id="Author"><UserId>{Esc(user)}</UserId><LogonType>InteractiveToken</LogonType><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
              <Settings>
                <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
                <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
                <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
                <AllowHardTerminate>true</AllowHardTerminate>
                <StartWhenAvailable>false</StartWhenAvailable>
                <IdleSettings><StopOnIdleEnd>false</StopOnIdleEnd><RestartOnIdle>false</RestartOnIdle></IdleSettings>
                <AllowStartOnDemand>true</AllowStartOnDemand>
                <Enabled>true</Enabled>
                <Hidden>false</Hidden>
                <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
                <Priority>4</Priority>
              </Settings>
              <Actions Context="Author"><Exec><Command>{Esc(exe)}</Command><Arguments>--autostart</Arguments><WorkingDirectory>{Esc(Path.GetDirectoryName(exe)!)}</WorkingDirectory></Exec></Actions>
            </Task>
            """;
        var file = Path.Combine(Path.GetTempPath(), "stableconnect-task.xml");
        File.WriteAllText(file, xml, System.Text.Encoding.Unicode);
        try { return Schtasks("/create", "/tn", TaskName, "/xml", file, "/f").Code == 0; }
        finally { try { File.Delete(file); } catch { } }
    }

    static (int Code, string Output) Schtasks(params string[] args)
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            };
            foreach (var a in args) psi.ArgumentList.Add(a);
            using var p = Process.Start(psi)!;
            var output = p.StandardOutput.ReadToEndAsync();
            p.StandardError.ReadToEnd();
            p.WaitForExit(10000);
            return (p.HasExited ? p.ExitCode : -1, output.Result);
        }
        catch { return (-1, ""); }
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
                "Reach 遥控器");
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
            MessageBox.Show($"打不开界面编辑器：{e.Message}", "Reach 遥控器");
        }
    }

    const int SW_RESTORE = 9;

    [DllImport("user32.dll")]
    static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll")]
    static extern bool SetForegroundWindow(IntPtr hWnd);
}
