namespace StableConnect.Remote;

/// <summary>
/// 从 FFmpeg 输出的 FLV 数据里一帧一帧取出画面（H.264 或 H.265），转成 WebRTC 要的 Annex B 格式。
///
/// 为什么用 FLV 而不是直接输出 H.264/H.265：直接输出时数据是连在一起的，
/// 只有等到下一帧开头出现，才知道上一帧结束了——每帧都要多等一帧的时间（60 帧/秒时约 17 毫秒）。
/// FLV 每一帧前面写着这一帧有多长，读够了就能马上发出去。
///
/// 两种写法：
///   老式 FLV（H.264）：标签第 1 字节低 4 位 = 7，第 2 字节 = 0 参数 / 1 画面，再跳过 3 字节时间差；
///   新式 FLV（H.265，新版 FFmpeg）：第 1 字节最高位 = 1，低 4 位是包类型（0 参数 / 1 画面带时间差 / 3 画面不带），
///                                   后面 4 字节写着格式（"hvc1"）。
/// </summary>
public sealed class FlvVideoReader(Stream stream)
{
    static readonly byte[] StartCode = [0, 0, 0, 1];

    bool started;
    bool hevc;
    int nalLengthSize = 4;
    byte[]? parameterSets; // SPS/PPS（H.265 还有 VPS），Annex B 格式；关键帧前面要带上，手机才能从这一帧开始解码
    byte[] data = new byte[1 << 16];
    readonly byte[] head = new byte[16];

    /// <summary>刚读到的这一帧上 FFmpeg 写的时间（毫秒，从抓屏开始算）</summary>
    public long FrameMs { get; private set; }

    /// <summary>读下一帧；数据流结束返回 null</summary>
    public byte[]? ReadFrame()
    {
        if (!started)
        {
            // FLV 文件头：'F' 'L' 'V'、版本、标志、头长度（4 字节），后面跟 4 字节"上一个标签长度"（0）
            if (!Fill(head, 9) || head[0] != 'F' || head[1] != 'L' || head[2] != 'V') return null;
            int skip = BigEndian(head, 5, 4) - 9 + 4;
            if (skip < 0 || !Skip(skip)) return null;
            started = true;
        }
        while (true)
        {
            // 标签头 11 字节：类型(1) 长度(3) 时间(3+1) 流编号(3)
            if (!Fill(head, 11)) return null;
            int type = head[0];
            int size = BigEndian(head, 1, 3);
            long ms = (uint)head[7] << 24 | (uint)BigEndian(head, 4, 3); // 低 24 位在前，最高 8 位单独放在后面
            if (data.Length < size) data = new byte[Math.Max(size, data.Length * 2)];
            if (!Fill(data, size) || !Skip(4)) return null;
            if (type != 9 || size < 5) continue; // 只要视频

            bool key = ((data[0] >> 4) & 7) == 1;
            int packet, at;
            if ((data[0] & 0x80) != 0)
            {
                // 新式：格式写在第 2–5 字节
                var fourCc = data.AsSpan(1, 4);
                if (fourCc.SequenceEqual("hvc1"u8)) hevc = true;
                else if (fourCc.SequenceEqual("avc1"u8)) hevc = false;
                else continue;
                packet = data[0] & 0x0F;
                if (packet == 0) at = 5;
                else if (packet == 1) { packet = 1; at = 8; }
                else if (packet == 3) { packet = 1; at = 5; }
                else continue; // 结束标记、颜色信息之类
            }
            else
            {
                if ((data[0] & 0x0F) != 7) continue; // 老式只认 H.264
                hevc = false;
                packet = data[1];
                at = 5;
            }
            if (at > size) continue;

            var body = data.AsSpan(at, size - at);
            if (packet == 0)
            {
                // 解码参数，开头来一次
                if (hevc) ParseHevcConfig(body);
                else ParseAvcConfig(body);
                continue;
            }
            if (packet != 1) continue;
            var frame = ToAnnexB(body, ref key, out bool hasSps);
            if (frame.Length == 0) continue;
            FrameMs = ms;
            if (key && !hasSps && parameterSets != null) return [.. parameterSets, .. frame];
            return frame;
        }
    }

