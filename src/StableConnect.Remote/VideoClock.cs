namespace StableConnect.Remote;

/// <summary>
/// 每一帧画面的时间标记（RTP 时间戳，90000 = 1 秒）：手机靠它决定每一帧什么时候显示。
///
/// 标记必须和真实时间走得一样快。以前是每发一帧固定加 1/60 秒，可抓屏每秒常常只有 58、59 帧，
/// 切到后台时更是一帧不发，标记就越走越慢，每分钟差一秒多；而连接里另外定时报给手机的"现在几点"
/// （RTCP 发送报告）是按真实时间走的，两边对不上，只有重新连接才从头算。
///
/// 现在用 FFmpeg 写在每一帧上的时间（少一帧，时间就多走一格）；
/// 抓屏重开时（切回来、换画质）从真实时间接着算，中间停了多久标记就跳多久。
/// </summary>
public sealed class VideoClock
{
    const int Rate = 90000;

    int fps = 60;
    bool segmentStart = true;
    long segmentBase;   // 这一段第一帧的标记
    long segmentFlvMs;  // 这一段第一帧上 FFmpeg 写的时间
    long last = -1;

    /// <summary>标记比真实时间慢了多少毫秒（负数 = 快了）；看完写进运行记录</summary>
    public long BehindMs { get; private set; }

    /// <summary>抓屏（重新）开始</summary>
    public void Restart(int newFps)
    {
        fps = Math.Max(1, newFps);
        segmentStart = true;
    }

    /// <param name="flvMs">FFmpeg 写在这一帧上的时间（毫秒）</param>
    /// <param name="elapsed">从连接开始到现在过了多久（真实时间）</param>
    public uint Stamp(long flvMs, TimeSpan elapsed)
    {
        long now = (long)(elapsed.TotalSeconds * Rate);
        if (segmentStart)
        {
            segmentStart = false;
            segmentFlvMs = flvMs;
            segmentBase = Math.Max(now, last + Rate / fps);
        }
        // FFmpeg 只写到毫秒（16、17、17…），按帧数对齐回整格，间隔才均匀
        long frame = (long)Math.Round((flvMs - segmentFlvMs) * fps / 1000.0);
        long at = Math.Max(segmentBase + frame * Rate / fps, last + 1);
        last = at;
        BehindMs = (now - at) / (Rate / 1000);
        return unchecked((uint)at);
    }
}
