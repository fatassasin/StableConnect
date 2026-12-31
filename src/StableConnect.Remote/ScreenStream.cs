using System.Diagnostics;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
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
///   5. 手机每秒发一个心跳 {"t":"hb"}；4 秒收不到（App 在后台被划掉、手机锁屏）就马上结束，
///      窗口立刻放回原处、虚拟屏幕立刻关掉。手机自己退出时发 {"t":"bye"}，同样马上收拾。
///      手机还一直连着 /api/stream/alive：App 被划掉时系统马上断开它，1.5 秒内没心跳就收拾，不用等满 4 秒。
///   6. 手机切到后台（设置里选了保持一段时间）发 {"t":"pause","on":true}：只停抓屏，屏幕、窗口、声音都不动；
///      回来发 on=false 接着抓。手机真被系统挂起了就收不到心跳，照第 5 条收拾。
///
/// 同一时间只允许一个人看；新的连接进来会关掉旧的。
/// 网络端口只开在 Tailscale 地址上（和遥控器本身一样），视频和操作都经过 WebRTC 自带的加密（DTLS）。
/// </summary>
public static class ScreenStream
{

    /// <summary>
    /// Virtual=true 时看虚拟屏幕（Width×Height），否则看电脑主屏（Width/Height 为 0 = 保持原样）。
    /// Scale 是 Windows 缩放百分比：虚拟屏幕 0 = 自动（系统推荐值），主屏 0 = 保持原样。
    /// Solo = 看虚拟屏幕时把电脑上的窗口都挪过去（显示器都不动），停止后放回原处。
    /// Cursor = 画面里要不要带电脑的鼠标指针（手机用"模拟指针"时不带，免得看到两个指针）。
    /// </summary>
    /// Remember = 按线路记住画质（从这条线路上次稳定的那一档开始）。
    /// FastRecover = 每秒一个完整画面（默认 2 秒）：丢包把画面弄坏后恢复得更快，同样码率下画面稍糊一点。
    /// Fec = 纠错包多发百分之几的流量（0 = 不发；-1 = 自动，按丢包、延迟、线路、码率随时调；手机不支持 FlexFEC 时也不发）。
    /// Codec = "h264" 或 "h265"（手机不支持 H.265 时自动用 H.264）。
    /// Adapt = 网差时自动降低清晰度（false = 一直按选的码率发，不降也不记线路）。
    /// Primary = 看虚拟屏幕时把它设成主屏（任务栏、右下角系统菜单、贴边小工具跟过去），看完恢复。
    public sealed record Options(int Fps, int Mbps, bool Virtual, int Width, int Height, int Scale, bool Solo, bool Cursor = true,
        bool Remember = true, string Codec = "h264", bool FastRecover = false, int Fec = 0, bool Adapt = true,
        bool Primary = true, int Audio = 0, bool FixedFps = false, bool AutoTop = false, string? Device = null,
        bool MuteAll = false, bool PauseMusic = false); // MuteAll = 静音被控端：电脑一直不出声；PauseMusic = 进来时暂停电脑上在放的音乐。 Audio：0 = 不要声音，1 = 带声音、电脑声音开着，2 = 带声音、先不放电脑声音

    static readonly object Gate = new();
    static Session? current;
    static DateTime lastEnded; // 上一段连接什么时候断的（自己退出的不算：再进来就是重新进来）
    const int ReconnectSecs = 30; // 断了之后这么久内连上算同一次

    /// <summary>实时画面开着（正在用 Reach）</summary>
    public static bool Active { get { lock (Gate) return current != null; } }

