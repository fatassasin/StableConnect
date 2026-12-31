import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart';
import '../live/handle_spot.dart';
import '../live/home_bar.dart';
import '../live/input_layers.dart';
import '../live/keyboard_lift.dart';
import '../live/live_prefs.dart';
import '../live/live_settings_sheet.dart';
import '../live/net_status.dart';
import '../live/pc_shortcuts.dart';
import '../live/pc_volume.dart';
import '../live/sound_mode.dart';
import '../live/toolbar_items.dart';
import '../ui/reach_menu.dart';
import '../ui/sfx.dart';
import '../platform/device_shell.dart';

/// 实时看电脑屏幕并操作（WebRTC）。
///
/// 手机先生成请求（offer：收视频 + 一条"操作数据通道"），通过遥控器接口发给电脑，电脑回答（answer）后，
/// 视频直接经 Tailscale 点对点传过来，由 iPhone 的硬件解码器播放；手指操作从数据通道发回电脑。
///
/// 可以看"虚拟屏幕"（电脑多出一块屏，分辨率和方向由手机定）或"电脑主屏"。
/// 操作方式有两种：直接触控（像平板）、鼠标（手机当触控板）。
class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key, required this.api, this.preview = false});

  final RemoteApi api;

  /// 只看界面、不连画面（黑屏）：电脑上的界面编辑器用——在被遥控的电脑上看自己会无限套娃
  final bool preview;

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

/// 要电脑把屏幕调成的样子
typedef _Display = ({int w, int h, int scale, bool solo, bool cursor});

/// 画质档位：名字 → 最高码率（Mbps）。网不好时电脑会在这个基础上自动往下降
const _qualities = LivePrefs.qualities;

class _LiveScreenState extends State<LiveScreen> with WidgetsBindingObserver {
  final _renderer = RTCVideoRenderer();
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  Timer? _statsTimer;
  String _status = '正在连接…';
  String? _error;
  String? _serverStatus; // 电脑发来的进度（比如"正在准备 1920×1080 的屏幕…"）
  String _stats = '';
  NetStatus? _net; // 电脑发来的网络情况（线路、画质、丢包、延迟）
  double? _receivedFps; // 手机实际收到并显示的帧数
  Uint8List? _snapshot; // 视频卡住时的备用画面（每秒从电脑要一张截图）
  DateTime? _stalledSince;
  int _snapshotGen = 0; // 每开 / 停一次备用画面加一，旧的那轮看到就退出
  bool _snapshotOn = false;
  DateTime? _connectedAt;
  bool _showBar = true;

  // "三个点"不操作时自动淡出
  bool _handleHidden = false;
  Timer? _handleTimer;
  DateTime _handlePoked = DateTime(0);
  bool _connected = false;
  bool _keyboard = false;
  // 键盘开着时，电脑每隔一会儿报一次正在打字的那个输入框在哪（占画面的比例 0~1），画面按它往上顶
  Rect? _fieldRect;
  double _panelH = 0; // 键盘栏有多高（量出来的）
  // 界面编辑器里假的"电脑上的输入框"（这次打开编辑器期间记住拖到哪）
  static Rect _previewField = const Rect.fromLTWH(0.08, 0.86, 0.84, 0.06);
  int? _lastBytes;
  int? _lastTotalBytes; // 整条连接收 + 发的字节（算每秒流量）
  double? _lastTotalAt;
  double? _traffic; // 每秒流量（收 + 发，字节；含声音、纠错包、包头）
  int? _lastFramesDecoded;
  double? _lastTimestamp; // 毫秒
  Completer<void>? _aliveAbort; // 断开"在线"连接（/api/stream/alive）用

  LivePrefs _prefs = LivePrefs();
  final _barKey = GlobalKey(); // 顶部工具栏那一排按钮：电脑音量的小卡片贴着它的下边弹出（不管下面有没有网络信息）
  List<PcShortcut> _pcKeys = []; // 顶部工具栏"快捷键"菜单里的（电脑上存的那份）
  bool _prefsReady = false; // 设置读到之前工具栏不放按钮（不然先闪一下默认的按钮和顺序）
  StreamInfo? _info;
  bool _ready = false;

  /// 电脑那边正在被看的屏幕大小（像素）和缩放
  int _screenW = 0, _screenH = 0;
  final _screenScale = ValueNotifier<ScreenScale>((current: 0, allowed: const []));

  /// 上次告诉电脑的（宽, 高, 缩放, 只用虚拟屏）
  _Display? _requested;
  final _orientationDebounce = Debouncer(const Duration(milliseconds: 600));

  /// 手机屏幕（物理像素）和方向。从 MediaQuery 读，这样电脑上的模拟器也能"假装"成手机
  Size _phonePhysical = Size.zero;
  bool? _lastPortrait;

  // 鼠标模式下手机本地的放大和平移（只影响手机上怎么显示）
  double _zoom = 1;
  Offset _pan = Offset.zero;
  Size _area = Size.zero;

  bool get _virtualAvailable => _info?.virtualDisplay ?? false;
  bool get _useVirtual => _prefs.virtualScreen && _virtualAvailable;

