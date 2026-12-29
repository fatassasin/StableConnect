using Windows.Media.Control;
using PlaybackStatus = Windows.Media.Control.GlobalSystemMediaTransportControlsSessionPlaybackStatus;

namespace StableConnect.Remote;

/// <summary>
/// 设置里的"自动暂停背景音乐"：进实时画面时，把电脑上正在放的 YouTube、音乐暂停；完全退出后接着放。
/// 用的是 Windows 自己的媒体控制（任务栏里那个播放、暂停），只按"暂停"，不会像键盘的播放键那样把停着的又放起来。
/// 接着放的只有我们暂停的那几个；看的时候自己又放起来过的不再管。
/// </summary>
static class MediaPause
{
    /// <summary>Chrome 同时只报一个正在放的：暂停一个之后下一个才露出来，所以隔一会儿再看几次</summary>
    const int Rounds = 5, GapMs = 400;

    static readonly SemaphoreSlim gate = new(1, 1);
    static readonly Dictionary<string, HashSet<string>> paused = []; // 我们暂停的：程序 → 当时在放的标题
    static bool watching;

    public static async Task PauseAsync(Action<string> log)
    {
        await gate.WaitAsync();
        try
        {
            var manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
            var now = new HashSet<string>();
            for (int i = 0; i < Rounds; i++)
            {
                if (i > 0) await Task.Delay(GapMs);
                foreach (var s in Playing(manager))
                {
                    var title = await TitleAsync(s);
                    if (!await s.TryPauseAsync()) continue;
                    if (!paused.TryGetValue(s.SourceAppUserModelId, out var titles)) paused[s.SourceAppUserModelId] = titles = [];
                    titles.Add(title);
                    now.Add(s.SourceAppUserModelId);
                }
            }
            await Task.Delay(GapMs);
            var still = Playing(manager).Select(s => s.SourceAppUserModelId).Distinct().ToList();
            foreach (var app in still) paused.Remove(app);
            log("声音：进实时画面，" + (now.Count == 0 && still.Count == 0 ? "电脑上没有在放的音乐 / 视频"
                : (now.Count > 0 ? $"暂停电脑上在放的音乐 / 视频（{string.Join("、", now)}）" : "")
                  + (still.Count > 0 ? $"没能停下来的：{string.Join("、", still)}" : "")));
            if (paused.Count > 0 && !watching)
            {
                watching = true;
                _ = Task.Run(() => WatchAsync(log));
            }
        }
        catch (Exception e) { log("声音：暂停电脑上的音乐失败 " + e.Message); }
        finally { gate.Release(); }
    }

    /// <summary>看的时候自己又放起来了：之后停不停都是自己决定的，退出时不替他按播放</summary>
    static async Task WatchAsync(Action<string> log)
    {
        while (true)
        {
            await Task.Delay(2000);
            await gate.WaitAsync();
            try
            {
                if (paused.Count > 0)
                {
                    var manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
                    foreach (var s in Playing(manager)) paused.Remove(s.SourceAppUserModelId);
                }
                if (paused.Count > 0) continue;
                watching = false;
                return;
            }
            catch (Exception e)
            {
                log("声音：看电脑上音乐的状态失败 " + e.Message);
                watching = false;
                return;
            }
            finally { gate.Release(); }
        }
    }

    /// <summary>完全退出后：等电脑的显示器恢复原样，再把我们暂停的接着放</summary>
    /// <param name="inUse">又进实时画面了：先不放，等那一次退出</param>
    public static async Task ResumeAsync(Func<bool> inUse, Action<string> log)
    {
        for (int i = 0; i < 30 && DisplayTopology.IsSolo && !inUse(); i++) await Task.Delay(500);
        await gate.WaitAsync();
        try
        {
            if (paused.Count == 0 || inUse()) return;
            var manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
            var sessions = manager.GetSessions();
            foreach (var (app, titles) in paused)
            {
                bool played = false;
                foreach (var s in sessions.Where(s => s.SourceAppUserModelId == app))
                {
                    if (!titles.Contains(await TitleAsync(s))) continue; // 已经换成别的了
                    played |= await s.TryPlayAsync();
                }
                log(played ? $"声音：退出实时画面，接着放（{app}）" : $"声音：退出实时画面，没能接着放（{app}：已经关掉或换成别的了）");
            }
            paused.Clear();
        }
        catch (Exception e) { log("声音：接着放电脑上的音乐失败 " + e.Message); }
        finally { gate.Release(); }
    }

    static List<GlobalSystemMediaTransportControlsSession> Playing(GlobalSystemMediaTransportControlsSessionManager manager) =>
        manager.GetSessions().Where(s => s.GetPlaybackInfo()?.PlaybackStatus == PlaybackStatus.Playing).ToList();

    static async Task<string> TitleAsync(GlobalSystemMediaTransportControlsSession s)
    {
        try { return (await s.TryGetMediaPropertiesAsync())?.Title ?? ""; }
        catch { return ""; }
    }
}
