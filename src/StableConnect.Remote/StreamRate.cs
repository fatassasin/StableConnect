namespace StableConnect.Remote;

/// <summary>
/// 自动调画质：按手机报回来的丢包和延迟，在几档码率之间上下调。
///
/// 为什么要有：电脑原来固定按手机选的码率（比如 12 Mbps）往外推，网速不够也不会慢下来。
/// 走 Tailscale 中转时路上只过得去几 Mbps，多出来的全被丢掉；一帧画面拆成几十个小包，
/// 丢一个这帧就坏了，后面的帧又都靠它，画面就整个卡死。
///
/// 怎么调：
///   - 手机大约每秒报一次"收到了多少、丢了多少"（RTCP 接收报告），也能算出来回延迟；
///   - 丢包多（≥8%）或者延迟比最好的时候高出一大截（路上在排队），连续 2 秒 → 降一档；
///     丢得特别多（≥25%）或者好几秒收不到报告 → 直接降两档；
///   - 手机支持逐包到达时间（TWCC）时：包在路上排队超过 80 毫秒（网速快不够了，还没开始丢）也算网不好；
///     降的时候按手机实际每秒收到多少，直接降到装得下的那一档（不用一档一档试）；
///   - 一直很顺 → 隔一阵升一档；某一档升上去很快又掉下来，下次再试这一档就等更久（最多 2 分钟）。
/// 换档 = 用新码率重启 FFmpeg，画面会顿一下（不到 1 秒），所以不频繁换。
/// </summary>
public sealed class StreamRate
{
    public sealed record Level(int Kbps, int Fps)
    {
        public string Text => $"{Kbps / 1000.0:0.#} Mbps，{Fps} 帧/秒";
    }

    /// <summary>码率档位（kbps）。手机选的画质是最高档，往下按这些档降</summary>
    static readonly int[] Ladder = [20000, 12000, 8000, 6000, 4000, 2500, 1500, 1000, 600];

    /// <summary>走中转时从这一档（或更低）开始，先保证能动起来，再慢慢往上试</summary>
    public const int RelayStartKbps = 1500;

    /// <summary>画质"自动"时，手机不在家（不是局域网直连，多半用流量）最高用到这一档，省流量</summary>
    public const int AwayTopKbps = 6000;

    public IReadOnlyList<Level> Levels { get; }
    public int Index { get; private set; }
    public Level Current => Levels[Index];

    // 最近一次手机报告（累计丢包数、收到的最大序号）和上一秒用过的那次
    readonly object gate = new();
    long reportLost, reportSeq;
    long reportCount, usedReportCount;
    long lastLost = -1, lastSeq = -1;
    int silentSeconds;

    double minRtt = double.MaxValue;
    int badStreak, goodSeconds;
    long lastChange = Environment.TickCount64;
    long lastUp; // 上次升档的时间（升上去很快又掉下来 = 这档太高）
    readonly int[] failures;
    const int waitAfterChangeMs = 2000;

    /// <summary>最近一秒的丢包比例（0–1），-1 = 还不知道</summary>
    public double Loss { get; private set; } = -1;
    /// <summary>最近的来回延迟（毫秒），0 = 还不知道</summary>
    public int RttMs { get; private set; }
    /// <summary>最近一次"稳住"（连续 20 秒没换档）的码率，0 = 还没稳过。看完时记下来，下次同一条线路从这里开始</summary>
    public int StableKbps { get; private set; }
    /// <summary>最近一次逐包到达时间的读数（没有 = Valid false）</summary>
    public TwccEstimator.Reading Twcc { get; private set; }
    /// <summary>上一次说"该降档"的原因（写进运行记录）</summary>
    public string Why { get; private set; } = "";

    /// <param name="fixedFps">true = 每一档都用 topFps（手机选了固定帧数）</param>
    public StreamRate(int topMbps, int topFps, bool fixedFps = false)
    {
        int top = Math.Max(600, topMbps * 1000);
        var list = new List<Level> { new(top, topFps) };
        foreach (var k in Ladder)
            if (k < top) list.Add(new(k, fixedFps ? topFps : FpsFor(k, topFps)));
        Levels = list;
        failures = new int[list.Count];
    }

