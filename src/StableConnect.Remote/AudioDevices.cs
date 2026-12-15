using NAudio.CoreAudioApi;

/// <summary>
/// 整个遥控器共用一个"声卡列表"（Windows 的 MMDeviceEnumerator），从不释放。
///
/// 为什么：Windows 对这个 COM 对象每次给的是同一个，.NET 只给它做一个"包装"。
/// 以前读音量、电脑静音、虚拟麦克风各自 new 一个、用完就释放，而且读音量用的是另一种写法：
///   - 两种写法的包装类型不一样，谁先建谁说了算，后来的那个一转类型就出错
///     （"Unable to cast ... MMDeviceEnumeratorComObject"：静音恢复不了、虚拟麦克风打不开）；
///   - 一边释放的同时另一边还在用，也会坏。
/// 现在都用 NAudio 的同一种写法、同一个对象，常驻不放，就不会互相干扰
/// </summary>
static class AudioDevices
{
    static readonly object Gate = new();
    static MMDeviceEnumerator? shared;

    public static MMDeviceEnumerator Enumerator
    {
        get { lock (Gate) return shared ??= new MMDeviceEnumerator(); }
    }
}
