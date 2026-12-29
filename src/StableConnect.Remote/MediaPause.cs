using Windows.Media.Control;

/// <summary>
/// 设置里的"自动暂停背景音乐"：进实时画面时，把电脑上正在放的 YouTube、音乐暂停。
/// 用的是 Windows 自己的媒体控制（按音量键时左上角 / 任务栏里那个播放、暂停），只按"暂停"，
/// 不会像键盘的播放键那样把停着的又放起来。退出时不自动接着放。
/// </summary>
static class MediaPause
{
    /// <summary>Chrome 同时只报一个正在放的：暂停一个之后下一个才露出来，所以隔一会儿再看几次</summary>
    const int Rounds = 5, GapMs = 400;

    public static async Task RunAsync(Action<string> log)
    {
        try
        {
            var manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
            var paused = new List<string>();
            for (int i = 0; i < Rounds; i++)
            {
                if (i > 0) await Task.Delay(GapMs);
                foreach (var s in manager.GetSessions())
                {
                    if (s.GetPlaybackInfo()?.PlaybackStatus != GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing) continue;
                    if (await s.TryPauseAsync()) paused.Add(s.SourceAppUserModelId);
                }
            }
            if (paused.Count > 0) log($"声音：进实时画面，暂停电脑上在放的音乐 / 视频（{string.Join("、", paused.Distinct())}）");
        }
        catch (Exception e) { log("声音：暂停电脑上的音乐失败 " + e.Message); }
    }
}
