using System.Diagnostics;
using System.Reflection;
using SIPSorcery.Net;

namespace StableConnect.Remote;

/// <summary>
/// 用"逐包到达时间"（TWCC）看网络是不是开始堵了。
///
/// 为什么要有：原来只能等手机每秒报一次"丢了多少"，丢包了才知道网速不够——那时画面已经坏了。
/// 网速快不够用时，包会先在路上排队（到得越来越慢），过一阵才开始丢。手机的 WebRTC 会把每个包
/// 是几点几分收到的告诉电脑（每秒十几次），电脑对比"什么时候发的"，就能看出路上排了多久队，
/// 在丢包之前先降画质；还能算出手机实际每秒收到多少，直接降到合适的那一档，不用一档一档试。
///
/// 怎么算：每个包"到达时间 − 发出时间"里有一个固定的差（两台机器的钟不一样），
/// 取最近 30 秒里最小的那个当"不排队"，其余比它多出来的就是排队时间。
/// 不多发任何东西：编号是视频包里本来就可以带的一个小字段（2 字节）。
/// </summary>
public sealed class TwccEstimator
{
    /// <summary>TWCC 字段在包头里的编号（手机的请求里写的），0 = 手机不支持</summary>
    public int ExtId { get; }

    readonly object gate = new();
    readonly Stopwatch clock = Stopwatch.StartNew();
    readonly double[] sentAt = new double[65536];
    readonly int[] sentBytes = new int[65536];

    // 每个收到的包：发出时间、到达时间（手机的钟）、排队前的路上用时、大小
    readonly Queue<(double sent, double arrival, double owd, int bytes, double got)> recent = new();
    // 每秒最小的路上用时（最近 30 秒）
    readonly Queue<(long second, double min)> minimums = new();
    double lastFeedbackMs = double.NegativeInfinity;

    /// <summary>收到过几次手机的到达时间报告（运行记录里看，确认手机真的在报）</summary>
    public long Reports;
    /// <summary>经过钩子的控制消息组数、其中读不懂的到达时间报告份数（查问题用）</summary>
    public long Tapped, Bad;

    public TwccEstimator(int extId) => ExtId = extId;

    /// <summary>从手机的请求里找 TWCC 字段的编号；没有返回 0</summary>
    public static int FindExtId(string offerSdp)
    {
        var m = System.Text.RegularExpressions.Regex.Match(offerSdp,
            @"a=extmap:(\d+)(?:/\w+)? http://www\.ietf\.org/id/draft-holmer-rmcat-transport-wide-cc-extensions-01");
        return m.Success ? int.Parse(m.Groups[1].Value) : 0;
    }

    /// <summary>一个视频包真的发出去了（排完队之后）。从包头里读出它的编号记下时间</summary>
    public void OnSent(byte[] packet, int length)
    {
        int seq = ReadSeq(packet, length, ExtId);
        if (seq < 0) return;
        double now = clock.Elapsed.TotalMilliseconds;
        lock (gate)
        {
            sentAt[seq] = now;
            sentBytes[seq] = length;
        }
    }

    /// <summary>包头里 TWCC 编号（一字节格式的扩展头 0xBEDE）；没有返回 -1</summary>
    public static int ReadSeq(byte[] p, int len, int id)
    {
        if (id <= 0 || len < 12 || (p[0] & 0x10) == 0) return -1;
        int off = 12 + (p[0] & 0x0F) * 4;
        if (off + 4 > len || p[off] != 0xBE || p[off + 1] != 0xDE) return -1;
        int end = off + 4 + ((p[off + 2] << 8) | p[off + 3]) * 4;
        if (end > len) return -1;
        int i = off + 4;
        while (i < end)
        {
            byte b = p[i];
            if (b == 0) { i++; continue; } // 填充
            int extId = b >> 4, extLen = (b & 0x0F) + 1;
            if (extId == 15) break;
            if (extId == id && extLen == 2 && i + 3 <= end) return (p[i + 1] << 8) | p[i + 2];
            i += 1 + extLen;
        }
        return -1;
    }

