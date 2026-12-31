using System.Runtime.InteropServices;

namespace StableConnect.Remote;

/// <summary>
/// 手机画面底部胶囊条左右滑：切换程序，规矩和 iPhone 的横条一样。
/// 第一下按"上次用的先后"记下一串窗口，之后每滑一下在这串里挪一格：往右 = 更早用过的，往左 = 往回；
/// 两头相接，往哪边滑都有得换。在换出来的窗口里点了、打了字，或者过了一会儿，下次重新记
/// （所以换过去用了一阵，再往右滑一下就是回到刚才那个）。
/// 和 Alt+Tab 一样，最小化的也算；关掉了、藏进托盘的不算。
/// </summary>
sealed class AppSwitcher(Action<string> log)
{
    const int KeepMs = 8000;

    readonly object gate = new();
    List<IntPtr> list = [];
    int index;
    IntPtr came; // 上一下是从哪个窗口换走的
    long lastTick;
    int logs; // 最多记几条，免得刷屏
    volatile bool used; // 换过去之后操作过了

    /// <summary>手机上点了、打了字：下次滑重新记先后</summary>
    public void Used() => used = true;

    /// <param name="dir">1 = 往右滑（更早用过的），-1 = 往左滑</param>
    /// <param name="screen">正在看的那块屏幕：别的屏幕上的窗口换到前面手机也看不见，不算</param>
    /// <param name="back">没松手又拖回来：直接换回上一下之前的那个，不管隔了多久、中间开关过什么窗口</param>
    public void Step(int dir, VirtualDisplay.Screen screen, bool back = false)
    {
        if (dir == 0) return;
        lock (gate)
        {
            var now = WindowMover.ZOrder().Where(h => WindowMover.IsCandidate(h) && (IsIconic(h) || OnScreen(h, screen))).ToList();
            var front = GetAncestor(GetForegroundWindow(), 3 /* 最外层的主人 */);
            bool same = !used && Environment.TickCount64 - lastTick < KeepMs && index < list.Count && list[index] == front;
            if (same)
            {
                // 中间关掉的去掉，新开的接在后面
                list = [.. list.Where(now.Contains), .. now.Where(h => !list.Contains(h))];
                index = list.IndexOf(front);
            }
            else
            {
                // 没最小化的按叠放先后（就是上次用的先后），最小化的在后面
                list = [.. now.Where(h => !IsIconic(h)), .. now.Where(IsIconic)];
                index = list.IndexOf(front);
                // 任务栏叫出来了（胶囊条上滑一点），前台是任务栏：当作还在最上面那个窗口，不然这一下只换回它自己
                if (index < 0 && list.Count > 0 && !IsIconic(list[0]) && WindowMover.IsTaskbar(front)) index = 0;
            }
            used = false;
            lastTick = Environment.TickCount64;
            int to = back && came != IntPtr.Zero ? list.IndexOf(came) : -1;
            if (to < 0) to = Next(list.Count, index, dir);
            if (to < 0 || to == index)
            {
                if (logs++ < 5) log($"切换程序：没有别的窗口可换（一共 {list.Count} 个）");
                return;
            }
            came = index < 0 ? IntPtr.Zero : list[index];
            index = to;
            var target = list[to];
            if (IsIconic(target)) ShowWindowAsync(target, 9 /* 还原 */);
            bool ok = WindowOrder.BringToFront(target);
            if (logs++ < 20) log($"切换程序：{(back ? "拖回来" : dir > 0 ? "往右" : "往左")}，第 {to + 1} / {list.Count} 个 {WindowMover.ProcessName(target)}{(ok ? "" : "（Windows 没让它到前面）")}");
        }
    }

    /// <summary>下一个是第几个；没有可换的返回 -1。[at] = -1：现在前台不是这些窗口（比如桌面），第一下换到最近用过的</summary>
    internal static int Next(int count, int at, int dir)
    {
        if (count == 0) return -1;
        if (at < 0) return dir > 0 ? 0 : count - 1;
        return ((at + Math.Sign(dir)) % count + count) % count;
    }

    static bool OnScreen(IntPtr h, VirtualDisplay.Screen s)
    {
        if (!GetWindowRect(h, out var r)) return false;
        int x = (r.Left + r.Right) / 2, y = (r.Top + r.Bottom) / 2;
        return x >= s.X && y >= s.Y && x < s.X + s.Width && y < s.Y + s.Height;
    }

    struct Edges { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out Edges r);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint how);
}
