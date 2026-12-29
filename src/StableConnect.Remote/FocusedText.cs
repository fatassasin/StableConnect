using System.Windows.Automation;
using System.Windows.Automation.Text;

namespace StableConnect.Remote;

/// <summary>
/// 读电脑上正在打字的那个输入框里已经有的字（光标前面最多 200 个字），
/// 手机键盘栏的输入框里显示，打字时看得到前面写了什么（"读取电脑输入框"开关）。
/// 密码框也读（自己用的）——不过 Windows 和大多数程序本身不让读密码框，读到的通常是空的或圆点；
/// 有的程序不给读，就返回 null（手机上只显示这次打的字）。
/// </summary>
static class FocusedText
{
    const int Max = 200;

    public static string? Read()
    {
        // 手机发的字刚打进去，等程序处理完再读
        Thread.Sleep(60);
        string? result = null;
        var t = new Thread(() => { try { result = ReadCore(); } catch { result = null; } }) { IsBackground = true };
        t.Start();
        return t.Join(800) ? result : null; // 程序卡住时不等它
    }

    static string? ReadCore()
    {
        var el = AutomationElement.FocusedElement;
        if (el == null) return null;
        if (el.TryGetCurrentPattern(TextPattern.Pattern, out var tp) && tp is TextPattern text)
        {
            var sel = text.GetSelection();
            if (sel.Length > 0)
            {
                // 从光标往前数 Max 个字
                var r = sel[0].Clone();
                r.MoveEndpointByRange(TextPatternRangeEndpoint.End, r, TextPatternRangeEndpoint.Start);
                r.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -Max);
                return Tail(r.GetText(Max * 2));
            }
        }
        if (el.TryGetCurrentPattern(ValuePattern.Pattern, out var vp) && vp is ValuePattern value)
            return Tail(value.Current.Value ?? "");
        return null;
    }

    /// <summary>
    /// 正在打字的那个输入框在屏幕上的位置（Windows 桌面坐标，物理像素）。手机键盘弹出来时按它把画面往上顶，
    /// 让输入框正好露在键盘上面。输入框太高（整篇文档、整个网页、代码编辑器）时改用光标所在那一行。
    /// 找不到（没有输入框、程序不给读）返回 null。会调到别的程序里，可能慢，别在要紧的线程上调。
    /// </summary>
    public static System.Windows.Rect? FieldRect(double tallLimit)
    {
        try
        {
            var el = AutomationElement.FocusedElement;
            if (el == null) return null;
            var r = el.Current.BoundingRectangle;
            if (r.IsEmpty || r.Width <= 0 || r.Height <= 0) return null;
            if (r.Height <= tallLimit) return r;
            if (el.TryGetCurrentPattern(TextPattern.Pattern, out var tp) && tp is TextPattern text)
            {
                var sel = text.GetSelection();
                if (sel.Length > 0)
                {
                    var caret = Caret(sel[0]);
                    if (caret is { } c) return c;
                }
            }
        }
        catch { }
        return null;
    }

    /// <summary>光标那一小块：选中的范围；光标没选字时取它后面（在最后时取前面）一个字的位置</summary>
    static System.Windows.Rect? Caret(TextPatternRange sel)
    {
        var rects = sel.GetBoundingRectangles();
        if (rects.Length > 0) return rects[^1];
        var r = sel.Clone();
        r.MoveEndpointByUnit(TextPatternRangeEndpoint.End, TextUnit.Character, 1);
        rects = r.GetBoundingRectangles();
        if (rects.Length > 0) return rects[^1];
        r = sel.Clone();
        r.MoveEndpointByUnit(TextPatternRangeEndpoint.Start, TextUnit.Character, -1);
        rects = r.GetBoundingRectangles();
        return rects.Length > 0 ? rects[^1] : null;
    }

    /// <summary>
    /// (x, y)（桌面坐标）是不是在选中的字上。先问这一点所在的页面：选中的字不一定在正在打字的地方，
    /// 比如网页正文；问不到再问正在打字的地方
    /// </summary>
    public static bool SelectionAt(int x, int y)
    {
        try
        {
            var el = AutomationElement.FromPoint(new System.Windows.Point(x, y));
            for (int i = 0; el != null && i < 60; i++, el = TreeWalker.RawViewWalker.GetParent(el))
                if (el.TryGetCurrentPattern(TextPattern.Pattern, out var tp) && tp is TextPattern text)
                {
                    if (Selected(text, x, y)) return true;
                    break;
                }
        }
        catch { }
        try
        {
            return AutomationElement.FocusedElement is { } focus
                && focus.TryGetCurrentPattern(TextPattern.Pattern, out var tp) && tp is TextPattern text && Selected(text, x, y);
        }
        catch { return false; }
    }

    /// <summary>正在打字的地方是个能改的输入框，而且 (x, y)（桌面坐标）在它里面。整篇文档、整个网页不算</summary>
    public static bool FieldAt(int x, int y)
    {
        try
        {
            var el = AutomationElement.FocusedElement;
            if (el == null || !el.Current.BoundingRectangle.Contains(x, y)) return false;
            var type = el.Current.ControlType;
            if (type != ControlType.Edit && type != ControlType.ComboBox) return false;
            return !el.TryGetCurrentPattern(ValuePattern.Pattern, out var vp) || vp is not ValuePattern value || !value.Current.IsReadOnly;
        }
        catch { return false; }
    }

    static bool Selected(TextPattern text, int x, int y) =>
        text.GetSelection().Any(s => s.GetText(1).Length > 0 && s.GetBoundingRectangles().Any(r => r.Contains(x, y)));

    static string Tail(string s)
    {
        s = s.Replace("\r\n", "\n").Replace('\r', '\n');
        return s.Length > Max ? s[^Max..] : s;
    }
}
