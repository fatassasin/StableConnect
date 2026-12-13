import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../layout/home_layout.dart';
import '../ui/mascot.dart';
import '../ui/neu.dart';
import '../ui/reach_icons.dart';
import '../ui/toast.dart';

// ═══════════════════════════════════════════════════════════════════════════
// 主页上的零件（照 design/ui-mist-control.html）：
//   上面一排：实时画面卡片 + 声音和播放卡片
//   下面：按钮拼成的"马赛克"——照片传到电脑是一块高的，旁边叠两块小的；
//        从电脑收照片是一整条，带几张小图
// ═══════════════════════════════════════════════════════════════════════════

/// 放在"声音和播放"卡片里的功能（不再单独当按钮出现）
const soundActions = {'vol-down', 'vol-up', 'mute', 'prev', 'playpause', 'next'};

/// 功能 → Reach 自己的圆角图标（没有对应的就用 Material 图标）
const _reachIconFor = {
  'clip-send': 'up',
  'clip-fetch': 'down',
  'photo-up': 'photoup',
  'photo-down': 'photos',
  'live': 'live',
  'vol-down': 'voldown',
  'vol-up': 'volup',
  'prev': 'prev',
  'playpause': 'play',
  'next': 'next',
};

/// 按钮的图标：用户没换过图标时用 Reach 的圆角图标
Widget actionIcon(ShownButton b, {double size = 24, Color color = Colors.white}) {
  final reach = _reachIconFor[b.def.id];
  if (reach != null && b.icon == iconFor(b.def.icon)) return ReachIcon(reach, size: size, color: color);
  return Icon(b.icon, size: size, color: color);
}

/// 按钮上面的小字（"剪贴板"）
String actionCaption(ActionDef def, String section) {
  if (def.id.startsWith('clip-')) return '剪贴板';
  if (def.id.startsWith(appPrefix)) return '打开程序';
  if (def.category == '电源') return '电源';
  if (def.id == 'screenshot') return '屏幕';
  return section;
}

// ── 实时画面的小预览 ──────────────────────────────────────────────────────

/// 凹进去的小屏幕：每隔一会儿截一张电脑画面。
/// 电脑上的界面编辑器里（看自己会套娃）、锁屏、连不上时画一个示意图
class LivePreview extends StatefulWidget {
  const LivePreview({super.key, required this.api, this.enabled = true, this.every = const Duration(seconds: 10)});

  final RemoteApi? api;
  final bool enabled;
  final Duration every;

  @override
  State<LivePreview> createState() => _LivePreviewState();
}

class _LivePreviewState extends State<LivePreview> {
  Uint8List? _jpg;
  String? _note;
  Timer? _timer;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.enabled && widget.api != null) {
      _grab();
      _timer = Timer.periodic(widget.every, (_) => _grab());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _grab() async {
    final api = widget.api;
    if (api == null || _busy) return;
    _busy = true;
    try {
      final jpg = await api.screenshot(scale: 0.2, quality: 60);
      if (mounted) {
        setState(() {
          _jpg = jpg;
          _note = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _note = e.message.contains('锁屏') ? '电脑锁屏中' : null);
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final jpg = _jpg;
    return NeuBox(
      style: NeuStyle.inset,
      radius: 16,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (jpg != null && _note == null)
              Padding(
                padding: const EdgeInsets.all(5),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(11),
                  child: Image.memory(jpg, fit: BoxFit.cover, gaplessPlayback: true),
                ),
              )
            else
              const _ScreenSketch(),
            if (_note != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 8,
                child: Text(
                  _note!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: Neu.sub),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 没有画面时的示意图：一个白窗口叠一个深色窗口
class _ScreenSketch extends StatelessWidget {
  const _ScreenSketch();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final w = c.maxWidth, h = c.maxHeight;
      return Stack(
        children: [
          Positioned(
            left: w * 0.16,
            top: h * 0.2,
            width: w * 0.42,
            height: h * 0.56,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(5),
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFE9E9EC), Color(0xFFC9C9CF)],
                ),
              ),
            ),
          ),
          Positioned(
            left: w * 0.44,
            top: h * 0.36,
            width: w * 0.4,
            height: h * 0.48,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF26272C),
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: const Color(0xFF3A3B41)),
                boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 10, offset: Offset(2, 4))],
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// 主页左上：实时画面卡片
class LiveCard extends StatelessWidget {
  const LiveCard({super.key, required this.api, required this.preview, required this.onTap, this.onLongPress});

  final RemoteApi? api;

  /// 截图预览（电脑上的界面编辑器里关掉）
  final bool preview;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => NeuButton(
    key: const ValueKey('live-card'),
    onTap: onTap,
    onLongPress: onLongPress,
    padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LivePreview(api: api, enabled: preview),
        ),
        const SizedBox(height: 10),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '实时画面',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
                ),
              ),
              ReachIcon('chev', size: 18, color: Neu.sub),
            ],
          ),
        ),
      ],
    ),
  );
}

