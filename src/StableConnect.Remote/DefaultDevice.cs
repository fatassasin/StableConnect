using System.Runtime.InteropServices;
using NAudio.CoreAudioApi;
using NAudio.CoreAudioApi.Interfaces;

/// <summary>
/// Windows 的默认麦克风 / 默认扬声器别停在虚拟声卡 VB-CABLE（Reach mic / Reach speaker）上。
///
/// 为什么会停上去：真设备从电脑上掉线时（比如 PD100X、KEF 音箱一起断开，19:48 那次连显示器也一起掉了），
/// Windows 只能把默认换成还在的设备，常常就是 VB-CABLE；真设备回来后它也不一定换回去。
/// - 默认停在 Reach mic：电脑上的软件都收不到真麦克风的声音；
/// - 默认停在 Reach speaker：电脑的声音都放进虚拟线，手机麦克风的声音也放在这里，
///   录"电脑声音"传给手机时就把手机自己录的声音又传了回去（PcAudio 那边看到这种情况不录）。
/// 2026-12-18：KEF 音箱关着、打开 HDMI 接的索尼电视，声音却在 Reach speaker 上——以前只在遥控器启动、
/// 实时画面开始 / 结束时才看一眼，平时被换了没人管；记下的真设备（KEF）不在、真设备又不止一个时也不换。
/// 做法（麦克风、扬声器各一份）：
/// - 看到默认是真设备时记下来（data/real-mic.txt、data/real-speaker.txt，最近用过的排前面，遥控器重启也记得）；
/// - 一直听着 Windows 的声音设备变化（插拔、开关、默认被换），加上遥控器启动、进实时画面、实时画面结束时：
///   默认要是成了 VB-CABLE，就换回记下的、还在的那个；记下的都不在，就换成随便一个在的真设备；
/// - 开始用 Reach 时自动切一次：开始传电脑声音时默认扬声器换成 Reach speaker，打开手机麦克风时默认麦克风换成
///   Reach mic（电脑的声音、麦克风都走手机 / iPad）。只切一次：之后在声音设置里自己换成别的，这一轮不再切回来；
/// - 正在用 Reach（实时画面开着）时不往真设备换。实时画面结束 5 秒后还没重新连上，才算这一轮用完：换回真设备，
///   下一轮再自动切一次（手机切出去又回来、换画质这种马上重连的，还算同一轮）；
/// - 默认是谁写进运行记录（换了才写），下次再被换能看出是什么时候换的。
/// 会议软件里自己选 Reach mic 不受影响（那是软件里的选择，不是 Windows 默认）。
/// </summary>
sealed class DefaultDevice
{
    public static readonly DefaultDevice Mic = new(DataFlow.Capture, "麦克风", "real-mic.txt");
    public static readonly DefaultDevice Speaker = new(DataFlow.Render, "扬声器", "real-speaker.txt");

    static Action<string> log = _ => { };