    /// <param name="phoneIp">手机的地址（用来问 Tailscale 现在走的是直连还是中转）</param>
    public static async Task<string> StartAsync(string offerSdp, IPAddress? bindIp, IPAddress? phoneIp, Options options, Action<string> log)
    {
        var ffmpeg = FindFfmpeg() ?? throw new InvalidOperationException("找不到 tools\\ffmpeg\\ffmpeg.exe");
        if (options.Virtual && !VirtualDisplay.IsInstalled)
            throw new InvalidOperationException("电脑上没装虚拟屏幕驱动，请先运行 tools\\VirtualDisplay\\install.ps1");
        // 先收拾旧连接，再建新的：旧连接收拾时会定"半分钟后关虚拟屏幕"，新连接一建就开始准备屏幕、
        // 顺手取消这个定时。以前顺序反了（先建新的再收拾旧的），定时取消不掉，半分钟后虚拟屏幕被关、画面卡住
        //（App 重开或闪退后马上回到实时画面时就会这样）
        Session? old;
        bool fresh;
        lock (Gate)
        {
            old = current;
            current = null;
            fresh = old == null && DateTime.UtcNow - lastEnded > TimeSpan.FromSeconds(ReconnectSecs);
        }
        old?.Close("有新的连接");
        // 断一下又重连、换画质的不算重新进来：那时在放的可能是看着画面自己点开的
        if (options.PauseMusic && fresh) _ = Task.Run(() => MediaPause.PauseAsync(log));
        var session = new Session(bindIp, phoneIp, options, ffmpeg, log, offerSdp);
        lock (Gate) { old = current; current = session; }
        old?.Close("有新的连接"); // 极少见：两个连接同时进来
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

    /// <summary>
    /// 正在看的那块屏幕截一张图（JPEG，长边不超过 maxLong）。视频卡死时手机用它保底：
    /// 截图走普通网络连接（丢了会自动重传），再差的网也能一张张过来。没人在看返回 null
    /// </summary>
    public static byte[]? Snapshot(int maxLong, long quality)
    {
        VirtualDisplay.Screen? s;
        lock (Gate) s = current?.Screen;
        if (s == null) return null;
        return PcActions.ScreenshotJpeg(new System.Drawing.Rectangle(s.X, s.Y, s.Width, s.Height), maxLong, quality);
    }

    /// <summary>
    /// 手机快要看画面了（刚点进实时画面，还在准备连接）：先把虚拟屏幕开好、调好分辨率。
    /// 开虚拟屏幕要 3–4 秒，和手机准备连接同时做，画面能早出来几秒。没人来看的话 1 分钟后关掉
    /// </summary>
    /// <summary>
    /// "虚拟屏驱动常驻"（界面编辑器里的开关，存在 data\prefs-pc.json 的 vkeep）：打开时先把驱动开好，
    /// 再从桌面拿掉（电脑上看不出多一块屏）；之后第一次看画面只要"接回桌面"，不用等 3–5 秒开驱动。
    /// 遥控器启动时、改了这个开关时调用
    /// </summary>
    public static void KeepChanged(Action<string> log)
    {
        if (!VirtualDisplay.KeepOn) { VirtualDisplay.KeepOff(log); return; }
        if (!VirtualDisplay.IsInstalled || VirtualDisplay.DriverOn) return;
        lock (Gate) { if (current != null) return; }
        _ = Task.Run(async () =>
        {
            try
            {
                log("虚拟屏幕：常驻已打开，先把驱动开好");
                await VirtualDisplay.EnsureAsync(1920, 1080, log);
                lock (Gate) { if (current == null) VirtualDisplay.ScheduleOff(TimeSpan.Zero, log); }
            }
            catch (Exception e) { log("虚拟屏幕：常驻准备失败 " + e.Message); }
        });
    }

    /// <summary>遥控器启动时调用：没人看时虚拟屏幕被 Windows 放回桌面的话再拿掉（见 VirtualDisplay.WatchStray）</summary>
    public static void WatchStray(Action<string> log)
    {
        VirtualDisplay.WatchStray(() => { lock (Gate) return current != null; }, log);
    }

    public static void Warm(int width, int height, Action<string> log)
    {
        lock (Gate) { if (current != null) return; } // 已经在看了
        if (!VirtualDisplay.IsInstalled) return;
        _ = Task.Run(async () =>
        {
            try
            {
                await VirtualDisplay.EnsureAsync(width, height, log);
                lock (Gate) { if (current == null) VirtualDisplay.ScheduleOff(TimeSpan.FromMinutes(1), log); }
            }
            catch (Exception e) { log("虚拟屏幕：提前准备失败 " + e.Message); }
        });
    }

    /// <summary>这台设备存了设置：正看着的时候打开"自动暂停背景音乐"，马上暂停，不用退出重进</summary>
    public static void PauseMusicChanged(string? device, bool on, Action<string> log)
    {
        Session? s;
        lock (Gate) s = current;
        if (s == null || s.Device != device || s.PauseMusic == on) return;
        s.PauseMusic = on;
        if (on) _ = Task.Run(() => MediaPause.PauseAsync(log));
    }

    /// <param name="now">true = 窗口马上放回原处、虚拟屏幕马上关（手机退出实时画面）</param>
    public static void StopAll(bool now = false)
    {
        Session? s;
        lock (Gate) { s = current; current = null; }
        s?.Close(now ? "手机退出了实时画面" : "手机要求停止", now);
    }

    /// <summary>
    /// 手机的"在线"连接（/api/stream/alive）断了。App 被划掉时手机系统会马上断开它，比等心跳 4 秒快得多。
    /// 网络抖一下也可能断，所以再等 1.5 秒：这段时间还收到心跳（每秒一个）就说明 App 还活着，不收拾
    /// </summary>
    public static async Task AliveClosedAsync()
    {
        Session? s;
        lock (Gate) s = current;
        if (s == null) return;
        long since = Environment.TickCount64;
        await Task.Delay(1500);
        if (!s.SilentSince(since)) return;
        lock (Gate) { if (current != s) return; current = null; }
        s.Close("手机 App 被关掉了", now: true);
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
        string[]? monitorsSeen;                 // 上次准备屏幕时电脑接着哪些真显示器（断电 / 插拔后要重新设主屏、对准点击）
        int displayGen;                         // 显示设置一会儿变好几次：只处理最后一次
        EventHandler? displayChanged;
        readonly System.Threading.Timer speakerWatch; // 每 2 秒看一下电脑的默认扬声器换没换
        string? speakerId;
        RTCDataChannel? channel;
        InputInjector? input;
        Process? ffmpeg;
        Task? pump;
        (int W, int H, int Scale, bool Solo, bool Cursor) wanted; // 手机最新要的分辨率、缩放、要不要挪窗口、画不画鼠标
        bool soloApplied, cursorApplied = true;
        readonly Queue<DateTime> crashes = new(); // FFmpeg 意外退出的时间（短时间内太多次就不再重启）
        VirtualDisplay.Screen? screen;    // 正在看的屏幕
        public VirtualDisplay.Screen? Screen => screen;
        int started, closed;
        long lastSeen = Environment.TickCount64; // 最后一次收到手机消息的时间
        bool heartbeats;                        // 手机会发心跳（老版本 App 不发，就不按心跳判断）
        volatile bool paused;                   // 手机切到后台：画面暂停（抓屏停掉不耗流量），屏幕、窗口、声音都不动
        static readonly TimeSpan HeartbeatTimeout = TimeSpan.FromSeconds(4);
        const int FecSpare = 148; // 纠错包后面给加密留的空位（和视频库自己留的一样）

        // 网络：走哪条路、自动调画质
        readonly IPAddress? phoneIp;
        readonly StreamRate rate;
        readonly Task<NetPath.Info> firstPath;
        NetPath.Info path = NetPath.Unknown;
        int keyframeRequests;   // 手机说"画面坏了，要一张完整画面"的次数（只记下来看）
        string? phoneBgStat; // 手机在后台时最近一次报的情况（{"t":"bgstat",...}）
        string? phoneAudioStat; // 手机最近一次报的声音情况（{"t":"astat",...}）
        int levelChanges;
        int changing;           // 正在换画质
        readonly SendPacer pacer; // 视频包匀速发（不一口气倒出去，经过 Clash 时不会被挤掉）
        bool paced;
        readonly bool hevc;       // 这次用 H.265
        readonly TwccEstimator? twcc; // 逐包到达时间（手机不支持时是 null）
        FlexFecEncoder? fec;            // 纠错包（没选或手机不支持时是 null）
        FlexFecEncoder.RawSender? fecSender;
        readonly FecAuto? fecAuto;      // 纠错包"自动"档
        readonly VideoClock videoClock = new(); // 每一帧的时间标记
        readonly System.Diagnostics.Stopwatch connectedFor = System.Diagnostics.Stopwatch.StartNew();
        long framesSent, netInfoFrames, netInfoAt = Environment.TickCount64; // 实际发出的帧数（算每秒几帧报给手机）
        readonly Task<VirtualDisplay.Screen>? prepared; // 一收到请求就开始准备的虚拟屏幕（和建连接同时做）
        readonly bool audioTrack;  // 这次连接带声音（手机要了、请求里也有 Opus）
        PcAudio? audio;            // 正在录电脑的声音（手机上喇叭开着）
        PhoneMic? mic;             // 正在把手机的声音放进虚拟麦克风（手机上麦克风开着）
        public string? Device => options.Device;
        public bool PauseMusic;
        bool muteAll;                           // 静音被控端：喇叭开没开电脑都不出声
        bool speakerWanted, micWanted, pcMuteWanted; // pcMuteWanted：喇叭开着时电脑静音
        bool bgSilent;                          // 手机在后台、设置里关了"后台播放声音"：先不发电脑声音（电脑照旧静音，回来接着放）
        volatile bool fieldWatch; // 手机键盘开着：每隔一会儿把电脑上正在打字的输入框在哪告诉手机（手机按它把画面往上顶）
        int fieldWatchGen;
        volatile bool screenReady; // 第一次准备屏幕做完了（之前电脑的声音先不传，见 PcAudio.Hold）
        readonly object soundGate = new();

        public Session(IPAddress? bindIp, IPAddress? phoneIp, Options options, string ffmpegPath, Action<string> log, string offerSdp)
        {
            this.options = options;
            PauseMusic = options.PauseMusic;
            this.ffmpegPath = ffmpegPath;
            this.log = log;
            this.phoneIp = phoneIp;
            wanted = (options.Width, options.Height, options.Scale, options.Solo, options.Cursor);
            rate = new StreamRate(options.Mbps, options.Fps, options.FixedFps);
            pacer = new SendPacer(rate.Current.Kbps);
            firstPath = NetPath.LookupAsync(phoneIp);
            speakerWatch = new System.Threading.Timer(_ => WatchSpeaker(), null, 2000, 2000);
            if (options.Virtual)
            {
                displayChanged = (_, _) => OnDisplayChanged();
                Microsoft.Win32.SystemEvents.DisplaySettingsChanged += displayChanged;
            }
            // 虚拟屏幕现在就开始准备，不等连接建好（建连接时手机和电脑来回几趟，这段时间正好用来开屏）
            if (options.Virtual)
            {
                prepared = VirtualDisplay.EnsureAsync(options.Width, options.Height, log);
                prepared.ContinueWith(t => _ = t.Exception, TaskContinuationOptions.OnlyOnFaulted);
            }

            pc = new RTCPeerConnection(new RTCConfiguration
            {
                // 只在 Tailscale 地址上收发（没有 Tailscale 时退回本机，只能在电脑上自己测试）
                X_BindAddress = bindIp ?? IPAddress.Loopback,
                X_UseRtpFeedbackProfile = true,
            });

            // 视频格式：
            //   H.264 Constrained Baseline：iPhone 和各种浏览器都能用硬件解码，兼容最好；
            //   H.265：同样清晰省 30–40% 流量，iPhone 也是硬件解码。手机的请求里没有 H.265 就退回 H.264
            var offered = OfferedCodecs(offerSdp);
            var h265 = options.Codec == "h265" ? H265Format(offerSdp) : null;
            hevc = h265 != null;
            log($"看屏幕：手机支持 {string.Join("、", offered)}，用 {(hevc ? "H.265" : "H.264")}" +
                (options.Codec == "h265" && !hevc ? "（手机没提供 H.265）" : ""));
            var format = h265 ?? new VideoFormat(VideoCodecsEnum.H264, 96, 90000,
                "level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f");
            var track = new MediaStreamTrack(format, MediaStreamStatusEnum.SendOnly);
            // 逐包到达时间（TWCC）：每个视频包带一个 2 字节的编号，手机回报每个包几点收到，电脑据此提前发现网络在堵
            int twccId = TwccEstimator.FindExtId(offerSdp);
            if (twccId > 0)
            {
                track.HeaderExtensions[twccId] = new TransportWideCCExtension(twccId);
                twcc = new TwccEstimator(twccId);
                pacer.Sent = twcc.OnSent;
            }
            pc.addTrack(track);
            // 声音：手机要了而且请求里有 Opus 才加（老版本 App 不要声音，照旧只有画面）
            // 两个方向都开：电脑的声音 → 手机（喇叭），手机的麦克风 → 电脑。真的发不发由手机上的两个按钮决定（数据通道里说）
            if (options.Audio > 0 && OpusPayloadType(offerSdp) is int opusPt)
            {
                var opus = new AudioFormat(AudioCodecsEnum.OPUS, opusPt, 48000, 2, "minptime=10;useinbandfec=1");
                pc.addTrack(new MediaStreamTrack(opus, MediaStreamStatusEnum.SendRecv));
                audioTrack = true;
                speakerWanted = options.Audio == 1;
                pc.OnRtpPacketReceived += (_, media, packet) =>
                {
                    if (media == SDPMediaTypesEnum.audio) mic?.Push(packet.Payload);
                };
            }
            else if (options.Audio > 0) log("看屏幕：手机要声音，但请求里没有 Opus，这次只传画面");
            muteAll = options.MuteAll;
            if (options.Fec < 0) fecAuto = new FecAuto(start: 15); // 自动档先发 15%，几秒后按网络情况调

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
                    // 加密协商完了才装得上匀速发包
                    if (!paced && pc.VideoStream != null)
                    {
                        paced = pacer.Attach(pc.VideoStream);
                        if (!paced) log("看屏幕：没法让视频包匀速发（视频库变了？），照旧一次发出去");
                        if (twcc != null && !twcc.Attach(pc.VideoStream, pc.PrimaryStream))
                            log("看屏幕：读不了手机的逐包到达时间（视频库变了？），只按丢包和延迟调画质");
                        if (fec != null)
                        {
                            fecSender = paced ? FlexFecEncoder.RawSender.Create(pc.VideoStream) : null;
                            if (fecSender == null) log("看屏幕：纠错包发不出去（视频库变了？），这次不发");
                        }
                    }
                    if (Interlocked.Exchange(ref started, 1) == 0)
                    {
                        _ = Task.Run(() => RestartCaptureAsync(first: true));
                        ApplySound();
                    }
                }
                else if (state is RTCPeerConnectionState.failed or RTCPeerConnectionState.closed or RTCPeerConnectionState.disconnected)
                    Close("连接断开");
            };

            // 手机大约每秒报一次收到了多少、丢了多少；丢的包库会自己补发（手机发 NACK 时）。
            // 手机也有声音通道时，它的报告常常挂在"声音"名下（库按报告发出人的编号分），
            // 所以这里不看库分到哪条，只认报告里写着画面编号的那几条
            pc.OnReceiveReport += (_, media, report) =>
            {
                uint mine = pc.VideoStream?.LocalTrack?.Ssrc ?? pc.VideoRtcpSession?.Ssrc ?? 0;
                bool video = media == SDPMediaTypesEnum.video;
                var samples = report.ReceiverReport?.ReceptionReports ?? report.SenderReport?.ReceptionReports;
                if (samples is { Count: > 0 })
                {
                    var s = samples.FirstOrDefault(r => r.SSRC == mine) ?? (video && mine == 0 ? samples[0] : null);
                    if (s != null) rate.OnReport(s.PacketsLost, s.ExtendedHighestSequenceNumber);
                }
                foreach (var fb in report.FeedbackMessages ?? [])
                {
                    bool aboutVideo = fb.MediaSSRC == mine || (fb.MediaSSRC == 0 && (video || fb.FeedbackSSRCs?.Contains(mine) == true));
                    if (!aboutVideo) continue;
                    if (fb.Header.PacketType == RTCPReportTypesEnum.RTPFB && fb.Header.FeedbackMessageType == RTCPFeedbackTypesEnum.NACK)
                        fecAuto?.OnNack(fb.LostSequenceNumbers);
                    if (fb.Header.PayloadFeedbackMessageType is PSFBFeedbackTypesEnum.PLI or PSFBFeedbackTypesEnum.FIR)
                        Interlocked.Increment(ref keyframeRequests);
                }
            };

            _ = WatchHeartbeatAsync();
            _ = WatchPathAsync();
        }

