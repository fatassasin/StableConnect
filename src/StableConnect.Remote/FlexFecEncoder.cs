using System.Reflection;
using System.Text.RegularExpressions;
using SIPSorcery.Net;

namespace StableConnect.Remote;

/// <summary>
/// 纠错包（FlexFEC）：每帧画面额外发几个"纠错包"，路上丢了一两个视频包时手机自己就能算回来，
/// 不用等电脑补发（补发要多等一个来回，走中转时一百多毫秒，画面会顿一下）。
///
/// 怎么算：把一组视频包逐字节"异或"在一起得到一个纠错包。这组里丢了任意一个，
/// 手机拿纠错包和收到的其他包再异或一次就还原出来了。一帧的包交错分成几组（第 0、3、6… 个一组，
/// 第 1、4、7… 个一组……），连着丢几个也能救回来。代价是多发这些纠错包的流量。
///
/// 格式按手机里的 WebRTC 认的 "flexfec-03"（照它的源码 flexfec_03_header_reader_writer 写的）：
/// 纠错包是单独的一路（自己的 SSRC 和编号），不打乱视频包的编号，H.264 也不受影响。
/// 视频库（SIPSorcery）自带的那种纠错包（RED + ULPFEC）手机和浏览器都解不出画面，所以自己做。
/// </summary>
public sealed class FlexFecEncoder
{
    /// <summary>一组最多保护这么多个连续的包（和 WebRTC 自己的上限一样）</summary>
    const int MaxGroup = 48;

    public int PayloadType { get; }
    public uint Ssrc { get; }
    public uint MediaSsrc { get; }

    /// <summary>多发的比例：0.2 = 每 10 个视频包配 2 个纠错包</summary>
    public double Overhead { get; set; }

    readonly List<byte[]> pending = new();
    int held;          // 小画面攒了几帧还没算纠错包
    int lastMediaSeq = -1; // 最新一个视频包的编号（补发的旧包不再算进来）
    ushort seq = (ushort)Random.Shared.Next(65536);

    /// <summary>运行记录用：保护了多少视频包、发了多少纠错包和字节</summary>
    public long MediaPackets, MediaBytes, FecPackets, FecBytes;

    /// <summary>一共发了多少个视频包（不算补发的；"自动"档拿它和手机请求补发的包数比，算路上丢了多少）</summary>
    public long SeenMedia => Interlocked.Read(ref seenMedia);
    /// <summary>一共发了多少字节视频（不管当时发没发纠错包；运行记录算"多用了百分之几"用）</summary>
    public long SeenBytes => Interlocked.Read(ref seenBytes);
    long seenMedia, seenBytes;

    public FlexFecEncoder(int payloadType, uint mediaSsrc, double overhead)
    {
        PayloadType = payloadType;
        MediaSsrc = mediaSsrc;
        Overhead = overhead;
        uint s;
        do s = (uint)Random.Shared.NextInt64(1, uint.MaxValue); while (s == mediaSsrc);
        Ssrc = s;
    }

    /// <summary>手机的请求里 flexfec-03 的编号；没有返回 0（手机不支持就不发纠错包）</summary>
    public static int FindPayloadType(string offerSdp)
    {
        var m = Regex.Match(offerSdp, @"a=rtpmap:(\d+) flexfec-03/90000", RegexOptions.IgnoreCase);
        return m.Success ? int.Parse(m.Groups[1].Value) : 0;
    }

    /// <summary>
    /// 在电脑的回复里写上纠错包这一路：m=video 行加上编号，再写明它的 SSRC 和"它保护的是哪一路视频"。
    /// 视频库自己不会写这些（它不认识 FlexFEC），只改发给手机的文本
    /// </summary>
    public string AddToAnswer(string sdp)
    {
        var mline = Regex.Match(sdp, @"m=video [^\r\n]*");
        if (!mline.Success) return sdp;
        sdp = sdp.Remove(mline.Index, mline.Length).Insert(mline.Index, mline.Value + " " + PayloadType);
        var cname = Regex.Match(sdp, $@"a=ssrc:{MediaSsrc} cname:([^\r\n]+)\r\n");
        if (!cname.Success) return sdp;
        string extra =
            $"a=rtpmap:{PayloadType} flexfec-03/90000\r\n" +
            $"a=fmtp:{PayloadType} repair-window=10000000\r\n" +
            $"a=ssrc-group:FEC-FR {MediaSsrc} {Ssrc}\r\n" +
            $"a=ssrc:{Ssrc} cname:{cname.Groups[1].Value}\r\n";
        return sdp.Insert(cname.Index + cname.Length, extra);
    }

