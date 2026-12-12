import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart';
import '../live/input_layers.dart';
import '../live/live_prefs.dart';
import '../live/live_settings_sheet.dart';

/// 实时看电脑屏幕并操作（WebRTC）。
///
/// 手机先生成请求（offer：收视频 + 一条"操作数据通道"），通过遥控器接口发给电脑，电脑回答（answer）后，
/// 视频直接经 Tailscale 点对点传过来，由 iPhone 的硬件解码器播放；手指操作从数据通道发回电脑。
///
/// 可以看"虚拟屏幕"（电脑多出一块屏，分辨率和方向由手机定）或"电脑主屏"。
/// 操作方式有两种：直接触控（像平板）、鼠标（手机当触控板）。
class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key, required this.api});

  final RemoteApi api;

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

/// 画质档位：名字 → 码率（Mbps）
const _qualities = {'流畅': 6, '标准': 12, '清晰': 20};

class _LiveScreenState extends State<LiveScreen> with WidgetsBindingObserver {
  final _renderer = RTCVideoRenderer();
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  Timer? _statsTimer;
  String _status = '正在连接…';
  String? _error;
  String? _serverStatus; // 电脑发来的进度（比如"正在准备 1920×1080 的屏幕…"）
  String _stats = '';
  bool _showBar = true;
  bool _connected = false;
  bool _keyboard = false;
  int? _lastBytes;
  double? _lastTimestamp;

  LivePrefs _prefs = LivePrefs();
  bool _virtualAvailable = false;
  bool _ready = false;

  /// 电脑那边正在被看的屏幕大小（像素）
  int _screenW = 0, _screenH = 0;
  (int, int)? _requestedSize;
  final _orientationDebounce = Debouncer(const Duration(milliseconds: 600));

  // 鼠标模式下手机本地的放大和平移（只影响手机上怎么显示）
  double _zoom = 1;
  Offset _pan = Offset.zero;
  Size _area = Size.zero;

