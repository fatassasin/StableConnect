using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace StableConnect.Remote;

/// <summary>
/// 触摸时垫在光标下面的小窗（5×5 像素，几乎全透明，看不见）。
///
/// 触摸时光标藏着，但还停在某个窗口上面。电脑上别的程序有点动静（动态壁纸、悬浮小窗……），Windows 就会给光标下面的
/// 窗口补发"鼠标动了"，哪怕鼠标根本没动（实测每秒几十次）。Chrome 收到触摸 0.5 秒以后，再来一条就当成用户改用鼠标了，
/// 把触摸弹出的"复制、粘贴"小菜单和选字的圆柄收起来。垫上这个小窗，补发的消息就归它，不给 Chrome。
///
/// 一共两个轮流用：光标要换地方时先在新位置垫好、挪过去、再撤掉旧的，中间不会漏给别的窗口。
/// </summary>
sealed class CursorShield : IDisposable
{
    const int Size = 5;
    readonly Pad?[] pads = new Pad?[2];
    readonly Thread thread;
    int current = -1;

    public CursorShield()
    {
        using var ready = new ManualResetEventSlim();
        thread = new Thread(() =>
        {
            try
            {
                pads[0] = new Pad();
                pads[1] = new Pad();
            }
            catch { pads[0] = pads[1] = null; }
            ready.Set();
            if (pads[1] != null) System.Windows.Forms.Application.Run();
        }) { IsBackground = true, Name = "CursorShield" };
        thread.SetApartmentState(ApartmentState.STA);
        thread.Start();
        ready.Wait(2000);
    }

    /// <summary>光标就停在 (x, y)，垫在它下面</summary>
    public void Cover(int x, int y) => MoveCursor(x, y, null);

    /// <summary>先在 (x, y) 垫好，再用 move 把光标挪过去，最后撤掉原来那个</summary>
    public void MoveCursor(int x, int y, Action? move)
    {
        if (current >= 0 && move == null && pads[current] is { } now && now.Covers(x, y)) { now.Show(x, y); return; }
        int next = current == 0 ? 1 : 0;
        pads[next]?.Show(x, y);
        move?.Invoke();
        if (current >= 0) pads[current]?.Hide();
        current = next;
    }

    public void Hide()
    {
        if (current >= 0) pads[current]?.Hide();
        current = -1;
    }

    public void Dispose()
    {
        foreach (var p in pads) if (p != null) PostMessageW(p.Handle, WM_CLOSE, 0, 0);
    }

    sealed class Pad : NativeWindow
    {
        int left, top;
        bool shown;

        public Pad()
        {
            CreateHandle(new CreateParams
            {
                Style = unchecked((int)0x80000000),                    // WS_POPUP
                ExStyle = 0x08000000 | 0x80000 | 0x80 | 0x8,           // 不抢焦点、可透明、不进任务栏、置顶
                Width = Size, Height = Size,
            });
            SetLayeredWindowAttributes(Handle, 0, 1, 2);               // 完全透明（0）的话鼠标消息会穿过去
        }

        public bool Covers(int x, int y) => shown && x >= left && y >= top && x < left + Size && y < top + Size;

        public void Show(int x, int y)
        {
            if (!Covers(x, y)) { left = x - Size / 2; top = y - Size / 2; }
            shown = SetWindowPos(Handle, -1 /* HWND_TOPMOST */, left, top, Size, Size, 0x10 | 0x40 /* 不激活、显示 */);
        }

        public void Hide()
        {
            shown = false;
            SetWindowPos(Handle, 0, 0, 0, 0, 0, 0x1 | 0x2 | 0x4 | 0x10 | 0x80 /* 只隐藏 */);
        }

        protected override void WndProc(ref Message m)
        {
            switch (m.Msg)
            {
                case 0x21: m.Result = 3; return;                       // WM_MOUSEACTIVATE：点到它也不抢焦点
                case 0x201 or 0x204 or 0x207 or 0x20A or 0x20E:        // 有人在用真鼠标点、滚：让开
                    Hide();
                    return;
                case WM_CLOSE:
                    DestroyHandle();
                    System.Windows.Forms.Application.ExitThread();
                    return;
            }
            base.WndProc(ref m);
        }
    }

    const int WM_CLOSE = 0x10;
    [DllImport("user32")] static extern bool SetWindowPos(IntPtr h, nint after, int x, int y, int w, int hgt, uint flags);
    [DllImport("user32")] static extern bool SetLayeredWindowAttributes(IntPtr h, uint key, byte alpha, uint flags);
    [DllImport("user32")] static extern bool PostMessageW(IntPtr h, uint msg, nint w, nint l);
}
