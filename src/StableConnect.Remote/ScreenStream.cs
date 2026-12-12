using System.Diagnostics;
using System.Net;
using System.Runtime.InteropServices;
using SIPSorcery.Net;
using SIPSorceryMedia.Abstractions;

namespace StableConnect.Remote;

/// <summary>
/// 实时看屏幕（第一版：只看，不能操作）。
///
/// 流程：
///   1. 手机（或网页）用 WebRTC 生成一个"我想收视频"的请求（offer），带着令牌 POST 到 /api/stream/offer；
///   2. 这里创建 WebRTC 连接，回一个答复（answer）；
///   3. 连接建立后启动 FFmpeg：ddagrab 用显卡抓屏，h264_nvenc 用显卡压缩成 H.264，
///      压缩结果从 FFmpeg 的标准输出流出来；
///   4. 这里把数据切成一帧一帧，通过 WebRTC 发给手机。
///
/// 同一时间只允许一个人看；新的连接进来会关掉旧的。
/// 网络端口只开在 Tailscale 地址上（和遥控器本身一样），视频经过 WebRTC 自带的加密（DTLS-SRTP）。
/// </summary>
public static class ScreenStream
{
    public sealed record Options(int Display, int Fps, int Mbps);

    static readonly object Gate = new();
    static Session? current;

    public static async Task<string> StartAsync(string offerSdp, IPAddress? bindIp, Options options, Action<string> log)
    {
        var ffmpeg = FindFfmpeg() ?? throw new InvalidOperationException("找不到 tools\\ffmpeg\\ffmpeg.exe");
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
        Process? ffmpeg;
        int closed;

        public Session(IPAddress? bindIp, Options options, string ffmpegPath, Action<string> log)
        {
            this.options = options;
            this.ffmpegPath = ffmpegPath;
            this.log = log;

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

            pc.onconnectionstatechange += state =>
            {
                log($"看屏幕：连接状态 {state}");
                if (state == RTCPeerConnectionState.connected) StartFfmpeg();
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

        void StartFfmpeg()
        {
            if (ffmpeg != null || closed != 0) return;
            var o = options;
            int kbps = o.Mbps * 1000;
            // 参数说明：
            //   ddagrab        Windows 桌面复制接口抓屏，画面一直留在显卡里（不经过 CPU）
            //   h264_nvenc     NVIDIA 显卡硬件编码；p1 + ull + zerolatency = 最低延迟
            //   baseline/bf 0  不用 B 帧，手机收到一帧就能马上显示
            //   cbr + bufsize  码率稳定，单帧不会突然变得特别大
            //   g              每 2 秒一个完整画面（关键帧），丢包后最多 2 秒自动恢复
            //   aud 1          每帧前加分隔符，方便这里把数据切成一帧一帧
            var args = string.Join(' ',
                "-hide_banner -loglevel error -nostats",
                $"-filter_complex \"ddagrab=output_idx={o.Display}:framerate={o.Fps}:draw_mouse=1\"",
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
            p.Exited += (_, _) => { if (closed == 0) Close($"FFmpeg 意外退出（{SafeExitCode(p)}）"); };
            p.Start();
            ChildProcessGuard.Add(p);
            p.BeginErrorReadLine();
            ffmpeg = p;
            log($"看屏幕：开始（显示器 {o.Display}，{o.Fps} 帧/秒，{o.Mbps} Mbps）");

            var stdout = p.StandardOutput.BaseStream;
            _ = Task.Run(() => PumpFrames(stdout));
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
            log($"看屏幕：共发送 {frames} 帧");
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
            try { if (ffmpeg is { HasExited: false }) ffmpeg.Kill(); } catch { }
            try { pc.close(); } catch { }
            lock (Gate) { if (current == this) current = null; }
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