    /// <summary>码率低的时候降帧数：每帧分到的数据多一点，字看得清</summary>
    static int FpsFor(int kbps, int top) => Math.Min(top, kbps >= 4000 ? 60 : kbps >= 1500 ? 30 : kbps >= 1000 ? 20 : 15);

    /// <summary>从不高于 kbps 的那一档开始（走中转时用）</summary>
    public void StartAtMost(int kbps, bool fastUp = false)
    {
        int i = 0;
        while (i < Levels.Count - 1 && Levels[i].Kbps > kbps) i++;
        Index = Math.Max(i, floor);
        lastChange = Environment.TickCount64;
        boost = fastUp && Index > floor;
    }

    /// <summary>最高只用到第几档（画质"自动"在外面时封顶，省流量）。0 = 不封顶</summary>
    int floor;

    /// <summary>现在能用的最高码率（kbps）：没封顶时就是手机选的画质</summary>
    public int TopKbps => Levels[floor].Kbps;

    /// <summary>最高不超过 kbps（画质"自动"、手机不在家时用）</summary>
    public void CapAt(int kbps)
    {
        int i = 0;
        while (i < Levels.Count - 1 && Levels[i].Kbps > kbps) i++;
        floor = i;
        if (Index < floor) Index = floor;
    }

    /// <summary>
    /// 从记住的低档开始（fastUp）：网顺的话 3 秒一次、一次升两档，很快回到选的画质。
    /// 记下的那一档可能是很久以前网不好时的，不能让人一直看着糊画面慢慢爬。第一次降档后恢复正常的慢慢升
    /// </summary>
    bool boost;

    /// <summary>收到过手机的接收报告没有（一份都没收到 = 降档是因为没报告，不是网差，这次的结果不该记住）</summary>
    public bool HadReports { get { lock (gate) return reportCount > 0; } }

    /// <summary>线路从中转换成直连：之前在中转上失败的记录作废，尽快往上试</summary>
    public void PathImproved()
    {
        Array.Clear(failures);
        goodSeconds = Math.Max(goodSeconds, 3);
    }

    /// <summary>手机发来的接收报告（RTCP 线程调用）</summary>
    public void OnReport(int cumulativeLost, uint extendedHighestSeq)
    {
        lock (gate)
        {
            reportLost = cumulativeLost;
            reportSeq = extendedHighestSeq;
            reportCount++;
        }
    }

