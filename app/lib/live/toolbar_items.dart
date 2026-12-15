import 'package:material_ui/material_ui.dart';

import '../ui/line_icons.dart';
import '../ui/neu.dart';
import '../ui/sfx.dart';
import '../ui/sheet_parts.dart';
import 'live_prefs.dart';

// 顶部工具栏：每个按钮的图标；实时画面设置里横着的一排预览（点喇叭、麦克风直接开关，✎ 进去改）；
// 编辑页（开关显示、按住 ≡ 拖动排顺序、恢复默认）

/// 工具栏上按钮的图标（画质是文字，这里给编辑页用的图标）
IconData barIcon(String item, LivePrefs p) => switch (item) {
  'input' => p.inputMode == InputMode.touch ? Icons.radio_button_checked_rounded : Icons.mouse,
  'keyboard' => Icons.keyboard,
  'speaker' => p.pcAudio ? Icons.volume_up : Icons.volume_off,
  'mic' => p.mic ? Icons.mic : Icons.mic_off,
  'settings' => Icons.settings,
  'quality' => Icons.high_quality_outlined,
  'fps' => Icons.speed,
  'shortcuts' => Icons.grid_view,
  'pcvol' => Icons.speaker,
  _ => Icons.refresh,
};

/// 工具栏上的帧率、画质：文字；"自动"时右上角一个小 A（显示的是现在实际的帧数 / 码率）
class AutoLabel extends StatelessWidget {
  const AutoLabel({super.key, required this.text, required this.auto, this.unit});

  final String text;
  final bool auto;

  /// 数字后面的单位（比如 Mbps），用小字，工具栏上少占地方
  final String? unit;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      text: text,
      style: const TextStyle(color: Colors.white, fontSize: 15, fontFeatures: [FontFeature.tabularFigures()]),
      children: [
        if (unit != null)
          TextSpan(
            text: ' $unit',
            style: const TextStyle(color: Colors.white70, fontSize: 10),
          ),
        if (auto)
          const WidgetSpan(
            alignment: PlaceholderAlignment.top,
            child: Padding(
              padding: EdgeInsets.only(left: 1),
              child: Text(
                'A',
                style: TextStyle(color: Colors.white70, fontSize: 9, fontWeight: FontWeight.w700),
              ),
            ),
          ),
      ],
    ),
  );
}

/// 喇叭、麦克风关着时图标变灰
bool barItemOff(String item, LivePrefs p) => (item == 'speaker' && !p.pcAudio) || (item == 'mic' && !p.mic);

/// 实时画面设置里的"顶部工具栏"：和画面上的工具栏一样横着一排图标。
/// 点喇叭、麦克风就是开关；最后的 ✎ 打开编辑页
class ToolbarStrip extends StatelessWidget {
  const ToolbarStrip({super.key, required this.prefs, required this.onToggle, required this.onEdit});

  final LivePrefs prefs;

  /// 点了喇叭（'speaker'）或麦克风（'mic'）
  final ValueChanged<String> onToggle;
  final VoidCallback onEdit;

  static const _bg = Color(0xFF1E1F23);

  @override
  Widget build(BuildContext context) {
    Widget item(String k) {
      if (k == 'quality' || k == 'fps') {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Center(
            child: k == 'quality'
                ? (prefs.autoQuality
                      ? AutoLabel(text: LivePrefs.qualityTier(LivePrefs.qualities['自动']! * 1000), auto: true)
                      : Text(prefs.quality, style: const TextStyle(color: Colors.white, fontSize: 14)))
                : AutoLabel(text: '${prefs.fps == 0 ? 60 : prefs.fps}', auto: prefs.fps == 0),
          ),
        );
      }
      final toggles = k == 'speaker' || k == 'mic';
      final icon = Icon(barIcon(k, prefs), size: 22, color: barItemOff(k, prefs) ? Colors.white54 : Colors.white);
      if (!toggles) {
        return SizedBox(width: 40, child: Center(child: icon));
      }
      return Tooltip(
        message: k == 'speaker'
            ? (prefs.pcAudio ? '喇叭开着（点一下关）' : '喇叭关着（点一下开）')
            : (prefs.mic ? '麦克风开着（点一下关）' : '麦克风关着（点一下开）'),
        child: InkResponse(
          key: ValueKey('strip-$k'),
          radius: 22,
          onTap: () {
            Sfx.press();
            onToggle(k);
          },
          child: SizedBox(width: 40, height: 48, child: Center(child: icon)),
        ),
      );
    }