        /// 手机 4 秒没动静（App 被划掉、锁屏、断网）：马上结束，不等 WebRTC 自己发现（要二十多秒）。
        /// 同一个循环里每秒看一次网络、该换档就换，每 2 秒把网络情况告诉手机
        async Task WatchHeartbeatAsync()
        {
            int tick = 0;
            while (closed == 0)
            {
                await Task.Delay(1000);
                if (heartbeats && Environment.TickCount64 - Interlocked.Read(ref lastSeen) > HeartbeatTimeout.TotalMilliseconds)
                {
                    Close("手机没有响应（App 可能被关掉了）", now: true);
                    return;
                }
                if (ffmpeg == null || changing != 0) continue; // 还没开始发 / 正在换分辨率或画质
                int step = rate.Tick(pc.VideoRtcpSession?.RoundTripTime ?? TimeSpan.Zero, twcc?.Read() ?? default);
                if (!options.Adapt) step = 0; // 手机关了"网差时自动降低清晰度"：一直按选的码率发
                if (fecAuto != null && fec != null && fecSender != null && pc.VideoStream is { } vs
                    && fecAuto.Tick(fec.SeenMedia, rate.RttMs, path.IsRelay, rate.Current.Kbps))
                {
                    fec.Overhead = fecAuto.Percent / 100.0;
                    log($"看屏幕：纠错包自动调到 {(fecAuto.Percent == 0 ? "不发" : $"+{fecAuto.Percent}%")}（{fecAuto.Why}）");
                    SendNetInfo();
                }
                if (step != 0 && Interlocked.Exchange(ref changing, 1) == 0)
                    _ = Task.Run(async () =>
                    {
                        try { await ChangeLevelAsync(step); }
                        finally { Interlocked.Exchange(ref changing, 0); }
                    });
                if (++tick % 2 == 0) SendNetInfo();
            }
        }

        /// 每 5 秒问一次 Tailscale 走的是哪条路（刚开始常常先走中转，过几秒才打通直连）
        async Task WatchPathAsync()
        {
            var info = await firstPath;
            while (closed == 0)
            {
                if (info.Kind != path.Kind || info.Text != path.Text)
                {
                    bool improved = path.IsRelay && !info.IsRelay && info.Kind != "unknown";
                    path = info;
                    log($"看屏幕：线路 {info.Text}");
                    if (improved) rate.PathImproved();
                    SendNetInfo();
                }
                await Task.Delay(5000);
                if (closed != 0) return;
                info = await NetPath.LookupAsync(phoneIp);
            }
        }

        void SendNetInfo()
        {
            var level = rate.Current;
            // 电脑实际每秒发出几帧：画面不动时虚拟屏幕不出新帧（0 帧是正常的），手机靠它分辨"没东西发"和"发了没收到"
            long nowMs = Environment.TickCount64, total = Interlocked.Read(ref framesSent);
            int sentFps = nowMs > netInfoAt ? (int)Math.Round((total - netInfoFrames) * 1000.0 / (nowMs - netInfoAt)) : 0;
            netInfoAt = nowMs;
            netInfoFrames = total;
            Send(new
            {
                t = "net",
                kind = path.Kind,
                path = path.Text,
                kbps = level.Kbps,
                fps = level.Fps,
                top = rate.TopKbps,
                loss = rate.Loss < 0 ? -1 : (int)Math.Round(rate.Loss * 100),
                rtt = rate.RttMs,
                codec = hevc ? "H.265" : "H.264",
                queue = rate.Twcc.Valid ? rate.Twcc.QueueMs : -1, // 画面在路上排队多久（毫秒），-1 = 不知道
                sent = sentFps,
                fec = fec != null && fecSender != null ? (int)Math.Round(fec.Overhead * 100) : 0, // 纠错包多发百分之几
                fecAuto = fecAuto != null && fec != null && fecSender != null, // 纠错包是"自动"档
            });
        }