    byte[] ToAnnexB(ReadOnlySpan<byte> body, ref bool key, out bool hasSps)
    {
        hasSps = false;
        using var ms = new MemoryStream(body.Length + 32);
        int i = 0;
        while (i + nalLengthSize <= body.Length)
        {
            int len = BigEndian(body, i, nalLengthSize);
            i += nalLengthSize;
            if (len <= 0 || i + len > body.Length) break;
            bool delimiter;
            if (hevc)
            {
                int nalType = (body[i] >> 1) & 0x3F;
                if (nalType == 33) hasSps = true;
                if (nalType is >= 16 and <= 21) key = true; // IDR / CRA 等可以从这里开始解码的帧
                delimiter = nalType == 35;
            }
            else
            {
                int nalType = body[i] & 0x1F;
                if (nalType == 7) hasSps = true;
                if (nalType == 5) key = true;
                delimiter = nalType == 9;
            }
            if (!delimiter) // 帧分隔符不用发
            {
                ms.Write(StartCode);
                ms.Write(body.Slice(i, len));
            }
            i += len;
        }
        return ms.ToArray();
    }

    /// <summary>AVCDecoderConfigurationRecord：版本、档次…、NAL 长度字节数、SPS 列表、PPS 列表</summary>
    void ParseAvcConfig(ReadOnlySpan<byte> c)
    {
        if (c.Length < 7) return;
        nalLengthSize = (c[4] & 3) + 1;
        using var ms = new MemoryStream();
        int i = 5;
        for (int list = 0; list < 2; list++)
        {
            if (i >= c.Length) break;
            int count = list == 0 ? c[i] & 0x1F : c[i];
            i++;
            for (int k = 0; k < count && i + 2 <= c.Length; k++)
            {
                int len = BigEndian(c, i, 2);
                i += 2;
                if (i + len > c.Length) return;
                ms.Write(StartCode);
                ms.Write(c.Slice(i, len));
                i += len;
            }
        }
        if (ms.Length > 0) parameterSets = ms.ToArray();
    }

    /// <summary>HEVCDecoderConfigurationRecord：前 22 字节是档次等信息（第 22 字节低 2 位 = NAL 长度字节数 - 1），
    /// 然后是几组 NAL（VPS、SPS、PPS…），每组：类型(1) 个数(2) 再一个个 长度(2)+内容</summary>
    void ParseHevcConfig(ReadOnlySpan<byte> c)
    {
        if (c.Length < 23) return;
        nalLengthSize = (c[21] & 3) + 1;
        int arrays = c[22];
        int i = 23;
        using var ms = new MemoryStream();
        for (int a = 0; a < arrays && i + 3 <= c.Length; a++)
        {
            int count = BigEndian(c, i + 1, 2);
            i += 3;
            for (int k = 0; k < count && i + 2 <= c.Length; k++)
            {
                int len = BigEndian(c, i, 2);
                i += 2;
                if (i + len > c.Length) return;
                ms.Write(StartCode);
                ms.Write(c.Slice(i, len));
                i += len;
            }
        }
        if (ms.Length > 0) parameterSets = ms.ToArray();
    }

    static int BigEndian(ReadOnlySpan<byte> b, int at, int n)
    {
        int v = 0;
        for (int k = 0; k < n; k++) v = (v << 8) | b[at + k];
        return v;
    }

    bool Fill(byte[] buf, int n)
    {
        int got = 0;
        while (got < n)
        {
            int r = stream.Read(buf, got, n - got);
            if (r <= 0) return false;
            got += r;
        }
        return true;
    }

    bool Skip(int n)
    {
        var tmp = new byte[Math.Min(Math.Max(n, 1), 4096)];
        while (n > 0)
        {
            int r = stream.Read(tmp, 0, Math.Min(n, tmp.Length));
            if (r <= 0) return false;
            n -= r;
        }
        return true;
    }
}