/// 吉祥物趴在卡片上沿（手正好搭在卡片边上）
class PeekingMascot extends StatelessWidget {
  const PeekingMascot({super.key, required this.child, this.width = 78});

  final Widget child;
  final double width;

  /// 吉祥物露在卡片上面的高度（外面要留出这么多空）
  static double overhang(double width) => width / 200 * (100 - 18);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: Mascot.enabled,
    builder: (context, on, child) {
      if (!on) return child!;
      final h = width / Mascot.aspect(MascotPose.peek);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          child!,
          Positioned(
            top: -overhang(width),
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Mascot(MascotPose.peek, width: width, height: h, line: Neu.bg),
              ),
            ),
          ),
        ],
      );
    },
    child: child,
  );
}

// ── 声音和播放 ────────────────────────────────────────────────────────────

/// 主页右上：上一首 / 播放 / 下一首，音量滑条（直接改电脑的系统音量）
class PlayerCard extends StatefulWidget {
  const PlayerCard({super.key, required this.api, required this.onKey, this.onLongPress});

  final RemoteApi? api;

  /// 按媒体键（prev / playpause / next / up / down）
  final Future<void> Function(String key) onKey;
  final VoidCallback? onLongPress;

  @override
  State<PlayerCard> createState() => _PlayerCardState();
}

class _PlayerCardState extends State<PlayerCard> {
  int? _level;
  bool _muted = false;
  bool _unsupported = false; // 电脑上的遥控器太旧，没有音量接口
  Timer? _timer;
  final _throttle = Throttle(const Duration(milliseconds: 150));
  DateTime _touched = DateTime(2000); // 刚拖过滑条：先别用电脑那边的旧数覆盖