  bool get _useVirtual => _prefs.virtualScreen && _virtualAvailable;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 看画面时手机不会自动锁屏；离开这个页面就恢复
    WakelockPlus.enable();
    _renderer.onResize = () {
      if (mounted) setState(() {});
    };
    _start();
  }

  Future<void> _start() async {
    await _renderer.initialize();
    _prefs = await LivePrefs.load();
    try {
      _virtualAvailable = await widget.api.virtualDisplayAvailable();
    } catch (_) {
      _virtualAvailable = false; // 老版本的电脑端没有这个接口
    }
    if (!mounted) return;
    setState(() => _ready = true);
    _applyOrientationLock();
    _connect();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _orientationDebounce.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([]);
    WakelockPlus.disable();
    _disconnect();
    _renderer.dispose();
    super.dispose();
  }

  /// 切到后台时 iOS 会暂停 App，连接反正会断，干脆主动断开；回来时自动重连
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _disconnect();
    } else if (state == AppLifecycleState.resumed && _pc == null && _ready) {
      _connect();
    }
  }

  /// 手机转动了（屏幕尺寸变了）
  @override
  void didChangeMetrics() {
    if (_useVirtual && _prefs.followPhone) _orientationDebounce(_sendResolution);
  }

  // ── 手机屏幕信息 ───────────────────────────────────────────────────────

  Size get _phonePhysical => WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;

  bool get _phoneIsPortrait {
    final s = _phonePhysical;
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
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else if (_prefs.portrait) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    } else {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    }
  }

  // ── 连接 ───────────────────────────────────────────────────────────────

  Future<void> _connect() async {
    await _disconnect();
    if (!mounted) return;
    setState(() {
      _status = '正在连接…';
      _error = null;
      _serverStatus = null;
      _stats = '';
      _connected = false;
      _screenW = _screenH = 0;
    });

    try {
      final pc = await createPeerConnection({'sdpSemantics': 'unified-plan', 'iceServers': []});
      _pc = pc;

      pc.onTrack = (event) async {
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
              _status = '';
              // 连上后几秒自动收起工具栏，画面更大
              Future.delayed(const Duration(seconds: 3), () {
                if (mounted && _connected && !_keyboard) setState(() => _showBar = false);
              });
            case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
            case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
              _connected = false;
              _error = '连接断开了，点右上角重新连接';
              _showBar = true;
            default:
              break;
          }
        });
      };

      // 操作数据通道：触摸、鼠标、键盘、换分辨率都从这里发
      final channel = await pc.createDataChannel('input', RTCDataChannelInit()..ordered = true);
      _channel = channel;
      channel.onMessage = (m) {
        if (pc == _pc && !m.isBinary) _onServerMessage(m.text);
      };

      await pc.addTransceiver(
        kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
      );

      // 生成请求，并等手机的网络地址收集完（最多 2 秒），一次性发给电脑
      final gathered = Completer<void>();
      pc.onIceGatheringState = (state) {
        if (state == RTCIceGatheringState.RTCIceGatheringStateComplete && !gathered.isCompleted) {
          gathered.complete();
        }
      };
      await pc.setLocalDescription(await pc.createOffer());
      await gathered.future.timeout(const Duration(seconds: 2), onTimeout: () {});
      final offer = await pc.getLocalDescription();

      final size = _useVirtual ? _targetSize : null;
      _requestedSize = size;
      final answer = await widget.api.streamOffer(
        offer!.sdp!,
        mbps: _qualities[_prefs.quality] ?? 12,
        virtualSize: size,
      );
      if (pc != _pc) return;
      await pc.setRemoteDescription(RTCSessionDescription(answer, 'answer'));

      _lastBytes = null;
      _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => _updateStats());
    } on ApiException catch (e) {
      await _disconnect();
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      await _disconnect();
      if (mounted) setState(() => _error = '连接失败：$e');
    }
  }

  Future<void> _disconnect() async {
    _statsTimer?.cancel();
    _statsTimer = null;
    final pc = _pc;
    _pc = null;
    _channel = null;
    if (pc != null) {
      _renderer.srcObject = null;
      await pc.close();
      // 告诉电脑停止抓屏（失败也没关系，电脑发现连接断开后也会自己停）
      unawaited(widget.api.streamStop().catchError((_) {}));
    }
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
            _serverStatus = null;
          case 'status':
            _serverStatus = m['msg'] as String?;
          case 'error':
            _serverStatus = null;
            _showMessage(m['msg'] as String? ?? '电脑那边出错了');
        }
      });
    } catch (_) {}
  }

  void _showMessage(String text) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));
  }

  void _send(Map<String, Object?> message) {
    final c = _channel;
    if (c == null || c.state != RTCDataChannelState.RTCDataChannelOpen) return;
    c.send(RTCDataChannelMessage(jsonEncode(message)));
  }

  /// 把现在要的分辨率告诉电脑（和上次一样就不发）
  void _sendResolution() {
    if (!_useVirtual || !mounted) return;
    final size = _targetSize;
    if (size == _requestedSize) return;
    _requestedSize = size;
    _send({'t': 'res', 'w': size.$1, 'h': size.$2});
    setState(() => _serverStatus = '正在切换到 ${size.$1}×${size.$2}…');
  }

  Future<void> _updateStats() async {
    final pc = _pc;
    if (pc == null) return;
    final reports = await pc.getStats();
    for (final r in reports) {
      if (r.type != 'inbound-rtp' || r.values['kind'] != 'video') continue;
      final v = r.values;
      final parts = <String>[];
      if (v['frameWidth'] != null) parts.add('${v['frameWidth']}×${v['frameHeight']}');
      final fps = v['framesPerSecond'];
      if (fps != null) parts.add('${(fps as num).round()} 帧/秒');
      final bytes = (v['bytesReceived'] as num?)?.toInt();
      if (bytes != null && _lastBytes != null && _lastTimestamp != null && r.timestamp > _lastTimestamp!) {
        final mbps = (bytes - _lastBytes!) * 8 / ((r.timestamp - _lastTimestamp!) * 1000);
        parts.add('${mbps.toStringAsFixed(1)} Mbps');
      }
      parts.add('丢包 ${v['packetsLost'] ?? 0}');
      _lastBytes = bytes;
      _lastTimestamp = r.timestamp;
      if (kDebugMode) debugPrint('实时画面：${parts.join(' · ')}');
      if (mounted) setState(() => _stats = parts.join(' · '));
    }
  }

  // ── 设置 ───────────────────────────────────────────────────────────────

  void _changeQuality(String q) {
    if (q == _prefs.quality) return;
    setState(() => _prefs.quality = q);
    _prefs.save();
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
      onChanged: ({bool reconnect = false}) {
        _prefs.save();
        _applyOrientationLock();
        setState(() {
          if (_prefs.inputMode == InputMode.touch) _resetZoom();
        });
        if (reconnect || wasVirtual != _useVirtual) {
          _connect();
        } else {
          // 手动改方向时手机界面也会跟着转，等它转完再发
          _orientationDebounce(_sendResolution);
        }
      },
    );
  }

  void _toggleInputMode() {
    setState(() {
      _prefs.inputMode = _prefs.inputMode == InputMode.touch ? InputMode.mouse : InputMode.touch;
      if (_prefs.inputMode == InputMode.touch) _resetZoom();
    });
    _prefs.save();
    _showMessage(_prefs.inputMode == InputMode.touch ? '直接触控：点哪里就是哪里' : '鼠标：手机当触控板用');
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
      p = Offset(
        p.dx.clamp(_area.width * (1 - newZoom), 0.0),
        p.dy.clamp(_area.height * (1 - newZoom), 0.0),
      );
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
    final waiting = _error ?? (_status.isNotEmpty ? _status : _serverStatus) ??
        (_connected && _renderer.videoWidth == 0 ? '正在准备画面…' : null);
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Positioned.fill(
            child: LayoutBuilder(builder: (context, constraints) {
              _area = constraints.biggest;
              final rect = _videoRect(_area);
              final screenW = _screenW > 0 ? _screenW : max(_renderer.videoWidth, 1);
              return Stack(
                children: [
                  Positioned.fill(
                    child: ClipRect(
                      child: Transform(
                        transform: Matrix4.identity()
                          ..translateByDouble(_pan.dx, _pan.dy, 0, 1)
                          ..scaleByDouble(_zoom, _zoom, 1, 1),
                        child: RTCVideoView(_renderer),
                      ),
                    ),
                  ),
                  if (_connected && _ready)
                    Positioned.fill(
                      child: _prefs.inputMode == InputMode.touch
                          ? TouchInputLayer(videoRect: rect, send: _send)
                          : MouseInputLayer(
                              videoRect: rect,
                              screenWidth: screenW,
                              zoom: _zoom,
                              send: _send,
                              onPinch: _onPinch,
                            ),
                    ),
                ],
              );
            }),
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
                      Text(waiting, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                    ],
                  ),
                ),
              ),
            ),
          if (_showBar) _topBar(context) else _barHandle(),
          if (_keyboard)
            Positioned(
              left: 0,
              right: 0,
              bottom: MediaQuery.viewInsetsOf(context).bottom,
              child: KeyboardPanel(
                send: _send,
                onClose: () => setState(() => _keyboard = false),
              ),
            ),
        ],
      ),
    );
  }

  /// 工具栏收起后，右上角留一个半透明小按钮，点它把工具栏叫回来
  Widget _barHandle() {
    return Positioned(
      top: 0,
      right: 0,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Material(
            color: Colors.black38,
            shape: const CircleBorder(),
            child: IconButton(
              icon: const Icon(Icons.more_horiz, color: Colors.white70),
              tooltip: '显示工具栏',
              onPressed: () => setState(() => _showBar = true),
            ),
          ),
        ),
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    const white = Colors.white;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        color: Colors.black54,
        child: SafeArea(
          bottom: false,
          child: IconButtonTheme(
            // 按钮紧凑一点，竖着拿手机时一排也放得下
            data: IconButtonThemeData(style: IconButton.styleFrom(visualDensity: VisualDensity.compact)),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.close, color: white),
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                ),
                Expanded(
                  child: Text(_stats,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
                if (_zoom > 1.01)
                  IconButton(
                    icon: const Icon(Icons.zoom_out_map, color: white),
                    tooltip: '还原画面大小',
                    onPressed: () => setState(_resetZoom),
                  ),
                IconButton(
                  icon: Icon(_prefs.inputMode == InputMode.touch ? Icons.touch_app : Icons.mouse, color: white),
                  tooltip: _prefs.inputMode == InputMode.touch ? '现在：直接触控（点一下换成鼠标）' : '现在：鼠标（点一下换成直接触控）',
                  onPressed: _toggleInputMode,
                ),
                IconButton(
                  icon: const Icon(Icons.keyboard, color: white),
                  tooltip: '键盘',
                  onPressed: () => setState(() => _keyboard = !_keyboard),
                ),
                IconButton(
                  icon: const Icon(Icons.aspect_ratio, color: white),
                  tooltip: '屏幕和分辨率',
                  onPressed: _ready ? _openSettings : null,
                ),
                PopupMenuButton<String>(
                  tooltip: '画质',
                  initialValue: _prefs.quality,
                  onSelected: _changeQuality,
                  itemBuilder: (_) => [
                    for (final q in _qualities.keys)
                      PopupMenuItem(value: q, child: Text('$q（${_qualities[q]} Mbps）')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
                    child: Text(_prefs.quality, style: const TextStyle(color: white)),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.refresh, color: white),
                  tooltip: '重新连接',
                  onPressed: _connect,
                ),
                IconButton(
                  icon: const Icon(Icons.expand_less, color: white),
                  tooltip: '收起工具栏',
                  onPressed: () => setState(() => _showBar = false),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