    /// <summary>
    /// 装到视频流上：手机发来的控制消息解密后，先由这里读出"逐包到达时间"报告。
    ///
    /// 为什么不用视频库自己读的：视频库（SIPSorcery）读这份报告有错（把"大间隔/负间隔"认成"小间隔"，
    /// 两种格式的块也弄反了），包一乱序或隔得久（Wi-Fi 上常见）后面的时间就全错位，
    /// 电脑会以为"路上排队 24 秒"把画质一路降到最低；有的报告还会让它直接出错。
    /// 所以这里自己按标准读，读完把报告里的包数改成 0，视频库看到的是一份空报告，不会再读错。
    /// 要在连接建好（加密协商完）之后调用；装不上返回 false。
    /// </summary>
    public bool Attach(params MediaStream?[] streams)
    {
        // 手机的控制消息用哪条流的解密器，要看消息里的编号对不对得上；对不上就用"主流"
        // （视频库默认把一条空的音频流当主流），所以视频流和主流都要装
        bool any = false;
        var done = new HashSet<SecureContext>(ReferenceEqualityComparer.Instance);
        foreach (var stream in streams)
        {
            try
            {
                if (stream == null) continue;
                var field = typeof(MediaStream).GetField("SecureContext", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
                if (field?.GetValue(stream) is not SecureContext ctx || !done.Add(ctx)) continue;
                var prop = typeof(SecureContext).GetProperty("UnprotectRtcpPacket", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
                if (prop?.GetValue(ctx) is not ProtectRtpPacket unprotect || prop.SetMethod == null) continue;
                ProtectRtpPacket tapped = (byte[] buf, int len, out int outLen) =>
                {
                    int r = unprotect(buf, len, out outLen);
                    if (r == 0)
                    {
                        try { TakeFeedback(buf, outLen > 0 ? outLen : len); }
                        catch { /* 读不懂的报告不管 */ }
                    }
                    return r;
                };
                prop.SetMethod.Invoke(ctx, [tapped]);
                any = true;
            }
            catch { }
        }
        return any;
    }

    /// <summary>一组控制消息里找出到达时间报告（类型 205、格式 15），读完把包数改成 0</summary>
    public void TakeFeedback(byte[] buf, int len)
    {
        Interlocked.Increment(ref Tapped);
        int off = 0;
        while (off + 4 <= len)
        {
            if ((buf[off] >> 6) != 2) return; // 不是 RTCP
            int size = (((buf[off + 2] << 8) | buf[off + 3]) + 1) * 4;
            if (size > len - off) return;
            if (buf[off + 1] == 205 && (buf[off] & 0x1F) == 15 && size >= 20)
            {
                OnFeedback(buf, off, size);
                buf[off + 14] = 0;
                buf[off + 15] = 0;
            }
            off += size;
        }
    }

    /// <summary>
    /// 读一份到达时间报告（transport-cc，draft-holmer-rmcat-transport-wide-cc-extensions-01 第 3.1 节）。
    /// 格式：+12 第一个包的编号，+14 包数，+16 参考时间（3 字节，单位 64 毫秒），+19 报告序号，
    /// +20 起是状态块（每块 2 字节），后面是每个收到的包的间隔（1 字节 0–63.75 毫秒，或 2 字节有正负，单位 0.25 毫秒）
    /// </summary>
    public void OnFeedback(byte[] p, int off, int size)
    {
        int end = off + size;
        int baseSeq = (p[off + 12] << 8) | p[off + 13];
        int count = (p[off + 14] << 8) | p[off + 15];
        long refTime = (p[off + 16] << 16) | (p[off + 17] << 8) | p[off + 18];
        if (count == 0) return;

        // 状态：0 没收到，1 小间隔，2 大间隔（或负的），3 不该出现
        var status = new byte[count];
        int n = 0, i = off + 20;
        while (n < count)
        {
            if (i + 2 > end) { Interlocked.Increment(ref Bad); return; }
            int chunk = (p[i] << 8) | p[i + 1];
            i += 2;
            if ((chunk & 0x8000) == 0)
            {
                // 连续一段相同状态：2 位状态 + 13 位长度
                byte s = (byte)((chunk >> 13) & 3);
                int run = chunk & 0x1FFF;
                for (int k = 0; k < run && n < count; k++) status[n++] = s;
            }
            else if ((chunk & 0x4000) == 0)
            {
                // 14 个 1 位的状态（1 = 收到，小间隔）
                for (int k = 13; k >= 0 && n < count; k--) status[n++] = (byte)((chunk >> k) & 1);
            }
            else
            {
                // 7 个 2 位的状态
                for (int k = 12; k >= 0 && n < count; k -= 2) status[n++] = (byte)((chunk >> k) & 3);
            }
        }

        var got = new List<(int seq, double arrival)>(count);
        double arrival = refTime * 64.0;
        for (int k = 0; k < count; k++)
        {
            switch (status[k])
            {
                case 0: continue;
                case 1:
                    if (i + 1 > end) { Interlocked.Increment(ref Bad); return; }
                    arrival += p[i] * 0.25;
                    i += 1;
                    break;
                case 2:
                    if (i + 2 > end) { Interlocked.Increment(ref Bad); return; }
                    arrival += (short)((p[i] << 8) | p[i + 1]) * 0.25;
                    i += 2;
                    break;
                default: Interlocked.Increment(ref Bad); return; // 报告坏了，整份不用
            }
            got.Add(((baseSeq + k) & 0xFFFF, arrival));
        }
        OnArrivals(got);
    }

    /// <summary>把读出来的"哪个包、手机几点收到（毫秒）"记下来</summary>
    void OnArrivals(List<(int seq, double arrival)> got)
    {
        double now = clock.Elapsed.TotalMilliseconds;
        lock (gate)
        {
            lastFeedbackMs = now;
            Reports++;
            foreach (var (seq, arrival) in got)
            {
                double sent = sentAt[seq];
                if (sent <= 0 || now - sent > 10000) continue; // 不认识或者太旧
                sentAt[seq] = 0;
                double owd = arrival - sent;
                recent.Enqueue((sent, arrival, owd, sentBytes[seq], now));
                long second = (long)(sent / 1000);
                if (minimums.Count > 0 && minimums.Last().second == second)
                {
                    var last = minimums.Last();
                    if (owd < last.min) ReplaceLast(minimums, (second, owd));
                }
                else minimums.Enqueue((second, owd));
            }
            // 按"什么时候报回来的"清旧的：排队几秒时，报回来的包都是好几秒前发的，不能按发出时间清
            while (recent.Count > 0 && now - recent.Peek().got > 2000) recent.Dequeue();
            while (minimums.Count > 0 && now / 1000 - minimums.Peek().second > 30) minimums.Dequeue();
        }
    }

    static void ReplaceLast<T>(Queue<T> q, T item)
    {
        var arr = q.ToArray();
        arr[^1] = item;
        q.Clear();
        foreach (var x in arr) q.Enqueue(x);
    }

    public readonly record struct Reading(bool Valid, int QueueMs, int ReceiveKbps);

    /// <summary>
    /// 最近一秒的情况：排队时间（中位数，毫秒）和手机实际每秒收到多少（kbps）。
    /// 最近 1.5 秒没收到报告、或者样本太少时 Valid = false（就只按丢包和延迟判断）
    /// </summary>
    public Reading Read()
    {
        double now = clock.Elapsed.TotalMilliseconds;
        lock (gate)
        {
            if (now - lastFeedbackMs > 1500 || minimums.Count == 0) return default;
            double baseOwd = minimums.Min(m => m.min);
            if (recent.Count == 0) return default;
            // 用已经报回来的最新那一秒（排队很久时，刚发的包还没到，不能按"现在往前一秒"取）
            double newestSent = recent.Max(r => r.sent);
            var last = recent.Where(r => r.sent > newestSent - 1000).ToList();
            if (last.Count < 10) return default;
            var queues = last.Select(r => r.owd - baseOwd).OrderBy(x => x).ToList();
            int queue = (int)Math.Round(queues[queues.Count / 2]);

            // 收到的速度：按手机的钟，最后收到的那个包往前 1 秒内收到了多少字节
            double lastArrival = recent.Max(r => r.arrival);
            var window = recent.Where(r => r.arrival > lastArrival - 1000).ToList();
            double span = lastArrival - window.Min(r => r.arrival);
            int kbps = span >= 500 ? (int)(window.Sum(r => (long)r.bytes) * 8 / span) : 0;
            return new Reading(true, Math.Max(0, queue), kbps);
        }
    }
}
