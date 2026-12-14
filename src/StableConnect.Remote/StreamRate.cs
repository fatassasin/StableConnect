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
    /// <summary>上一次说"该降档"的原因（写进运行记录）</summary>
    public string Why { get; private set; } = "";

    public StreamRate(int topMbps, int topFps)
    {
        int top = Math.Max(600, topMbps * 1000);
        var list = new List<Level> { new(top, topFps) };
        foreach (var k in Ladder)
            if (k < top) list.Add(new(k, FpsFor(k, topFps)));
        Levels = list;
        failures = new int[list.Count];
    }

    /// <summary>码率低的时候降帧数：每帧分到的数据多一点，字看得清</summary>
    static int FpsFor(int kbps, int top) => Math.Min(top, kbps >= 4000 ? 60 : kbps >= 1500 ? 30 : kbps >= 1000 ? 20 : 15);

    /// <summary>从不高于 kbps 的那一档开始（走中转时用）</summary>
    public void StartAtMost(int kbps)
    {
        int i = 0;
        while (i < Levels.Count - 1 && Levels[i].Kbps > kbps) i++;
        Index = i;
        lastChange = Environment.TickCount64;
    }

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
    /// 每秒调用一次。返回 -1/-2 = 该降一/两档，+1 = 该升一档，0 = 不动。
    /// rtt = 现在的来回延迟（0 = 不知道）
    /// </summary>
    public int Tick(TimeSpan rtt)
    {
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
        bool severe = (fresh && Loss >= 0.25) || silentSeconds >= 6;
        bool bad = severe || (fresh && Loss >= 0.08) || queueing || silentSeconds >= 4;
        bool good = fresh && Loss >= 0 && Loss < 0.02 && !(RttMs > 0 && RttMs > minRtt + 150);

        badStreak = bad ? badStreak + 1 : 0;
        goodSeconds = good ? goodSeconds + 1 : (bad ? 0 : goodSeconds);

        if (Index < Levels.Count - 1 && (severe || badStreak >= 2) && sinceChange >= 3000)
        {
            var why = new List<string>();
            if (Loss >= 0) why.Add($"丢包 {Loss * 100:0}%");
            if (silentSeconds >= 4) why.Add($"{silentSeconds} 秒没收到手机的接收报告");
            if (queueing) why.Add($"延迟 {RttMs} ms，比最好时高 {RttMs - minRtt:0} ms（路上在排队）");
            else if (RttMs > 0) why.Add($"延迟 {RttMs} ms");
            Why = string.Join("，", why);
            // 刚升上来不到 15 秒就扛不住：记下这一档失败过，下次等更久再试
            if (now - lastUp < 15000) failures[Index] = Math.Min(failures[Index] + 1, 4);
            return severe ? -2 : -1;
        }
        if (Index > 0 && goodSeconds >= UpWaitSeconds(Index - 1)) return +1;
        return 0;
    }

    /// <summary>升到第 i 档前要连续顺多少秒：第一次 6 秒，这一档每失败一次翻一倍（最多 2 分钟）</summary>
    int UpWaitSeconds(int i) => Math.Min(120, 6 << failures[i]);

    /// <summary>真的换了档之后调用</summary>
    public void Changed(int step)
    {
        Index = Math.Clamp(Index - step, 0, Levels.Count - 1); // step < 0 = 降画质 = 往后面的档走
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