        /// <summary>
        /// 暂停：停掉抓屏（不发画面、不耗流量），虚拟屏幕、窗口、声音都留着；
        /// 继续：重新开始抓屏，第一帧就是完整画面，手机马上能看
        /// </summary>
        async Task ApplyPauseAsync()
        {
            await captureGate.WaitAsync();
            try
            {
                if (closed != 0) return;
                if (paused && ffmpeg != null)
                {
                    await StopFfmpegAsync();
                    log("看屏幕：手机切到后台，画面暂停（屏幕和窗口不动）");
                }
                else if (!paused && ffmpeg == null && screen is { } s)
                {
                    StartFfmpeg(s);
                    SendScreenInfo();
                    log("看屏幕：手机回来了，画面继续");
                }
            }
            catch (Exception e) { log("看屏幕：暂停 / 继续出错 " + e.Message); }
            finally { captureGate.Release(); }
        }

        /// <summary>换一档码率：用新码率重启 FFmpeg（屏幕不动，画面顿一下）</summary>
        async Task ChangeLevelAsync(int step)
        {
            await captureGate.WaitAsync();
            try
            {
                var s = screen;
                if (closed != 0 || s == null || ffmpeg == null) return;
                var before = rate.Current;
                rate.Changed(step);
                var after = rate.Current;
                if (after == before) return;
                levelChanges++;
                string why = step < 0 ? $"网不好（{rate.Why}）" : "网络顺畅";
                log($"看屏幕：{why}，{(step < 0 ? "降" : "升")}到 {after.Text}");
                await StopFfmpegAsync();
                if (closed != 0) return;
                StartFfmpeg(s);
                SendNetInfo();
            }
            catch (Exception e)
            {
                log("看屏幕：换画质失败 " + e.Message);
            }
            finally { captureGate.Release(); }
        }

        /// <summary>按手机上喇叭、麦克风两个按钮的状态开 / 关录电脑声音、虚拟麦克风</summary>
        void ApplySound()
        {
            string? micProblem = null;
            bool micStarted = false;
            lock (soundGate)
            {
                if (closed != 0 || started == 0) return;
                bool sendSound = audioTrack && speakerWanted && !bgSilent;
                if (sendSound && audio == null)
                    audio = PcAudio.Start((duration, data) =>
                    {
                        if (closed == 0) pc.SendAudio(duration, data);
                    }, log, hold: !screenReady);
                else if (!sendSound && audio != null)
                {
                    audio.Dispose();
                    audio = null;
                }
                if (audioTrack && micWanted && mic == null)
                {
                    (mic, micProblem) = PhoneMic.Start(log);
                    micStarted = mic != null;
                }
                else if (!micWanted && mic != null)
                {
                    mic.Dispose();
                    mic = null;
                }
                // 录得到电脑声音、喇叭开着、设置里要静音：电脑自己不出声
                // 手机在后台暂时不收声音时电脑也照旧静音（不然手机切出去电脑突然外放）
                PcMute.Want(this, muteAll || ((audio != null || bgSilent) && speakerWanted && pcMuteWanted), muteAll);
            }
            // 告诉手机麦克风能不能用（没装虚拟麦克风时手机上提示，按钮变回关）
            if (micProblem != null) Send(new { t = "mic", ok = false, why = micProblem });
            else if (micStarted) Send(new { t = "mic", ok = true, device = mic?.MicName ?? "CABLE Output" });
        }

        /// <summary>
        /// 电脑的默认扬声器换了（音箱接在显示器上，显示器一断电音箱就没了，Windows 换成别的扬声器；接回来又换回去）：
        /// 正在录的电脑声音跟着旧扬声器断了，手机上就没声音。重新开始录；要静音的话把新的默认扬声器静音
        /// </summary>
        void WatchSpeaker()
        {
            try
            {
                if (closed != 0) return;
                PcMute.Keep();
                var id = PcAudio.DefaultSpeakerId();
                if (id == null || id == speakerId) return;
                bool firstLook = speakerId == null;
                speakerId = id;
                if (firstLook) return;
                bool restarted = false;
                lock (soundGate)
                {
                    if (closed != 0) return;
                    if (audio != null)
                    {
                        audio.Dispose();
                        audio = null;
                        restarted = true;
                    }
                }
                if (restarted) log("声音：电脑的默认扬声器换了（音箱断电或接回来），重新开始录电脑的声音");
                ApplySound();
                PcMute.Refresh();
            }
            catch (Exception e) { log("声音：换扬声器后重新录失败 " + e.Message); }
        }

        /// <summary>手机请求里 Opus 声音的编号（没有 = null）</summary>
        static int? OpusPayloadType(string sdp) =>
            Regex.Match(sdp, @"a=rtpmap:(\d+) opus/48000", RegexOptions.IgnoreCase) is { Success: true } m
                ? int.Parse(m.Groups[1].Value)
                : null;

        /// <summary>手机的请求里列出的视频格式（H264、H265、VP8……）</summary>
        static List<string> OfferedCodecs(string sdp) =>
            Regex.Matches(sdp, @"a=rtpmap:\d+ ([A-Za-z0-9-]+)/90000")
                .Select(m => m.Groups[1].Value.ToUpperInvariant())
                .Where(c => c is not ("RTX" or "RED" or "ULPFEC" or "FLEXFEC-03"))
                .Distinct()
                .ToList();

        /// <summary>手机请求里的 H.265 格式（编号和参数照抄手机的，保证对得上）；没有就是 null</summary>
        static VideoFormat? H265Format(string sdp)
        {
            var m = Regex.Match(sdp, @"a=rtpmap:(\d+) H265/90000", RegexOptions.IgnoreCase);
            if (!m.Success) return null;
            int pt = int.Parse(m.Groups[1].Value);
            var f = Regex.Match(sdp, $@"a=fmtp:{pt} ([^\r\n]+)");
            return new VideoFormat(VideoCodecsEnum.H265, pt, 90000, f.Success ? f.Groups[1].Value : "");
        }

        public async Task<string> AnswerAsync(string offerSdp)
        {
            var result = pc.setRemoteDescription(new RTCSessionDescriptionInit { type = RTCSdpType.offer, sdp = offerSdp });
            if (result != SetDescriptionResultEnum.OK)
                throw new InvalidOperationException("手机发来的 WebRTC 请求无法处理：" + result);

            var answer = pc.createAnswer(null);
            await pc.setLocalDescription(answer);
            var sdp = pc.localDescription.sdp.ToString();
            if (options.Fec != 0)
            {
                int pt = FlexFecEncoder.FindPayloadType(offerSdp);
                if (pt > 0 && pc.VideoStream?.LocalTrack is { } local)
                {
                    fec = new FlexFecEncoder(pt, local.Ssrc, (fecAuto?.Percent ?? options.Fec) / 100.0);
                    pacer.BeforeProtect = fec.AddMedia;
                    sdp = fec.AddToAnswer(sdp);
                }
                else log("看屏幕：手机不支持纠错包（FlexFEC），这次不发");
            }
            return sdp;
        }

        /// 手机会发心跳，而且从 since 以后一个消息都没来过
        public bool SilentSince(long since) => heartbeats && Interlocked.Read(ref lastSeen) < since;

