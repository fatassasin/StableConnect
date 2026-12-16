using System.Runtime.InteropServices;
using NAudio.Wave;

/// <summary>
/// 录"电脑上所有程序放的声音，但不算遥控器自己放的"（Windows 10 2004 以后的"按进程回环录音"）。
///
/// 为什么不用普通的回环录音：普通的录的是默认扬声器里的全部声音。音箱关着时 Windows 把默认扬声器换成
/// 虚拟线 Reach speaker，而手机麦克风的声音也是遥控器放进 Reach speaker 的——录下来传给手机，
/// 手机就听到自己麦克风的声音。按进程录、把遥控器自己排除掉，电脑声音照样传，手机麦克风的声音不会绕回去。
///
/// 格式固定 48kHz 立体声 32 位浮点（Windows 帮着转换），正好是传给手机用的格式。
/// 用法和 NAudio 的 WasapiLoopbackCapture 一样（IWaveIn）。
/// </summary>
sealed class ProcessLoopback : IWaveIn
{
    const int Rate = 48000, Channels = 2;

    readonly IAudioClient client;
    readonly IAudioCaptureClient captureClient;
    readonly AutoResetEvent ready = new(false);
    Thread? thread;
    volatile bool stopping;

    public WaveFormat WaveFormat { get; set; } = WaveFormat.CreateIeeeFloatWaveFormat(Rate, Channels);
    public event EventHandler<WaveInEventArgs>? DataAvailable;
    public event EventHandler<StoppedEventArgs>? RecordingStopped;

    /// <summary>排除 excludePid 这个进程（和它启动的子进程）放的声音；Windows 不支持时抛异常</summary>
    public ProcessLoopback(int excludePid)
    {
        client = Activate(excludePid);
        var fmt = new WaveFormatNative
        {
            wFormatTag = 3, // IEEE float
            nChannels = Channels,
            nSamplesPerSec = Rate,
            nAvgBytesPerSec = Rate * Channels * 4,
            nBlockAlign = Channels * 4,
            wBitsPerSample = 32,
            cbSize = 0,
        };
        const uint Loopback = 0x00020000, EventCallback = 0x00040000, AutoConvert = 0x80000000, SrcDefaultQuality = 0x08000000;
        client.Initialize(0, Loopback | EventCallback | AutoConvert | SrcDefaultQuality, 2_000_000 /* 200 毫秒 */, 0, ref fmt, IntPtr.Zero);
        client.SetEventHandle(ready.SafeWaitHandle.DangerousGetHandle());
        var iid = typeof(IAudioCaptureClient).GUID;
        client.GetService(ref iid, out var svc);
        captureClient = (IAudioCaptureClient)svc;
    }

    static IAudioClient Activate(int pid)
    {
        var p = new ActivationParams { ActivationType = 1 /* 按进程回环 */, TargetProcessId = (uint)pid, ProcessLoopbackMode = 1 /* 排除这个进程 */ };
        int size = Marshal.SizeOf<ActivationParams>();
        IntPtr paramPtr = Marshal.AllocHGlobal(size);
        IntPtr variant = Marshal.AllocHGlobal(Marshal.SizeOf<BlobVariant>());
        try
        {
            Marshal.StructureToPtr(p, paramPtr, false);
            Marshal.StructureToPtr(new BlobVariant { vt = 65 /* VT_BLOB */, cbSize = (uint)size, pBlobData = paramPtr }, variant, false);
            var done = new Completion();
            ActivateAudioInterfaceAsync("VAD\\Process_Loopback", typeof(IAudioClient).GUID, variant, done, out _);
            if (!done.Finished.Wait(5000)) throw new TimeoutException("Windows 5 秒没回应");
            done.Operation!.GetActivateResult(out int hr, out var iface);
            Marshal.ThrowExceptionForHR(hr);
            return (IAudioClient)iface;
        }
        finally
        {
            Marshal.FreeHGlobal(variant);
            Marshal.FreeHGlobal(paramPtr);
        }
    }

    public void StartRecording()
    {
        stopping = false;
        client.Start();
        thread = new Thread(Loop) { IsBackground = true, Name = "ProcessLoopback", Priority = ThreadPriority.AboveNormal };
        thread.Start();
    }