    /// <summary>一个视频包要发了（加密前的明文，整包）。纠错包这一路自己的包不算</summary>
    public void AddMedia(byte[] packet, int length)
    {
        if (length < 12 || ReadSsrc(packet) != MediaSsrc) return;
        ushort s = ReadSeq(packet);
        lock (pending)
        {
            // 手机要求补发的旧包会再走一遍这里，跳过（它已经被算过了）
            if (lastMediaSeq >= 0 && (short)(s - (ushort)lastMediaSeq) <= 0) return;
            lastMediaSeq = s;
            seenMedia++;
            seenBytes += length;
            if (Overhead <= 0) return; // 自动档暂时不发：只数包，不攒
            pending.Add(packet.AsSpan(0, length).ToArray());
        }
    }

    /// <summary>这一帧发完了：算出这一帧的纠错包（明文 RTP 包，后面留好加密要用的空位）</summary>
    public List<byte[]> Flush(int spare)
    {
        List<byte[]> media;
        lock (pending)
        {
            if (pending.Count == 0) return [];
            // 画面小（低码率时一帧只有两三个包）：一帧配一个纠错包流量就翻倍了，
            // 所以先攒着，最多攒 3 帧一起算，这样多用的流量才接近选的比例
            if (FecCount(pending) < 0.8 && held < 2) { held++; return []; }
            held = 0;
            media = [.. pending];
            pending.Clear();
        }
        var result = new List<byte[]>();
        if (Overhead <= 0) return result;
        MediaPackets += media.Count;
        foreach (var p in media) MediaBytes += p.Length;
        // 按编号连续的一段一段算（一组最多 48 个）
        int start = 0;
        while (start < media.Count)
        {
            int end = start + 1;
            while (end < media.Count && end - start < MaxGroup && (ushort)(ReadSeq(media[end]) - ReadSeq(media[start])) == end - start) end++;
            var block = media.GetRange(start, end - start);
            int k = block.Count;
            int m = Math.Clamp((int)Math.Round(FecCount(block)), 1, k);
            for (int j = 0; j < m; j++)
            {
                var group = new List<int>();
                for (int i = j; i < k; i += m) group.Add(i);
                var fec = Build(block, group, spare);
                result.Add(fec);
                FecPackets++;
                FecBytes += fec.Length - spare;
            }
            start = end;
        }
        return result;
    }

    /// <summary>按字节算该配几个纠错包：一个纠错包和这组里最大的包一样大，小包多时按个数算会多用流量</summary>
    double FecCount(List<byte[]> packets)
    {
        long bytes = 0;
        int max = 1;
        foreach (var p in packets) { bytes += p.Length; max = Math.Max(max, p.Length); }
        return bytes * Overhead / max;
    }

