using NAudio.CoreAudioApi;

/// <summary>
/// 看实时画面时让电脑自己不出声。两种要法：
/// - "手机放声音时电脑静音"：喇叭开着才静音，静音一次就不再管（中途你自己取消了，结束时也不动它）；
/// - "静音被控端"（always）：喇叭开没开都静音，中途被别的软件取消了也再静音回去。
///
/// 回环录音录的是电脑要放的声音，音箱静音不影响录（测过：LSX II LT 静音、音量调到最小都照样录得到），
/// 所以直接把播放设备静音就行。
/// - 本来就是静音的：不碰，结束时也不取消；
/// - 遥控器中途被关掉 / 出错退出：留了个记号（data/pc-muted.txt，一行一台设备），下次启动先把电脑声音恢复；
/// - 要恢复时那台设备断着电（音箱在显示器上）：记号留着，它一回来就恢复。
/// 同一时间可能有新旧两段连接（换画质重连时），谁要静音记一笔，都不要了才恢复。
/// </summary>
static class PcMute
{
    static readonly object gate = new();
    static readonly Dictionary<object, bool> wanting = []; // 谁要静音 → 是不是 always
    static readonly List<string> mutedIds = []; // 我们静音的设备
    static Action<string> log = _ => { };
    static string markPath = "";

    /// <summary>启动时调一次：记下运行记录、记号放哪；上次静音了没恢复的话先恢复</summary>
    public static void Init(string dataDir, Action<string> logger)
    {
        log = logger;
        markPath = Path.Combine(dataDir, "pc-muted.txt");
        AppDomain.CurrentDomain.ProcessExit += (_, _) => ReleaseAll();
        lock (gate)
        {
            try
            {
                if (!File.Exists(markPath)) return;
                mutedIds.AddRange(File.ReadAllLines(markPath).Select(l => l.Trim()).Where(l => l.Length > 0).Distinct());
                log("声音：上次电脑被静音后遥控器没来得及恢复，现在恢复");
                UnmuteAll();
            }
            catch (Exception e) { log("声音：恢复电脑声音失败 " + e.Message); }
        }
    }

    /// <summary>owner（一段看画面的连接）要不要电脑静音；always = 不管电脑声音走哪台设备，一直静音</summary>
    public static void Want(object owner, bool on, bool always = false)
    {
        lock (gate)
        {
            bool had = wanting.TryGetValue(owner, out bool before);
            if (on == had && (!on || before == always)) return;
            if (on) wanting[owner] = always; else wanting.Remove(owner);
            Apply();
        }
    }

    /// <summary>
    /// 默认扬声器换了、声音设备插拔了（音箱断电又接回来之类）：还有人要静音就把现在的默认扬声器也静音；
    /// 没人要了就把上次断着电没能恢复的恢复
    /// </summary>
    public static void Refresh() { lock (gate) Apply(); }

    /// <summary>"静音被控端"开着时隔一两秒看一次：别的软件（比如语音输入说完话恢复系统声音）取消了静音就再静音</summary>
    public static void Keep()
    {
        lock (gate)
        {
            if (!wanting.ContainsValue(true)) return;
            try { Mute(again: true); } catch { } // 设备正在插拔：下一次再看
        }
    }

    static void Apply()
    {
        try
        {
            if (wanting.Count > 0) Mute(again: false);
            else UnmuteAll();
        }
        catch (Exception e) { log("声音：电脑静音 / 恢复失败 " + e.Message); }
    }

    static void ReleaseAll()
    {
        lock (gate)
        {
            wanting.Clear();
            try { UnmuteAll(); } catch { }
        }
    }

    /// <param name="again">我们静音过、又被取消的也再静音</param>
    static void Mute(bool again)
    {
        // 默认扬声器是虚拟线 Reach speaker：电脑本来就没出声，静音它反而让手机麦克风也没声
        // （手机麦克风的声音就是放进 Reach speaker 的）。always 时把真音箱静音：有的软件自己指定了音箱，不跟着默认走
        MMDevice? dev;
        if (!DefaultDevice.Speaker.DefaultIsCable(out _)) dev = AudioDevices.Enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia);
        else if (wanting.ContainsValue(true)) dev = DefaultDevice.Speaker.PickReal();
        else return;
        if (dev == null) return;
        using (dev)
        {
            bool ours = mutedIds.Contains(dev.ID);
            if (ours && !again) return;
            var vol = dev.AudioEndpointVolume;
            if (vol.Mute) return; // 本来就静音：不碰
            if (!ours)
            {
                mutedIds.Add(dev.ID);
                SaveMark(); // 先留记号再静音：中途退出也能恢复
            }
            vol.Mute = true;
            log(ours ? $"声音：电脑（{dev.FriendlyName}）被别的软件取消了静音，再静音" : $"声音：电脑（{dev.FriendlyName}）先静音");
        }
    }

    static void SaveMark()
    {
        if (mutedIds.Count > 0) File.WriteAllLines(markPath, mutedIds);
        else File.Delete(markPath);
    }

    /// <summary>
    /// 恢复出声。失败时（比如声卡一时读不了）记号留着、过几秒再试，最多试 5 次；
    /// 以前失败了也把记号删掉，电脑就一直静音着（重启遥控器也不会恢复）
    /// </summary>
    static void UnmuteAll(int attempt = 1)
    {
        if (mutedIds.Count == 0) return;
        string? problem = null;
        foreach (var id in mutedIds.ToList())
        {
            try
            {
                using var dev = AudioDevices.Enumerator.GetDevice(id);
                if (dev.State != DeviceState.Active) continue; // 断着电：回来时 Refresh 再恢复
                if (dev.AudioEndpointVolume.Mute)
                {
                    dev.AudioEndpointVolume.Mute = false;
                    log($"声音：电脑（{dev.FriendlyName}）恢复出声");
                }
                mutedIds.Remove(id);
            }
            catch (Exception e) when (e.HResult == unchecked((int)0x80070490)) { mutedIds.Remove(id); } // 这台设备已经不存在了
            catch (Exception e) { problem = e.Message; }
        }
        SaveMark();
        if (problem == null) return;
        if (attempt >= 5)
        {
            log($"声音：电脑恢复出声试了 {attempt} 次都失败（{problem}），声音设备有变化或下次启动遥控器时再试");
            return;
        }
        log($"声音：电脑恢复出声失败（{problem}），3 秒后再试");
        _ = Task.Delay(3000).ContinueWith(_ =>
        {
            lock (gate)
            {
                try { if (wanting.Count == 0) UnmuteAll(attempt + 1); }
                catch (Exception e) { log("声音：电脑恢复出声失败 " + e.Message); }
            }
        });
    }
}
