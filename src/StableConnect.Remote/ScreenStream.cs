using System.Diagnostics;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using SIPSorcery.Net;
using SIPSorceryMedia.Abstractions;

namespace StableConnect.Remote;

/// <summary>
/// 实时看屏幕 + 操作电脑。
///
/// 流程：
///   1. 手机用 WebRTC 生成一个请求（offer，里面有"收视频"和一条"操作数据通道"），带着令牌 POST 到 /api/stream/offer；
///   2. 这里创建 WebRTC 连接，回一个答复（answer）；
///   3. 连接建立后：
///        - 看虚拟屏幕：先把虚拟屏幕开好、调成手机要的分辨率，再用 gfxcapture 抓这块屏；
///        - 看电脑主屏：用 ddagrab 抓主屏；
///      h264_nvenc 用显卡压缩成 H.264，从 FFmpeg 的标准输出流出来，切成一帧一帧发给手机；
///   4. 手机的触摸 / 鼠标 / 键盘操作从数据通道过来，交给 InputInjector；
///      手机要换分辨率（比如手机转成横屏）也走数据通道：{"t":"res","w":2556,"h":1179}，
///      这里换好分辨率后重启 FFmpeg，视频不断线。
///
/// 同一时间只允许一个人看；新的连接进来会关掉旧的。
/// 网络端口只开在 Tailscale 地址上（和遥控器本身一样），视频和操作都经过 WebRTC 自带的加密（DTLS）。
/// </summary>
public static class ScreenStream
{
    /// <summary>
    /// Virtual=true 时看虚拟屏幕（Width×Height），否则看电脑主屏（Width/Height 为 0 = 保持原样）。
    /// Scale 是 Windows 缩放百分比：虚拟屏幕 0 = 自动（系统推荐值），主屏 0 = 保持原样。
    /// Solo = 只用虚拟屏：看的时候暂时关掉其他显示器，所有窗口都会挪到虚拟屏幕上。
    /// </summary>
    public sealed record Options(int Fps, int Mbps, bool Virtual, int Width, int Height, int Scale, bool Solo);

    static readonly object Gate = new();
    static Session? current;

    public static async Task<string> StartAsync(string offerSdp, IPAddress? bindIp, Options options, Action<string> log)
    {
        var ffmpeg = FindFfmpeg() ?? throw new InvalidOperationException("找不到 tools\\ffmpeg\\ffmpeg.exe");
        if (options.Virtual && !VirtualDisplay.IsInstalled)
            throw new InvalidOperationException("电脑上没装虚拟屏幕驱动，请先运行 tools\\VirtualDisplay\\install.ps1");
        var session = new Session(bindIp, options, ffmpeg, log);
        Session? old;
        lock (Gate) { old = current; current = session; }
        old?.Close("有新的连接");
        try
        {
            return await session.AnswerAsync(offerSdp);
        }
        catch
        {
            Stop(session);
            throw;
        }
    }

    public static void StopAll()
    {
        Session? s;
        lock (Gate) { s = current; current = null; }
        s?.Close("手机要求停止");
    }

    static void Stop(Session s)
    {
        lock (Gate) { if (current == s) current = null; }
        s.Close("出错");
    }

