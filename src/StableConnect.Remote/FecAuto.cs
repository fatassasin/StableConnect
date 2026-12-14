namespace StableConnect.Remote;

/// <summary>
/// 纠错包"自动"档：每秒看一次网络，决定纠错包多发百分之几（0 / 15 / 30 / 50）。
///
/// 看什么：手机每发现少了一个包就会请求补发（NACK），所以"请求补发的包数 ÷ 发出的视频包数"
/// 就是路上真正丢了多少（手机报的"丢包"是补回来之后的，开了纠错包会偏低，不能用）。
/// 同一个包没等到会每隔一个来回再要一次，所以按包的编号去重，一个包只算一次。
/// 一口气连着丢十几个以上（网络断了一下）纠错包补不回来（一组最多 48 个包，交错着最多补连着丢的几个），
/// 那种交给"降画质"去管，这里不算，免得白白多发。
///
/// 怎么选（照测试台量出来的结果）：
/// - 最近 5 秒基本没丢（&lt; 0.3%）：局域网 / 直连低延迟就不发；走中转或延迟高（≥ 150 ms，补发一次要等很久）留 15% 防突然丢包
/// - 有一点丢包：发 15%；延迟高或码率低（≤ 1.5 Mbps，一帧只有几个包，丢一个整帧就坏了）直接 30%
/// - 丢 2% 以上：30%
/// - 丢 8% 以上：50%
/// "丢了多少"按每秒分开算，取最近 5 秒里第二高的那一秒：至少有 2 秒丢这么多才算数，
/// 刚连上时手机一次性要补发一批（开头几个包没收到）这种一次性的尖峰不会把纠错包拉满。刚开始 5 秒不看。
/// 变多马上变；变少要连续 10 秒都用不着那么多，才往下降一级（免得网时好时坏来回跳）。
/// 画面不动时几乎不发包，看不出丢包，就保持不变。
/// </summary>
public sealed class FecAuto
{
    public static readonly int[] Levels = [0, 15, 30, 50];
    const int WindowSeconds = 5;
    const int DownAfterSeconds = 10;
    const int WarmupSeconds = 5;
    const int MinPackets = 10; // 这一秒少于这么多个包：画面基本没动，这一秒不算
    const int LongRun = 10;    // 连着丢超过这么多个：网络断了一下，纠错包补不回来，不算

    readonly Queue<double> window = new(); // 最近几秒每秒的丢包比例（-1 = 这一秒包太少不算）
    readonly Dictionary<ushort, long> asked = new(); // 最近要过补发的包编号 → 什么时候（去重用）
    long distinctNacks;
    long lastNacks = -1, lastMedia = -1;
    int lowerSeconds, seconds;

    /// <summary>现在多发百分之几</summary>
    public int Percent { get; private set; }

    /// <summary>最近 5 秒路上真正丢了多少（0–1），-1 = 数据不够</summary>
    public double RawLoss { get; private set; } = -1;

    /// <summary>上次调整的原因（写进运行记录）</summary>
    public string Why { get; private set; } = "";

    /// <summary>自动调了几次</summary>
    public int Changes { get; private set; }

    public FecAuto(int start = 15) => Percent = start;

    /// <summary>手机请求补发这些编号的包（RTCP 线程调用）</summary>
    public void OnNack(IEnumerable<ushort> seqs)
    {
        long now = Environment.TickCount64;
        var list = seqs.ToList();
        lock (asked)
        {
            int start = 0;
            while (start < list.Count)
            {
                int end = start + 1;
                while (end < list.Count && (ushort)(list[end] - list[end - 1]) == 1) end++;
                bool counts = end - start <= LongRun;
                for (int i = start; i < end; i++)
                {
                    var s = list[i];
                    if (asked.TryGetValue(s, out long t) && now - t < 5000) continue; // 同一个包又要了一次
                    asked[s] = now;
                    if (counts) distinctNacks++;
                }
                start = end;
            }
            if (asked.Count > 4096)
                foreach (var k in asked.Where(kv => now - kv.Value >= 5000).Select(kv => kv.Key).ToList()) asked.Remove(k);
        }
    }

    /// <summary>
    /// 每秒调用一次（手机要补发的包数自己数，见 OnNack）。media = 累计发出的视频包数；
    /// rttMs = 来回延迟（0 = 不知道）；relay = 走中转；kbps = 现在的视频码率。返回 true = Percent 变了
    /// </summary>
    public bool Tick(long media, int rttMs, bool relay, int kbps)
    {
        long nacks;
        lock (asked) nacks = distinctNacks;
        return Tick(nacks, media, rttMs, relay, kbps);
    }

    /// <summary>
    /// 同上，nacks = 手机累计请求补发的（不同的）包数；media = 累计发出的视频包数；
    /// rttMs = 来回延迟（0 = 不知道）；relay = 走中转；kbps = 现在的视频码率。返回 true = Percent 变了
    /// </summary>
    bool Tick(long nacks, long media, int rttMs, bool relay, int kbps)
    {
        long dn = Math.Max(0, nacks - lastNacks), dm = Math.Max(0, media - lastMedia);
        bool first = lastNacks < 0;
        lastNacks = nacks;
        lastMedia = media;
        if (first || ++seconds <= WarmupSeconds) return false; // 刚开始：手机会一次性要补发开头没收到的包，不算
        window.Enqueue(dm >= MinPackets ? Math.Min(1, (double)dn / dm) : -1);
        while (window.Count > WindowSeconds) window.Dequeue();

        var valid = window.Where(x => x >= 0).OrderByDescending(x => x).ToList();
        if (valid.Count < 2) return false; // 画面基本没动，看不出来，保持
        double loss = valid[1]; // 第二高的那一秒：至少 2 秒都丢这么多
        RawLoss = valid.Average();

        bool slowRepair = rttMs >= 150 || relay; // 补发一次要等很久
        bool fragile = kbps > 0 && kbps <= 1500; // 一帧只有几个包
        int want =
            loss >= 0.08 ? 50 :
            loss >= 0.02 ? 30 :
            loss >= 0.003 ? (slowRepair || fragile ? 30 : 15) :
            slowRepair ? 15 : 0;

        if (want > Percent)
        {
            Change(want, loss, rttMs, relay, fragile);
            return true;
        }
        if (want < Percent)
        {
            if (++lowerSeconds >= DownAfterSeconds)
            {
                int i = Array.IndexOf(Levels, Percent);
                int next = i > 0 ? Levels[i - 1] : 0;
                Change(Math.Max(want, next), loss, rttMs, relay, fragile);
                return true;
            }
            return false;
        }
        lowerSeconds = 0;
        return false;
    }

    void Change(int to, double loss, int rttMs, bool relay, bool fragile)
    {
        var why = new List<string> { $"最近几秒路上丢了约 {loss * 100:0.#}% 的包" };
        if (rttMs > 0) why.Add($"延迟 {rttMs} ms");
        if (relay) why.Add("走中转");
        if (fragile) why.Add("码率低");
        Why = string.Join("，", why);
        Percent = to;
        lowerSeconds = 0;
        Changes++;
    }
}
