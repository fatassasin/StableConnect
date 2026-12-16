import 'package:material_ui/material_ui.dart';

/// 电脑每 2 秒发来的网络情况（数据通道 {"t":"net", ...}）
class NetStatus {
  const NetStatus({
    required this.kind,
    required this.path,
    required this.kbps,
    required this.fps,
    required this.top,
    required this.loss,
    required this.rtt,
    this.codec,
    this.queue = -1,
    this.sent = -1,
    this.fec = 0,
    this.fecAuto = false,
  });

  /// lan 局域网直连 / direct 直连 / relay 中转 / unknown 查不到
  final String kind;

  /// 给人看的线路，比如"中转（香港）"
  final String path;

  /// 电脑现在用的码率（kbps）、帧数，和手机选的画质对应的最高码率
  final int kbps, fps, top;

  /// 最近一秒的丢包百分比（-1 = 还不知道）、来回延迟毫秒（0 = 还不知道）
  final int loss, rtt;

  /// 视频格式："H.264" / "H.265"（老版本电脑端不发）
  final String? codec;

  /// 视频在路上排队多少毫秒（看每个包的到达时间算的，比丢包早发现网速不够；-1 = 手机没报或老版本电脑端）
  final int queue;

  /// 电脑实际每秒发出几帧（画面不动时可能是 0；-1 = 老版本电脑端不报）
  final int sent;

  /// 纠错包多发了百分之几的流量（0 = 没开或手机不支持）
  final int fec;

  /// 纠错包是"自动"档（电脑自己按网络调）
  final bool fecAuto;

  bool get isRelay => kind == 'relay';

  /// 网不好，电脑自动把画质降下来了
  bool get lowered => kbps < top;

  static NetStatus? fromJson(Map<String, dynamic> m) {
    int i(String k, [int d = 0]) => (m[k] as num?)?.toInt() ?? d;
    return NetStatus(
      kind: m['kind'] as String? ?? 'unknown',
      path: m['path'] as String? ?? '线路未知',
      kbps: i('kbps'),
      fps: i('fps'),
      top: i('top'),
      loss: i('loss', -1),
      rtt: i('rtt'),
      codec: m['codec'] as String?,
      queue: i('queue', -1),
      sent: i('sent', -1),
      fec: i('fec'),
      fecAuto: m['fecAuto'] as bool? ?? false,
    );
  }

  /// 每秒用掉的流量（收 + 发，字节）：1.4 MB/秒、320 KB/秒
  static String traffic(double bytesPerSec) => bytesPerSec >= 1000 * 1000
      ? '${(bytesPerSec / 1000 / 1000).toStringAsFixed(1)} MB/秒'
      : '${(bytesPerSec / 1000).round()} KB/秒';

  static String mbps(int kbps) {
    final v = kbps / 1000;
    return v == v.roundToDouble() ? '${v.round()} Mbps' : '${v.toStringAsFixed(1)} Mbps';
  }
}

enum NetHealth { unknown, good, fair, bad }

/// 绿 = 顺畅；黄 = 走中转 / 有点丢包 / 画质被自动降了；红 = 丢包很多或者画面没过来
NetHealth netHealth(NetStatus? n, {bool noPicture = false}) {
  if (n == null) return NetHealth.unknown;
  if (noPicture || n.loss >= 10) return NetHealth.bad;
  if (n.isRelay || n.loss >= 3 || n.lowered || n.rtt >= 300 || n.queue >= 80) return NetHealth.fair;
  return NetHealth.good;
}

Color netColor(NetHealth h) => switch (h) {
  NetHealth.good => const Color(0xFF5EE08A),
  NetHealth.fair => const Color(0xFFFFC857),
  NetHealth.bad => const Color(0xFFFF7A6B),
  NetHealth.unknown => Colors.white38,
};

/// 一行字说清楚现在的网络：线路 · 电脑在用的画质 · 每秒流量 · 手机实际收到几帧 · 丢包 · 延迟
String netSummary(NetStatus n, {double? receivedFps, double? traffic, bool compact = false}) {
  final parts = <String>[compact ? _shortPath(n) : n.path];
  if (!compact) {
    final rate = n.lowered ? '自动降到 ${NetStatus.mbps(n.kbps)}' : NetStatus.mbps(n.kbps);
    parts.add(n.codec == 'H.265' ? '$rate H.265' : rate);
    if (traffic != null) parts.add('流量 ${NetStatus.traffic(traffic)}');
    if (receivedFps != null) parts.add('收到 ${receivedFps.round()}/${n.fps} 帧');
  } else if (n.lowered) {
    parts.add('已降画质');
  }
  if (n.loss >= 0) parts.add('丢包 ${n.loss}%');
  if (n.rtt > 0 && (!compact || n.rtt >= 300)) parts.add('延迟 ${n.rtt} ms');
  if (!compact && n.queue >= 30) parts.add('排队 ${n.queue} ms');
  if (!compact && n.fecAuto) {
    parts.add(n.fec > 0 ? '纠错 自动 +${n.fec}%' : '纠错 自动 待命');
  } else if (!compact && n.fec > 0) {
    parts.add('纠错 +${n.fec}%');
  }
  return parts.join(' · ');
}

String _shortPath(NetStatus n) => switch (n.kind) {
  'lan' => '局域网',
  'direct' => '直连',
  'relay' => '中转',
  _ => '线路未知',
};

/// 小圆点 + 一行字
class NetBadge extends StatelessWidget {
  const NetBadge({super.key, required this.text, required this.health, this.fontSize = 12});

  final String text;
  final NetHealth health;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: netColor(health), shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.white70, fontSize: fontSize),
          ),
        ),
      ],
    );
  }
}
