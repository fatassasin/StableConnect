using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;

namespace StableConnect.Remote;

/// <summary>
/// 遥控器以管理员身份运行（这样手机才能点任务管理器这类管理员窗口）时要注意的几件事：
///   - 进程间的"信号"（只能开一个、--quit）要让普通身份的自己也能打开；
///   - 从手机打开的程序不能也变成管理员身份：借资源管理器（桌面）的身份去开，和在电脑上双击一样。
/// </summary>
static class Elevation
{
    public static readonly bool IsElevated = CheckElevated();

    static bool CheckElevated()
    {
        try { return new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator); }
        catch { return false; }
    }

    /// <summary>你自己的账号、管理员组、系统都能完全使用；完整性标签设成"普通"，普通身份的程序也能打开</summary>
    static string Sddl()
    {
        var me = WindowsIdentity.GetCurrent().User!.Value;
        return $"D:(A;;GA;;;{me})(A;;GA;;;BA)(A;;GA;;;SY)S:(ML;;NW;;;ME)";
    }

    public static Mutex SharedMutex(string name, out bool created)
    {
        try
        {
            var sec = new MutexSecurity();
            sec.SetSecurityDescriptorSddlForm(Sddl());
            return MutexAcl.Create(true, name, out created, sec);
        }
        catch (Exception e) when (e is not UnauthorizedAccessException)
        {
            return new Mutex(true, name, out created);
        }
    }

    public static EventWaitHandle SharedEvent(string name)
    {
        try
        {
            var sec = new EventWaitHandleSecurity();
            sec.SetSecurityDescriptorSddlForm(Sddl());
            return EventWaitHandleAcl.Create(false, EventResetMode.AutoReset, name, out _, sec);
        }
        catch (Exception e) when (e is not UnauthorizedAccessException)
        {
            return new EventWaitHandle(false, EventResetMode.AutoReset, name);
        }
    }

    /// <summary>用桌面（资源管理器）的身份运行一条命令，不弹黑窗口</summary>
    public static void StartAsDesktopUser(string commandLine)
    {
        var shell = GetShellWindow();
        if (shell == IntPtr.Zero) throw new InvalidOperationException("找不到桌面（资源管理器没在运行）");
        GetWindowThreadProcessId(shell, out uint pid);
        var proc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid);
        if (proc == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
        IntPtr token = IntPtr.Zero, primary = IntPtr.Zero;
        try
        {
            if (!OpenProcessToken(proc, TOKEN_DUPLICATE, out token)) throw new Win32Exception(Marshal.GetLastWin32Error());
            const uint access = TOKEN_QUERY | TOKEN_DUPLICATE | TOKEN_ASSIGN_PRIMARY | TOKEN_ADJUST_DEFAULT | TOKEN_ADJUST_SESSIONID;
            if (!DuplicateTokenEx(token, access, IntPtr.Zero, 2 /* SecurityImpersonation */, 1 /* TokenPrimary */, out primary))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            var si = new STARTUPINFO { cb = Marshal.SizeOf<STARTUPINFO>() };
            var cmd = new System.Text.StringBuilder(commandLine);
            if (!CreateProcessWithTokenW(primary, 0, null, cmd, CREATE_NO_WINDOW, IntPtr.Zero,
                    Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ref si, out var pi))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            CloseHandle(pi.hProcess);
            CloseHandle(pi.hThread);
        }
        finally
        {
            if (primary != IntPtr.Zero) CloseHandle(primary);
            if (token != IntPtr.Zero) CloseHandle(token);
            CloseHandle(proc);
        }
    }

    const uint PROCESS_QUERY_LIMITED_INFORMATION = 0x1000;
    const uint TOKEN_ASSIGN_PRIMARY = 0x1, TOKEN_DUPLICATE = 0x2, TOKEN_QUERY = 0x8, TOKEN_ADJUST_DEFAULT = 0x80, TOKEN_ADJUST_SESSIONID = 0x100;
    const uint CREATE_NO_WINDOW = 0x08000000;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO
    {
        public int cb;
        public string? lpReserved, lpDesktop, lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }

    [DllImport("user32.dll")] static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr proc, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool DuplicateTokenEx(IntPtr token, uint access, IntPtr attrs, int level, int type, out IntPtr newToken);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcessWithTokenW(IntPtr token, int logonFlags, string? app, System.Text.StringBuilder cmd, uint flags,
        IntPtr env, string? dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
}