    static string? FindFfmpeg()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
        {
            var file = Path.Combine(dir.FullName, "tools", "ffmpeg", "ffmpeg.exe");
            if (File.Exists(file)) return file;
        }
        return null;
    }

    sealed class Session
    {
        readonly RTCPeerConnection pc;
        readonly Options options;
        readonly string ffmpegPath;
        readonly Action<string> log;
        readonly SemaphoreSlim captureGate = new(1, 1);
        RTCDataChannel? channel;
        InputInjector? input;
        Process? ffmpeg;
        Task? pump;
        (int W, int H, int Scale, bool Solo) wanted; // 手机最新要的分辨率、缩放、要不要只用虚拟屏
        bool soloApplied;
        VirtualDisplay.Screen? screen;    // 正在看的屏幕
        int started, closed;

        public Session(IPAddress? bindIp, Options options, string ffmpegPath, Action<string> log)
        {
            this.options = options;
            this.ffmpegPath = ffmpegPath;
            this.log = log;
            wanted = (options.Width, options.Height, options.Scale, options.Solo);

            pc = new RTCPeerConnection(new RTCConfiguration
            {
                // 只在 Tailscale 地址上收发（没有 Tailscale 时退回本机，只能在电脑上自己测试）
                X_BindAddress = bindIp ?? IPAddress.Loopback,
                X_UseRtpFeedbackProfile = true,
            });

            // H.264 Constrained Baseline：iPhone 和各种浏览器都能用硬件解码
            var h264 = new VideoFormat(VideoCodecsEnum.H264, 96, 90000,
                "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f");
            pc.addTrack(new MediaStreamTrack(h264, MediaStreamStatusEnum.SendOnly));

            pc.ondatachannel += dc =>
            {
                channel = dc;
                dc.onmessage += (_, _, data) => OnMessage(Encoding.UTF8.GetString(data));
                dc.onopen += () => SendScreenInfo();
            };

            pc.onconnectionstatechange += state =>
            {
                log($"看屏幕：连接状态 {state}");
                if (state == RTCPeerConnectionState.connected)
                {
                    if (Interlocked.Exchange(ref started, 1) == 0) _ = Task.Run(() => RestartCaptureAsync(first: true));
                }
                else if (state is RTCPeerConnectionState.failed or RTCPeerConnectionState.closed or RTCPeerConnectionState.disconnected)
                    Close("连接断开");
            };
        }

        public async Task<string> AnswerAsync(string offerSdp)
        {
            var result = pc.setRemoteDescription(new RTCSessionDescriptionInit { type = RTCSdpType.offer, sdp = offerSdp });
            if (result != SetDescriptionResultEnum.OK)
                throw new InvalidOperationException("手机发来的 WebRTC 请求无法处理：" + result);

            var answer = pc.createAnswer(null);
            await pc.setLocalDescription(answer);
            return pc.localDescription.sdp.ToString();
        }

        void OnMessage(string json)
        {
            if (closed != 0) return;
            if (json.Contains("\"res\""))
            {
                try
                {
                    using var doc = JsonDocument.Parse(json);
                    var m = doc.RootElement;
                    if (m.GetProperty("t").GetString() == "res")
                    {
                        lock (this)
                        {
                            int w = m.TryGetProperty("w", out var pw) ? pw.GetInt32() : wanted.W;
                            int h = m.TryGetProperty("h", out var ph) ? ph.GetInt32() : wanted.H;
                            int scale = m.TryGetProperty("scale", out var ps) ? ps.GetInt32() : wanted.Scale;
                            bool solo = m.TryGetProperty("solo", out var po) ? po.GetBoolean() : wanted.Solo;
                            if (options.Virtual) (w, h) = VirtualDisplay.Normalize(w, h);
                            else if (w <= 0 || h <= 0) (w, h) = (0, 0);
                            wanted = (w, h, Math.Max(0, scale), solo);
                        }
                        _ = Task.Run(() => RestartCaptureAsync(first: false));
                        return;
                    }
                }
                catch (Exception e) when (e is JsonException or KeyNotFoundException or InvalidOperationException) { return; }
            }
            input?.Handle(json);
        }

        /// <summary>（重新）准备屏幕并启动 FFmpeg。连续几次换分辨率时只做最后一次</summary>
        async Task RestartCaptureAsync(bool first)
        {
            await captureGate.WaitAsync();
            try
            {
                if (closed != 0) return;
                (int W, int H, int Scale, bool Solo) target;
                lock (this) target = wanted;
                var size = options.Virtual ? (target.W, target.H) : MainDisplay.Resolve(target.W, target.H);
                bool soloSame = !options.Virtual || target.Solo == soloApplied;

                // 只改缩放、分辨率没变：不用重启抓屏（画面尺寸不变，桌面内容会自己重新排版）
                if (!first && screen != null && ffmpeg != null && soloSame && screen.Width == size.Item1 && screen.Height == size.Item2)
                {
                    if (options.Virtual) SetVirtualScale(screen, target.Scale);
                    else screen = MainDisplay.Apply(target.W, target.H, target.Scale, log);
                    SendScreenInfo();
                    return;
                }

                Send(new { t = "status", msg = $"正在准备 {size.Item1}×{size.Item2} 的{(options.Virtual ? "虚拟屏幕" : "主屏")}…" });
                await StopFfmpegAsync();
                if (closed != 0) return;

                if (options.Virtual)
                {
                    screen = await VirtualDisplay.EnsureAsync(target.W, target.H, log,
                        progress: msg => Send(new { t = "status", msg }));
                    screen = await ApplySoloAsync(screen, target.Solo);
                    SetVirtualScale(screen, target.Scale);
                }
                else
                {
                    screen = MainDisplay.Apply(target.W, target.H, target.Scale, log);
                    await Task.Delay(500); // 刚换完分辨率，等显卡切好再开始抓
                }
                if (closed != 0) return;

                if (input == null) input = new InputInjector(screen, log);
                else input.SetTarget(screen);

                StartFfmpeg(screen);
                SendScreenInfo();
            }
            catch (Exception e)
            {
                log("看屏幕：" + e.Message);
                Send(new { t = "error", msg = e.Message });
                if (first) Close("准备屏幕失败");
            }
            finally { captureGate.Release(); }
        }

        void SendScreenInfo()
        {
            var s = screen;
            if (s == null) return;
            // scales：这块屏能选的缩放档位（Windows 按屏幕大小限制，比如手机形状的虚拟屏幕最多 175%）
            var info = DisplayScale.Get(s.DeviceName);
            Send(new { t = "screen", w = s.Width, h = s.Height, @virtual = options.Virtual, scale = info?.Current ?? 0, scales = info?.Allowed ?? [] });
        }

        /// <summary>
        /// 只用虚拟屏：关掉 / 开回其他显示器。显示器一变，虚拟屏幕的位置和句柄也会变，所以重新找一次
        /// </summary>
        async Task<VirtualDisplay.Screen> ApplySoloAsync(VirtualDisplay.Screen s, bool solo)
        {
            bool changed;
            if (solo)
            {
                var r = DisplayTopology.Solo(s.DeviceName, log);
                changed = r == DisplayTopology.SoloResult.Switched;
                if (r == DisplayTopology.SoloResult.Failed) Send(new { t = "error", msg = "没能关掉其他显示器，先照常看虚拟屏幕" });
            }
            else
            {
                changed = DisplayTopology.IsSolo;
                DisplayTopology.RestoreNow(log);
            }
            soloApplied = solo && DisplayTopology.IsSolo;
            if (!changed) return s;

            // 等系统切换好（最多约 3 秒）：只用虚拟屏时它会被挪到 (0,0) 成为主屏
            await Task.Delay(450);
            for (int i = 0; i < 18; i++)
            {
                var now = VirtualDisplay.Find();
                if (now != null && (!soloApplied || (now.X == 0 && now.Y == 0)))
                {
                    await Task.Delay(300);
                    return VirtualDisplay.Find() ?? now;
                }
                await Task.Delay(150);
            }
            return VirtualDisplay.Find() ?? s;
        }

        /// <summary>虚拟屏幕的缩放：0 = 系统推荐值</summary>
        void SetVirtualScale(VirtualDisplay.Screen s, int scale)
        {
            var info = DisplayScale.Get(s.DeviceName);
            if (info == null) return;
            int target = scale > 0 ? scale : info.Recommended;
            if (info.Current == target) return;
            var done = DisplayScale.Set(s.DeviceName, target);
            log(done != null ? $"虚拟屏幕：缩放 {done}%" : "虚拟屏幕：改缩放失败");
        }

        void Send(object message)
        {
            try
            {
                var dc = channel;
                if (dc != null && dc.readyState == RTCDataChannelState.open) dc.send(JsonSerializer.Serialize(message));
            }
            catch { }
        }

        void StartFfmpeg(VirtualDisplay.Screen s)
        {
            var o = options;
            int kbps = o.Mbps * 1000;
            // 抓屏：
            //   gfxcapture  Windows 新的抓屏接口，按显示器句柄抓指定的那块屏（用于虚拟屏幕）；
            //               输出尺寸固定成屏幕尺寸，万一刚换完分辨率系统还没完全切好，也不会卡在旧尺寸
            //   ddagrab     桌面复制接口，抓主屏（第一版就用它，很稳）
            // 两种方式画面都一直留在显卡里（不经过 CPU）。
            // 编码参数：
            //   h264_nvenc     NVIDIA 显卡硬件编码；p1 + ull + zerolatency = 最低延迟
            //   baseline/bf 0  不用 B 帧，手机收到一帧就能马上显示
            //   cbr + bufsize  码率稳定，单帧不会突然变得特别大
            //   g              每 2 秒一个完整画面（关键帧），丢包后最多 2 秒自动恢复
            //   aud 1          每帧前加分隔符，方便这里把数据切成一帧一帧
            string capture = o.Virtual
                ? $"gfxcapture=hmonitor={s.HMonitor.ToInt64()}:max_framerate={o.Fps}:capture_cursor=1:width={s.Width}:height={s.Height}:resize_mode=scale"
                : $"ddagrab=output_idx=0:framerate={o.Fps}:draw_mouse=1";
            var args = string.Join(' ',
                "-hide_banner -loglevel error -nostats",
                $"-filter_complex \"{capture}\"",
                "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -profile:v baseline -bf 0",
                $"-rc cbr -b:v {kbps}k -maxrate {kbps}k -bufsize {kbps / o.Fps * 2}k",
                $"-g {o.Fps * 2} -forced-idr 1 -aud 1",
                "-f h264 -");

            var p = new Process
            {
                StartInfo = new ProcessStartInfo(ffmpegPath, args)
                {
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                },
                EnableRaisingEvents = true,
            };
            p.ErrorDataReceived += (_, e) => { if (!string.IsNullOrWhiteSpace(e.Data)) log("FFmpeg：" + e.Data); };
            p.Exited += (_, _) => { if (closed == 0 && ffmpeg == p) Close($"FFmpeg 意外退出（{SafeExitCode(p)}）"); };
            p.Start();
            ChildProcessGuard.Add(p);
            p.BeginErrorReadLine();
            ffmpeg = p;
            log($"看屏幕：开始（{(o.Virtual ? "虚拟屏幕" : "主屏")} {s.Width}×{s.Height}，{o.Fps} 帧/秒，{o.Mbps} Mbps{(!o.Virtual ? "" : soloApplied ? "，只用虚拟屏" : wanted.Solo ? "，没能关掉其他显示器" : "，手机没要求只用虚拟屏")}）");

            var stdout = p.StandardOutput.BaseStream;
            pump = Task.Run(() => PumpFrames(stdout));
        }

        async Task StopFfmpegAsync()
        {
            var p = ffmpeg;
            ffmpeg = null;
            if (p == null) return;
            try { if (!p.HasExited) p.Kill(); } catch { }
            if (pump != null) await Task.WhenAny(pump, Task.Delay(3000));
            pump = null;
        }

        static string SafeExitCode(Process p) { try { return p.ExitCode.ToString(); } catch { return "?"; } }

        /// <summary>
        /// FFmpeg 输出的是连续的 H.264 数据（Annex B 格式：每个单元前面有 00 00 01 起始码）。
        /// 每帧以"帧分隔符"（AUD，类型 9）开头；看到下一个分隔符，就说明上一帧完整了，把它发出去。
        /// </summary>
        void PumpFrames(Stream stdout)
        {
            uint duration = (uint)(90000 / options.Fps);
            var buf = new byte[1 << 20];
            var frame = new MemoryStream(1 << 20);
            int len = 0;
            long frames = 0;
            try
            {
                while (closed == 0)
                {
                    if (len == buf.Length) Array.Resize(ref buf, buf.Length * 2);
                    int n = stdout.Read(buf, len, buf.Length - len);
                    if (n <= 0) break;
                    len += n;

                    // 找出缓冲区里所有完整的 NAL 单元（两个起始码之间的部分）
                    int start = FindStartCode(buf, 0, len, out int scLen);
                    if (start < 0) { continue; }
                    while (true)
                    {
                        int next = FindStartCode(buf, start + scLen, len, out int nextScLen);
                        if (next < 0) break;
                        int nalType = buf[start + scLen] & 0x1F;
                        if (nalType == 9)
                        {
                            // 新的一帧开始了：把攒好的上一帧发出去
                            if (frame.Length > 0)
                            {
                                pc.SendVideo(duration, frame.ToArray());
                                frame.SetLength(0);
                                frames++;
                            }
                        }
                        else
                        {
                            frame.Write(buf, start, next - start);
                        }
                        start = next;
                        scLen = nextScLen;
                    }
                    // 把没处理完的部分挪到缓冲区开头
                    Buffer.BlockCopy(buf, start, buf, 0, len - start);
                    len -= start;
                }
            }
            catch (Exception e) when (closed != 0 || e is ObjectDisposedException or IOException)
            {
            }
            catch (Exception e)
            {
                log("看屏幕：发送出错 " + e.Message);
            }
            log($"看屏幕：这一段共发送 {frames} 帧");
        }

        static int FindStartCode(byte[] b, int from, int to, out int scLen)
        {
            for (int i = from; i + 2 < to; i++)
            {
                if (b[i] == 0 && b[i + 1] == 0)
                {
                    if (b[i + 2] == 1) { scLen = 3; return i; }
                    if (b[i + 2] == 0 && i + 3 < to && b[i + 3] == 1) { scLen = 4; return i; }
                }
            }
            scLen = 0;
            return -1;
        }

        public void Close(string reason)
        {
            if (Interlocked.Exchange(ref closed, 1) != 0) return;
            log($"看屏幕：结束（{reason}）");
            var p = ffmpeg;
            ffmpeg = null;
            try { if (p is { HasExited: false }) p.Kill(); } catch { }
            try { input?.Dispose(); } catch { }
            try { pc.close(); } catch { }
            lock (Gate) { if (current == this) current = null; }
            // 虚拟屏幕过半分钟再关：手机切到后台再回来、或者换画质重连时，不用重新开屏
            if (options.Virtual)
            {
                // 关掉的显示器 5 秒后开回来（这几秒内重连就接着用）；虚拟屏幕半分钟后再关
                DisplayTopology.ScheduleRestore(TimeSpan.FromSeconds(5), log);
                VirtualDisplay.ScheduleOff(TimeSpan.FromSeconds(30), log);
            }
            // 主屏改过分辨率/缩放的话，过几秒改回原样（这几秒内重连就接着用，不来回切）
            else MainDisplay.ScheduleRestore(TimeSpan.FromSeconds(5), log);
        }
    }
}

