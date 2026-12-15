using NAudio.CoreAudioApi;

namespace StableConnect.Remote;

/// <summary>
/// 电脑的主音量（就是任务栏小喇叭那个）：读、设。
/// 改的是当前默认的播放设备（音箱 / 耳机），和按键盘上的音量键效果一样，只是能一下子设到某个值。
/// 声卡列表和声音功能共用一个（见 AudioDevices），不再自己另建
/// </summary>
static class SystemVolume
{
    /// <summary>音量 0~100，是否静音。没有播放设备时抛 InvalidOperationException</summary>
    public static (int Level, bool Muted) Get()
    {
        using var dev = Default();
        var v = dev.AudioEndpointVolume;
        return ((int)Math.Round(v.MasterVolumeLevelScalar * 100), v.Mute);
    }

    /// <summary>设音量（0~100），可以顺便设静音；调大音量时自动取消静音（和音量键一样）</summary>
    public static (int Level, bool Muted) Set(int? level, bool? muted)
    {
        using (var dev = Default())
        {
            var v = dev.AudioEndpointVolume;
            if (level is int l)
            {
                v.MasterVolumeLevelScalar = Math.Clamp(l, 0, 100) / 100f;
                if (muted is null && l > 0) v.Mute = false;
            }
            if (muted is bool m) v.Mute = m;
        }
        return Get();
    }

    static MMDevice Default()
    {
        try { return AudioDevices.Enumerator.GetDefaultAudioEndpoint(DataFlow.Render, Role.Multimedia); }
        catch (System.Runtime.InteropServices.COMException)
        {
            throw new InvalidOperationException("电脑上没有能用的播放设备（音箱 / 耳机）");
        }
    }
}
