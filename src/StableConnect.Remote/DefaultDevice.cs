using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;

/// <summary>
/// Windows 的默认麦克风 / 默认扬声器别停在虚拟声卡 VB-CABLE（Reach mic / Reach speaker）上。
///
/// 为什么会停上去：真设备从电脑上掉线时（比如 PD100X、KEF 音箱一起断开，19:48 那次连显示器也一起掉了），
/// Windows 只能把默认换成还在的设备，常常就是 VB-CABLE；真设备回来后它也不一定换回去。
/// - 默认停在 Reach mic：电脑上的软件都收不到真麦克风的声音；
/// - 默认停在 Reach speaker：电脑的声音都放进虚拟线，手机麦克风的声音也放在这里，
///   录"电脑声音"传给手机时就把手机自己录的声音又传了回去（PcAudio 那边看到这种情况不录）。
/// 做法（麦克风、扬声器各一份）：
/// - 看到默认是真设备时记下来（data/real-mic.txt、data/real-speaker.txt，遥控器重启也记得）；
/// - 遥控器启动、进实时画面、实时画面结束时：默认要是成了 VB-CABLE，就换回记下的那个；
/// - 每次都把默认是谁写进运行记录，下次再被换能看出是什么时候换的。
/// 会议软件里自己选 Reach mic 不受影响（那是软件里的选择，不是 Windows 默认）。
/// </summary>
sealed class DefaultDevice
{
    public static readonly DefaultDevice Mic = new(DataFlow.Capture, "麦克风", "real-mic.txt");
    public static readonly DefaultDevice Speaker = new(DataFlow.Render, "扬声器", "real-speaker.txt");

    static Action<string> log = _ => { };
    static string dataDir = "";

    readonly object gate = new();
    readonly DataFlow flow;
    readonly string noun, fileName;

    DefaultDevice(DataFlow flow, string noun, string fileName)
    {
        this.flow = flow;
        this.noun = noun;
        this.fileName = fileName;
    }

    string SavePath => Path.Combine(dataDir, fileName);

    public static void Init(string dir, Action<string> logger)
    {
        log = logger;
        dataDir = dir;
        Mic.Check("遥控器启动");
        Speaker.Check("遥控器启动");
    }

    /// <summary>看一眼默认设备：是真设备就记下；是 VB-CABLE 就换回记下的真设备</summary>
    public void Check(string when)
    {
        lock (gate)
        {
            try
            {
                MMDevice? now = null;
                try { now = AudioDevices.Enumerator.GetDefaultAudioEndpoint(flow, Role.Multimedia); }
                catch (COMException) { } // 一个都没有
                if (now == null) return;
                using (now)
                {
                    if (!IsCable(now))
                    {
                        if (Saved() != now.ID) File.WriteAllText(SavePath, now.ID);
                        log($"{noun}：{when}，电脑默认{noun}是 {now.FriendlyName}");
                        return;
                    }
                    var id = Saved();
                    MMDevice? real = null;
                    try { if (id != null) real = AudioDevices.Enumerator.GetDevice(id); } catch { }
                    // 还没记过（或者记的那个拔掉了）：电脑上只有一个真设备的话就用它
                    if (real == null || real.State != DeviceState.Active)
                    {
                        real?.Dispose();
                        real = OnlyReal();
                    }
                    using (real)
                    {
                        if (real == null || real.State != DeviceState.Active)
                        {
                            log($"{noun}：{when}，电脑默认{noun}是虚拟的 {now.FriendlyName}，原来的真{noun}不在（拔掉了 / 掉线了），没法换回");
                            return;
                        }
                        // 默认设备分三种用途（一般、多媒体、通讯），都换回去
                        var policy = (IPolicyConfig)new PolicyConfigClient();
                        foreach (var role in new[] { 0, 1, 2 })
                            Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(real.ID, role));
                        log($"{noun}：{when}，电脑默认{noun}被换成了虚拟的 {now.FriendlyName}，已换回 {real.FriendlyName}");
                    }
                }
            }
            catch (Exception e) { log($"{noun}：{when}，检查 / 换回默认{noun}失败 {e.Message}"); }
        }
    }

    /// <summary>现在的默认设备是不是 VB-CABLE（读不到当作不是）</summary>
    public bool DefaultIsCable(out string name)
    {
        name = "";
        try
        {
            using var d = AudioDevices.Enumerator.GetDefaultAudioEndpoint(flow, Role.Multimedia);
            name = d.FriendlyName;
            return IsCable(d);
        }
        catch { return false; }
    }

    /// <summary>电脑上唯一一个真设备（不是 VB-CABLE、也不是别的软件的虚拟声卡）；没有或者不止一个就不猜</summary>
    MMDevice? OnlyReal()
    {
        var all = AudioDevices.Enumerator.EnumerateAudioEndPoints(flow, DeviceState.Active).ToList();
        var real = all.Where(d => !IsCable(d) && !LooksVirtual(d)).ToList();
        foreach (var d in all) if (real.Count != 1 || d != real[0]) d.Dispose();
        return real.Count == 1 ? real[0] : null;
    }

    /// <summary>别的软件装的虚拟声卡（比如"UU远程虚拟音频设备"、"Virtual Desktop Audio"）</summary>
    static bool LooksVirtual(MMDevice d)
    {
        string card = "";
        try { card = d.DeviceFriendlyName; } catch { }
        return card.Contains("虚拟") || card.Contains("Virtual", StringComparison.OrdinalIgnoreCase)
            || d.FriendlyName.Contains("Steam Streaming", StringComparison.OrdinalIgnoreCase);
    }

    string? Saved()
    {
        try { return File.Exists(SavePath) ? File.ReadAllText(SavePath).Trim() : null; } catch { return null; }
    }

    /// <summary>VB-CABLE 的录音端 / 播放端（改了名也认得出：看声卡名）</summary>
    static bool IsCable(MMDevice d)
    {
        string card = "";
        try { card = d.DeviceFriendlyName; } catch { }
        return card.Contains("VB-Audio", StringComparison.OrdinalIgnoreCase)
            || d.FriendlyName.Contains("CABLE Output", StringComparison.OrdinalIgnoreCase)
            || d.FriendlyName.Contains("CABLE Input", StringComparison.OrdinalIgnoreCase);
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