  @override
  void initState() {
    super.initState();
    _read();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _read());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _throttle.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final api = widget.api;
    if (api == null || _unsupported) return;
    if (DateTime.now().difference(_touched) < const Duration(seconds: 2)) return;
    try {
      final v = await api.volume();
      if (mounted && DateTime.now().difference(_touched) >= const Duration(seconds: 2)) {
        setState(() {
          _level = v.level;
          _muted = v.muted;
        });
      }
    } on ApiException catch (e) {
      if (e.message.contains('404') || e.message.contains('找不到')) _unsupported = true;
    }
  }

  void _set(int level) {
    final api = widget.api;
    if (api == null) return;
    _touched = DateTime.now();
    setState(() => _level = level);
    _throttle.run(() async {
      try {
        await api.setVolume(level);
      } on ApiException catch (e) {
        if (mounted) ReachToast.show(context, e.message, kind: ToastKind.error);
      }
    });
  }

  Future<void> _step(String key, int delta) async {
    final level = _level;
    if (level != null && !_unsupported) {
      _set((level + delta).clamp(0, 100));
    } else {
      await widget.onKey(key);
    }
  }

  @override
  Widget build(BuildContext context) {
    final level = _level;
    return GestureDetector(
      onLongPress: widget.onLongPress,
      child: NeuBox(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('声音和播放', style: TextStyle(fontSize: 11.5, color: Neu.sub)),
            const SizedBox(height: 3),
            Text(
              level == null ? '电脑音量' : (_muted ? '已静音' : '音量 $level%'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
            ),
            const Spacer(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                NeuIconTap(
                  onTap: () => widget.onKey('prev'),
                  child: const ReachIcon('prev', size: 22, color: Colors.white),
                ),
                NeuIconTap(
                  onTap: () => widget.onKey('playpause'),
                  child: const ReachIcon('play', size: 34, color: Colors.white),
                ),
                NeuIconTap(
                  onTap: () => widget.onKey('next'),
                  child: const ReachIcon('next', size: 22, color: Colors.white),
                ),
              ],
            ),
            const Spacer(),
            Row(
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _step('down', -4),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: ReachIcon('voldown', size: 16, color: Neu.sub),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Opacity(
                    opacity: level == null ? 0.4 : 1,
                    child: NeuSlider(
                      value: (level ?? 0) / 100,
                      onChanged: (v) => level == null ? null : _set((v * 100).round()),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _step('up', 4),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: ReachIcon('volup', size: 16, color: Neu.sub),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── 按钮拼成的马赛克 ──────────────────────────────────────────────────────

/// 一个要显示的按钮 + 它所在的分组名
typedef MosaicItem = ({ShownButton button, String section});

/// 普通的小按钮：上面一行小字、下面大字，右边图标
class MosaicTile extends StatelessWidget {
  const MosaicTile({super.key, required this.item, required this.onTap, this.onLongPress});

  final MosaicItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => NeuButton(
    key: ValueKey('action-${item.button.def.id}'),
    onTap: onTap,
    onLongPress: onLongPress,
    height: 80,
    padding: const EdgeInsets.fromLTRB(15, 12, 14, 12),
    child: Row(
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                actionCaption(item.button.def, item.section),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11, color: Neu.sub),
              ),
              const SizedBox(height: 3),
              Text(
                item.button.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
              ),
            ],
          ),
        ),
        const SizedBox(width: 6),
        actionIcon(item.button, size: 22),
      ],
    ),
  );
}

/// 高的那块（照片传到电脑）：左上图标，下面两行字
class TallTile extends StatelessWidget {
  const TallTile({super.key, required this.item, required this.onTap, this.onLongPress, this.subtitle});

  final MosaicItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => NeuButton(
    key: ValueKey('action-${item.button.def.id}'),
    onTap: onTap,
    onLongPress: onLongPress,
    padding: const EdgeInsets.fromLTRB(16, 16, 14, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        actionIcon(item.button, size: 26),
        const Spacer(),
        Text(
          item.button.label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 3),
          Text(subtitle!, style: const TextStyle(fontSize: 11.5, color: Neu.sub)),
        ],
      ],
    ),
  );
}

/// 一整条（从电脑收照片）：图标、两行字，右边一个凹槽里放几张小图
class StripTile extends StatelessWidget {
  const StripTile({
    super.key,
    required this.item,
    required this.files,
    required this.thumbnail,
    required this.onTap,
    this.onLongPress,
  });

  final MosaicItem item;