  /// 手机 Tailscale 地址（100.64.0.0/10）的连接候选
  static final _tailscaleCandidate = RegExp(r' 100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d+\.\d+ \d+ typ ');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    DeviceShell.setImmersive(true);
    if (!widget.preview) Sfx.live = true;
    // 看画面时手机不会自动锁屏；离开这个页面就恢复
    if (!widget.preview) WakelockPlus.enable();
    _renderer.onResize = () {
      if (mounted) setState(() {});
    };
    _start();
  }

  Future<void> _start() async {
    final rendererReady = widget.preview ? Future<void>.value() : _renderer.initialize();
    if (!widget.preview) {
      // 先按手机上存的设置，让电脑马上开虚拟屏幕（要 3–4 秒），和下面读设置、建连接同时做
      final local = await LivePrefs.load();
      if (local.virtualScreen && mounted) {
        final (w, h) = local.targetSize(phoneIsPortrait: _phoneIsPortraitNow);
        unawaited(widget.api.streamWarm(w, h).catchError((_) {})); // 老版本电脑端没有这个接口，没关系
      }
    }
    // 读电脑上的设置和屏幕信息：两件事同时问
    final prefs = LivePrefs.load(api: widget.api);
    final info = widget.api.streamInfo().then<StreamInfo?>((i) => i).catchError((_) => null); // 老版本电脑端没有这个接口
    final pcKeys = PcShortcutStore.load(widget.api);
    _prefs = await prefs;
    if (mounted) setState(() => _prefsReady = true);
    _pcKeys = await pcKeys;
    if (mounted) setState(() {});
    _info = await info;
    await rendererReady;
    if (!widget.preview) unawaited(LivePrefs.markLive(true)); // 下次打开 App 可以直接回到这里
    if (!mounted) return;
    setState(() => _ready = true);
    _applyOrientationLock();
    _connect();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bgTimer?.cancel();
    _orientationDebounce.cancel();
    DeviceShell.setImmersive(false);
    DeviceShell.setPreferredOrientations([]);
    _handleTimer?.cancel();
    if (!widget.preview) Sfx.live = false;
    _stopMic(tell: false);
    _audioSession(leaving: true);
    _screenScale.dispose();
    if (!widget.preview) WakelockPlus.disable();
    if (!widget.preview) {
      unawaited(LivePrefs.markLive(false)); // 自己退出实时画面：下次打开 App 回主页
      _disconnect(leaving: true);
      _renderer.dispose();
    }
    super.dispose();
  }

  bool _inBackground = false;
  Timer? _bgTimer;

  /// 切到后台 / 锁屏：
  ///   设置里"切到后台"选了保持一段时间：告诉电脑先暂停画面（不耗流量，屏幕、窗口、声音都不动），
  ///     到时间还没回来才真的退出；回来就让电脑接着发画面，不用重连。
  ///     App 在后台靠声音通道（"后台播放音频"）活着；万一还是被系统挂起，电脑 4 秒收不到心跳会自己收拾，回来再重连。
  ///   选了"马上断开"（或者在后台被划掉）：马上告诉电脑退出——窗口放回原处、关掉虚拟屏幕；回来时自动重连
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.preview) return;
    if (state == AppLifecycleState.detached) {
      _leaveBackground();
      _disconnect(leaving: true);
    } else if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      if (_inBackground) return; // hidden 之后还会来一个 paused
      if (_pc == null || _prefs.bgKeep == 0) {
        _disconnect(leaving: true);
        return;
      }
      _inBackground = true;
      _bgStatTick = 0;
      // 设置里关了"后台声音和麦克风"：电脑这段时间先不发声音
      _send({'t': 'pause', 'on': true, 'audio': _prefs.bgAudio});
      _audioSession();
      if (_prefs.bgKeep > 0) {
        _bgTimer = Timer(Duration(seconds: _prefs.bgKeep), () {
          if (_inBackground) _disconnect(leaving: true);
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      final wasBackground = _inBackground;
      _leaveBackground();
      if (!_ready) return;
      final channelOpen = _channel?.state == RTCDataChannelState.RTCDataChannelOpen;
      if (_pc == null || (wasBackground && (!_connected || !channelOpen))) {
        _connect(); // 断了（到时间了、或者在后台被系统挂起太久）：重连
      } else if (wasBackground) {
        _send({'t': 'pause', 'on': false});
        _resetAudioWatch(); // 声音模块要跟着换回来：没起来的话还能自己重启
        _audioSession();
      }
    }
  }

  void _leaveBackground() {
    _inBackground = false;
    _bgTimer?.cancel();
    _bgTimer = null;
  }

  // ── 手机屏幕信息 ───────────────────────────────────────────────────────

  /// 每次重建时调用：记下手机屏幕大小；手机转动了就（稍等转完）告诉电脑新的分辨率
  void _trackPhone(BuildContext context) {
    final mq = MediaQuery.of(context);
    _phonePhysical = mq.size * mq.devicePixelRatio;
    final portrait = mq.orientation == Orientation.portrait;
    if (_lastPortrait != null && _lastPortrait != portrait && _useVirtual && _prefs.followPhone) {
      _orientationDebounce(_sendDisplay);
    }
    _lastPortrait = portrait;
  }

  bool get _phoneIsPortrait => _phonePhysical.height >= _phonePhysical.width;

  /// 还没画过界面时（刚进来）直接问系统手机现在是竖是横
  bool get _phoneIsPortraitNow {
    if (_phonePhysical.width > 0) return _phoneIsPortrait;
    final s = View.of(context).physicalSize;
    return s.height >= s.width;
  }

  Resolution get _phoneResolution {
    final s = _phonePhysical;
    return Resolution(s.width.round(), s.height.round(), label: '本机');
  }

  (int, int) get _targetSize => _prefs.targetSize(phoneIsPortrait: _phoneIsPortrait);

  /// 跟随手机方向时手机可以随便转；手动选方向时，把手机界面固定在那个方向，画面正好铺满
  void _applyOrientationLock() {
    if (!_useVirtual || _prefs.followPhone) {
      DeviceShell.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else if (_prefs.portrait) {
      DeviceShell.setPreferredOrientations([DeviceOrientation.portraitUp]);
    } else {
      DeviceShell.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
  }

  // ── 声音 ───────────────────────────────────────────────────────────────

  RTCRtpTransceiver? _audioTx; // 双向的声音通道：收电脑的声音、发手机的麦克风
  MediaStreamTrack? _remoteAudio; // 电脑的声音
  MediaStream? _micStream; // 手机麦克风（开着时）
  SoundMode? _sessionMode;
  bool _canQuiet = true; // 声音模块能不能不做"通话"处理；设不了就退回通话模式
  bool _callProcessingOff = false;
  bool _micPaused = false; // 在后台：麦克风开关还开着，但先不录音
  Future<void> _sessionJob = Future.value(); // 换声音模式一次一个来（刚切走马上又回来时不会交错）
  bool _leftLive = false;

  SoundMode get _wantedMode => soundMode(
    leaving: _leftLive,
    speaker: _prefs.pcAudio,
    mic: _prefs.mic,
    inBackground: _inBackground,
    backgroundSound: _prefs.bgAudio,
    rawSound: _prefs.rawSound,
    canQuiet: _canQuiet,
  );
  bool _micStarting = false; // 正在等麦克风权限 / 打开

  /// iPhone / iPad 的声音模式（选哪个见 [soundMode]）：
  ///   喇叭开着：系统的"通话"模式，边录边放（扬声器外放，不走听筒；静音开关拨下也响），和别的 App 的声音混着放。
  ///     切到后台时麦克风先停，换成普通的"播放"——通话模式下手机音量键调的是通话音量，别的 App 的声音调不动；
  ///   喇叭关着：也是边录边放，但不做"通话"处理，别的 App 的音乐不会变响变薄。切到后台只停麦克风，声音模式不变。
  ///   喇叭开着、又开着"原声播放"：在前台和喇叭关着时一样不做"通话"处理，切到后台和喇叭开着时一样；
  ///   离开实时画面：换回界面音效用的"环境音"（静音开关拨下时不响）。
  /// 停麦克风、换模式都要重启声音模块，而和别的 App 混着放的 App 在后台不一定重启得了，没声音可"播"就会被系统挂起、
  /// 断开连接，所以实时画面里一直另外放着一段没有声音的声音（见 [keepSilent]，设置里能关）
  /// 边录边放是 WebRTC 声音模块（AudioEngine）带麦克风启动的前提，"只放"模式下它起不来
  Future<void> _audioSession({bool leaving = false}) {
    if (widget.preview || !Platform.isIOS) return Future.value();
    if (leaving) _leftLive = true;
    return _sessionJob = _sessionJob.then((_) => _applySession().timeout(const Duration(seconds: 5), onTimeout: () {}));
  }

  Future<void> _applySession() async {
    var mode = _wantedMode;
    if (mode != _sessionMode) {
      if (mode == SoundMode.quiet && !await _callProcessing(false)) {
        _canQuiet = false;
        mode = _wantedMode;
      }
      if (mode != _sessionMode) {
        _sessionMode = mode;
        try {
          await _enterMode(mode);
        } catch (_) {
          // 设不了就用系统默认的，不影响画面
        }
      }
    }
    await _pauseMic(
      pauseMic(mode: mode, mic: _prefs.mic, inBackground: _inBackground, backgroundSound: _prefs.bgAudio),
    );
    // 放在最后：前面重启声音模块、换模式都可能把它停掉
    await NativeAudio.keepAlive(_wantSilent);
  }

  bool get _wantSilent => keepSilent(
    mode: _wantedMode,
    enabled: _prefs.bgSilent,
    keepSecs: _prefs.bgKeep,
    inBackground: _inBackground,
    connected: _pc != null,
  );

  int _bgStatTick = 0;

  /// 在后台时每 5 秒告诉电脑那段没有声音的声音还在不在放（电脑写进运行记录，查"切走就断"用）
  Future<void> _reportBackground() async {
    if (!Platform.isIOS || ++_bgStatTick % 5 != 1) return;
    final playing = await NativeAudio.silentPlaying();
    if (_inBackground) _send({'t': 'bgstat', 'want': _wantSilent, 'play': playing, 'mode': _sessionMode?.name ?? ''});
  }

  Future<void> _enterMode(SoundMode mode) async {
    switch (mode) {
      case SoundMode.background:
        // 顺序不能反：声音模块还带着麦克风时换成"播放"，它会整个停掉
        await _admMute(true);
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playback,
            appleAudioCategoryOptions: {AppleAudioCategoryOption.mixWithOthers},
            appleAudioMode: AppleAudioMode.default_,
          ),
        );
      case SoundMode.call || SoundMode.quiet:
        final call = mode == SoundMode.call;
        await Sfx.quiet(); // 界面音效还在加载的话会把声音模式改回去，先等它停下
        await Helper.setAppleAudioConfiguration(
          AppleAudioConfiguration(
            appleAudioCategory: AppleAudioCategory.playAndRecord,
            appleAudioCategoryOptions: {
              // 和手机上别的 App 的声音一起放（听歌、播客不会被暂停）
              AppleAudioCategoryOption.mixWithOthers,
              AppleAudioCategoryOption.defaultToSpeaker,
              // 用蓝牙耳机的麦克风会让耳机里的声音也变成通话音质：不做"通话"处理时用手机自己的麦克风
              if (call) AppleAudioCategoryOption.allowBluetooth,
              AppleAudioCategoryOption.allowBluetoothA2DP,
            },
            appleAudioMode: call ? AppleAudioMode.videoChat : AppleAudioMode.default_,
          ),
        );
        if (call && _callProcessingOff) await _callProcessing(true);
        // 不调插件的"外放、蓝牙耳机优先"（setSpeakerphoneOnButPreferBluetooth）：它会把声音模式重设一遍、
        // 去掉"和别的 App 混着放"，再马上启用声音通道——后台在放的 YouTube、音乐就被暂停了。
        // 上面的 defaultToSpeaker 已经是外放（连着蓝牙耳机时走耳机），声音通道等 WebRTC 声音模块启动时按上面的设置自己打开。
        // 麦克风静音的方式：默认那种（系统的"人声处理"静音）每次静音 / 取消静音 iPhone 都会"滴"一声，
        // 声音模块刚启动时也会切一下，所以以前打开 App 第一次进实时画面会"滴"。
        // 换成"重启声音模块、不带麦克风"：不出声，而且关着麦克风时真的不录音（屏幕上方不再亮橙点）
        try {
          await Helper.setMicrophoneMuteMode(MicrophoneMuteMode.restartEngine);
          await Helper.setMicrophoneMuted(!_prefs.mic);
          _micPaused = false;
        } catch (_) {
          // 这台设备设不了：照旧（顶多"滴"一声），声音模式已经设好了
        }
      case SoundMode.ambient:
        await Sfx.restoreSession();
    }
  }

  /// 开 / 关系统的"通话"声音处理；改成了返回 true
  Future<bool> _callProcessing(bool on) async {
    try {
      await WebRTC.initialize(); // 声音模块是插件初始化时建的，没建好之前改不了
    } catch (_) {
      return false;
    }
    final ok = await NativeAudio.allowVoiceProcessing(on);
    if (ok) _callProcessingOff = !on;
    return ok;
  }

  /// 切到后台先不录音 / 回来接着录
  Future<void> _pauseMic(bool on) async {
    if (on == _micPaused) return;
    _micPaused = on;
    // 在后台没重启成的话，声音模块停了、却还记着麦克风开着：回来时先关一次再开，它才会真的重启
    await _admMute(true);
    if (!on && _prefs.mic) await _admMute(false);
  }

  /// iPhone / iPad：声音模块那一层的麦克风开关（静音 = 声音模块不带麦克风重启，不录音、不"滴"）
  Future<void> _admMute(bool muted) async {
    if (widget.preview || !Platform.isIOS) return;
    try {
      await Helper.setMicrophoneMuted(muted);
    } catch (_) {
      // 设不了：麦克风照旧，不影响画面和声音
    }
  }

  /// 告诉电脑：喇叭（要不要电脑的声音）、麦克风（手机的声音要不要放进电脑的虚拟麦克风）、
  /// 喇叭开着时电脑要不要静音、电脑要不要一直静音
  void _sendSound() => _send({
    't': 'sound',
    'pc': _prefs.pcAudio,
    'mic': _micStream != null,
    'pcMute': _prefs.pcMute,
    'muteAll': _prefs.muteAll,
  });

  void _toggleSpeaker() {
    setState(() => _prefs.pcAudio = !_prefs.pcAudio);
    _prefs.save(api: widget.api);
    _applySound();
  }

  void _toggleMic() {
    setState(() => _prefs.mic = !_prefs.mic);
    _prefs.save(api: widget.api);
    _applySound();
  }

  /// 喇叭、麦克风的开关变了（工具栏上点的，或者设置里点的）：照着开关办
  void _applySound() {
    _remoteAudio?.enabled = _prefs.pcAudio; // 手机这边马上静音 / 出声，不等电脑
    _soundAgain = true;
    if (!_soundBusy) unawaited(_syncSound());
  }

  bool _soundBusy = false, _soundAgain = false;

  /// 一次一个来：连着点几下，最后按最新的开关办
  Future<void> _syncSound() async {
    _soundBusy = true;
    try {
      while (_soundAgain && mounted) {
        _soundAgain = false;
        await _syncSoundOnce();
      }
    } finally {
      _soundBusy = false;
    }
  }

  Future<void> _syncSoundOnce() async {
    final pc = _pc;
    if (Platform.isIOS && pc != null && _sessionMode != null && _wantedMode != _sessionMode) {
      _sendSound(); // 电脑那边不用等手机换完
      // 声音处理的方式在麦克风打开时才定下来：先关掉，换好模式再打开
      await _stopMic(tell: false);
      if (pc != _pc) return;
      await _audioSession();
      if (pc != _pc) return;
      _lastRx = _lastPlay = _lastTx = null;
    }
    if (_prefs.mic && _micStream == null) {
      await _startMic();
    } else if (!_prefs.mic && _micStream != null) {
      await _stopMic();
    } else {
      _sendSound();
    }
  }

  /// 打开手机麦克风，录的声音从声音通道发给电脑（不用重连）
  Future<void> _startMic() async {
    final tx = _audioTx;
    if (widget.preview || tx == null || _micStream != null || _micStarting) return;
    _micStarting = true;
    try {
      await _admMute(false);
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
        'video': false,
      });
      if (_audioTx != tx || !_prefs.mic) {
        // 等权限的时候断开了 / 又关了
        for (final t in stream.getTracks()) {
          await t.stop();
        }
        await stream.dispose();
        return;
      }
      _micStream = stream;
      await tx.sender.replaceTrack(stream.getAudioTracks().first);
      _sendSound();
      if (mounted) setState(() {});
    } catch (e) {
      if (!mounted) return;
      setState(() => _prefs.mic = false);
      _prefs.save(api: widget.api);
      _showMessage('打不开手机的麦克风：请到 iPhone 设置 → Reach 里允许使用麦克风');
    } finally {
      _micStarting = false;
    }
  }

  Future<void> _stopMic({bool tell = true}) async {
    final stream = _micStream;
    _micStream = null;
    if (stream == null) return;
    try {
      await _audioTx?.sender.replaceTrack(null);
    } catch (_) {}
    for (final t in stream.getTracks()) {
      await t.stop();
    }
    await stream.dispose();
    if (tell) await _admMute(true); // 离开实时画面时不用（声音模块跟着连接一起关）
    if (tell) _sendSound();
    if (mounted) setState(() {});
  }

  // ── 连接 ───────────────────────────────────────────────────────────────

  Future<void> _connect() async {
    if (widget.preview) return _fakeConnect();
    await _disconnect();
    if (!mounted) return;
    setState(() {
      _status = '正在连接…';
      _error = null;
      _serverStatus = null;
      _stats = '';
      _net = null;
      _receivedFps = null;
      _stopSnapshots();
      _connectedAt = null;
      _connected = false;
      _resetAudioWatch();
      _screenW = _screenH = 0;
    });

    try {
      // 声音模块启动前先设好"边录边放"（每次连接都重新设：上一个连接关掉时插件可能把声音通道关了）
      _sessionMode = null;
      _canQuiet = true;
      await _audioSession();
      final pc = await createPeerConnection({'sdpSemantics': 'unified-plan', 'iceServers': []});
      _pc = pc;

      pc.onTrack = (event) async {
        if (event.track.kind == 'audio') {
          _remoteAudio = event.track;
          event.track.enabled = _prefs.pcAudio;
          return;
        }
        if (event.track.kind != 'video') return;
        if (event.streams.isNotEmpty) {
          _renderer.srcObject = event.streams.first;
        } else {
          final stream = await createLocalMediaStream('live');
          await stream.addTrack(event.track);
          _renderer.srcObject = stream;
        }
      };
      pc.onConnectionState = (state) {
        if (!mounted || pc != _pc) return;
        setState(() {
          switch (state) {
            case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
              _connected = true;
              _connectedAt = DateTime.now();
              _status = '';
              // 连上后几秒自动收起工具栏，画面更大
              Future.delayed(const Duration(seconds: 3), () {
                if (mounted && _connected && !_keyboard) _collapseBar();
              });
            case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
            case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
              _connected = false;
              _error = '连接断开了';
              _showBar = true;
              if (_inBackground && state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
                unawaited(NativeAudio.keepAlive(false)); // 连不回来了：别在后台空耗电，回来时会重连
              }
            default:
              break;
          }
        });
      };

      // 操作数据通道：触摸、鼠标、键盘、换分辨率都从这里发
      final channel = await pc.createDataChannel('input', RTCDataChannelInit()..ordered = true);
      _channel = channel;
      channel.onDataChannelState = (state) {
        if (state != RTCDataChannelState.RTCDataChannelOpen || pc != _pc) return;
        _sendSound();
        if (_prefs.mic) _startMic(); // 上次开着麦克风：接着开
        if (_keyboard) _send({'t': 'caret', 'on': true}); // 重连了：键盘还开着，接着报输入框在哪
      };
      channel.onMessage = (m) {
        if (pc == _pc && !m.isBinary) _onServerMessage(m.text);
      };

      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );
      // 声音：一条双向的声音通道。电脑的声音收到就从手机扬声器（或耳机）放出来，音量跟着手机音量键；
      // 麦克风开着时手机录的声音从这里发给电脑。喇叭、麦克风开关都在数据通道里说，不用重连
      _audioTx = await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv),
      );

      // 生成请求，并等手机的网络地址收集完（最多 2 秒），一次性发给电脑。
      // 电脑只认 Tailscale 的地址（100.x），收到它再稍等一下（同一批的其他地址）就不用干等了
      final gathered = Completer<void>();
      pc.onIceGatheringState = (state) {
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete && !gathered.isCompleted) {
          gathered.complete();
        }
      };
      pc.onIceCandidate = (c) {
        if (gathered.isCompleted || !_tailscaleCandidate.hasMatch(c.candidate ?? '')) return;
        Future.delayed(const Duration(milliseconds: 300), () {
          if (!gathered.isCompleted) gathered.complete();
        });
      };
      await pc.setLocalDescription(await pc.createOffer());
      await gathered.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      final offer = await pc.getLocalDescription();

      final want = _wantedDisplay;
      _requested = want;
      final answer = await widget.api.streamOffer(
        offer!.sdp!,
        mbps: _qualities[_prefs.quality] ?? 12,
        fps: _prefs.fps == 0 ? 60 : _prefs.fps,
        fixedFps: _prefs.fps != 0,
        virtualSize: _useVirtual ? (want.w, want.h) : null,
        mainSize: !_useVirtual && want.w > 0 ? (want.w, want.h) : null,
        scale: want.scale,
        solo: want.solo,
        cursor: want.cursor,
        remember: _prefs.rememberRate,
        adapt: _prefs.autoQuality,
        autoTop: _prefs.autoQuality,
        primary: true, // 看虚拟屏幕时总是把它设成主屏、窗口都挪过去（看完恢复）
        codec: _prefs.codec,
        fastRecover: _prefs.fastRecover,
        fec: _prefs.fec,
        audio: _prefs.pcAudio ? 1 : 2,
        muteAll: _prefs.muteAll,
        pauseBg: _prefs.pauseBg,
      );
      if (pc != _pc) return;
      await pc.setRemoteDescription(RTCSessionDescription(answer, 'answer'));
      _startAlive();

      _lastBytes = null;
      _lastFramesDecoded = null;
      _lastTotalBytes = null;
      _traffic = null;
      _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        // 心跳：电脑 4 秒收不到就当 App 被关掉了，马上收拾（不用等连接超时的二十多秒）
        _send({'t': 'hb'});
        if (_inBackground) {
          unawaited(_reportBackground());
          return; // 在后台画面是暂停的：不算网速、不当成"画面卡住"
        }
        _updateStats().whenComplete(_checkStall);
      });
    } on ApiException catch (e) {
      await _disconnect();
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      await _disconnect();
      if (mounted) setState(() => _error = '连接失败：$e');
    }
  }

  /// leaving = 真的不看了（退出、切到后台）：先告诉电脑马上收拾。
  /// 只是重连（换画质等）时不告诉——新连接一来电脑就接着用原来的虚拟屏幕，窗口也不来回挪
  Future<void> _disconnect({bool leaving = false}) async {
    _statsTimer?.cancel();
    _statsTimer = null;
    final pc = _pc;
    if (pc != null && leaving) {
      // 数据通道最快（已经连着）；再补一个 HTTP 请求，两条都在 App 被暂停前发出去
      _send({'t': 'bye'});
      unawaited(widget.api.streamStop(now: true).catchError((_) {}));
    }
    if (leaving) _stopAlive();
    if (leaving) unawaited(NativeAudio.keepAlive(false)); // 已经断开了，不用再撑着后台
    await _stopMic(tell: false);
    _pc = null;
    _channel = null;
    _audioTx = null;
    _remoteAudio = null;
    if (pc != null) {
      _renderer.srcObject = null;
      await pc.close();
    }
  }

  /// 和电脑保持一条"在线"连接，直到真的不看了（换画质重连时不断）。
  /// 网络闪断把它断了就过 2 秒再连（电脑那边断了会再等 1.5 秒看有没有心跳，App 还活着就不收拾）
  void _startAlive() {
    if (_aliveAbort != null || widget.preview) return;
    final abort = _aliveAbort = Completer<void>();
    unawaited(() async {
      while (mounted && !abort.isCompleted) {
        int? code;
        try {
          code = await widget.api.streamAlive(abort.future);
        } catch (_) {
          // 断了（或者是自己断开的）
        }
        if (code == 404 || abort.isCompleted) break; // 404 = 电脑端是老版本
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }());
  }

  void _stopAlive() {
    final abort = _aliveAbort;
    _aliveAbort = null;
    if (abort != null && !abort.isCompleted) abort.complete();
  }

  void _onServerMessage(String text) {
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      if (!mounted) return;
      setState(() {
        switch (m['t']) {
          case 'screen':
            _screenW = (m['w'] as num).toInt();
            _screenH = (m['h'] as num).toInt();
            _screenScale.value = (
              current: (m['scale'] as num?)?.toInt() ?? 0,
              allowed: [for (final v in (m['scales'] as List? ?? [])) (v as num).toInt()],
            );
            _serverStatus = null;
          case 'status':
            _serverStatus = m['msg'] as String?;
          case 'net':
            _net = NetStatus.fromJson(m);
          case 'frect':
            _fieldRect = m['ok'] == true
                ? Rect.fromLTWH(
                    (m['x'] as num).toDouble(),
                    (m['y'] as num).toDouble(),
                    (m['w'] as num).toDouble(),
                    (m['h'] as num).toDouble(),
                  )
                : null;
          case 'mic':
            if (m['ok'] == false) {
              // 电脑上没装虚拟麦克风：提示，按钮变回关
              _prefs.mic = false;
              _prefs.save(api: widget.api);
              _stopMic();
              _showMessage(m['why'] as String? ?? '电脑那边用不了麦克风');
            }
          case 'error':
            _serverStatus = null;
            _showMessage(m['msg'] as String? ?? '电脑那边出错了');
        }
      });
    } catch (_) {}
  }

  /// 出错提示：放在"实时画面设置"最上面（不盖画面），点 × 清掉；清掉的同样提示一天内不再显示。
  /// 有提示没看时，工具栏的设置按钮（齿轮）和收起后的三个点上亮一个小红点
  String? _notice;

  Future<void> _showMessage(String text) async {
    if (await LivePrefs.noticeMuted(text) || !mounted) return;
    setState(() => _notice = text);
  }

  @visibleForTesting
  LivePrefs get prefsForTest => _prefs;

  /// 自动测试用：假装电脑那边来了一条出错提示
  @visibleForTesting
  Future<void> showNoticeForTest(String text) => _showMessage(text);

  void _clearNotice() {
    final text = _notice;
    if (text == null) return;
    setState(() => _notice = null);
    unawaited(LivePrefs.muteNotice(text));
  }

  /// 打开 / 收起键盘。开着时电脑每隔一会儿报一次输入框在哪（画面按它往上顶）
  void _setKeyboard(bool on) {
    setState(() {
      _keyboard = on;
      if (!on) _fieldRect = null;
    });
    _send({'t': 'caret', 'on': on});
  }

  /// 键盘弹出来时画面往上顶多少：让电脑上正在打字的输入框正好露在键盘栏上面（本来就在上面就不顶）。
  /// iPad 的小键盘（浮动键盘）不占屏幕底部，不顶
  double _lift(BuildContext context, Rect video) {
    if (!_keyboard || _panelH <= 0) return 0;
    final media = MediaQuery.of(context);
    final insets = media.viewInsets.bottom;
    if (media.size.shortestSide >= 600 && insets < 120) return 0;
    return keyboardLift(
      field: widget.preview ? _previewField : _fieldRect,
      video: video,
      zoom: _zoom,
      pan: _pan,
      pageHeight: _area.height,
      coverTop: _area.height - insets - _panelH,
    );
  }

  /// 界面编辑器：假的"电脑上的输入框"，上下拖动换位置，看画面怎么跟着往上顶
  Widget _previewFieldBox(Rect video) {
    final f = _previewField;
    Offset at(double x, double y) =>
        Offset((video.left + x * video.width) * _zoom + _pan.dx, (video.top + y * video.height) * _zoom + _pan.dy);
    return Positioned.fromRect(
      rect: Rect.fromPoints(at(f.left, f.top), at(f.right, f.bottom)),
      child: GestureDetector(
        key: const ValueKey('preview-field'),
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (d) {
          final h = video.height * _zoom;
          if (h <= 0) return;
          setState(() {
            final top = (_previewField.top + d.delta.dy / h).clamp(0.0, 1.0 - _previewField.height);
            _previewField = Rect.fromLTWH(_previewField.left, top, _previewField.width, _previewField.height);
          });
        },
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF1A73E8), width: 1.5),
          ),
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          child: const FittedBox(
            child: Text('电脑上的输入框（可上下拖动）', style: TextStyle(color: Color(0xFF5F6368))),
          ),
        ),
      ),
    );
  }

  void _send(Map<String, Object?> message) {
    if (widget.preview) return _previewInput(message);
    final c = _channel;
    if (c == null || c.state != RTCDataChannelState.RTCDataChannelOpen) return;
    c.send(RTCDataChannelMessage(jsonEncode(message)));
  }

  /// 现在要的屏幕设置。看主屏时宽高为 0 = 保持原样；缩放 0 = 自动 / 保持原样
  _Display get _wantedDisplay {
    if (_useVirtual) {
      final (w, h) = _targetSize;
      return (w: w, h: h, scale: _prefs.virtualScale, solo: true, cursor: _prefs.showRemoteCursor);
    }
    final size = _prefs.mainSize ?? (0, 0);
    return (w: size.$1, h: size.$2, scale: _prefs.mainScale, solo: false, cursor: _prefs.showRemoteCursor);
  }

  /// 预览：假装连上了，画面区域按要的分辨率画成黑的
  // ── 界面编辑器预览：点屏幕换背景（看键盘栏、工具栏这些半透明的东西盖在不同画面上的样子） ──

  /// 这次打开界面编辑器期间记住选的背景
  static int _previewBgLast = 0;
  int _previewBg = _previewBgLast;
  static Uint8List? _previewShot; // 电脑现在的画面（选到这个背景时拍一张）
  Offset? _tapAt; // 按下的位置（占画面的比例 0~1）
  DateTime? _tapTime;
  double _tapMoved = 0;

  /// 预览时手指 / 鼠标在画面上的操作不发给电脑：只认"点一下"，点一下换一个背景
  void _previewInput(Map<String, Object?> m) {
    final now = DateTime.now();
    bool quick() => _tapTime != null && now.difference(_tapTime!) < const Duration(milliseconds: 400);
    switch (m['t']) {
      case 'touch':
        final pts = (m['p'] as List).cast<Map>();
        if (pts.length != 1) {
          _tapTime = null;
          return;
        }
        final e = pts.first;
        final at = Offset((e['x'] as num).toDouble(), (e['y'] as num).toDouble());
        if (e['s'] == 'down') {
          _tapAt = at;
          _tapTime = now;
        } else if (e['s'] == 'up') {
          // 坐标是 0~1（占画面的比例）：挪动不到 3% 算点一下
          final near = _tapAt != null && (at - _tapAt!).distance < 0.03;
          if (quick() && near) _nextPreviewBg();
          _tapTime = null;
        } else if (e['s'] == 'cancel') {
          _tapTime = null;
        }
      case 'btn':
        if (m['b'] != 'left') return;
        if (m['d'] == true) {
          _tapTime = now;
          _tapMoved = 0;
        } else {
          if (quick() && _tapMoved < 20) _nextPreviewBg();
          _tapTime = null;
        }
      case 'move':
        _tapMoved += ((m['dx'] as num?)?.abs() ?? 0) + ((m['dy'] as num?)?.abs() ?? 0);
    }
  }

  Future<void> _nextPreviewBg() async {
    var next = (_previewBg + 1) % _PreviewScreen.count;
    if (next == _PreviewScreen.realScreen) {
      try {
        _previewShot = await widget.api.screenshot(scale: 0.5, quality: 80);
      } catch (_) {
        _previewShot = null;
      }
      if (_previewShot?.isNotEmpty != true) next++; // 拍不到：跳过这个
    }
    if (!mounted) return;
    setState(() => _previewBg = _previewBgLast = next);
  }

  void _fakeConnect() {
    if (!mounted) return;
    setState(() {
      _connected = true;
      _status = '';
      _error = null;
      _serverStatus = null;
      _stats = '预览';
      // 电脑上的界面编辑器不传画面，连接情况放一个样子，方便看位置
      final kbps = (_qualities[_prefs.quality] ?? 12) * 1000;
      _net = NetStatus(kind: 'lan', path: '预览（不传画面）', kbps: kbps, fps: 60, top: kbps, loss: -1, rtt: 0);
      _applyPreviewSize();
    });
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && !_keyboard) _collapseBar();
    });
  }

  void _applyPreviewSize() {
    final want = _wantedDisplay;
    final main = _info?.main;
    _screenW = want.w > 0 ? want.w : (main?.width ?? 1920);
    _screenH = want.h > 0 ? want.h : (main?.height ?? 1080);
  }

  /// 把现在要的分辨率和缩放告诉电脑（和上次一样就不发）
  void _sendDisplay() {
    if (widget.preview) {
      if (mounted) setState(_applyPreviewSize);
      return;
    }
    if (!mounted || _pc == null) return;
    final want = _wantedDisplay;
    if (want == _requested) return;
    final old = _requested;
    _requested = want;
    _send({'t': 'res', 'w': want.w, 'h': want.h, 'scale': want.scale, 'solo': want.solo, 'cursor': want.cursor});
    if (old == null || want.w != old.w || want.h != old.h) {
      // 已经有画面时换分辨率（比如转方向）不提示：先停在上一帧，新画面一来就换
      if (old != null && _renderer.videoWidth > 0) return;
      setState(() => _serverStatus = want.w > 0 ? '正在切换到 ${want.w}×${want.h}…' : '正在恢复原来的分辨率…');
    } else if (want.solo != old.solo) {
      setState(() => _serverStatus = want.solo ? '正在把窗口挪到虚拟屏幕…' : '正在把窗口放回原处…');
    }
  }

  Future<void> _updateStats() async {
    final pc = _pc;
    if (pc == null) return;
    final reports = await pc.getStats();
    _reportAudio(reports);
    _measureTraffic(reports);
    for (final r in reports) {
      if (r.type != 'inbound-rtp' || r.values['kind'] != 'video') continue;
      final v = r.values;
      // 视频库给的时间是微秒（苹果、Windows 都是），换成毫秒。
      // 以前直接当毫秒用，算出的"每秒解出几帧"小了 1000 倍，手机一直以为视频卡住、拿每秒一张的截图盖在画面上
      final now = r.timestamp / 1000;
      final parts = <String>[];
      if (v['frameWidth'] != null) parts.add('${v['frameWidth']}×${v['frameHeight']}');
      final fps = v['framesPerSecond'];
      if (fps != null) parts.add('${(fps as num).round()} 帧/秒');
      final bytes = (v['bytesReceived'] as num?)?.toInt();
      if (bytes != null && _lastBytes != null && _lastTimestamp != null && now > _lastTimestamp!) {
        final mbps = (bytes - _lastBytes!) * 8 / ((now - _lastTimestamp!) * 1000);
        parts.add('${mbps.toStringAsFixed(1)} Mbps');
      }
      parts.add('丢包 ${v['packetsLost'] ?? 0}');
      // 手机这一秒实际解出来几帧（画面卡住时是 0，比 framesPerSecond 可靠：没帧时它干脆不给）
      final decoded = (v['framesDecoded'] as num?)?.toInt();
      if (decoded != null && _lastFramesDecoded != null && _lastTimestamp != null && now > _lastTimestamp!) {
        _receivedFps = max(0, decoded - _lastFramesDecoded!) * 1000 / (now - _lastTimestamp!);
      }
      _lastFramesDecoded = decoded;
      _lastBytes = bytes;
      _lastTimestamp = now;
      if (kDebugMode) debugPrint('实时画面：${parts.join(' · ')}');
      if (mounted) setState(() => _stats = parts.join(' · '));
      break; // 只有一路视频
    }
  }

  /// 每秒流量：整条连接（transport）收 + 发的字节；没有 transport 就把各路声音、画面加起来
  void _measureTraffic(List<StatsReport> reports) {
    int? total;
    double? at;
    for (final r in reports) {
      if (r.type != 'transport') continue;
      final rx = (r.values['bytesReceived'] as num?)?.toInt();
      final tx = (r.values['bytesSent'] as num?)?.toInt();
      if (rx == null && tx == null) continue;
      total = (total ?? 0) + (rx ?? 0) + (tx ?? 0);
      at = r.timestamp / 1000;
    }
    if (total == null) {
      for (final r in reports) {
        final b = r.type == 'inbound-rtp'
            ? r.values['bytesReceived']
            : r.type == 'outbound-rtp'
            ? r.values['bytesSent']
            : null;
        if (b is num) {
          total = (total ?? 0) + b.toInt();
          at = r.timestamp / 1000;
        }
      }
    }
    if (total == null || at == null) return;
    if (_lastTotalBytes != null && _lastTotalAt != null && at > _lastTotalAt!) {
      _traffic = max(0, total - _lastTotalBytes!) * 1000 / (at - _lastTotalAt!);
    }
    _lastTotalBytes = total;
    _lastTotalAt = at;
  }

  /// 网络那一栏显示的每秒流量。界面编辑器预览不传画面：按画质算一个样子（码率 ÷ 8）
  double? get _trafficShown => widget.preview ? (_net == null ? null : _net!.kbps * 1000 / 8) : _traffic;

  int _audioStatTick = 0;

  /// 每 3 秒告诉电脑手机这边的声音情况（电脑看完写进运行记录，排查"没声音"）：
  /// 收到电脑声音多少包、放出来多少秒、最近音量，麦克风发出多少包
  void _reportAudio(List<StatsReport> reports) {
    if (++_audioStatTick % 3 != 0) return;
    final m = <String, Object>{'t': 'astat'};
    for (final r in reports) {
      final v = r.values;
      if (v['kind'] != 'audio') continue;
      if (r.type == 'inbound-rtp') {
        if (v['packetsReceived'] is num) m['rx'] = v['packetsReceived'] as num;
        if (v['totalSamplesDuration'] is num) m['play'] = v['totalSamplesDuration'] as num;
        if (v['audioLevel'] is num) m['lvl'] = v['audioLevel'] as num;
      } else if (r.type == 'outbound-rtp') {
        if (v['packetsSent'] is num) m['tx'] = v['packetsSent'] as num;
      }
    }
    if (_sessionMode != null) m['mode'] = _sessionMode!.name;
    if (_audioKicks > 0) m['kick'] = _audioKicks;
    _send(m);
    _watchAudio(m['rx'] as num?, m['play'] as num?, m['tx'] as num?);
  }

  num? _lastRx, _lastPlay, _lastTx; // 上一次（3 秒前）的声音统计
  int _audioKicks = 0; // 这个连接里已经重启过几次声音模块
  bool _audioKicking = false;

  void _resetAudioWatch() {
    _lastRx = _lastPlay = _lastTx = null;
    _audioKicks = 0;
  }

  /// iPhone / iPad：声音模块偶尔没起来（多见于 App 刚闪退 / 被划掉又马上回到实时画面）：
  /// 电脑的声音一直收到却一秒都没放出来，或者麦克风开着却一包都没发出去，之后整个连接都没声音。
  /// 看到这样就把声音模式重新设一遍，再重启声音模块（麦克风静音来回切一下，插件就会把声音模块重建），每个连接最多两次
  void _watchAudio(num? rx, num? play, num? tx) {
    final lastRx = _lastRx, lastPlay = _lastPlay, lastTx = _lastTx;
    _lastRx = rx;
    _lastPlay = play;
    _lastTx = tx;
    if (widget.preview || !Platform.isIOS || _inBackground || _audioKicking || _audioKicks >= 2) return;
    final at = _connectedAt;
    if (at == null || DateTime.now().difference(at) < const Duration(seconds: 5)) return;
    final playDead =
        _prefs.pcAudio &&
        rx != null &&
        lastRx != null &&
        rx - lastRx > 50 &&
        play != null &&
        lastPlay != null &&
        play - lastPlay <= 0;
    final micDead = _micStream != null && tx != null && lastTx != null && tx - lastTx <= 0;
    if (!playDead && !micDead) return;
    _audioKicks++;
    unawaited(_kickAudio());
  }

  Future<void> _kickAudio() async {
    _audioKicking = true;
    final muted = _micStream == null;
    try {
      _sessionMode = null; // 声音模式可能被别的插件改掉了：光重启模块没用，要连模式一起重设
      await _audioSession();
      await Helper.setMicrophoneMuted(!muted);
      await Helper.setMicrophoneMuted(muted);
    } catch (_) {
      // 设不了就算了，不影响画面
    }
    _lastRx = _lastPlay = _lastTx = null; // 重启后重新看
    _audioKicking = false;
  }

  // ── 设置 ───────────────────────────────────────────────────────────────

  void _changeFps(int f) {
    if (f == _prefs.fps) return;
    setState(() => _prefs.fps = f);
    _prefs.save(api: widget.api);
    _connect();
  }

  /// 快捷键菜单：点一个 = 电脑上按一下这组键；-1 = 打开编辑页
  Future<void> _runShortcut(int i) async {
    if (i < 0) {
      final r = await showPcShortcutEditor(context, widget.api, _pcKeys);
      if (r != null && mounted) setState(() => _pcKeys = r);
      return;
    }
    if (i >= _pcKeys.length) return;
    final op = _pcKeys[i].op;
    if (op != null) {
      // 电脑操作（锁屏、关机、打开程序、剪贴板……）：走遥控器的接口，出错放进设置最上面的提示
      final err = await runPcOp(context, widget.api, op, powerDelay: _pcKeys[i].powerDelay);
      if (err != null && mounted) unawaited(_showMessage(err));
      return;
    }
    final keys = _pcKeys[i].keys;
    final c = _channel;
    if (c != null && c.state == RTCDataChannelState.RTCDataChannelOpen) {
      _send({'t': 'key', 'k': keys});
      return;
    }
    // 没有画面连接（界面编辑器里只是预览、或者正在重连）：直接让电脑按
    try {
      await widget.api.combo(keys);
    } catch (e) {
      unawaited(_showMessage('快捷键没按出去：$e'));
    }
  }

  void _changeQuality(String q) {
    if (q == _prefs.quality) return;
    setState(() => _prefs.quality = q);
    _prefs.save(api: widget.api);
    _connect();
  }

  void _openSettings() {
    final wasVirtual = _useVirtual;
    showLiveSettings(
      context,
      prefs: _prefs,
      phone: _phoneResolution,
      phoneIsPortrait: _phoneIsPortrait,
      virtualAvailable: _virtualAvailable,
      info: _info,
      screenScale: _screenScale,
      notice: _notice,
      onClearNotice: _clearNotice,
      onChanged: ({bool reconnect = false}) {
        _prefs.save(api: widget.api);
        _applyOrientationLock();
        _applySound();
        _pokeHandle();
        setState(() {
          if (_prefs.inputMode == InputMode.touch) _resetZoom();
        });
        if (reconnect || wasVirtual != _useVirtual) {
          _connect();
        } else {
          // 手动改方向时手机界面也会跟着转，等它转完再发
          _orientationDebounce(_sendDisplay);
        }
      },
    );
  }

  void _toggleInputMode() {
    setState(() {
      _prefs.inputMode = _prefs.inputMode == InputMode.touch ? InputMode.mouse : InputMode.touch;
      if (_prefs.inputMode == InputMode.touch) _resetZoom();
    });
    _prefs.save(api: widget.api);
    _sendDisplay(); // 模拟指针时电脑画面里不画鼠标，换模式要告诉电脑
    // 不弹提示（会在底部挡一条），工具栏上的按钮图标已经变了
  }

  void _resetZoom() {
    _zoom = 1;
    _pan = Offset.zero;
  }

  void _onPinch(Offset focal, double scale, Offset pan) {
    setState(() {
      final newZoom = (_zoom * scale).clamp(1.0, 6.0);
      // 以两指中间为中心放大，同时跟着手指平移
      var p = focal - (focal - _pan) * (newZoom / _zoom) + pan;
      p = Offset(p.dx.clamp(_area.width * (1 - newZoom), 0.0), p.dy.clamp(_area.height * (1 - newZoom), 0.0));
      _zoom = newZoom;
      _pan = p;
    });
  }

  // ── 界面 ───────────────────────────────────────────────────────────────

  /// 画面（等比缩放后居中）在页面里的位置
  Rect _videoRect(Size area) {
    final vw = _renderer.videoWidth > 0 ? _renderer.videoWidth : _screenW;
    final vh = _renderer.videoHeight > 0 ? _renderer.videoHeight : _screenH;
    if (vw <= 0 || vh <= 0 || area.isEmpty) return Offset.zero & area;
    final scale = min(area.width / vw, area.height / vh);
    final w = vw * scale, h = vh * scale;
    return Rect.fromLTWH((area.width - w) / 2, (area.height - h) / 2, w, h);
  }

  @override
  Widget build(BuildContext context) {
    _trackPhone(context);
    final noPicture = _noPicture;
    final waiting =
        _error ??
        (_status.isNotEmpty ? _status : _serverStatus) ??
        (_connected && !widget.preview && _renderer.videoWidth == 0 && _snapshot == null
            ? (noPicture && _net != null ? _noPictureText(_net!) : '正在准备画面…')
            : null);
    final health = netHealth(_net, noPicture: noPicture);
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      // 只听不抢：点、拖、移动鼠标、滚轮都照常给画面，顺便让淡出的"三个点"露出来
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _pokeHandle,
        onPointerMove: _pokeHandle,
        onPointerHover: _pokeHandle,
        onPointerSignal: _pokeHandle,
        child: Stack(
          children: [
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  _area = constraints.biggest;
                  final rect = _videoRect(_area);
                  final screenW = _screenW > 0 ? _screenW : max(_renderer.videoWidth, 1);
                  // 键盘弹出来时整个画面（连同点击）往上顶，让电脑上的输入框露在键盘栏上面
                  return TweenAnimationBuilder<double>(
                    tween: Tween(end: _lift(context, rect)),
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    builder: (context, lift, child) => Transform.translate(offset: Offset(0, -lift), child: child),
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: ClipRect(
                            child: Transform(
                              transform: Matrix4.identity()
                                ..translateByDouble(_pan.dx, _pan.dy, 0, 1)
                                ..scaleByDouble(_zoom, _zoom, 1, 1),
                              child: widget.preview
                                  ? _PreviewScreen(rect: rect, background: _previewBg, shot: _previewShot)
                                  : Stack(
                                      children: [
                                        Positioned.fill(child: RTCVideoView(_renderer)),
                                        if (_snapshot != null)
                                          Positioned.fromRect(
                                            rect: rect,
                                            child: Image.memory(
                                              _snapshot!,
                                              key: const ValueKey('live-snapshot'),
                                              fit: BoxFit.contain,
                                              gaplessPlayback: true, // 换下一张时不闪黑
                                            ),
                                          ),
                                      ],
                                    ),
                            ),
                          ),
                        ),
                        if (_connected && _ready)
                          Positioned.fill(
                            child: _prefs.inputMode == InputMode.touch
                                ? TouchInputLayer(
                                    videoRect: rect,
                                    send: _send,
                                    holdDrag: _prefs.holdDrag,
                                    holdMs: _prefs.holdMs,
                                  )
                                : MouseInputLayer(
                                    videoRect: rect,
                                    screenWidth: screenW,
                                    zoom: _zoom,
                                    pan: _pan,
                                    localPointer: _prefs.localPointer,
                                    pointerSpeed: _prefs.pointerSpeed,
                                    scrollSpeed: _prefs.scrollSpeed,
                                    scrollStrip: _prefs.scrollStrip,
                                    stripInvert: _prefs.stripInvert,
                                    stripLeft: _prefs.stripLeft,
                                    stripPos: _prefs.stripPos,
                                    stripSize: _prefs.stripSize,
                                    pointerSize: _prefs.pointerSize,
                                    holdDrag: _prefs.holdDrag,
                                    holdMs: _prefs.holdMs,
                                    send: _send,
                                    onPinch: _onPinch,
                                  ),
                          ),
                        if (widget.preview && _keyboard) _previewFieldBox(rect),
                      ],
                    ),
                  );
                },
              ),
            ),
            if (waiting != null)
              IgnorePointer(
                ignoring: _error == null,
                child: Center(
                  child: Container(
                    margin: const EdgeInsets.all(24),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_error == null) const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text(
                          waiting,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 12),
                          FilledButton.tonalIcon(
                            key: const ValueKey('reconnect'),
                            onPressed: _connect,
                            icon: const Icon(Icons.refresh),
                            label: const Text('重新连接'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            if (_showBar) _topBar(context, health) else _barHandle(),
            // 工具栏收起时，左上角一直留一个小小的连接情况（点得穿，不挡操作）
            if (!_showBar && _net != null && _prefs.showNet && _prefs.netWhenCollapsed)
              Positioned(
                top: 0,
                left: 0,
                child: SafeArea(
                  child: IgnorePointer(
                    child: Container(
                      key: const ValueKey('net-badge-floating'),
                      margin: const EdgeInsets.all(8),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(color: Colors.black45, borderRadius: BorderRadius.circular(10)),
                      child: NetBadge(text: netSummary(_net!, compact: true), health: health, fontSize: 11),
                    ),
                  ),
                ),
              ),
            if (_keyboard)
              Positioned(
                left: 0,
                right: 0,
                bottom: MediaQuery.viewInsetsOf(context).bottom,
                child: MeasureSize(
                  onSize: (s) {
                    if (mounted && s.height != _panelH) setState(() => _panelH = s.height);
                  },
                  child: KeyboardPanel(
                    send: _send,
                    api: widget.api,
                    scale: _prefs.keyBarSize,
                    showClose: !(_prefs.kbButton && _prefs.kbBarNoClose),
                    onClose: () => _setKeyboard(false),
                  ),
                ),
              ),
            // 底部胶囊条：放在系统横条的上方（最底下那一条，手指一滑就回手机主屏了）。键盘开着时让给键盘栏
            if (_connected && _ready && _prefs.homeBar && !_keyboard)
              Positioned(
                left: 0,
                right: 0,
                bottom: max(0.0, MediaQuery.viewPaddingOf(context).bottom - 6) + _prefs.homeBarLift,
                child: Center(
                  heightFactor: 1,
                  child: HomeBar(
                    key: const ValueKey('home-bar'),
                    length: _prefs.homeBarLength,
                    thickness: _prefs.homeBarThick,
                    clear: _prefs.homeBarClear,
                    pull: _prefs.homeBarPull,
                    nearOnly: _prefs.homeBarNear,
                    onSwitch: (way, back) => _send({'t': 'app', 'd': way, if (back) 'back': true}),
                    onTaskView: () => _send({
                      't': 'key',
                      'k': ['win', 'tab'],
                    }),
                    onTaskbar: _prefs.homeBarTaskbar
                        ? () => _send({
                            't': 'key',
                            'k': ['win', 'b'],
                          })
                        : null,
                  ),
                ),
              ),
            // 键盘按钮放最上层：键盘栏盖不住它
            if (_prefsReady && _prefs.kbButton) _keyboardButton(),
          ],
        ),
      ),
    );
  }

  /// 连上 4 秒了还一帧画面都没有
  bool get _noPicture =>
      _connected &&
      !widget.preview &&
      _renderer.videoWidth == 0 &&
      _connectedAt != null &&
      DateTime.now().difference(_connectedAt!) > const Duration(seconds: 4);

  /// 视频卡住了：一帧都没来过，或者电脑在发（每秒 3 帧以上）手机却一帧都没收到。
  /// 画面不动时电脑本来就不发新帧，那不算卡（老版本电脑端不报发了几帧，就只看"一帧都没来过"）
  bool get _videoStalled {
    if (!_connected || widget.preview) return false;
    if (_noPicture) return true;
    return _renderer.videoWidth > 0 && (_receivedFps ?? 1) < 0.5 && (_net?.sent ?? -1) >= 3;
  }

  /// 每秒看一次：卡住 3 秒（一帧都没来过就不再多等）开始每秒要一张截图，视频恢复就停
  void _checkStall() {
    if (!mounted) return;
    if (!_videoStalled) {
      _stalledSince = null;
      if (_snapshotOn || _snapshot != null) setState(_stopSnapshots);
      return;
    }
    final since = _stalledSince ??= DateTime.now();
    if (_snapshotOn || (!_noPicture && DateTime.now().difference(since) < const Duration(seconds: 3))) return;
    _snapshotOn = true;
    unawaited(_snapshotLoop(++_snapshotGen, _pc));
  }

  void _stopSnapshots() {
    _snapshotGen++;
    _snapshotOn = false;
    _snapshot = null;
    _stalledSince = null;
  }

  Future<void> _snapshotLoop(int gen, RTCPeerConnection? pc) async {
    while (mounted && gen == _snapshotGen && pc != null && pc == _pc) {
      final started = DateTime.now();
      try {
        final img = await widget.api.streamSnapshot();
        if (img != null && mounted && gen == _snapshotGen) setState(() => _snapshot = img);
      } catch (_) {
        // 这一张没拿到（网太差超时），下一秒再试
      }
      final left = const Duration(seconds: 1) - DateTime.now().difference(started);
      if (left > Duration.zero) await Future<void>.delayed(left);
    }
  }

  String _noPictureText(NetStatus n) {
    final lines = ['画面还没传过来', netSummary(n, receivedFps: _receivedFps, traffic: _traffic)];
    if (n.isRelay) {
      lines.add('现在绕道中转服务器，网速很慢，电脑已自动降低画质');
    } else if (n.loss >= 10) {
      lines.add('路上丢包很多，电脑正在自动降低画质');
    }
    return lines.join('\n');
  }

  /// 工具栏收起后留一个"三个点"小按钮：没有底色，三个灰点的颜色跟着下面的画面变（像 iOS：画面亮时偏黑、
  /// 暗时偏白）。点它把工具栏叫回来；按住拖动可以放到任意位置，松手后记住（和电脑上的界面编辑器共用）
  /// 收起工具栏（只剩"三个点"）
  void _collapseBar() {
    setState(() => _showBar = false);
    _handleTimer?.cancel();
    _handleTimer = null;
    _pokeHandle();
  }

  /// 有操作（点、拖、移动鼠标、滚轮）："三个点"露出来，重新开始计时
  void _pokeHandle([Object? _]) {
    if (!_prefs.handleAutoHide || _showBar) {
      _handleTimer?.cancel();
      if (_handleHidden) setState(() => _handleHidden = false);
      return;
    }
    if (_handleHidden) setState(() => _handleHidden = false);
    // 移动时事件很多，最多每 0.2 秒重新计时一次
    final now = DateTime.now();
    if ((_handleTimer?.isActive ?? false) && now.difference(_handlePoked) < const Duration(milliseconds: 200)) return;
    _handlePoked = now;
    _handleTimer?.cancel();
    _handleTimer = Timer(Duration(seconds: _prefs.handleHideSecs), () {
      if (mounted && _prefs.handleAutoHide && !_showBar) setState(() => _handleHidden = true);
    });
  }

  /// 画面上可以拖动的键盘按钮（设置里打开）：一直在，点一下打开键盘，再点一下收起
  Widget _keyboardButton() {
    final size = 48.0 * _prefs.kbSize;
    return Positioned.fill(
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: LayoutBuilder(
            builder: (context, box) {
              final w = max(0.0, box.maxWidth - size), h = max(0.0, box.maxHeight - size);
              return Stack(
                children: [
                  Positioned(
                    left: _prefs.kbX * w,
                    top: _prefs.kbY * h,
                    child: GestureDetector(
                      key: const ValueKey('kb-float'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        Sfx.press();
                        _setKeyboard(!_keyboard);
                      },
                      onPanUpdate: (d) => setState(() {
                        if (w > 0) _prefs.kbX = (_prefs.kbX + d.delta.dx / w).clamp(0.0, 1.0);
                        if (h > 0) _prefs.kbY = (_prefs.kbY + d.delta.dy / h).clamp(0.0, 1.0);
                      }),
                      onPanEnd: (_) => _prefs.save(api: widget.api),
                      child: Container(
                        width: size,
                        height: size,
                        decoration: BoxDecoration(
                          color: const Color(0xB31C1D20),
                          shape: BoxShape.circle,
                          border: Border.all(color: const Color(0x33FFFFFF), width: 0.8),
                        ),
                        child: Icon(
                          _keyboard ? Icons.keyboard_hide_rounded : Icons.keyboard_rounded,
                          size: size * 0.5,
                          color: const Color(0xE6FFFFFF),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _barHandle() {
    final scale = _prefs.handleSize;
    // 点得到的范围：至少 32，点越大范围越大
    final size = max(32.0, 48.0 * scale);
    final hidden = _handleHidden && _prefs.handleAutoHide && _notice == null; // 有提示没看时不淡出
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, box) {
          // 整块屏幕都能放（不缩在安全区里），handleSpot 只避开刘海、圆角和底部横条
          final dots = _AdaptiveDots.sizeAt(scale);
          final w = max(1.0, box.maxWidth - dots.width), h = max(1.0, box.maxHeight - dots.height);
          final spot = handleSpot(
            screen: box.biggest,
            safe: MediaQuery.viewPaddingOf(context),
            dots: dots,
            fx: _prefs.handleX,
            fy: _prefs.handleY,
          );
          return Stack(
            children: [
              Positioned(
                left: spot.dx - size / 2,
                top: spot.dy - size / 2,
                // 淡出后点不到：那里的点击照常给电脑，同时三个点重新露出来
                child: IgnorePointer(
                  ignoring: hidden,
                  child: AnimatedOpacity(
                    key: const ValueKey('bar-handle-fade'),
                    opacity: hidden ? 0 : 1,
                    duration: Duration(milliseconds: hidden ? 600 : 150),
                    child: GestureDetector(
                      key: const ValueKey('bar-handle'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _showBar = true),
                      onPanUpdate: (d) => setState(() {
                        _prefs.handleX = (_prefs.handleX + d.delta.dx / w).clamp(0.0, 1.0);
                        _prefs.handleY = (_prefs.handleY + d.delta.dy / h).clamp(0.0, 1.0);
                      }),
                      onPanEnd: (_) => _prefs.save(api: widget.api),
                      child: Tooltip(
                        message: '显示工具栏（按住可拖动）',
                        child: SizedBox.square(
                          dimension: size,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              _AdaptiveDots(scale: scale),
                              // 有出错提示没看：右上角一个小红点（点开工具栏就看到）
                              if (_notice != null)
                                Positioned(
                                  top: size / 2 - 10 * scale,
                                  right: size / 2 - 15 * scale,
                                  child: Container(
                                    key: const ValueKey('bar-handle-alert'),
                                    width: 6 * scale + 2,
                                    height: 6 * scale + 2,
                                    decoration: const BoxDecoration(color: Color(0xFFFF5A4A), shape: BoxShape.circle),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 工具栏第二行：连接情况（线路、画质、收到几帧、丢包、延迟）。独占一行，竖着拿手机也看得全
  Widget _netLine(NetHealth health) {
    if (!_prefs.showNet || (_net == null && _stats.isEmpty)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: _net != null
            ? NetBadge(
                key: const ValueKey('net-badge'),
                text: netSummary(_net!, receivedFps: _receivedFps, traffic: _trafficShown),
                health: health,
              )
            : Text(
                _stats,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
      ),
    );
  }

  /// 工具栏左上角：现在的分辨率（点一下直接换方案）
  Widget _resolutionMenu() {
    final main = _info?.main;
    // 顶部工具栏里关掉了"分辨率"：不显示（还能在实时画面设置里换）
    if (!_prefs.barRes || !_ready || (!_useVirtual && main == null)) return const SizedBox.shrink();
    final want = _wantedDisplay;
    // 只显示简称：本机 / 1080p / 2K / 4K，自己的方案写 宽×高；主屏没改是"原样"
    final current = _useVirtual
        ? _prefs.resolutionName(_phoneResolution, want.w, want.h)
        : want.w > 0
        ? resolutionShort(want.w, want.h)
        : '原样';
    // 看虚拟屏幕：本机 / 预设 / 自己保存的方案；看主屏：原样 / 显示器支持的分辨率
    final items = <(String, String, bool)>[
      if (_useVirtual)
        for (final r in _prefs.schemes(_phoneResolution)) (r.text, r.title, _prefs.resolution == r)
      else ...[
        ('', '原样 ${main!.originalWidth}×${main.originalHeight}', _prefs.mainSize == null),
        for (final m in main.modes) ('${m.$1}×${m.$2}', '${m.$1}×${m.$2}', _prefs.mainSize == m),
      ],
    ];
    return ReachMenuButton<String>(
      key: const ValueKey('resolution-menu'),
      tooltip: '换分辨率',
      onSelected: _pickResolution,
      entries: [
        for (final (value, title, selected) in items)
          ReachMenuEntry(
            value,
            title,
            selected: selected,
            detail: title == value
                ? null
                : value.isEmpty
                ? null
                : value,
          ),
        const ReachMenuEntry.divider(),
        const ReachMenuEntry('__manage', '管理方案…'),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 竖着拿手机、按钮多时地方小：字自动缩小，不挤出去
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                current,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const Icon(Icons.arrow_drop_down, color: Colors.white),
        ],
      ),
    );
  }

  void _pickResolution(String value) {
    if (value == '__manage') return _openSettings();
    setState(() {
      if (_useVirtual) {
        final r = _prefs.schemes(_phoneResolution).firstWhere((r) => r.text == value);
        _prefs.selectScheme(r);
      } else {
        final parts = value.split('×');
        _prefs.mainSize = value.isEmpty ? null : (int.parse(parts[0]), int.parse(parts[1]));
      }
    });
    _prefs.save(api: widget.api);
    _sendDisplay();
  }

  /// 顶部工具栏里可以自己选放不放的按钮（实时画面设置最下面"顶部工具栏"里选）
  Widget? _barButton(String item) {
    const white = Colors.white;
    const off = Colors.white54;
    switch (item) {
      case 'input':
        final touch = _prefs.inputMode == InputMode.touch;
        return IconButton(
          key: const ValueKey('bar-input'),
          icon: Icon(touch ? Icons.radio_button_checked_rounded : Icons.mouse, color: white),
          tooltip: touch ? '现在：直接触控（点一下换成鼠标）' : '现在：鼠标（点一下换成直接触控）',
          onPressed: _toggleInputMode,
        );
      case 'keyboard':
        return IconButton(
          key: const ValueKey('bar-keyboard'),
          icon: const Icon(Icons.keyboard, color: white),
          tooltip: '键盘',
          onPressed: () => _setKeyboard(!_keyboard),
        );
      case 'speaker':
        final on = _prefs.pcAudio;
        return IconButton(
          key: const ValueKey('bar-speaker'),
          icon: Icon(on ? Icons.volume_up : Icons.volume_off, color: on ? white : off),
          tooltip: on ? '喇叭开着：手机在放电脑的声音（点一下静音）' : '喇叭关着（点一下在手机上放电脑的声音）',
          onPressed: _toggleSpeaker,
        );
      case 'mic':
        final on = _prefs.mic;
        return IconButton(
          key: const ValueKey('bar-mic'),
          icon: Icon(on ? Icons.mic : Icons.mic_off, color: on ? white : off),
          tooltip: on ? '麦克风开着：你说的话传到电脑（点一下关）' : '麦克风关着（点一下把手机的声音传到电脑）',
          onPressed: _toggleMic,
        );
      case 'settings':
        return IconButton(
          key: const ValueKey('bar-settings'),
          icon: Badge(
            key: const ValueKey('bar-settings-alert'),
            isLabelVisible: _notice != null,
            smallSize: 8,
            backgroundColor: const Color(0xFFFF5A4A),
            child: const Icon(Icons.settings, color: white),
          ),
          tooltip: '实时画面设置（屏幕、分辨率、操作方式、顶部放哪些按钮）',
          onPressed: _ready ? _openSettings : null,
        );
      case 'quality':
        // 自动：显示电脑现在的码率算哪一档（清晰 / 标准…），右上角小 A（网慢、不在家时会变）
        final autoQ = _prefs.autoQuality;
        final nowKbps = _net?.kbps ?? (_qualities['自动']! * 1000);
        final nowRate = NetStatus.mbps(nowKbps);
        return ReachMenuButton<String>(
          key: const ValueKey('bar-quality'),
          tooltip: '画质',
          onSelected: _changeQuality,
          entries: [
            for (final q in _qualities.keys)
              ReachMenuEntry(
                q,
                q,
                selected: q == _prefs.quality,
                detail: q == '自动' ? (autoQ ? '现在 $nowRate' : '按网速调') : '${_qualities[q]} Mbps',
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: autoQ
                ? AutoLabel(key: const ValueKey('bar-quality-auto'), text: LivePrefs.qualityTier(nowKbps), auto: true)
                : Text(_prefs.quality, style: const TextStyle(color: white)),
          ),
        );
      case 'fps':
        final auto = _prefs.fps == 0;
        // 自动：显示电脑现在实际用的帧数（网慢降画质时会变）
        final now = auto ? (_net?.fps ?? 60) : _prefs.fps;
        return ReachMenuButton<int>(
          key: const ValueKey('bar-fps'),
          tooltip: auto ? '帧率：自动（现在 $now 帧/秒）' : '帧率：每秒 $now 帧',
          onSelected: _changeFps,
          entries: [
            for (final f in LivePrefs.fpsChoices)
              ReachMenuEntry(
                f,
                f == 0 ? '自动' : '$f 帧/秒',
                selected: f == _prefs.fps,
                detail: f == 0 ? '现在 $now 帧' : null,
              ),
          ],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
            child: AutoLabel(text: '$now', auto: auto),
          ),
        );
      case 'shortcuts':
        final shown = [
          for (final (i, s) in _pcKeys.indexed)
            if (s.on) (i, s),
        ];
        return ReachMenuButton<int>(
          key: const ValueKey('bar-shortcuts'),
          tooltip: '快捷键',
          onSelected: _runShortcut,
          entries: [
            for (final (i, s) in shown)
              ReachMenuEntry(i, s.name, icon: s.iconData, detail: s.combo, key: ValueKey('pcs-menu-$i')),
            if (shown.isNotEmpty) const ReachMenuEntry.divider(),
            const ReachMenuEntry(-1, '编辑快捷键…', icon: Icons.edit_outlined, key: ValueKey('pcs-menu-edit')),
          ],
          child: const Padding(
            padding: EdgeInsets.all(8),
            child: Icon(Icons.grid_view, color: white),
          ),
        );
      case 'pcvol':
        return Builder(
          builder: (anchor) => IconButton(
            key: const ValueKey('bar-pcvol'),
            icon: const Icon(Icons.speaker, color: white),
            tooltip: '电脑音量',
            onPressed: () {
              Sfx.press();
              showReachPopover(
                anchor,
                below: _barKey,
                child: PcVolumeSlider(api: widget.api),
              );
            },
          ),
        );
      case 'reconnect':
        return IconButton(
          key: const ValueKey('bar-reconnect'),
          icon: const Icon(Icons.refresh, color: white),
          tooltip: '重新连接',
          onPressed: _connect,
        );
    }
    return null;
  }

  Widget _topBar(BuildContext context, NetHealth health) {
    return Positioned(top: 0, left: 0, right: 0, child: _topBarBody(context, health));
  }

  /// 工具栏按设置的大小缩放：先按"屏幕宽 ÷ 倍数"排好，再整体缩放到屏幕宽，
  /// 所以缩小后按钮还是排满一整行、贴着顶部，点的位置也跟着缩放
  Widget _scaledBar(Widget child) {
    final s = _prefs.barSize;
    if ((s - 1).abs() < 0.01) return child;
    return LayoutBuilder(
      builder: (context, box) => FittedBox(
        key: const ValueKey('bar-scaled'),
        fit: BoxFit.fitWidth,
        alignment: Alignment.topCenter,
        child: SizedBox(width: box.maxWidth / s, child: child),
      ),
    );
  }

  Widget _topBarBody(BuildContext context, NetHealth health) {
    const white = Colors.white;
    return Container(
      color: Colors.black54,
      child: SafeArea(
        bottom: false,
        child: IconButtonTheme(
          // 按钮紧凑一点，竖着拿手机时一排也放得下
          data: IconButtonThemeData(style: IconButton.styleFrom(visualDensity: VisualDensity.compact)),
          child: _scaledBar(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LayoutBuilder(
                  key: _barKey,
                  // 按钮多、竖着拿手机时一行放不下：中间这组按钮可以左右滑（先露出最右边的），
                  // 左边分辨率（开着时）至少留 60 宽，关闭和收起按钮一直在两头
                  builder: (context, box) => Row(
                    children: [
                      IconButton(
                        icon: const Icon(Icons.close, color: white),
                        tooltip: '关闭',
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                      Expanded(
                        child: Align(alignment: Alignment.centerLeft, child: _resolutionMenu()),
                      ),
                      ConstrainedBox(
                        // 分辨率关掉时它那 60 宽也让给中间的按钮
                        constraints: BoxConstraints(
                          maxWidth: max(0.0, box.maxWidth - 2 * 48 - (_prefs.barRes ? 60 : 0)),
                        ),
                        child: SingleChildScrollView(
                          key: const ValueKey('bar-items'),
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_zoom > 1.01)
                                IconButton(
                                  icon: const Icon(Icons.zoom_out_map, color: white),
                                  tooltip: '还原画面大小',
                                  onPressed: () => setState(_resetZoom),
                                ),
                              if (_prefsReady)
                                for (final item in _prefs.bar) ?_barButton(item),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.expand_less, color: white),
                        tooltip: '收起工具栏',
                        onPressed: _collapseBar,
                      ),
                    ],
                  ),
                ),
                _netLine(health),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 预览时的"画面"（界面编辑器里不传画面）。点屏幕换背景，看半透明的键盘栏、工具栏盖在各种画面上的样子：
/// 黑屏、电脑现在的画面、浅色网页、深色代码编辑器、桌面壁纸
class _PreviewScreen extends StatelessWidget {
  const _PreviewScreen({required this.rect, this.background = 0, this.shot});

  final Rect rect;
  final int background;
  final Uint8List? shot;

  static const count = 5;
  static const realScreen = 1;

  @override
  Widget build(BuildContext context) {
    final Widget content = switch (background) {
      realScreen when shot != null => Image.memory(shot!, fit: BoxFit.cover, gaplessPlayback: true),
      2 => const CustomPaint(painter: _FakePagePainter(dark: false)),
      3 => const CustomPaint(painter: _FakePagePainter(dark: true)),
      4 => const DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0B2A5B), Color(0xFF1F6FD1), Color(0xFF8FC3F2)],
          ),
        ),
      ),
      _ => const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Text('预览：点屏幕换背景', style: TextStyle(color: Colors.white38)),
        ),
      ),
    };
    return Stack(
      children: [
        Positioned.fromRect(
          rect: rect,
          child: Container(
            key: const ValueKey('live-preview'),
            foregroundDecoration: BoxDecoration(border: Border.all(color: Colors.white24)),
            child: ClipRect(
              child: SizedBox.expand(key: ValueKey('preview-bg-$background'), child: content),
            ),
          ),
        ),
      ],
    );
  }
}

/// 假的网页（浅色）/ 代码编辑器（深色）：一行行长短不一的"字"
class _FakePagePainter extends CustomPainter {
  const _FakePagePainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = dark ? const Color(0xFF1E1E1E) : Colors.white);
    final u = size.shortestSide / 40; // 一行的高度
    // 顶上一条（浏览器地址栏 / 编辑器标签页）
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, u * 1.8),
      Paint()..color = dark ? const Color(0xFF2D2D2D) : const Color(0xFFF1F3F4),
    );
    final colors = dark
        ? const [Color(0xFF569CD6), Color(0xFFCE9178), Color(0xFF9CDCFE), Color(0xFF6A9955), Color(0xFFD4D4D4)]
        : const [Color(0xFF202124), Color(0xFF5F6368), Color(0xFF1A73E8), Color(0xFF5F6368), Color(0xFF3C4043)];
    final widths = [0.55, 0.8, 0.35, 0.7, 0.62, 0.2, 0.75, 0.5, 0.85, 0.4];
    var y = u * 3;
    var i = 0;
    while (y < size.height - u) {
      final w = widths[i % widths.length];
      final indent = dark ? (i % 4) * u * 1.2 : 0.0;
      final left = (dark ? u * 3 : size.width * 0.12) + indent;
      final right = dark ? size.width * 0.9 : size.width * 0.88;
      final paint = Paint()
        ..color = colors[i % colors.length].withValues(alpha: dark ? 0.9 : (i % 6 == 0 ? 0.9 : 0.55));
      final h = (!dark && i % 6 == 0) ? u * 0.9 : u * 0.5; // 网页里隔几行一个标题
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(left, y, (right - left) * w, h), Radius.circular(h / 3)),
        paint,
      );
      y += (!dark && i % 6 == 5) ? u * 2.2 : u * 1.25;
      i++;
    }
  }

  @override
  bool shouldRepaint(_FakePagePainter old) => old.dark != dark;
}

/// 三个灰点：每个点只显示它正下方那一小块画面"去色 → 反色 → 往中灰拉"后的样子，
/// 所以画面白的地方点是深灰、黑的地方是浅灰，本身没有底色
class _AdaptiveDots extends StatelessWidget {
  const _AdaptiveDots({this.scale = 1});

  final double scale;

  static Size sizeAt(double scale) => Size(31 * scale, 7 * scale);

  // 亮度 L（0–255）→ 204 − 0.6·L：白底约 51（深灰），黑底约 204（浅灰）
  static const _filter = ColorFilter.matrix(<double>[
    -0.1276, -0.4291, -0.0433, 0, 204, //
    -0.1276, -0.4291, -0.0433, 0, 204, //
    -0.1276, -0.4291, -0.0433, 0, 204, //
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    Widget dot() => ClipOval(
      child: BackdropFilter(
        filter: _filter,
        child: SizedBox.square(dimension: 7 * scale),
      ),
    );
    return Row(mainAxisSize: MainAxisSize.min, spacing: 5 * scale, children: [dot(), dot(), dot()]);
  }
}