        void OnMessage(string json)
        {
            if (closed != 0) return;
            Interlocked.Exchange(ref lastSeen, Environment.TickCount64);
            if (json == "{\"t\":\"hb\"}") { heartbeats = true; return; }
            if (json == "{\"t\":\"bye\"}")
            {
                lock (Gate) { if (current == this) current = null; }
                Close("手机退出了实时画面", now: true);
                return;
            }
            if (json.StartsWith("{\"t\":\"pause\""))
            {
                // 手机切到后台 {"t":"pause","on":true,"audio":false} / 回来 {"t":"pause","on":false}
                // audio = 后台还放不放电脑的声音（没带 = 放）
                bool on = json.Contains("\"on\":true");
                bool silent = on && json.Contains("\"audio\":false");
                if (on != paused) { paused = on; _ = Task.Run(ApplyPauseAsync); }
                bool soundChanged;
                lock (soundGate) { soundChanged = silent != bgSilent; bgSilent = silent; }
                if (soundChanged && audioTrack)
                {
                    log(silent ? "声音：手机在后台，先不发电脑声音" : "声音：手机回来了，接着发电脑声音");
                    _ = Task.Run(ApplySound);
                }
                return;
            }
            if (json.StartsWith("{\"t\":\"astat\""))
            {
                // 手机每几秒报一次它那边的声音：收到电脑声音多少包、放出来多少秒、发出麦克风多少包（看完写进运行记录）
                phoneAudioStat = json;
                return;
            }
            if (json.StartsWith("{\"t\":\"bgstat\""))
            {
                // 手机在后台每 5 秒报一次：{"t":"bgstat","want":true,"play":true,"mode":"background"}。变了才写进运行记录
                if (json == phoneBgStat) return;
                phoneBgStat = json;
                bool want = json.Contains("\"want\":true"), play = json.Contains("\"play\":true");
                log($"手机在后台：无声常驻{(!want ? "没开" : play ? "在放" : "开着但没放起来")}");
                return;
            }
            if (json.StartsWith("{\"t\":\"caret\""))
            {
                // 手机键盘弹出 / 收起：{"t":"caret","on":true}
                bool on = json.Contains("\"on\":true");
                if (on == fieldWatch) return;
                fieldWatch = on;
                if (on) StartFieldWatch();
                return;
            }
            if (json == "{\"t\":\"field\"}")
            {
                // 读取电脑输入框：手机键盘栏的输入框里显示电脑上那个输入框光标前面的字
                _ = Task.Run(() =>
                {
                    var text = FocusedText.Read();
                    Send(new { t = "field", ok = text != null, s = text ?? "" });
                });
                return;
            }
            if (json.StartsWith("{\"t\":\"sound\""))
            {
                // 手机上点了喇叭 / 麦克风：{"t":"sound","pc":true,"mic":false}
                try
                {
                    using var doc = JsonDocument.Parse(json);
                    var m = doc.RootElement;
                    lock (soundGate)
                    {
                        if (m.TryGetProperty("pc", out var ps)) speakerWanted = ps.GetBoolean();
                        if (m.TryGetProperty("mic", out var pm)) micWanted = pm.GetBoolean();
                        if (m.TryGetProperty("pcMute", out var pmu)) pcMuteWanted = pmu.GetBoolean();
                        if (m.TryGetProperty("muteAll", out var pma)) muteAll = pma.GetBoolean();
                    }
                    _ = Task.Run(ApplySound);
                }
                catch (Exception e) when (e is JsonException or InvalidOperationException) { }
                return;
            }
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
                            bool cursor = m.TryGetProperty("cursor", out var pc2) ? pc2.GetBoolean() : wanted.Cursor;
                            if (options.Virtual) (w, h) = VirtualDisplay.Normalize(w, h);
                            else if (w <= 0 || h <= 0) (w, h) = (0, 0);
                            wanted = (w, h, Math.Max(0, scale), solo, cursor);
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
        /// <summary>
        /// 进实时画面时，电脑在准备屏幕（开虚拟屏、设主屏、挪窗口、叠窗口），Windows 会趁这几秒响提示音
        /// （"滴"一声、任务栏挪屏的通知声），喇叭开着就跟着传到手机上。所以这段时间电脑的声音先不传，
        /// 屏幕准备好之后再等这么久才开始传
        /// </summary>
        const int SoundHoldAfterReadyMs = 2500;

        async Task RestartCaptureAsync(bool first)
        {
            await captureGate.WaitAsync();
            try
            {
                if (closed != 0) return;
                // 动窗口之前记下现在的前后顺序，退出后放回（"画面"页里的"退出后窗口放回原样"）
                if (first) WindowOrder.Remember(this, options.Device, log);
                (int W, int H, int Scale, bool Solo, bool Cursor) target;
                lock (this) target = wanted;
                var size = options.Virtual ? (target.W, target.H) : MainDisplay.Resolve(target.W, target.H);
                bool soloSame = !options.Virtual || target.Solo == soloApplied;

                // 分辨率、窗口都没变（只改缩放，或者手机在鼠标 / 触屏之间切换、要不要在画面里画鼠标变了）：
                // 屏幕不用重新准备。缩放直接改（画面尺寸不变，桌面会自己重新排版）；
                // 鼠标要不要画是抓屏的参数，只重开一下抓屏（第一帧就是完整画面），不提示"正在准备"
                // 电脑的显示器变了（断电 / 拔掉 / 接回来）：Windows 把桌面重排过了，虚拟屏幕多半不再是主屏，
                // 点击位置也对不上了。整个重新准备一遍（设主屏、挪窗口、对准点击）
                bool monitorsChanged = false;
                if (options.Virtual && !first && monitorsSeen != null)
                {
                    var now = VirtualDisplay.RealMonitors();
                    if (!now.SequenceEqual(monitorsSeen, StringComparer.OrdinalIgnoreCase))
                    {
                        log($"显示器：电脑的显示器变了（{monitorsSeen.Length} 块 → {now.Length} 块，断电或插拔），重新设主屏、对准点击位置");
                        monitorsSeen = now;
                        DisplayTopology.ExternalChange();
                        monitorsChanged = true;
                    }
                }
                if (!first && !monitorsChanged && screen != null && ffmpeg != null && soloSame && screen.Width == size.Item1 && screen.Height == size.Item2)
                {
                    if (options.Virtual) SetVirtualScale(screen, target.Scale);
                    else screen = MainDisplay.Apply(target.W, target.H, target.Scale, log);
                    if (target.Cursor != cursorApplied)
                    {
                        await StopFfmpegAsync();
                        if (closed != 0) return;
                        cursorApplied = target.Cursor;
                        if (!paused) StartFfmpeg(screen);
                    }
                    SendScreenInfo();
                    return;
                }

                // 只在刚进画面时提示"正在准备"；中途换分辨率（比如手机转方向）不提示，手机上先停在上一帧，新画面一来就换
                if (first) Send(new { t = "status", msg = $"正在准备 {size.Item1}×{size.Item2} 的{(options.Virtual ? "虚拟屏幕" : "主屏")}…" });
                await StopFfmpegAsync();
                if (closed != 0) return;

                if (options.Virtual)
                {
                    // 第一次：用一收到请求就开始准备的那块屏（大小没变的话）
                    var clock = System.Diagnostics.Stopwatch.StartNew();
                    VirtualDisplay.Screen? ready = null;
                    if (first && prepared != null && (target.W, target.H) == (options.Width, options.Height))
                    {
                        try { ready = await prepared; } catch { ready = null; }
                    }
                    screen = ready ?? await VirtualDisplay.EnsureAsync(target.W, target.H, log,
                        progress: msg => Send(new { t = "status", msg }));
                    // 开屏要好几秒，手机可能已经退出了：这时不能再挪窗口（退出时已经放回过一次，
                    // 再挪过去就没人放回了），刚才"马上关屏"也被开屏取消了，要重新关
                    if (closed != 0) { UndoAfterClose(); return; }
                    // 先把缩放设好，再设主屏、挪窗口：屏幕接回桌面时 Windows 会把缩放改回默认，
                    // 以前是窗口挪过去以后才改缩放、紧接着就开始抓画面，手机上看到的头一下是旧缩放的样子，
                    // 然后窗口、任务栏才重新排版（看起来像分辨率先被挤一下再恢复）
                    bool scaleChanged = SetVirtualScale(screen, target.Scale);
                    var tScreen = clock.Elapsed.TotalSeconds;
                    // 中途换分辨率（转方向）时虚拟屏幕本来就是主屏（在 0,0）：不用再设，也不用等桌面"换好主屏"（以前白等 0.6 秒）
                    bool alreadyPrimary = !first && screen.X == 0 && screen.Y == 0;
                    if (options.Primary && !alreadyPrimary && DisplayTopology.MakePrimary(screen.DeviceName, log))
                    {
                        // 桌面整体挪了位置：重新拿虚拟屏幕的位置和句柄（抓画面、点哪里、挪窗口都要用新的）
                        screen = await VirtualDisplay.RefreshAfterPrimaryAsync(screen);
                        if (closed != 0) { UndoAfterClose(); return; }
                    }
                    var tPrimary = clock.Elapsed.TotalSeconds;
                    ApplyWindows(screen, target.Solo);
                    if (monitorsChanged && target.Solo) WindowMover.RestoreLayout(log);
                    if (closed != 0) { UndoAfterClose(); return; }
                    scaleChanged |= SetVirtualScale(screen, target.Scale); // 设主屏后万一又被改回去，再设一次（一样就什么都不做）
                    // 缩放刚改过：等窗口、任务栏按新缩放排好再开始抓，手机上第一眼就是排好的样子
                    if (scaleChanged) await Task.Delay(600);
                    if (closed != 0) { UndoAfterClose(); return; }
                    var tAll = clock.Elapsed.TotalSeconds;
                    // 记下每一步用了多久，找哪里慢
                    log($"看屏幕：准备用了 {tAll:0.0} 秒（虚拟屏幕 {tScreen:0.0}、设主屏 {tPrimary - tScreen:0.0}、挪窗口 {tAll - tPrimary:0.0}）");
                }
                else
                {
                    screen = MainDisplay.Apply(target.W, target.H, target.Scale, log);
                    await Task.Delay(500); // 刚换完分辨率，等显卡切好再开始抓
                }
                if (closed != 0) return;
                if (first)
                {
                    // 屏幕准备好了：再过一会儿（等任务栏挪好、窗口叠好、Windows 的提示音响完）开始把电脑的声音传给手机
                    // 放在后台做：换默认扬声器、麦克风要一两秒，一直占着 soundGate，在这里等它的话画面也跟着晚出来
                    long readyAt = Environment.TickCount64;
                    screenReady = true;
                    _ = Task.Run(() =>
                    {
                        lock (soundGate)
                            audio?.ReleaseAfter((int)Math.Max(0, SoundHoldAfterReadyMs - (Environment.TickCount64 - readyAt)));
                    });
                }
                if (first) // 按手机上排好的顺序把窗口叠好（只改前后，不挪位置）；放在后台做，读浏览器标签页要一点时间，不耽误开画面
                    _ = Task.Run(() => { try { WindowOrder.Apply(options.Device, log); } catch (Exception e) { log($"窗口：叠放顺序没排成（{e.Message}）"); } });

                if (input == null) input = new InputInjector(screen, log);
                else input.SetTarget(screen);
                if (options.Virtual) monitorsSeen = VirtualDisplay.RealMonitors();

                if (first && (options.Adapt || options.AutoTop))
                {
                    // 走中转：路上只过得去几 Mbps，先从低码率开始保证画面能动，网络顺再慢慢往上加
                    var p = await Task.WhenAny(firstPath, Task.Delay(3000)) == firstPath ? firstPath.Result : NetPath.Unknown;
                    // 画质"自动"：在家（局域网）最高用到手机给的上限；不在家（多半用流量）最高 6 Mbps，省流量
                    if (options.AutoTop && p.Kind != "lan" && rate.Current.Kbps > StreamRate.AwayTopKbps)
                    {
                        rate.CapAt(StreamRate.AwayTopKbps);
                        log($"看屏幕：画质自动，{p.Text}不是家里的网，最高 {rate.Current.Text}");
                    }
                    if (options.Adapt)
                    {
                        // 按线路记住画质：这条线路上次稳定在哪一档，就从那一档开始（网络顺的话之后照样往上试）
                        int? remembered = options.Remember && p != NetPath.Unknown ? RateMemory.Get(p.Text) : null;
                        if (remembered is { } k && k < rate.Current.Kbps)
                        {
                            rate.StartAtMost(k, fastUp: true);
                            log($"看屏幕：{p.Text}上次稳定在 {k / 1000.0:0.#} Mbps，这次从 {rate.Current.Text} 开始");
                        }
                        else if (remembered == null && p.IsRelay && rate.Current.Kbps > StreamRate.RelayStartKbps)
                        {
                            rate.StartAtMost(StreamRate.RelayStartKbps);
                            log($"看屏幕：走的是{p.Text}，先用 {rate.Current.Text}");
                        }
                    }
                }

                cursorApplied = target.Cursor;
                if (!paused) StartFfmpeg(screen); // 手机在后台：等它回来再开始抓
                SendScreenInfo();
                if (options.Virtual && (screen.Width, screen.Height) != (target.W, target.H)) KeepResizing();
            }
            catch (Exception e)
            {
                log("看屏幕：" + e.Message);
                Send(new { t = "error", msg = e.Message });
                if (first) Close("准备屏幕失败");
            }
            finally { captureGate.Release(); }
        }

        int resizing; // 正在后台接着换虚拟屏幕的尺寸

        /// <summary>虚拟屏幕暂时换不成手机要的尺寸：画面先照样传，后台每隔几秒再换，换成了重新准备一遍</summary>
        void KeepResizing()
        {
            if (Interlocked.Exchange(ref resizing, 1) != 0) return;
            _ = Task.Run(async () =>
            {
                try
                {
                    for (int i = 1; closed == 0; i++)
                    {
                        await Task.Delay(i <= 20 ? 3000 : 10000);
                        if (closed != 0) return;
                        (int W, int H, int Scale, bool Solo, bool Cursor) target;
                        lock (this) target = wanted;
                        if (!await VirtualDisplay.TryResizeAsync(target.W, target.H)) continue;
                        log($"虚拟屏幕：第 {i} 次重试换成了 {target.W}×{target.H}");
                        break;
                    }
                }
                catch (Exception e) { log("虚拟屏幕：接着换尺寸出错 " + e.Message); return; }
                finally { Interlocked.Exchange(ref resizing, 0); }
                await RestartCaptureAsync(first: false);
            });
        }

        void SendScreenInfo()
        {
            var s = screen;
            if (s == null) return;
            // scales：这块屏能选的缩放档位（Windows 按屏幕大小限制，比如手机形状的虚拟屏幕最多 175%）
            var info = DisplayScale.Get(s.DeviceName);
            Send(new { t = "screen", w = s.Width, h = s.Height, @virtual = options.Virtual, scale = info?.Current ?? 0, scales = info?.Allowed ?? [] });
        }

        /// <summary>开屏途中手机就退出了：窗口放回去、虚拟屏幕关掉（已经有新的一次在看就不关）</summary>
        void UndoAfterClose()
        {
            log("看屏幕：屏幕准备好时手机已经退出了，放回窗口、关掉虚拟屏幕");
            lock (Gate) { if (current != null) return; }
            if (WindowMover.Active) WindowMover.RestoreNow(log);
            WindowOrder.RestoreNow(this, log);
            VirtualDisplay.ScheduleOff(TimeSpan.Zero, log);
        }

        /// <summary>把电脑上的窗口挪到虚拟屏幕 / 放回原处（显示器都不动）</summary>
        void ApplyWindows(VirtualDisplay.Screen s, bool solo)
        {
            if (solo) WindowMover.Start(s.HMonitor, options.Device, log);
            else if (WindowMover.Active) WindowMover.RestoreNow(log);
            soloApplied = solo;
        }

        /// <summary>虚拟屏幕的缩放：0 = 系统推荐值。真的改了返回 true</summary>
        bool SetVirtualScale(VirtualDisplay.Screen s, int scale)
        {
            var info = DisplayScale.Get(s.DeviceName);
            if (info == null) return false;
            int target = scale > 0 ? scale : info.Recommended;
            if (info.Current == target) return false;
            var done = DisplayScale.Set(s.DeviceName, target);
            if (done == null) { log("虚拟屏幕：改缩放失败"); return false; }
            // 读回来确认 Windows 真的换了（最多等 1.5 秒）
            int? now = null;
            for (int i = 0; i < 15; i++)
            {
                Thread.Sleep(100);
                now = DisplayScale.Get(s.DeviceName)?.Current;
                if (now == done) break;
            }
            log(now == done
                ? $"虚拟屏幕：缩放 {done}%（已生效）"
                : $"虚拟屏幕：要改成 {done}%，但 Windows 现在还是 {now?.ToString() ?? "?"}%");
            return true;
        }

        /// <summary>
        /// 键盘开着时每 0.3 秒看一次电脑上正在打字的输入框在哪，变了才告诉手机：
        /// {"t":"frect","ok":true,"x":..,"y":..,"w":..,"h":..}（占正在看的那块屏幕的比例 0~1），找不到 = {"t":"frect","ok":false}。
        /// 单独一条线程：读输入框要问到别的程序里，那个程序卡住也只卡这条线
        /// </summary>
        void StartFieldWatch()
        {
            int gen = Interlocked.Increment(ref fieldWatchGen);
            new Thread(() =>
            {
                string? last = null;
                while (fieldWatch && closed == 0 && gen == Volatile.Read(ref fieldWatchGen))
                {
                    var s = screen;
                    string msg;
                    if (s == null || paused) msg = "";
                    else
                    {
                        var r = FocusedText.FieldRect(s.Height * 0.4);
                        if (r is { } f && f.Right > s.X && f.Left < s.X + s.Width && f.Bottom > s.Y && f.Top < s.Y + s.Height)
                        {
                            double x = (f.X - s.X) / s.Width, y = (f.Y - s.Y) / s.Height, w = f.Width / s.Width, h = f.Height / s.Height;
                            msg = JsonSerializer.Serialize(new { t = "frect", ok = true, x = Math.Round(x, 4), y = Math.Round(y, 4), w = Math.Round(w, 4), h = Math.Round(h, 4) });
                        }
                        else msg = "{\"t\":\"frect\",\"ok\":false}";
                    }
                    if (msg.Length > 0 && msg != last)
                    {
                        last = msg;
                        try
                        {
                            var dc = channel;
                            if (dc != null && dc.readyState == RTCDataChannelState.open) dc.send(msg);
                        }
                        catch { }
                    }
                    Thread.Sleep(300);
                }
            }) { IsBackground = true, Name = "FieldWatch" }.Start();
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
            var level = rate.Current; // 自动调画质选的这一档（网络好时就是手机选的画质）
            int kbps = level.Kbps, fps = level.Fps;
            pacer.SetRate(kbps);
            int cursor = cursorApplied ? 1 : 0;
            // 抓屏：
            //   gfxcapture  Windows 新的抓屏接口，按显示器句柄抓指定的那块屏（用于虚拟屏幕）；
            //               输出尺寸固定成屏幕尺寸，万一刚换完分辨率系统还没完全切好，也不会卡在旧尺寸
            //   ddagrab     桌面复制接口，抓主屏（第一版就用它，很稳）
            // 两种方式画面都一直留在显卡里（不经过 CPU）。
            // 编码参数：
            //   h264_nvenc     NVIDIA 显卡硬件编码；p1 + ull + zerolatency = 最低延迟
            //   baseline/bf 0  不用 B 帧，手机收到一帧就能马上显示
            //   vbr + cq       画质封顶的可变码率：画面不动时画质停在完整画面那一档，不会每个完整画面先糊后清
            //                  （以前用固定码率，画面不动时后面的帧越补越清楚，下一个完整画面又掉回去，暗的画面特别明显）；
            //                  画面在动时码率顶到上限，和固定码率一样。顺带画面不动时省很多流量
            //   bufsize        单帧不会突然变得特别大
            //   码率按 92% 给   可变码率短时间会冲过上限一点，留出余量免得排队变卡
            //   g              每 2 秒一个完整画面（关键帧），丢包后最多 2 秒自动恢复（选了"丢包后恢复更快"是 1 秒）
            //   hevc_nvenc     选了 H.265 时用它，参数一样（main 档次，同样不用 B 帧）
            //   flv            每帧前面写明长度，读完一帧马上发（见 FlvVideoReader）；flush_packets 每帧立刻写出来
            string capture = o.Virtual
                ? $"gfxcapture=hmonitor={s.HMonitor.ToInt64()}:max_framerate={fps}:capture_cursor={cursor}:width={s.Width}:height={s.Height}:resize_mode=scale"
                : $"ddagrab=output_idx=0:framerate={fps}:draw_mouse={cursor}";
            var args = string.Join(' ',
                "-hide_banner -loglevel error -nostats",
                $"-filter_complex \"{capture}\"",
                hevc
                    ? "-c:v hevc_nvenc -preset p1 -tune ull -zerolatency 1 -profile:v main -bf 0"
                    : "-c:v h264_nvenc -preset p1 -tune ull -zerolatency 1 -profile:v baseline -bf 0",
                $"-rc vbr -cq {(kbps >= 10000 ? 19 : 22)} -b:v {kbps * 92 / 100}k -maxrate {kbps * 92 / 100}k -bufsize {kbps * 92 / 100 / fps * 2}k",
                $"-g {fps * (o.FastRecover ? 1 : 2)} -forced-idr 1",
                "-flush_packets 1 -f flv -flvflags no_duration_filesize -");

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
            p.Exited += (_, _) => OnFfmpegExited(p);
            p.Start();
            ChildProcessGuard.Add(p);
            p.BeginErrorReadLine();
            ffmpeg = p;
            log($"看屏幕：开始（{(o.Virtual ? "虚拟屏幕" : "主屏")} {s.Width}×{s.Height}，{(hevc ? "H.265，" : "")}{level.Text}{(cursorApplied ? "" : "，画面不带鼠标")}{(o.Adapt ? "" : "，不自动降画质")}{(!o.Virtual ? "" : soloApplied ? "，窗口都挪到虚拟屏幕" : "，窗口不挪")}）");

            var stdout = p.StandardOutput.BaseStream;
            pump = Task.Run(() => PumpFrames(stdout, fps));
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

        /// <summary>
        /// Windows 的显示设置变了（自己设主屏、换分辨率也会触发）：等 2 秒稳定下来，
        /// 只有电脑接着的真显示器变了（断电 / 拔掉 / 接回来）才重新准备屏幕
        /// </summary>
        void OnDisplayChanged()
        {
            if (closed != 0) return;
            int gen = Interlocked.Increment(ref displayGen);
            _ = Task.Run(async () =>
            {
                await Task.Delay(2000);
                if (closed != 0 || gen != Volatile.Read(ref displayGen)) return;
                var seen = monitorsSeen;
                if (seen == null || VirtualDisplay.RealMonitors().SequenceEqual(seen, StringComparer.OrdinalIgnoreCase)) return;
                try { await RestartCaptureAsync(first: false); }
                catch (Exception e) { log("看屏幕：显示器变了以后重新准备失败 " + e.Message); }
            });
        }

        static string SafeExitCode(Process p) { try { return p.ExitCode.ToString(); } catch { return "?"; } }

        /// <summary>
        /// FFmpeg 意外退出（比如显示器布局变了，抓屏被系统打断）：重新准备屏幕再抓，
        /// 手机那边只会卡一下，不用断开重连。1 分钟内退出超过 3 次才放弃
        /// </summary>
        void OnFfmpegExited(Process p)
        {
            if (closed != 0 || ffmpeg != p) return;
            var now = DateTime.UtcNow;
            lock (crashes)
            {
                while (crashes.Count > 0 && now - crashes.Peek() > TimeSpan.FromMinutes(1)) crashes.Dequeue();
                crashes.Enqueue(now);
                if (crashes.Count > 3)
                {
                    Close($"FFmpeg 反复意外退出（{SafeExitCode(p)}）");
                    return;
                }
            }
            log($"看屏幕：FFmpeg 意外退出（{SafeExitCode(p)}），重新开始抓屏");
            Send(new { t = "status", msg = "画面中断了一下，正在恢复…" });
            ffmpeg = null;
            _ = Task.Run(() => RestartCaptureAsync(first: false));
        }

        void PumpFrames(Stream stdout, int fps)
        {
            videoClock.Restart(fps);
            var reader = new FlvVideoReader(stdout);
            long frames = 0;
            try
            {
                while (closed == 0 && reader.ReadFrame() is { } frame)
                {
                    pc.SendVideoAt(videoClock.Stamp(reader.FrameMs, connectedFor.Elapsed), frame);
                    // 这一帧的纠错包紧跟着发（丢了包的话，手机收到它就能马上把那一帧补全）
                    if (fec != null)
                    {
                        var repair = fec.Flush(FecSpare);
                        if (fecSender != null) foreach (var r in repair) fecSender.Send(r, FecSpare);
                    }
                    frames++;
                    Interlocked.Increment(ref framesSent);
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

        /// <summary>这一次看画面的网络情况写进运行记录（下次出门卡了，回来能查是怎么回事）</summary>
        /// <summary>手机那边的声音：收到 / 放出电脑的声音没有、麦克风发出去没有（排查"没声音"用）</summary>
        void LogPhoneAudio()
        {
            var json = phoneAudioStat;
            if (!audioTrack || json == null) return;
            try
            {
                using var doc = JsonDocument.Parse(json);
                var m = doc.RootElement;
                long Num(string k) => m.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? (long)v.GetDouble() : -1;
                double Dbl(string k) => m.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : -1;
                string Txt(string k) => m.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() ?? "" : "";
                var parts = new List<string>();
                long rx = Num("rx");
                parts.Add(rx < 0 ? "没有收电脑声音的通道" : $"收到电脑声音 {rx} 包");
                double play = Dbl("play");
                if (play >= 0) parts.Add($"放出来 {play:0.#} 秒");
                double lvl = Dbl("lvl");
                if (lvl >= 0) parts.Add($"最近音量 {lvl:0.###}");
                long tx = Num("tx");
                parts.Add(tx < 0 ? "麦克风没在发" : $"麦克风发出 {tx} 包");
                string mode = Txt("mode");
                if (mode != "") parts.Add($"声音模式 {mode}");
                long kick = Num("kick");
                if (kick > 0) parts.Add($"声音没起来、手机自己重启过 {kick} 次");
                log("声音：手机那边 " + string.Join("，", parts));
            }
            catch { }
        }

        void LogNetSummary()
        {
            try
            {
                var m = pc.VideoStream?.RetransmissionMetrics;
                var parts = new List<string> { $"线路 {path.Text}", $"最后 {rate.Current.Text}" };
                if (levelChanges > 0) parts.Add($"自动换了 {levelChanges} 次画质");
                if (m != null && m.RetransmissionsRequested > 0)
                    parts.Add($"手机说丢了 {m.RetransmissionsRequested} 个包，补发 {m.PacketsRetransmitted} 个" +
                              (m.PacketsNotKept > 0 ? $"，{m.PacketsNotKept} 个太旧补不了" : ""));
                if (keyframeRequests > 0) parts.Add($"手机要了 {keyframeRequests} 次完整画面");
                if (paced) parts.Add($"匀速发出 {pacer.Packets} 个包（{pacer.Waited} 个排过队）");
                parts.Add(twcc == null ? "手机不支持逐包到达时间" : $"手机报回逐包到达时间 {twcc.Reports} 次" + (twcc.Bad > 0 ? $"（{twcc.Bad} 份读不懂）" : "") + (twcc.Reports == 0 ? $"（收到控制消息 {twcc.Tapped} 组）" : ""));
                if (Interlocked.Read(ref framesSent) > 0) parts.Add($"最后一帧的时间标记比真实时间{(videoClock.BehindMs >= 0 ? "慢" : "快")} {Math.Abs(videoClock.BehindMs)} 毫秒");
                if (fecAuto != null && fec != null && fec.FecBytes == 0)
                    parts.Add($"纠错包自动档一直没用上（没怎么丢包），调了 {fecAuto.Changes} 次");
                if (fec != null && fec.FecBytes > 0 && fec.SeenBytes > 0)
                    parts.Add($"纠错包 {fec.FecPackets} 个（多用 {fec.FecBytes * 100.0 / fec.SeenBytes:0}% 流量"
                              + (fecAuto != null ? $"，自动档调了 {fecAuto.Changes} 次，最后 {fecAuto.Percent}%" : "") + "）");
                if (options.Adapt && rate.StableKbps > 0 && rate.HadReports && path != NetPath.Unknown)
                {
                    RateMemory.Set(path.Text, rate.StableKbps);
                    parts.Add($"记下这条线路稳定在 {rate.StableKbps / 1000.0:0.#} Mbps");
                }
                log("看屏幕：网络 " + string.Join("，", parts));
            }
            catch { }
        }

        /// <param name="now">true = 手机确实不看了：窗口马上放回原处、虚拟屏幕马上关；
        /// false = 可能马上重连（比如网络闪断）：过几秒再收拾</param>
        public void Close(string reason, bool now = false)
        {
            if (Interlocked.Exchange(ref closed, 1) != 0) return;
            if (displayChanged != null) Microsoft.Win32.SystemEvents.DisplaySettingsChanged -= displayChanged;
            speakerWatch.Dispose();
            log($"看屏幕：结束（{reason}）");
            // 手机确实不看了：窗口最先放回（关视频、关连接有时要一秒多，别让窗口等着）
            if (now && options.Virtual) WindowMover.RestoreNow(log);
            // 前后顺序放回进画面前的样子（位置放回后再排；不是马上退出时过几秒再排，这几秒内重连就接着用）
            if (now) WindowOrder.RestoreNow(this, log);
            else WindowOrder.ScheduleRestore(this, TimeSpan.FromSeconds(options.Virtual ? 5.5 : 5), log);
            LogNetSummary();
            LogPhoneAudio();
            if (input != null) log(input.Summary());
            var p = ffmpeg;
            ffmpeg = null;
            try { if (p is { HasExited: false }) p.Kill(); } catch { }
            try { input?.Dispose(); } catch { }
            lock (soundGate)
            {
                try { audio?.Dispose(); } catch { }
                try { mic?.Dispose(); } catch { }
                audio = null;
                mic = null;
            }
            // 可能马上重连（切出去又回来、换画质）：过几秒再恢复，免得电脑中间突然响一下
            if (now) PcMute.Want(this, false);
            else _ = Task.Delay(5000).ContinueWith(_ => PcMute.Want(this, false));
            // 默认麦克风 / 扬声器要是被换成了虚拟声卡（Reach mic / Reach speaker），换回真设备。
            // 等 5 秒：手机切回来、换画质时会马上重新连上，那时还在用 Reach，别把自己选的 Reach speaker 换掉
            _ = Task.Run(async () =>
            {
                await Task.Delay(5000);
                DefaultDevice.Mic.Released("实时画面结束");
                DefaultDevice.Speaker.Released("实时画面结束");
                // 扬声器换回来之后再接着放音乐，不然开头几秒放进了虚拟声卡。断线的多等一会儿：重新连上就不放
                if (!now) await Task.Delay(TimeSpan.FromSeconds(ReconnectSecs - 5));
                await MediaPause.ResumeAsync(() => Active, log);
            });
            try { pc.close(); } catch { }
            pacer.Dispose();
            lock (Gate) { lastEnded = now ? default : DateTime.UtcNow; if (current == this) current = null; }
            // 虚拟屏幕过半分钟再关：手机切到后台再回来、或者换画质重连时，不用重新开屏
            if (options.Virtual)
            {
                if (now) VirtualDisplay.ScheduleOff(TimeSpan.Zero, log);
                else
                {
                    // 挪过去的窗口 5 秒后放回原处（这几秒内重连就接着用）；虚拟屏幕半分钟后再关
                    WindowMover.ScheduleRestore(TimeSpan.FromSeconds(5), log);
                    VirtualDisplay.ScheduleOff(TimeSpan.FromSeconds(30), log);
                }
            }
            // 主屏改过分辨率/缩放的话，改回原样（不是马上退出时过几秒再改，这几秒内重连就接着用，不来回切）
            else if (now) MainDisplay.RestoreNow(log);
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
