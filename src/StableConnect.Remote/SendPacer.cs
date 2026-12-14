using System.Diagnostics;
using System.Reflection;
using System.Runtime.InteropServices;
using SIPSorcery.Net;

namespace StableConnect.Remote;

/// <summary>
/// 视频包匀速发出去，不一口气全倒出去。
///
/// 为什么要有：一帧画面会拆成几十上百个小包（完整画面那一帧更多），视频库默认是一瞬间全发出去。
/// 手机用流量时，这些包要先经过电脑上 Clash 的虚拟网卡（TUN）再出门，它一下子接不住这么多，
/// 实测连发 300 个包能丢掉一大半；同样的包每次放 10 个左右、匀速放行，一个都不丢。
/// 包丢多了，手机拼不出完整画面，就一直是零帧。（在家连 WiFi 不经过 Clash，所以没事）
///
/// 怎么做：视频库每发一个包之前都要先加密，这里在加密那一步后面加一道关卡，
/// 按"码率的几倍"这个速度放行；空闲一阵后最多允许连发约 10 个包。补发的包也走这道关卡。
/// </summary>
public sealed class SendPacer : IDisposable
{
    /// <summary>空闲之后最多连发这么多字节（约 10 个包）</summary>
    const int BurstBytes = 12_000;

    readonly object gate = new();
    readonly Stopwatch clock = Stopwatch.StartNew();
    double bytesPerMs;
    double nextFreeMs; // 已经放行的包按这个速度"占用"到的时间点
    bool timerRaised;

    /// <summary>被拦下来等过的包数（运行记录里看）</summary>
    public long Waited;
    /// <summary>经过关卡的包数</summary>
    public long Packets;

    /// <summary>每个包真的放行之后调用（加密后的整包、长度），用来记发出时间（见 TwccEstimator）</summary>
    public Action<byte[], int>? Sent;

    /// <summary>每个包加密之前调用（明文整包、长度），纠错包要用明文来算（见 FlexFecEncoder）</summary>
    public Action<byte[], int>? BeforeProtect;

    public SendPacer(int kbps) => SetRate(kbps);

    /// <summary>放行速度 = 视频码率的 4 倍（10–50 Mbps 之间）：一帧几十毫秒内就能发完，又不会一下子倒出去</summary>
    public void SetRate(int kbps)
    {
        int pace = Math.Clamp(kbps * 4, 10_000, 50_000);
        lock (gate) bytesPerMs = pace / 8.0; // kbit/s ÷ 8 = 字节/毫秒
    }

    /// <summary>
    /// 装到视频流上：之后每个视频包加密完先在这里排队再发。装不上（视频库内部变了）返回 false，照常不限速发。
    /// 要在连接建好（加密协商完）之后调用。
    /// </summary>
    public bool Attach(MediaStream stream)
    {
        try
        {
            var field = typeof(MediaStream).GetField("SecureContext", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
            if (field?.GetValue(stream) is not SecureContext ctx) return false;
            var prop = typeof(SecureContext).GetProperty("ProtectRtpPacket", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
            if (prop?.GetValue(ctx) is not ProtectRtpPacket protect || prop.SetMethod == null) return false;
            ProtectRtpPacket paced = (byte[] buf, int len, out int outLen) =>
            {
                BeforeProtect?.Invoke(buf, len);
                int r = protect(buf, len, out outLen);
                Wait(outLen > 0 ? outLen : len);
                if (r == 0) Sent?.Invoke(buf, outLen > 0 ? outLen : len);
                return r;
            };
            prop.SetMethod.Invoke(ctx, [paced]);
            if (timeBeginPeriod(1) == 0) timerRaised = true; // 让 1 毫秒的小睡真的是 1 毫秒（默认要 15 毫秒）
            return true;
        }
        catch
        {
            return false;
        }
    }

    /// <summary>这个包该等多久就等多久（在发包的线程上等）</summary>
    public void Wait(int bytes)
    {
        double now = clock.Elapsed.TotalMilliseconds;
        double start;
        lock (gate)
        {
            // 空闲时攒下的额度最多够连发 BurstBytes
            start = Math.Max(nextFreeMs, now - BurstBytes / bytesPerMs);
            nextFreeMs = start + bytes / bytesPerMs;
        }
        Interlocked.Increment(ref Packets);
        if (start <= now) return;

        Interlocked.Increment(ref Waited);
        double until = start;
        while (true)
        {
            double left = until - clock.Elapsed.TotalMilliseconds;
            if (left <= 0) return;
            if (left > 1.5) Thread.Sleep(1);
            else Thread.SpinWait(50);
        }
    }

    public void Dispose()
    {
        if (timerRaised)
        {
            timerRaised = false;
            timeEndPeriod(1);
        }
    }

    [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
    [DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);
}
