using Concentus;
using NAudio.CoreAudioApi;
using NAudio.Wave;

/// <summary>
/// 手机麦克风 → 电脑：手机录的声音（Opus）解出来，放进虚拟声卡 VB-CABLE 的播放端
/// （这台电脑上改名叫"Reach speaker"，原名 CABLE Input）。
/// 电脑上的会议软件、录音软件把麦克风选成它的录音端（"Reach mic"，原名 CABLE Output），听到的就是手机这边的声音。
///
/// 只攒很少的声音（最多 200 毫秒），网络卡一下宁可丢掉旧的，也不让声音越拖越晚。
/// </summary>
sealed class PhoneMic : IDisposable
{
    const int Rate = 48000;
    static readonly TimeSpan MaxDelay = TimeSpan.FromMilliseconds(200);

    readonly IOpusDecoder decoder = OpusCodecFactory.CreateDecoder(Rate, 2);
    readonly BufferedWaveProvider buffer;
    readonly WasapiOut output;
    readonly Action<string> log;
    readonly float[] pcm = new float[5760 * 2]; // Opus 一包最长 120 毫秒
    readonly byte[] bytes = new byte[5760 * 2 * 4];
    long packets, dropped;
    // 手机麦克风的声音有多响（写进运行记录）：会议软件 / 听写软件说"没录到声音"时，看这里就知道手机发来的是不是静音
    float peak;
    long loudPackets; // 比 -50 dB 响的包（有人说话或者有环境声）
    bool startLogged;
    bool disposed;

    /// <summary>虚拟线播放端的原名（VB-CABLE 装好后"播放设备"里的 CABLE Input；
    /// 改了名也认得出：看声卡名 VB-Audio Virtual Cable）</summary>
    public const string CableName = "CABLE Input";
    const string CableCard = "VB-Audio Virtual Cable";

    /// <summary>是不是 VB-CABLE 的那个播放设备（不要 16 声道的那个）</summary>
    static bool IsCable(MMDevice d)
    {
        string name = d.FriendlyName, card = "";
        try { card = d.DeviceFriendlyName; } catch { }
        if (name.Replace(" ", "").Contains("16ch", StringComparison.OrdinalIgnoreCase)) return false;
        return name.Contains(CableName, StringComparison.OrdinalIgnoreCase)
            || card.Equals(CableCard, StringComparison.OrdinalIgnoreCase)
            || name.Contains(CableCard, StringComparison.OrdinalIgnoreCase);
    }

    /// <summary>会议软件里要选的麦克风名字（VB-CABLE 的录音端，比如"Reach mic"）</summary>
    public string MicName { get; }

    /// <summary>"Reach mic (VB-Audio Virtual Cable)" → "Reach mic"</summary>
    static string Short(string name)
    {
        int i = name.LastIndexOf(" (", StringComparison.Ordinal);
        return i > 0 ? name[..i] : name;
    }

    PhoneMic(MMDevice device, string micName, Action<string> log)
    {
        this.log = log;
        MicName = micName;
        buffer = new BufferedWaveProvider(WaveFormat.CreateIeeeFloatWaveFormat(Rate, 2))
        {
            BufferDuration = TimeSpan.FromSeconds(1),
            DiscardOnBufferOverflow = true,
            ReadFully = true, // 没声音时给静音，不停下
        };
        output = new WasapiOut(device, AudioClientShareMode.Shared, true, 40);
        output.Init(buffer);
        output.Play();
        log($"麦克风：手机的声音放进 {device.FriendlyName}（会议软件里麦克风选 {micName}）");
    }

    /// <summary>找虚拟麦克风、开始放；没装 VB-CABLE 时返回原因</summary>
    public static (PhoneMic? Mic, string? Why) Start(Action<string> log)
    {
        DefaultDevice.Mic.Check("打开手机麦克风"); // 记下这时电脑默认麦克风是谁
        DefaultDevice.Mic.UseReachOnce("打开手机麦克风"); // 这一轮第一次：默认麦克风换成 Reach mic
        try
        {
            var devices = AudioDevices.Enumerator; // 整个遥控器共用一个，不释放
            var cable = devices.EnumerateAudioEndPoints(DataFlow.Render, DeviceState.Active)
                .FirstOrDefault(IsCable);
            if (cable == null)
            {
                log("麦克风：电脑上没找到虚拟麦克风 VB-CABLE（Reach speaker / CABLE Input），手机的声音没地方放");
                return (null, "电脑上还没装虚拟麦克风 VB-CABLE，装好后再打开麦克风");
            }
            // 同一块虚拟声卡的录音端，就是会议软件里要选的麦克风
            string card = "";
            try { card = cable.DeviceFriendlyName; } catch { }
            var capture = devices.EnumerateAudioEndPoints(DataFlow.Capture, DeviceState.Active)
                .FirstOrDefault(d => { try { return d.DeviceFriendlyName == card; } catch { return false; } });
            return (new PhoneMic(cable, capture != null ? Short(capture.FriendlyName) : "CABLE Output", log), null);
        }
        catch (Exception e)
        {
            log("麦克风：打开虚拟麦克风失败 " + e.Message);
            return (null, "电脑上打开虚拟麦克风失败：" + e.Message);
        }
    }

    /// <summary>收到手机发来的一包 Opus</summary>
    public void Push(byte[] opus)
    {
        if (disposed || opus.Length == 0) return;
        try
        {
            int frames = decoder.Decode(opus, pcm, pcm.Length / 2, false);
            if (frames <= 0) return;
            int n = frames * 2 * sizeof(float);
            Buffer.BlockCopy(pcm, 0, bytes, 0, n);
            // 攒太多了（网络卡完一下子来一堆）：丢掉旧的，声音不拖后
            if (buffer.BufferedDuration > MaxDelay)
            {
                buffer.ClearBuffer();
                dropped++;
            }
            buffer.AddSamples(bytes, 0, n);
            packets++;
            float m = 0;
            for (int i = 0; i < frames * 2; i++) m = Math.Max(m, Math.Abs(pcm[i]));
            if (m > peak) peak = m;
            if (m > 0.00316f) loudPackets++;
            if (!startLogged && packets == 250)
            {
                startLogged = true;
                log($"麦克风：开头 5 秒手机声音最响 {Db(peak)}，{loudPackets} 包有声音");
            }
        }
        catch { }
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        try { output.Stop(); } catch { }
        try { output.Dispose(); } catch { }
        log($"麦克风：停止（收到 {packets} 包，约 {packets / 50} 秒，最响 {Db(peak)}，{loudPackets} 包有声音{(dropped > 0 ? $"，网络卡时丢掉旧声音 {dropped} 次" : "")}）");
    }

    static string Db(float v) => v > 0 ? $"{20 * Math.Log10(v):0} dB" : "全是静音";
}