    /// <summary>
    /// 每秒调用一次。返回负数 = 该降几档，+1 = 该升一档，0 = 不动。
    /// rtt = 现在的来回延迟（0 = 不知道）；twcc = 逐包到达时间的读数（手机不支持时 Valid = false）
    /// </summary>
    public int Tick(TimeSpan rtt, TwccEstimator.Reading twcc = default)
    {
        Twcc = twcc;
        long lost, seq;
        bool fresh;
        lock (gate)
        {
            fresh = reportCount != usedReportCount;
            usedReportCount = reportCount;
            lost = reportLost;
            seq = reportSeq;
        }

        if (rtt > TimeSpan.Zero)
        {
            RttMs = (int)rtt.TotalMilliseconds;
            minRtt = Math.Min(minRtt, rtt.TotalMilliseconds);
        }

        if (fresh)
        {
            silentSeconds = 0;
            if (lastSeq >= 0 && seq > lastSeq)
            {
                double expected = seq - lastSeq;
                double lostNow = Math.Max(0, lost - lastLost);
                Loss = Math.Clamp(lostNow / expected, 0, 1);
            }
            else if (lastSeq >= 0 && seq == lastSeq) Loss = 1; // 报告来了，但一个新包都没收到
            lastLost = lost;
            lastSeq = seq;
        }
        else silentSeconds++;

        long now = Environment.TickCount64;
        long sinceChange = now - lastChange;
        if (sinceChange >= 20000) StableKbps = Current.Kbps;
        if (sinceChange < waitAfterChangeMs) return 0; // 刚换完档，FFmpeg 在重启，先不看

        bool queueing = RttMs > 0 && minRtt < double.MaxValue && RttMs > minRtt + 400;
        bool pathQueue = twcc.Valid && twcc.QueueMs >= QueueBadMs; // 路上开始排队了（还没丢包）
        bool severe = (fresh && Loss >= 0.25) || silentSeconds >= 6;
        bool bad = severe || (fresh && Loss >= 0.08) || queueing || pathQueue || silentSeconds >= 4;
        bool good = fresh && Loss >= 0 && Loss < 0.02 && !(RttMs > 0 && RttMs > minRtt + 150)
                    && !(twcc.Valid && twcc.QueueMs > QueueGoodMs);

        badStreak = bad ? badStreak + 1 : 0;
        goodSeconds = good ? goodSeconds + 1 : (bad ? 0 : goodSeconds);

        if (Index < Levels.Count - 1 && (severe || badStreak >= 2) && sinceChange >= 3000)
        {
            var why = new List<string>();
            if (Loss >= 0) why.Add($"丢包 {Loss * 100:0}%");
            if (silentSeconds >= 4) why.Add($"{silentSeconds} 秒没收到手机的接收报告");
            if (queueing) why.Add($"延迟 {RttMs} ms，比最好时高 {RttMs - minRtt:0} ms（路上在排队）");
            else if (RttMs > 0) why.Add($"延迟 {RttMs} ms");
            if (pathQueue) why.Add($"画面在路上排队 {twcc.QueueMs} ms");
            if (pathQueue && twcc.ReceiveKbps > 0) why.Add($"手机实际每秒收到 {twcc.ReceiveKbps / 1000.0:0.#} Mbps");
            Why = string.Join("，", why);
            // 刚升上来不到 15 秒就扛不住：记下这一档失败过，下次等更久再试
            if (now - lastUp < 15000) failures[Index] = Math.Min(failures[Index] + 1, 4);
            boost = false;
            return -StepsDown(severe ? 2 : 1, twcc);
        }
        if (boost && Index > floor && goodSeconds >= 3) return Math.Min(2, Index - floor);
        if (Index > floor && goodSeconds >= UpWaitSeconds(Index - 1)) return +1;
        return 0;
    }

    /// <summary>排队超过这么多毫秒算网不好；不超过 QueueGoodMs 才算顺</summary>
    const int QueueBadMs = 80, QueueGoodMs = 25;

    /// <summary>
    /// 降几档：路上在排队时，手机实际每秒收到多少就是这条路的上限，直接降到"码率不超过它的 85%"的那一档
    /// （至少降 least 档）。不排队时收到的少可能只是画面没怎么动（发得本来就少），不能当上限，就只降 least 档
    /// </summary>
    int StepsDown(int least, TwccEstimator.Reading twcc)
    {
        int target = Math.Min(Index + least, Levels.Count - 1);
        if (twcc.Valid && twcc.QueueMs >= QueueBadMs && twcc.ReceiveKbps > 0)
        {
            int fit = Index;
            while (fit < Levels.Count - 1 && Levels[fit].Kbps > twcc.ReceiveKbps * 0.85) fit++;
            target = Math.Max(target, fit);
        }
        return Math.Max(1, target - Index);
    }

    /// <summary>升到第 i 档前要连续顺多少秒：第一次 6 秒，这一档每失败一次翻一倍（最多 2 分钟）</summary>
    int UpWaitSeconds(int i) => Math.Min(120, 6 << failures[i]);

    /// <summary>真的换了档之后调用</summary>
    public void Changed(int step)
    {
        Index = Math.Clamp(Index - step, floor, Levels.Count - 1); // step < 0 = 降画质 = 往后面的档走
        long now = Environment.TickCount64;
        lastChange = now;
        if (step > 0) lastUp = now;
        badStreak = 0;
        goodSeconds = 0;
        silentSeconds = 0;
        // 重启 FFmpeg 那一下会少发几个包，不算到新档头上
        lock (gate) usedReportCount = reportCount;
        lastSeq = -1;
        lastLost = -1;
        Loss = -1;
    }
}
