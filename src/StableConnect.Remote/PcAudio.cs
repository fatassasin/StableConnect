using System.Diagnostics;
using Concentus;
using Concentus.Enums;
using NAudio.Wave;

/// <summary>
/// 电脑正在放的声音 → 手机：用 Windows 自带的"回环录音"录下电脑上各个程序放的声音
/// （按程序录，不算遥控器自己放的手机麦克风声音，见 ProcessLoopback；Windows 太老时退回录整个默认扬声器），
/// 压成 Opus（48kHz 立体声，每 20 毫秒一包），交给 WebRTC 和画面一起发。
///
/// 电脑没声音时 Windows 不给数据，这里照样每 20 毫秒发一包静音（几个字节），
/// 手机那边时间线连续，声音一来马上就能放，不会忽快忽慢。
/// </summary>
sealed class PcAudio : IDisposable
{
    const int Rate = 48000, FrameSamples = 960; // 20 毫秒
    const int MaxBacklog = Rate / 5;             // 最多攒 200 毫秒，再多就丢掉旧的（宁可跳一下也不要越拖越慢）

    readonly IWaveIn capture;
    readonly IOpusEncoder encoder;
    readonly Action<uint, byte[]> send;
    readonly Action<string> log;
    readonly object gate = new();
    readonly Queue<(float L, float R)> ready = new(); // 已经换成 48kHz 立体声、等着压缩的
    readonly Thread pump;
    volatile bool stopped;

    // 电脑的声音格式不是 48kHz 时，按比例插值换成 48kHz
    readonly int inRate, inChannels, inBits;
    readonly bool inFloat;
    double resamplePos;
    (float L, float R) last;
    float accL, accR;
    int accN;
    long framesIn, packetsSent;

    // 先不传（发静音）：进实时画面时屏幕还在准备，这几秒 Windows 的提示音不要传到手机上
    readonly Stopwatch clock = Stopwatch.StartNew();
    long holdUntilMs; // 到这个时刻（clock 的毫秒）之前发静音；long.MaxValue = 一直不传，等 ReleaseAfter

    PcAudio(IWaveIn capture, string what, Action<uint, byte[]> send, Action<string> log, bool hold)
    {
        this.send = send;
        this.log = log;
        holdUntilMs = hold ? long.MaxValue : 0;
        this.capture = capture;
        var f = capture.WaveFormat;
        inRate = f.SampleRate;
        inChannels = Math.Max(1, f.Channels);
        inBits = f.BitsPerSample;
        inFloat = f.Encoding == WaveFormatEncoding.IeeeFloat
            || (f is WaveFormatExtensible x && x.SubFormat == new Guid("00000003-0000-0010-8000-00aa00389b71"))
            || (f.Encoding == WaveFormatEncoding.Extensible && inBits == 32);
        encoder = OpusCodecFactory.CreateEncoder(Rate, 2, OpusApplication.OPUS_APPLICATION_AUDIO);
        encoder.Bitrate = 96000;
        encoder.UseInbandFEC = true;   // 丢一包时手机能从下一包里补回个大概
        encoder.PacketLossPercent = 5;
        capture.DataAvailable += (_, e) => OnData(e.Buffer, e.BytesRecorded);
        capture.RecordingStopped += (_, e) =>
        {
            if (!stopped && e.Exception != null) log("声音：录电脑声音停了 " + e.Exception.Message);
        };
        log($"声音：开始把电脑的声音传给手机（{what}，{inRate}Hz {inChannels} 声道 {inBits} 位{(inFloat ? " 浮点" : "")}）");
        capture.StartRecording();
        pump = new Thread(Pump) { IsBackground = true, Name = "PcAudio", Priority = ThreadPriority.AboveNormal };
        pump.Start();
    }

