using System.Runtime.InteropServices;

namespace StableConnect.Remote;

/// <summary>
/// 电脑的主音量（就是任务栏小喇叭那个）：读、设。
/// 用的是 Windows 自带的"核心音频"接口（Core Audio，IAudioEndpointVolume），
/// 改的是当前默认的播放设备（音箱 / 耳机），和按键盘上的音量键效果一样，只是能一下子设到某个值。
/// </summary>
static class SystemVolume
{
    /// <summary>音量 0~100，是否静音。没有播放设备时抛 InvalidOperationException</summary>
    public static (int Level, bool Muted) Get()
    {
        var ep = Endpoint();
        try
        {
            ep.GetMasterVolumeLevelScalar(out float level);
            ep.GetMute(out bool muted);
            return ((int)Math.Round(level * 100), muted);
        }
        finally { Marshal.ReleaseComObject(ep); }
    }

    /// <summary>设音量（0~100），可以顺便设静音；调大音量时自动取消静音（和音量键一样）</summary>
    public static (int Level, bool Muted) Set(int? level, bool? muted)
    {
        var ep = Endpoint();
        try
        {
            var ctx = Guid.Empty;
            if (level is int l)
            {
                ep.SetMasterVolumeLevelScalar(Math.Clamp(l, 0, 100) / 100f, ref ctx);
                if (muted is null && l > 0) ep.SetMute(false, ref ctx);
            }
            if (muted is bool m) ep.SetMute(m, ref ctx);
        }
        finally { Marshal.ReleaseComObject(ep); }
        return Get();
    }

    static IAudioEndpointVolume Endpoint()
    {
        // 不用 new 一个带同样编号的类：声音功能（NAudio）先建过同一个 COM 类后，运行时会把它认成 NAudio 的类型，这里一转就出错
        var enumerator = (IMMDeviceEnumerator)Activator.CreateInstance(Type.GetTypeFromCLSID(EnumeratorClsid, throwOnError: true)!)!;
        try
        {
            int hr = enumerator.GetDefaultAudioEndpoint(EDataFlow.Render, ERole.Multimedia, out var device);
            if (hr != 0 || device is null) throw new InvalidOperationException("电脑上没有能用的播放设备（音箱 / 耳机）");
            try
            {
                var iid = typeof(IAudioEndpointVolume).GUID;
                Marshal.ThrowExceptionForHR(device.Activate(ref iid, 1 /* CLSCTX_INPROC_SERVER */, IntPtr.Zero, out object o));
                return (IAudioEndpointVolume)o;
            }
            finally { Marshal.ReleaseComObject(device); }
        }
        finally { Marshal.ReleaseComObject(enumerator); }
    }

    enum EDataFlow { Render = 0 }
    enum ERole { Multimedia = 1 }

    static readonly Guid EnumeratorClsid = new("BCDE0395-E52F-467C-8E3D-C4579291692E"); // MMDeviceEnumerator

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(EDataFlow dataFlow, int stateMask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(EDataFlow dataFlow, ERole role, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object anInterface);
    }

    // 方法顺序必须和 Windows 的 endpointvolume.h 一模一样（COM 按位置找方法）
    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume
    {
        void RegisterControlChangeNotify(IntPtr notify);
        void UnregisterControlChangeNotify(IntPtr notify);
        void GetChannelCount(out uint count);
        void SetMasterVolumeLevel(float levelDb, ref Guid eventContext);
        void SetMasterVolumeLevelScalar(float level, ref Guid eventContext);
        void GetMasterVolumeLevel(out float levelDb);
        void GetMasterVolumeLevelScalar(out float level);
        void SetChannelVolumeLevel(uint channel, float levelDb, ref Guid eventContext);
        void SetChannelVolumeLevelScalar(uint channel, float level, ref Guid eventContext);
        void GetChannelVolumeLevel(uint channel, out float levelDb);
        void GetChannelVolumeLevelScalar(uint channel, out float level);
        void SetMute([MarshalAs(UnmanagedType.Bool)] bool mute, ref Guid eventContext);
        void GetMute([MarshalAs(UnmanagedType.Bool)] out bool mute);
    }
}
