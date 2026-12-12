import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api.dart';

/// 实时看电脑屏幕（WebRTC）。
///
/// 手机先生成"我想收视频"的请求（offer），通过遥控器接口发给电脑，电脑回答（answer）后，
/// 视频直接经 Tailscale 点对点传过来，由 iPhone 的硬件解码器播放。
/// 双指缩放、拖动查看细节；轻点画面显示 / 隐藏顶部工具栏。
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
  Timer? _statsTimer;
  String _status = '正在连接…';
  String? _error;
  String _stats = '';
  bool _showBar = true;
  bool _connected = false;
  String _quality = '标准';
  int? _lastBytes;
  double? _lastTimestamp;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 看画面时手机不会自动锁屏；离开这个页面就恢复
    WakelockPlus.enable();
    _renderer.initialize().then((_) => _connect());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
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
    } else if (state == AppLifecycleState.resumed && _pc == null) {
      _connect();
    }
  }

  Future<void> _connect() async {
    await _disconnect();
    if (!mounted) return;
    setState(() {
      _status = '正在连接…';
      _error = null;
      _stats = '';
      _connected = false;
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
                if (mounted && _connected) setState(() => _showBar = false);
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

      final answer = await widget.api.streamOffer(offer!.sdp!, mbps: _qualities[_quality]!);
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
    if (pc != null) {
      _renderer.srcObject = null;
      await pc.close();
      // 告诉电脑停止抓屏（失败也没关系，电脑发现连接断开后也会自己停）
      unawaited(widget.api.streamStop().catchError((_) {}));
    }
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

  void _changeQuality(String q) {
    if (q == _quality) return;
    setState(() => _quality = q);
    _connect();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => setState(() => _showBar = !_showBar),
              child: InteractiveViewer(
                maxScale: 6,
                child: RTCVideoView(_renderer),
              ),
            ),
          ),
          if (_error != null || _status.isNotEmpty)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_error == null) const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text(_error ?? _status,
                        textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                  ],
                ),
              ),
            ),
          if (_showBar) _topBar(context),
        ],
      ),
    );
  }

  Widget _topBar(BuildContext context) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        color: Colors.black54,
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                ),
                Expanded(
                  child: Text(_stats,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
                PopupMenuButton<String>(
                  tooltip: '画质',
                  initialValue: _quality,
                  onSelected: _changeQuality,
                  itemBuilder: (_) => [
                    for (final q in _qualities.keys)
                      PopupMenuItem(value: q, child: Text('$q（${_qualities[q]} Mbps）')),
                  ],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                    child: Text(_quality, style: const TextStyle(color: Colors.white)),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.refresh, color: Colors.white),
                  tooltip: '重新连接',
                  onPressed: _connect,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