    /// <summary>开始录、开始发；电脑没有声卡 / 录不了时返回 null（只写一行运行记录，画面照常）</summary>
    /// <summary>电脑现在的默认扬声器（设备编号）；读不了返回 null</summary>
    public static string? DefaultSpeakerId()
    {
        try
        {
            using var dev = AudioDevices.Enumerator.GetDefaultAudioEndpoint(NAudio.CoreAudioApi.DataFlow.Render, NAudio.CoreAudioApi.Role.Multimedia);
            return dev.ID;
        }
        catch { return null; }
    }

    public static PcAudio? Start(Action<uint, byte[]> send, Action<string> log, bool hold = false)
    {
        // 默认扬声器停在虚拟线 Reach speaker 上、真音箱又回来了的话，先换回真音箱
        DefaultDevice.Speaker.Check("传电脑声音前");
        // 这一轮第一次传电脑声音：默认扬声器换成 Reach speaker，电脑自己不出声、声音照样传给手机（按程序录，不靠默认扬声器）
        DefaultDevice.Speaker.UseReachOnce("开始传电脑声音");
        IWaveIn capture;
        string what;
        try
        {
            // 按程序录、不算遥控器自己：音箱关着时默认扬声器是 Reach speaker，手机麦克风的声音也放在里面，
            // 这样录电脑声音照样传，手机麦克风的声音不会绕回手机
            capture = new ProcessLoopback(Environment.ProcessId);
            what = "各程序的声音，不含手机麦克风";
        }
        catch (Exception e)
        {
            if (DefaultDevice.Speaker.DefaultIsCable(out var cable))
            {
                log($"声音：没法按程序录声音（{e.Message}），电脑默认扬声器又是虚拟的 {cable}，录了会把手机麦克风的声音传回手机，这次不传电脑声音");
                return null;
            }
            log($"声音：没法按程序录声音（{e.Message}），改成录整个默认扬声器");
            try { capture = new WasapiLoopbackCapture(); }
            catch (Exception e2)
            {
                log("声音：录不了电脑的声音（" + e2.Message + "），这次只传画面");
                return null;
            }
            what = "整个默认扬声器";
        }
        try { return new PcAudio(capture, what, send, log, hold); }
        catch (Exception e)
        {
            try { capture.Dispose(); } catch { }
            log("声音：录不了电脑的声音（" + e.Message + "），这次只传画面");
            return null;
        }
    }

    float Sample(byte[] b, int offset) => inFloat
        ? BitConverter.ToSingle(b, offset)
        : inBits switch
        {
            16 => BitConverter.ToInt16(b, offset) / 32768f,
            24 => ((b[offset] | (b[offset + 1] << 8) | (b[offset + 2] << 16)) << 8 >> 8) / 8388608f,
            32 => BitConverter.ToInt32(b, offset) / 2147483648f,
            _ => 0,
        };

    void OnData(byte[] buffer, int bytes)
    {
        int bytesPerSample = inBits / 8, frameBytes = bytesPerSample * inChannels;
        if (frameBytes == 0) return;
        int frames = bytes / frameBytes;
        lock (gate)
        {
            for (int i = 0; i < frames; i++)
            {
                int o = i * frameBytes;
                float l = Sample(buffer, o);
                float r = inChannels > 1 ? Sample(buffer, o + bytesPerSample) : l;
                if (inRate == Rate)
                {
                    ready.Enqueue((l, r));
                    continue;
                }
                if (inRate > Rate)
                {
                    // 降采样（比如 192kHz → 48kHz）：每段时间里的采样取平均，高频不会折回来变成杂音
                    accL += l;
                    accR += r;
                    accN++;
                    resamplePos += (double)Rate / inRate;
                    if (resamplePos >= 1)
                    {
                        resamplePos -= 1;
                        ready.Enqueue((accL / accN, accR / accN));
                        accL = accR = 0;
                        accN = 0;
                    }
                    continue;
                }
                // 升采样（比如 44.1kHz → 48kHz）：在上一个和这一个采样之间按 48kHz 的间隔插值
                double step = (double)inRate / Rate;
                while (resamplePos < 1)
                {
                    float t = (float)resamplePos;
                    ready.Enqueue((last.L + (l - last.L) * t, last.R + (r - last.R) * t));
                    resamplePos += step;
                }
                resamplePos -= 1;
                last = (l, r);
            }
            framesIn += frames;
            while (ready.Count > MaxBacklog) ready.Dequeue();
        }
    }

