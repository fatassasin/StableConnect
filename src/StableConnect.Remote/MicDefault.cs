using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;

/// <summary>
/// Windows 的默认麦克风别停在虚拟麦克风（Reach mic，VB-CABLE 的录音端）上。
///
/// 遥控器自己从来不改默认麦克风，但有时它会被别的东西换成 Reach mic（原因还没查到），
/// 退出实时画面后电脑上的软件就都在用虚拟麦克风、收不到真麦克风（比如 PD100X）的声音。
/// - 看到默认是真麦克风时记下来（data/real-mic.txt，遥控器重启也记得）；
/// - 实时画面结束、遥控器启动时：默认要是成了 Reach mic，就换回记下的那个；
/// - 每次都把默认麦克风是谁写进运行记录，下次再被换能看出是什么时候换的。
/// 会议软件里自己选 Reach mic 不受影响（那是软件里的选择，不是 Windows 默认）。
/// </summary>
static class MicDefault
{
    static readonly object gate = new();
    static Action<string> log = _ => { };
    static string savePath = "";

    public static void Init(string dataDir, Action<string> logger)
    {
        log = logger;
        savePath = Path.Combine(dataDir, "real-mic.txt");
        Check("遥控器启动");
    }

    /// <summary>看一眼默认麦克风：是真麦克风就记下；是虚拟麦克风就换回记下的真麦克风</summary>
    public static void Check(string when)
    {
        lock (gate)
        {
            try
            {
                MMDevice? now = null;
                try { now = AudioDevices.Enumerator.GetDefaultAudioEndpoint(DataFlow.Capture, Role.Console); }
                catch (COMException) { } // 一个麦克风都没有
                if (now == null) return;
                using (now)
                {
                    if (!IsVirtual(now))
                    {
                        if (Saved() != now.ID) File.WriteAllText(savePath, now.ID);
                        log($"麦克风：{when}，电脑默认麦克风是 {now.FriendlyName}");
                        return;
                    }
                    var id = Saved();
                    MMDevice? real = null;
                    try { if (id != null) real = AudioDevices.Enumerator.GetDevice(id); } catch { }
                    // 还没记过（或者记的那个拔掉了）：电脑上只有一个真麦克风的话就用它
                    if (real == null || real.State != DeviceState.Active)
                    {
                        real?.Dispose();
                        real = OnlyRealMic();
                    }
                    using (real)
                    {
                        if (real == null || real.State != DeviceState.Active)
                        {
                            log($"麦克风：{when}，电脑默认麦克风是虚拟的 {now.FriendlyName}，但没记下原来的真麦克风（或者它拔掉了），没法换回");
                            return;
                        }
                        // 默认设备分三种用途（一般、多媒体、通讯），都换回去
                        var policy = (IPolicyConfig)new PolicyConfigClient();
                        foreach (var role in new[] { 0, 1, 2 })
                            Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(real.ID, role));
                        log($"麦克风：{when}，电脑默认麦克风被换成了虚拟的 {now.FriendlyName}，已换回 {real.FriendlyName}");
                    }
                }
            }
            catch (Exception e) { log($"麦克风：{when}，检查 / 换回默认麦克风失败 {e.Message}"); }
        }
    }

    /// <summary>电脑上唯一一个真麦克风（不是 VB-CABLE、也不是别的软件的虚拟麦克风）；没有或者不止一个就不猜</summary>
    static MMDevice? OnlyRealMic()
    {
        var all = AudioDevices.Enumerator.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active).ToList();
        var real = all.Where(d => !IsVirtual(d) && !LooksVirtual(d)).ToList();
        foreach (var d in all) if (real.Count != 1 || d != real[0]) d.Dispose();
        return real.Count == 1 ? real[0] : null;
    }

    /// <summary>别的软件装的虚拟麦克风（比如"UU远程虚拟音频设备"）</summary>
    static bool LooksVirtual(MMDevice d)
    {
        string card = "";
        try { card = d.DeviceFriendlyName; } catch { }
        return card.Contains("虚拟") || card.Contains("Virtual", StringComparison.OrdinalIgnoreCase);
    }

    static string? Saved()
    {
        try { return File.Exists(savePath) ? File.ReadAllText(savePath).Trim() : null; } catch { return null; }
    }

    /// <summary>VB-CABLE 的录音端（改了名也认得出：看声卡名）</summary>
    static bool IsVirtual(MMDevice d)
    {
        string card = "";
        try { card = d.DeviceFriendlyName; } catch { }
        return card.Contains("VB-Audio", StringComparison.OrdinalIgnoreCase)
            || d.FriendlyName.Contains("CABLE Output", StringComparison.OrdinalIgnoreCase);
    }

    // Windows 设置默认声音设备的接口（没有公开文档，但"声音"设置面板、各种切换工具都用它）。
    // 前面几个方法用不到，只占位置；顺序不能改
    [ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig
    {
        void GetMixFormat();
        void GetDeviceFormat();
        void ResetDeviceFormat();
        void SetDeviceFormat();
        void GetProcessingPeriod();
        void SetProcessingPeriod();
        void GetShareMode();
        void SetShareMode();
        void GetPropertyValue();
        void SetPropertyValue();
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string deviceId, int role);
        void SetEndpointVisibility();
    }

    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")]
    class PolicyConfigClient { }
}