    void Loop()
    {
        Exception? error = null;
        var bytes = new byte[Rate * Channels * 4 / 5]; // 200 毫秒
        try
        {
            while (!stopping)
            {
                ready.WaitOne(100);
                while (!stopping)
                {
                    captureClient.GetNextPacketSize(out uint next);
                    if (next == 0) break;
                    captureClient.GetBuffer(out IntPtr data, out uint frames, out uint flags, out _, out _);
                    int n = (int)frames * Channels * 4;
                    if (n > bytes.Length) bytes = new byte[n];
                    if ((flags & 0x2) != 0) Array.Clear(bytes, 0, n); // 这一段是静音
                    else Marshal.Copy(data, bytes, 0, n);
                    captureClient.ReleaseBuffer(frames);
                    DataAvailable?.Invoke(this, new WaveInEventArgs(bytes, n));
                }
            }
        }
        catch (Exception e) { error = e; }
        try { client.Stop(); } catch { }
        RecordingStopped?.Invoke(this, new StoppedEventArgs(error));
    }

    public void StopRecording()
    {
        stopping = true;
        ready.Set();
        thread?.Join(1000);
    }

    public void Dispose()
    {
        StopRecording();
        try { Marshal.ReleaseComObject(captureClient); } catch { }
        try { Marshal.ReleaseComObject(client); } catch { }
        ready.Dispose();
    }

    // ---- Windows 接口 ----

    [DllImport("Mmdevapi.dll", ExactSpelling = true, PreserveSig = false)]
    static extern void ActivateAudioInterfaceAsync(
        [MarshalAs(UnmanagedType.LPWStr)] string deviceInterfacePath,
        [MarshalAs(UnmanagedType.LPStruct)] Guid riid,
        IntPtr activationParams,
        IActivateAudioInterfaceCompletionHandler completionHandler,
        out IActivateAudioInterfaceAsyncOperation activationOperation);

    [StructLayout(LayoutKind.Sequential)]
    struct ActivationParams
    {
        public int ActivationType;
        public uint TargetProcessId;
        public int ProcessLoopbackMode;
    }

    /// <summary>PROPVARIANT 里装一个 BLOB（64 位下 16 字节头 + 指针）</summary>
    [StructLayout(LayoutKind.Sequential)]
    struct BlobVariant
    {
        public ushort vt;
        public ushort r1, r2, r3;
        public uint cbSize;
        public IntPtr pBlobData;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    struct WaveFormatNative
    {
        public ushort wFormatTag;
        public ushort nChannels;
        public uint nSamplesPerSec;
        public uint nAvgBytesPerSec;
        public ushort nBlockAlign;
        public ushort wBitsPerSample;
        public ushort cbSize;
    }

    sealed class Completion : IActivateAudioInterfaceCompletionHandler, IAgileObject
    {
        public readonly ManualResetEventSlim Finished = new(false);
        public IActivateAudioInterfaceAsyncOperation? Operation;

        public void ActivateCompleted(IActivateAudioInterfaceAsyncOperation op)
        {
            Operation = op;
            Finished.Set();
        }
    }

    [ComImport, Guid("41D949AB-9862-444A-80F6-C261334DA5EB"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IActivateAudioInterfaceCompletionHandler
    {
        void ActivateCompleted(IActivateAudioInterfaceAsyncOperation op);
    }

    [ComImport, Guid("72A22D78-CDE4-431D-B8CC-843A71199B6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IActivateAudioInterfaceAsyncOperation
    {
        void GetActivateResult(out int activateResult, [MarshalAs(UnmanagedType.IUnknown)] out object activatedInterface);
    }

    [ComImport, Guid("94ea2b94-e9cc-49e0-c0ff-ee64ca8f5b90"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAgileObject { }

    [ComImport, Guid("1CB9AD4C-DBFA-4c32-B178-C2F568A703B2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioClient
    {
        void Initialize(int shareMode, uint streamFlags, long bufferDuration, long periodicity, ref WaveFormatNative format, IntPtr sessionGuid);
        void GetBufferSize(out uint frames);
        void GetStreamLatency(out long latency);
        void GetCurrentPadding(out uint frames);
        void IsFormatSupported();
        void GetMixFormat();
        void GetDevicePeriod();
        void Start();
        void Stop();
        void Reset();
        void SetEventHandle(IntPtr handle);
        void GetService(ref Guid iid, [MarshalAs(UnmanagedType.IUnknown)] out object service);
    }

    [ComImport, Guid("C8ADBD64-E71E-48a0-A4DE-185C395CD317"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioCaptureClient
    {
        void GetBuffer(out IntPtr data, out uint frames, out uint flags, out ulong devicePosition, out ulong qpcPosition);
        void ReleaseBuffer(uint frames);
        void GetNextPacketSize(out uint frames);
    }
}