  /// 电脑发来的（null = 还不知道）
  final List<RemoteFile>? files;
  final ImageProvider? Function(RemoteFile f) thumbnail;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final files = this.files;
    final media = [...?files?.where((f) => f.isMedia).take(3)];
    return NeuButton(
      key: ValueKey('action-${item.button.def.id}'),
      onTap: onTap,
      onLongPress: onLongPress,
      height: 74,
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      child: Row(
        children: [
          actionIcon(item.button, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.button.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Colors.white),
                ),
                const SizedBox(height: 2),
                Text(
                  files == null
                      ? '电脑发来的照片视频'
                      : files.isEmpty
                      ? '电脑还没发来'
                      : '电脑发来 ${files.length} 个',
                  style: const TextStyle(fontSize: 11.5, color: Neu.sub),
                ),
              ],
            ),
          ),
          if (media.isNotEmpty)
            NeuBox(
              style: NeuStyle.inset,
              radius: 14,
              padding: const EdgeInsets.all(5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (i, f) in media.indexed) ...[
                    if (i > 0) const SizedBox(width: 5),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: SizedBox(
                        width: 38,
                        height: 38,
                        child: switch (thumbnail(f)) {
                          final img? => Image(
                            image: img,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF2B2C31)),
                          ),
                          null => const ColoredBox(color: Color(0xFF2B2C31)),
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 把按钮排成马赛克：
///   有"照片传到电脑"：它是一块高的，右边叠后面两个小按钮；
///   "从电脑收照片"：一整条放最后；其余小按钮两个一排
class ActionMosaic extends StatelessWidget {
  const ActionMosaic({
    super.key,
    required this.items,
    required this.onTap,
    required this.stripBuilder,
    this.onLongPress,
  });

  final List<MosaicItem> items;
  final void Function(ShownButton b) onTap;
  final Widget Function(MosaicItem item) stripBuilder;
  final VoidCallback? onLongPress;

  static const gap = 14.0;

  @override
  Widget build(BuildContext context) {
    final rest = [...items];
    MosaicItem? take(String id) {
      final i = rest.indexWhere((m) => m.button.def.id == id);
      return i < 0 ? null : rest.removeAt(i);
    }

    final tall = take('photo-up');
    final strip = take('photo-down');
    Widget small(MosaicItem m) => MosaicTile(item: m, onTap: () => onTap(m.button), onLongPress: onLongPress);

    final rows = <Widget>[];
    if (tall != null) {
      final side = [for (var i = 0; i < 2 && rest.isNotEmpty; i++) rest.removeAt(0)];
      rows.add(
        SizedBox(
          height: 80 * 2 + gap,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: TallTile(
                  item: tall,
                  subtitle: '照片 · 视频',
                  onTap: () => onTap(tall.button),
                  onLongPress: onLongPress,
                ),
              ),
              const SizedBox(width: gap),
              Expanded(
                child: Column(
                  children: [
                    for (final (i, m) in side.indexed) ...[if (i > 0) const SizedBox(height: gap), small(m)],
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    for (var i = 0; i < rest.length; i += 2) {
      rows.add(
        Row(
          children: [
            Expanded(child: small(rest[i])),
            const SizedBox(width: gap),
            Expanded(child: i + 1 < rest.length ? small(rest[i + 1]) : const SizedBox()),
          ],
        ),
      );
    }
    if (strip != null) rows.add(stripBuilder(strip));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, r) in rows.indexed) ...[if (i > 0) const SizedBox(height: gap), r],
      ],
    );
  }
}

/// "从电脑收照片"那一条：自己每 5 秒问一次电脑发来了几个
class OutboxStrip extends StatefulWidget {
  const OutboxStrip({super.key, required this.api, required this.item, required this.onTap, this.onLongPress});

  final RemoteApi api;
  final MosaicItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<OutboxStrip> createState() => _OutboxStripState();
}

class _OutboxStripState extends State<OutboxStrip> {
  List<RemoteFile>? _files;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final files = await widget.api.outbox();
      if (mounted) setState(() => _files = files);
    } on ApiException {
      // 连不上：保持原样
    }
  }

  @override
  Widget build(BuildContext context) => StripTile(
    item: widget.item,
    files: _files,
    thumbnail: (f) => NetworkImage(widget.api.thumbnailUri(f, 120).toString(), headers: widget.api.authHeaders),
    onTap: widget.onTap,
    onLongPress: widget.onLongPress,
  );
}