    return Container(
      height: 52,
      decoration: BoxDecoration(color: _bg, borderRadius: BorderRadius.circular(16)),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            for (final k in prefs.bar) item(k),
            // ✎ 在最后：滑到头才看到
            Tooltip(
              message: '改顶部放哪些按钮、排顺序',
              child: InkResponse(
                key: const ValueKey('strip-edit'),
                radius: 22,
                onTap: () {
                  Sfx.press();
                  onEdit();
                },
                child: const SizedBox(
                  width: 44,
                  height: 48,
                  child: Center(child: LIcon(LineIcon.pencil, size: 20, color: Colors.white70)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 编辑顶部工具栏：每个按钮能开关显示（设置不能藏），按住 ≡ 拖动排顺序。
/// 每改一下就调用 [onChanged]（外面负责保存、刷新）
Future<void> showToolbarEditor(BuildContext context, {required LivePrefs prefs, required VoidCallback onChanged}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Neu.p.sheet,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
    builder: (_) => _ToolbarEditor(prefs: prefs, onChanged: onChanged),
  );
}

class _ToolbarEditor extends StatefulWidget {
  const _ToolbarEditor({required this.prefs, required this.onChanged});

  final LivePrefs prefs;
  final VoidCallback onChanged;

  @override
  State<_ToolbarEditor> createState() => _ToolbarEditorState();
}

class _ToolbarEditorState extends State<_ToolbarEditor> {
  LivePrefs get _p => widget.prefs;

  void _change(VoidCallback edit) {
    setState(edit);
    widget.onChanged();
  }

  Widget _row(int i, Widget grip) {
    final k = _p.barOrder[i];
    final fixed = LivePrefs.barFixed.contains(k);
    final shown = _p.onBar(k);
    final state = switch (k) {
      'speaker' => _p.pcAudio ? '开着' : '关着',
      'mic' => _p.mic ? '开着' : '关着',
      _ => null,
    };
    return Row(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 14, 0),
          child: Icon(barIcon(k, _p), size: 22, color: shown ? Neu.text : Neu.faint),
        ),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                LivePrefs.barItems[k]!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: shown ? Neu.text : Neu.sub, fontSize: 15, fontWeight: FontWeight.w500),
              ),
              if (state != null)
                Text(
                  state,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Neu.sub, fontSize: 12),
                ),
            ],
          ),
        ),
        if (fixed)
          Text('一直在', style: TextStyle(color: Neu.sub, fontSize: 13))
        else
          NeuToggle(key: ValueKey('bar-$k-toggle'), value: shown, onChanged: (v) => _change(() => _p.setOnBar(k, v))),
        grip,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: media.size.height * 0.88),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SheetHeader(
              title: '顶部工具栏',
              hint: '按住 ≡ 拖动排序',
              doneKey: const ValueKey('toolbar-done'),
              onDone: () => Navigator.pop(context),
            ),
            // 分辨率：固定在最左边，只能开关，不参与排序
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Container(
                height: 56,
                decoration: BoxDecoration(
                  color: sheetCardFill,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: sheetCardBorder),
                ),
                child: Row(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 0, 14, 0),
                      child: Icon(Icons.aspect_ratio, size: 22, color: _p.barRes ? Neu.text : Neu.faint),
                    ),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '分辨率',
                            style: TextStyle(
                              color: _p.barRes ? Neu.text : Neu.sub,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text('固定在最左边', style: TextStyle(color: Neu.sub, fontSize: 12)),
                        ],
                      ),
                    ),
                    NeuToggle(
                      key: const ValueKey('bar-res-toggle'),
                      value: _p.barRes,
                      onChanged: (v) => _change(() => _p.barRes = v),
                    ),
                    // 和下面列表的 ≡ 一样宽，开关对齐
                    const SizedBox(width: 52),
                  ],
                ),
              ),
            ),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: DragReorderList(
                  count: _p.barOrder.length,
                  itemKey: (i) => _p.barOrder[i],
                  itemBuilder: (_, i, grip) => _row(i, grip),
                  onReorder: (from, to) => _change(() => _p.barOrder.insert(to, _p.barOrder.removeAt(from))),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Align(
                alignment: Alignment.centerRight,
                child: FlatButton(
                  key: const ValueKey('toolbar-reset'),
                  onTap: () => _change(_p.resetBar),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [LIcon(LineIcon.reset, size: 18), Text('恢复默认')],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
