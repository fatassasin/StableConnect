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

    static string Tail(string s)
    {
        s = s.Replace("\r\n", "\n").Replace('\r', '\n');
        return s.Length > Max ? s[^Max..] : s;
    }
}
