using NAudio.CoreAudioApi;

/// <summary>
/// 手机放电脑声音时让电脑自己静音（实时画面设置里"手机放声音时电脑静音"）。
///
/// 回环录音录的是电脑要放的声音，音箱静音不影响录（测过：LSX II LT 静音、音量调到最小都照样录得到），
/// 所以直接把默认播放设备静音就行。
/// - 本来就是静音的：不碰，结束时也不取消；
/// - 中途你自己取消了静音：结束时不再动它；
/// - 遥控器中途被关掉 / 出错退出：留了个记号（data/pc-muted.txt），下次启动先把电脑声音恢复。
/// 同一时间可能有新旧两段连接（换画质重连时），谁要静音记一笔，都不要了才恢复。
/// </summary>
static class PcMute
{
    static readonly object gate = new();
    static readonly HashSet<object> wanting = [];
    static string? mutedId; // 我们静音的那台设备
    static Action<string> log = _ => { };
    static string markPath = "";

    /// <summary>启动时调一次：记下运行记录、记号放哪；上次静音了没恢复的话先恢复</summary>
    public static void Init(string dataDir, Action<string> logger)
    {
        log = logger;
        markPath = Path.Combine(dataDir, "pc-muted.txt");
        AppDomain.CurrentDomain.ProcessExit += (_, _) => ReleaseAll();
        try
        {
            if (!File.Exists(markPath)) return;
            var id = File.ReadAllText(markPath).Trim();
            log("声音：上次电脑被静音后遥控器没来得及恢复，现在恢复");
            Unmute(id);
        }
        catch (Exception e) { log("声音：恢复电脑声音失败 " + e.Message); }
    }

    /// <summary>owner（一段看画面的连接）要不要电脑静音</summary>
    public static void Want(object owner, bool on)
    {
        lock (gate)
        {
            bool changed = on ? wanting.Add(owner) : wanting.Remove(owner);
            if (!changed) return;
            try
            {
                if (wanting.Count > 0 && mutedId == null) Mute();
                else if (wanting.Count == 0 && mutedId != null) Unmute(mutedId);
            }
            catch (Exception e) { log("声音：电脑静音 / 恢复失败 " + e.Message); }
        }
    }

    static void ReleaseAll()
    {
        lock (gate)
        {
            wanting.Clear();
            try { if (mutedId != null) Unmute(mutedId); } catch { }
        }
    }

    static void Mute()
    {
        using var en = new MMDeviceEnumerator();
        using var dev = en.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
        var vol = dev.AudioEndpointVolume;
        if (vol.Mute) return; // 本来就静音：不碰
        File.WriteAllText(markPath, dev.ID); // 先留记号再静音：中途退出也能恢复
        vol.Mute = true;
        mutedId = dev.ID;
        log($"声音：手机在放，电脑（{dev.FriendlyName}）先静音");
    }

    static void Unmute(string id)
    {
        mutedId = null;
        try
        {
            using var en = new MMDeviceEnumerator();
            using var dev = en.GetDevice(id);
            if (dev.State == DeviceState.Active && dev.AudioEndpointVolume.Mute)
            {
                dev.AudioEndpointVolume.Mute = false;
                log($"声音：电脑（{dev.FriendlyName}）恢复出声");
            }
        }
        finally
        {
            try { File.Delete(markPath); } catch { }
        }
    }
}
