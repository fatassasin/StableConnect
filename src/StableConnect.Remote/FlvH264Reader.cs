namespace StableConnect.Remote;

/// <summary>
/// 从 FFmpeg 输出的 FLV 数据里一帧一帧取出 H.264 画面（转成 WebRTC 要的 Annex B 格式）。
///
/// 为什么用 FLV 而不是直接输出 H.264：直接输出时数据是连在一起的，
/// 只有等到下一帧开头出现，才知道上一帧结束了——每帧都要多等一帧的时间（60 帧/秒时约 17 毫秒）。
/// FLV 每一帧前面写着这一帧有多长，读够了就能马上发出去。
/// </summary>
public sealed class FlvH264Reader(Stream stream)
{
    static readonly byte[] StartCode = [0, 0, 0, 1];

    bool started;
    int nalLengthSize = 4;
    byte[]? parameterSets; // SPS + PPS（Annex B 格式），关键帧前面要带上，手机才能从这一帧开始解码
    byte[] data = new byte[1 << 16];
    readonly byte[] head = new byte[16];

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
            if (data.Length < size) data = new byte[Math.Max(size, data.Length * 2)];
            if (!Fill(data, size) || !Skip(4)) return null;
            if (type != 9 || size < 5 || (data[0] & 0x0F) != 7) continue; // 只要 H.264 视频

            bool key = (data[0] >> 4) == 1;
            switch (data[1])
            {
                case 0: // 解码参数（SPS/PPS），开头来一次
                    ParseConfig(data.AsSpan(5, size - 5));
                    continue;
                case 1: // 一帧画面
                    var frame = ToAnnexB(data.AsSpan(5, size - 5), ref key, out bool hasSps);
                    if (frame.Length == 0) continue;
                    if (key && !hasSps && parameterSets != null) return [.. parameterSets, .. frame];
                    return frame;
                default:
                    continue;
            }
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
            int nalType = body[i] & 0x1F;
            if (nalType == 7) hasSps = true;
            if (nalType == 5) key = true;
            if (nalType != 9) // 帧分隔符不用发
            {
                ms.Write(StartCode);
                ms.Write(body.Slice(i, len));
            }
            i += len;
        }
        return ms.ToArray();
    }

    /// <summary>AVCDecoderConfigurationRecord：版本、档次…、NAL 长度字节数、SPS 列表、PPS 列表</summary>
    void ParseConfig(ReadOnlySpan<byte> c)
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