/// <summary>
/// 把 FFmpeg 放进一个 Windows "作业对象"：遥控器程序一退出（哪怕是被强行关掉），
/// 系统会自动结束 FFmpeg，不会留下一个还在抓屏的后台进程。
/// </summary>
static class ChildProcessGuard
{
    static readonly IntPtr Job = CreateJob();

    public static void Add(Process p)
    {
        if (Job != IntPtr.Zero) AssignProcessToJobObject(Job, p.Handle);
    }

    static IntPtr CreateJob()
    {
        var job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero) return IntPtr.Zero;
        var info = new JOBOBJECT_EXTENDED_LIMIT_INFORMATION();
        info.BasicLimitInformation.LimitFlags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        int size = Marshal.SizeOf(info);
        var ptr = Marshal.AllocHGlobal(size);
        try
        {
            Marshal.StructureToPtr(info, ptr, false);
            SetInformationJobObject(job, 9 /* JobObjectExtendedLimitInformation */, ptr, (uint)size);
        }
        finally { Marshal.FreeHGlobal(ptr); }
        return job;
    }

    [DllImport("kernel32", CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr attributes, string? name);
    [DllImport("kernel32")] static extern bool SetInformationJobObject(IntPtr job, int infoClass, IntPtr info, uint length);
    [DllImport("kernel32")] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_BASIC_LIMIT_INFORMATION
    {
        public long PerProcessUserTimeLimit, PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass, SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct IO_COUNTERS { public ulong R, W, O, RB, WB, OB; }

    [StructLayout(LayoutKind.Sequential)]
    struct JOBOBJECT_EXTENDED_LIMIT_INFORMATION
    {
        public JOBOBJECT_BASIC_LIMIT_INFORMATION BasicLimitInformation;
        public IO_COUNTERS IoInfo;
        public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed;
    }
}