    /// <summary>用 block 里 group 这几个包（下标）算一个纠错包</summary>
    byte[] Build(List<byte[]> block, List<int> group, int spare)
    {
        int last = group[^1];
        // 掩码长度：保护到第 15 个以内用 2 字节，46 个以内 6 字节，再多 14 字节
        int maskSize = last <= 14 ? 2 : last <= 45 ? 6 : 14;
        int headerSize = 18 + maskSize;
        int payload = group.Max(i => block[i].Length - 12);
        var fec = new byte[headerSize + payload];

        foreach (int i in group)
        {
            var p = block[i];
            int len = p.Length - 12;
            fec[0] ^= p[0];
            fec[1] ^= p[1];
            fec[2] ^= (byte)(len >> 8);
            fec[3] ^= (byte)len;
            fec[4] ^= p[4]; fec[5] ^= p[5]; fec[6] ^= p[6]; fec[7] ^= p[7];
            for (int b = 0; b < len; b++) fec[headerSize + b] ^= p[12 + b];
        }
        fec[0] &= 0x3F; // R、F 两位清零
        fec[8] = 1;     // 只保护一路
        WriteU32(fec, 12, MediaSsrc);
        ushort baseSeq = ReadSeq(block[0]);
        fec[16] = (byte)(baseSeq >> 8);
        fec[17] = (byte)baseSeq;

        // 掩码：K 位表示"掩码到这里结束"，K0 在第 0 位，K1 在第 16 位，K2 在第 48 位，其余每一位对应一个包
        void Set(int bit) => fec[18 + bit / 8] |= (byte)(0x80 >> (bit % 8));
        Set(maskSize == 2 ? 0 : maskSize == 6 ? 16 : 48);
        foreach (int i in group) Set(i <= 14 ? 1 + i : i <= 45 ? 17 + (i - 15) : 49 + (i - 46));

        // 套上 RTP 头：自己的编号和 SSRC，时间戳跟最后一个视频包
        var pkt = new byte[12 + fec.Length + spare];
        pkt[0] = 0x80;
        pkt[1] = (byte)PayloadType;
        ushort s = seq++;
        pkt[2] = (byte)(s >> 8);
        pkt[3] = (byte)s;
        Array.Copy(block[^1], 4, pkt, 4, 4);
        WriteU32(pkt, 8, Ssrc);
        fec.CopyTo(pkt, 12);
        return pkt;
    }

    static ushort ReadSeq(byte[] p) => (ushort)((p[2] << 8) | p[3]);
    static uint ReadSsrc(byte[] p) => (uint)((p[8] << 24) | (p[9] << 16) | (p[10] << 8) | p[11]);
    static void WriteU32(byte[] b, int o, uint v)
    {
        b[o] = (byte)(v >> 24); b[o + 1] = (byte)(v >> 16); b[o + 2] = (byte)(v >> 8); b[o + 3] = (byte)v;
    }

    /// <summary>
    /// 把自己做的包（明文 + 后面的空位）加密后从视频那条线发出去。走视频库内部的发送方法（反射），
    /// 加密那一步也就是匀速发包的那道关卡，所以纠错包一样匀速发。视频库内部变了找不到方法时 Create 返回 null
    /// </summary>
    public sealed class RawSender
    {
        readonly MediaStream stream;
        readonly Action<byte[]> send;
        readonly PropertyInfo protectProp;
        readonly FieldInfo contextField;

        RawSender(MediaStream stream, Action<byte[]> send, PropertyInfo protectProp, FieldInfo contextField)
        {
            this.stream = stream;
            this.send = send;
            this.protectProp = protectProp;
            this.contextField = contextField;
        }

        public static RawSender? Create(MediaStream stream)
        {
            var method = typeof(MediaStream).GetMethod("SendOnRtpChannel", BindingFlags.Instance | BindingFlags.NonPublic, [typeof(byte[])]);
            var field = typeof(MediaStream).GetField("SecureContext", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
            var prop = typeof(SecureContext).GetProperty("ProtectRtpPacket", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
            if (method == null || field == null || prop == null) return null;
            var send = (Action<byte[]>)Delegate.CreateDelegate(typeof(Action<byte[]>), stream, method);
            return new RawSender(stream, send, prop, field);
        }

        /// <summary>packet 后面要留 spare 个字节给加密用</summary>
        public bool Send(byte[] packet, int spare)
        {
            if (contextField.GetValue(stream) is not SecureContext ctx || protectProp.GetValue(ctx) is not ProtectRtpPacket protect) return false;
            if (protect(packet, packet.Length - spare, out int outLen) != 0) return false;
            send(packet.AsSpan(0, outLen).ToArray());
            return true;
        }
    }
}
