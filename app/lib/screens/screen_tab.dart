import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../live/live_prefs.dart';
import '../live/live_settings_sheet.dart';
import '../ui/neu.dart';
import '../ui/reach_icons.dart';
import 'home_tab.dart';
import 'window_order.dart';

/// 画质档位（和实时画面里一样）
const _qualityNames = ['自动', '省流', '流畅', '标准', '清晰'];

/// 底部"画面"页：上面是电脑画面的小预览（点开进实时画面），
/// 下面是分辨率、画质、全部设置，"手指怎么用"（触控板 / 直接点），和窗口叠放顺序
class ScreenTab extends StatefulWidget {
  const ScreenTab({super.key, required this.api, required this.preview, required this.onOpenLive});

  final RemoteApi? api;

  /// 截图预览（电脑上的界面编辑器里关掉）
  final bool preview;
  final VoidCallback onOpenLive;

  @override
  State<ScreenTab> createState() => _ScreenTabState();
}

class _ScreenTabState extends State<ScreenTab> {
  LivePrefs? _prefs;
  StreamInfo? _info;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.api;
    final prefs = await LivePrefs.load(api: api);
    if (mounted) setState(() => _prefs = prefs);
    if (api == null) return;
    try {
      final info = await api.streamInfo();
      if (mounted) setState(() => _info = info);
    } on ApiException {
      // 连不上：用默认的
    }
  }

  void _save() {
    final p = _prefs;
    if (p == null) return;
    setState(() {});
    p.save(api: widget.api);
  }

  Future<void> _openSettings() async {
    final prefs = _prefs;
    if (prefs == null) return;
    final mq = MediaQuery.of(context);
    final physical = mq.size * mq.devicePixelRatio;
    await showLiveSettings(
      context,
      prefs: prefs,
      phone: Resolution(physical.width.round(), physical.height.round()),
      phoneIsPortrait: mq.size.height >= mq.size.width,
      virtualAvailable: _info?.virtualDisplay ?? true,
      info: _info,
      onChanged: ({bool reconnect = false}) => prefs.save(api: widget.api),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = _prefs;
    final mode = p?.inputMode ?? InputMode.touch;
    final res = p == null ? '分辨率' : (p.virtualScreen ? p.resolution.text : '电脑主屏');
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
      children: [
        Row(
          children: [
            Expanded(child: Text('画面', style: Neu.title)),
            if (p != null) NeuPill(text: '画质 ${p.quality}', dot: null),
          ],
        ),
        const SizedBox(height: 18),
        NeuButton(
          key: const ValueKey('screen-preview'),
          onTap: widget.onOpenLive,
          padding: const EdgeInsets.all(8),
          child: AspectRatio(
            aspectRatio: 16 / 10,
            child: LivePreview(api: widget.api, enabled: widget.preview, every: const Duration(seconds: 6)),
          ),
        ),
        const SizedBox(height: 18),
        Row(
          children: [
            _SmallTile(icon: 'res', label: res, onTap: _openSettings),
            const SizedBox(width: 12),
            _SmallTile(
              icon: 'hq',
              label: '画质 ${p?.quality ?? '自动'}',
              onTap: p == null
                  ? null
                  : () {
                      final i = _qualityNames.indexOf(p.quality);
                      p.quality = _qualityNames[(i + 1) % _qualityNames.length];
                      _save();
                    },
            ),
            const SizedBox(width: 12),
            _SmallTile(icon: 'tune', label: '全部设置', onTap: _openSettings),
            const SizedBox(width: 12),
            _SmallTile(icon: 'full', label: '横屏全屏', onTap: widget.onOpenLive),
          ],
        ),
        const SizedBox(height: 22),
        Text('手指怎么用', style: Neu.label),
        const SizedBox(height: 10),
        NeuSegmented<InputMode>(
          items: const [(InputMode.mouse, '触控板'), (InputMode.touch, '直接点')],
          value: mode,
          onChanged: (m) {
            p?.inputMode = m;
            _save();
          },
        ),
        const SizedBox(height: 14),
        NeuBox(
          style: NeuStyle.inset,
          radius: 20,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
          child: Text(
            mode == InputMode.mouse
                ? '手机屏幕当触控板：单指滑动 = 移动鼠标\n轻点 = 左键 · 双指点 = 右键 · 右边那条上下拖 = 滚动'
                : '手指点哪里就是哪里，像平板一样\n长按 = 右键 · 双指缩放、拖动都可以',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Neu.sub, height: 1.7),
          ),
        ),
        const SizedBox(height: 20),
        NeuButton(
          key: const ValueKey('open-live'),
          onTap: widget.onOpenLive,
          height: 56,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ReachIcon('live', size: 22, color: Neu.strong),
              SizedBox(width: 10),
              Text(
                '进入实时画面',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Neu.strong),
              ),
            ],
          ),
        ),
        const SizedBox(height: 26),
        WindowOrderSection(api: widget.api),
      ],
    );
  }
}

class _SmallTile extends StatelessWidget {
  const _SmallTile({required this.icon, required this.label, required this.onTap});

  final String icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Expanded(
    child: NeuButton(
      onTap: onTap,
      height: 76,
      radius: 20,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ReachIcon(icon, size: 22, color: Neu.strong),
          const SizedBox(height: 7),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: Neu.p.pillText),
          ),
        ],
      ),
    ),
  );
}