    /// <summary>正在用 Reach（实时画面开着）：这时默认是 VB-CABLE 也不换</summary>
    public static Func<bool> InUse = () => false;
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
        try { AudioDevices.Enumerator.RegisterEndpointNotificationCallback(Watcher.Instance); }
        catch (Exception e) { log($"声音设备：没法监听声音设备的变化（{e.Message}），只在遥控器启动、实时画面开始 / 结束时检查"); }
    }

    /// <summary>
    /// Windows 的声音设备变化通知（插拔、开关、默认被换）。通知是在 Windows 自己的线程上来的，
    /// 不能在里面再调声音设备的接口，而且一次开关往往连着来好几条：等安静 1.5 秒再检查一次
    /// </summary>
    sealed class Watcher : IMMNotificationClient
    {
        public static readonly Watcher Instance = new(); // 常驻：被回收了 Windows 回调时就崩
        readonly System.Threading.Timer timer = new(_ =>
        {
            Mic.Check("声音设备变了", quiet: true);
            Speaker.Check("声音设备变了", quiet: true);
            PcMute.Refresh(); // 断着电没能恢复出声的音箱回来了
        });

        void Soon() { try { timer.Change(1500, Timeout.Infinite); } catch { } }
        public void OnDeviceStateChanged(string deviceId, DeviceState newState) => Soon();
        public void OnDeviceAdded(string pwstrDeviceId) => Soon();
        public void OnDeviceRemoved(string deviceId) => Soon();
        public void OnDefaultDeviceChanged(DataFlow flow, Role role, string defaultDeviceId) => Soon();
        public void OnPropertyValueChanged(string pwstrDeviceId, PropertyKey key) { } // 音量、名字之类，一直在来，不管
    }

    string? lastSeen; // 上次看到的默认设备：quiet 时没变就不写运行记录
    bool switchedThisRound; // 这一轮用 Reach 已经自动切过了：自己换成别的就不再切

    /// <summary>开始用 Reach：这一轮还没切过的话，把默认设备换成 VB-CABLE（Reach speaker / Reach mic）</summary>
    public void UseReachOnce(string when)
    {
        lock (gate)
        {
            if (switchedThisRound) return;
            switchedThisRound = true;
            try
            {
                MMDevice? now = null;
                try { now = AudioDevices.Enumerator.GetDefaultAudioEndpoint(flow, Role.Multimedia); } catch (COMException) { }
                using (now)
                {
                    if (now != null && IsCable(now)) return;
                    if (now != null) Remember(now.ID); // 用完换回它
                }
                var all = AudioDevices.Enumerator.EnumerateAudioEndPoints(flow, DeviceState.Active).ToList();
                var cable = all.FirstOrDefault(IsCable);
                foreach (var d in all) if (d != cable) d.Dispose();
                if (cable == null) return;
                using (cable)
                {
                    var policy = (IPolicyConfig)new PolicyConfigClient();
                    foreach (var role in new[] { 0, 1, 2 })
                        Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(cable.ID, role));
                    lastSeen = cable.ID;
                    log($"{noun}：{when}，电脑默认{noun}换成 {cable.FriendlyName}（这一轮只换这一次，自己换成别的不再换回来；用完换回真{noun}）");
                }
            }
            catch (Exception e) { log($"{noun}：{when}，换成 Reach 失败 {e.Message}"); }
        }
    }

    /// <summary>这一轮 Reach 用完了（实时画面结束后一直没重连）：换回真设备，下一轮再自动切</summary>
    public void Released(string when)
    {
        lock (gate)
        {
            if (InUse()) return;
            switchedThisRound = false;
        }
        Check(when);
    }

    /// <summary>看一眼默认设备：是真设备就记下；是 VB-CABLE 就换回记下的真设备</summary>
    public void Check(string when, bool quiet = false)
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
                    bool changed = lastSeen != now.ID;
                    lastSeen = now.ID;
                    if (!IsCable(now))
                    {
                        Remember(now.ID);
                        if (!quiet || changed) log($"{noun}：{when}，电脑默认{noun}是 {now.FriendlyName}");
                        return;
                    }
                    if (InUse())
                    {
                        if (!quiet || changed) log($"{noun}：{when}，电脑默认{noun}是虚拟的 {now.FriendlyName}，正在用 Reach，不换");
                        return;
                    }
                    using (var real = PickReal())
                    {
                        if (real == null)
                        {
                            if (!quiet || changed)
                                log($"{noun}：{when}，电脑默认{noun}是虚拟的 {now.FriendlyName}，电脑上没有别的真{noun}在（拔掉了 / 关着），没法换");
                            return;
                        }
                        // 默认设备分三种用途（一般、多媒体、通讯），都换回去
                        var policy = (IPolicyConfig)new PolicyConfigClient();
                        foreach (var role in new[] { 0, 1, 2 })
                            Marshal.ThrowExceptionForHR(policy.SetDefaultEndpoint(real.ID, role));
                        lastSeen = real.ID;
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

    /// <summary>
    /// 换成谁：记下的真设备里最近用过、现在还在的那个；记下的都不在，就是现在在的真设备里的第一个
    /// （不是 VB-CABLE、也不是别的软件的虚拟声卡）。一个都没有返回 null
    /// </summary>
    public MMDevice? PickReal()
    {
        var all = AudioDevices.Enumerator.EnumerateAudioEndPoints(flow, DeviceState.Active).ToList();
        var real = all.Where(d => !IsCable(d) && !LooksVirtual(d)).ToList();
        var saved = Saved();
        MMDevice? pick = null;
        foreach (var id in saved)
            if ((pick = real.FirstOrDefault(d => d.ID == id)) != null) break;
        pick ??= real.FirstOrDefault();
        foreach (var d in all) if (d != pick) d.Dispose();
        return pick;
    }

    /// <summary>别的软件装的虚拟声卡（比如"UU远程虚拟音频设备"、"Virtual Desktop Audio"）</summary>
    static bool LooksVirtual(MMDevice d)
    {
        string card = "";
        try { card = d.DeviceFriendlyName; } catch { }
        return card.Contains("虚拟") || card.Contains("Virtual", StringComparison.OrdinalIgnoreCase)
            || d.FriendlyName.Contains("Steam Streaming", StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>记下的真设备，最近用过的在前（以前的文件只有一行，照样读）</summary>
    List<string> Saved()
    {
        try
        {
            return File.Exists(SavePath)
                ? File.ReadAllLines(SavePath).Select(l => l.Trim()).Where(l => l.Length > 0).ToList()
                : [];
        }
        catch { return []; }
    }

    /// <summary>把这个真设备排到最前面，最多记 8 个</summary>
    void Remember(string id)
    {
        var list = Saved();
        if (list.Count > 0 && list[0] == id) return;
        list.Remove(id);
        list.Insert(0, id);
        try { File.WriteAllLines(SavePath, list.Take(8)); } catch { }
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