    /// <summary>过 ms 毫秒后开始真的传电脑的声音（在这之前发静音）</summary>
    public void ReleaseAfter(int ms) => Interlocked.Exchange(ref holdUntilMs, clock.ElapsedMilliseconds + ms);

    // 开头几秒电脑放出的声音有多响（写进运行记录）：手机刚进实时画面听到怪声时，看这一行就知道是不是电脑那边放的
    const long WatchMs = 8000;
    float startPeak;
    long startPeakAt;
    bool startPeakHeld; // 最响那一下在"先不传"的时候（没传给手机）
    int startLogged; // 1 = 已经写过（录音线程和关闭时都可能来写，只写一次）

    void LogStartPeak(long ms)
    {
        if (Interlocked.Exchange(ref startLogged, 1) == 1) return;
        double db = startPeak > 0 ? 20 * Math.Log10(startPeak) : -999;
        log(db < -60
            ? $"声音：开头 {ms / 1000.0:0.#} 秒电脑没放出声音"
            : $"声音：开头 {ms / 1000.0:0.#} 秒电脑放出的声音最响 {db:0} dB（开始后第 {startPeakAt / 1000.0:0.0} 秒{(startPeakHeld ? "，那时屏幕还在准备，没传给手机" : "")}）");
    }

    /// <summary>每 20 毫秒压一包发出去（有多少声音用多少，不够补静音）</summary>
    void Pump()
    {
        var pcm = new float[FrameSamples * 2];
        var packet = new byte[1500];
        long due = 0; // 下一包该在第几毫秒发
        while (!stopped)
        {
            long now = clock.ElapsedMilliseconds;
            if (now < due)
            {
                Thread.Sleep((int)Math.Min(5, due - now));
                continue;
            }
            // 卡了很久（电脑忙）：不补发一大堆，从现在重新算
            if (now - due > 200) due = now;
            due += 20;
            bool held = now < Interlocked.Read(ref holdUntilMs);
            lock (gate)
            {
                for (int i = 0; i < FrameSamples; i++)
                {
                    var (l, r) = ready.Count > 0 ? ready.Dequeue() : (0f, 0f);
                    pcm[2 * i] = l;
                    pcm[2 * i + 1] = r;
                    if (startLogged == 0)
                    {
                        float m = Math.Max(Math.Abs(l), Math.Abs(r));
                        if (m > startPeak) { startPeak = m; startPeakAt = now; startPeakHeld = held; }
                    }
                }
                if (held) Array.Clear(pcm); // 先不传：读出来的声音丢掉，发静音（手机那边时间线照样连续）
            }
            if (startLogged == 0 && now >= WatchMs) LogStartPeak(WatchMs);
            try
            {
                int n = encoder.Encode(pcm, FrameSamples, packet, packet.Length);
                if (n > 0)
                {
                    send(FrameSamples, packet.AsSpan(0, n).ToArray());
                    packetsSent++;
                }
            }
            catch (Exception e)
            {
                if (!stopped) log("声音：发送出错 " + e.Message);
            }
        }
    }

    public void Dispose()
    {
        if (stopped) return;
        stopped = true;
        LogStartPeak(Math.Min(WatchMs, packetsSent * 20)); // 没看满几秒就退出了：把已经发出去的这段报一下
        try { capture.StopRecording(); } catch { }
        try { capture.Dispose(); } catch { }
        log($"声音：停止（发了 {packetsSent} 包，约 {packetsSent / 50} 秒）");
    }
}
