import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import 'live_prefs.dart';

/// 正在看的那块屏幕现在的缩放，以及 Windows 允许选的档位（电脑连上后告诉我们）
typedef ScreenScale = ({int current, List<int> allowed});

/// 实时画面的设置面板（从底部弹出）。每改一项就立刻通知外面生效。
///
/// [phone] 是手机自己的分辨率（物理像素），会作为"本机"方案放在第一个。
/// [info] 是电脑端的屏幕信息（主屏能选的分辨率、缩放）；老版本电脑端没有，为 null。
/// [screenScale] 是正在看的屏幕的缩放，会随电脑的通知更新。
Future<void> showLiveSettings(
  BuildContext context, {
  required LivePrefs prefs,
  required Resolution phone,
  required bool phoneIsPortrait,
  required bool virtualAvailable,
  StreamInfo? info,
  ValueListenable<ScreenScale>? screenScale,
  required void Function({bool reconnect}) onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true, // 不钻到刘海 / 状态栏底下，顶上的把手和关闭按钮一定点得到
    // 最多占屏幕 85% 高：上面露出一截画面，点那里也能关
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
    builder: (context) {
      var editingSchemes = false; // 方案后面显示 ×
      return StatefulBuilder(
        builder: (context, setSheet) {
          void change(VoidCallback edit, {bool reconnect = false}) {
            setSheet(edit);
            onChanged(reconnect: reconnect);
          }

          final theme = Theme.of(context);
          final (w, h) = prefs.targetSize(phoneIsPortrait: phoneIsPortrait);
          final schemes = prefs.schemes(phone);

          Widget section(String title) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
            child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
          );
          Widget hint(String text) => Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
            child: Text(text, style: theme.textTheme.bodySmall),
          );
          Widget chips(List<Widget> children) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(spacing: 8, runSpacing: 4, children: children),
          );
          final useVirtual = prefs.virtualScreen && virtualAvailable;

          /// 滑动条：拖动时只更新数字，松手才保存、生效
          Widget rangeSlider({
            required String title,
            required double value,
            required double min,
            required double max,
            required ValueChanged<double> onChanged,
            String low = '慢',
            String high = '快',
            int? divisions,
            String Function(double)? format,
          }) {
            final text = (format ?? (v) => '×${v.toStringAsFixed(2)}')(value);
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
              child: Row(
                children: [
                  SizedBox(width: 72, child: Text(title)),
                  Text(low, style: theme.textTheme.bodySmall),
                  Expanded(
                    child: Slider(
                      value: value.clamp(min, max),
                      min: min,
                      max: max,
                      divisions: divisions,
                      label: text,
                      onChanged: onChanged,
                      onChangeEnd: (_) => change(() {}),
                    ),
                  ),
                  Text(high, style: theme.textTheme.bodySmall),
                  SizedBox(
                    width: 48,
                    child: Text(text, textAlign: TextAlign.end, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            );
          }

          Widget speedSlider({required String title, required double value, required ValueChanged<double> onChanged}) =>
              rangeSlider(
                title: title,
                value: value,
                min: LivePrefs.speedMin,
                max: LivePrefs.speedMax,
                divisions: 11,
                onChanged: onChanged,
              );
          final main = info?.main;

          /// 缩放档位：电脑告诉过我们这块屏真正能选的，就用那个
          Widget scaleChips({
            required List<int> fallback,
            required String zeroLabel,
            required int selected,
            required void Function(int) onSelect,
            int? skip,
          }) {
            Widget build(ScreenScale? live) {
              final allowed = live != null && live.allowed.isNotEmpty ? live.allowed : fallback;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  chips([
                    ChoiceChip(label: Text(zeroLabel), selected: selected == 0, onSelected: (_) => onSelect(0)),
                    for (final v in allowed)
                      if (v != skip)
                        ChoiceChip(label: Text('$v%'), selected: selected == v, onSelected: (_) => onSelect(v)),
                  ]),
                  if (live != null && live.current > 0) hint('现在电脑上是 ${live.current}%。'),
                ],
              );
            }

            return screenScale == null
                ? build(null)
                : ValueListenableBuilder<ScreenScale>(valueListenable: screenScale, builder: (_, v, _) => build(v));
          }

          return _SheetFrame(
            title: '实时画面设置',
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  section('看哪块屏幕'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SegmentedButton<bool>(
                      segments: [
                        ButtonSegment(
                          value: true,
                          label: const Text('虚拟屏幕'),
                          icon: const Icon(Icons.phone_iphone),
                          enabled: virtualAvailable,
                        ),
                        const ButtonSegment(value: false, label: Text('电脑主屏'), icon: Icon(Icons.desktop_windows)),
                      ],
                      selected: {prefs.virtualScreen && virtualAvailable},
                      onSelectionChanged: (s) => change(() => prefs.virtualScreen = s.first, reconnect: true),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: Text(
                      !virtualAvailable
                          ? '电脑上还没装虚拟屏幕驱动，只能看主屏。'
                          : prefs.virtualScreen
                          ? '电脑会多出一块专门给手机用的屏幕，分辨率按下面的设置来；不看时自动关掉。'
                          : main != null
                          ? '直接看电脑的主屏。分辨率和缩放可以在下面临时改。'
                          : '直接看电脑现在的主屏，分辨率不变。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (prefs.virtualScreen && virtualAvailable) ...[
                    SwitchListTile(
                      title: const Text('窗口都挪到虚拟屏幕'),
                      subtitle: const Text(
                        '看的时候把电脑上的窗口都挪到虚拟屏幕上（之后新打开的也会挪过去），'
                        '电脑前的显示器不动、不关；停止看约 5 秒后，窗口放回原来的位置。',
                      ),
                      value: prefs.virtualOnly,
                      onChanged: (v) => change(() => prefs.virtualOnly = v),
                    ),
                    section('方向'),
                    SwitchListTile(
                      title: const Text('跟随手机方向'),
                      subtitle: const Text('手机横过来，电脑屏幕也变成横的；竖过来就变成竖的'),
                      value: prefs.followPhone,
                      onChanged: (v) => change(() {
                        prefs.followPhone = v;
                        if (!v) prefs.portrait = phoneIsPortrait;
                      }),
                    ),
                    if (!prefs.followPhone)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: SegmentedButton<bool>(
                          segments: const [
                            ButtonSegment(value: false, label: Text('横屏'), icon: Icon(Icons.stay_current_landscape)),
                            ButtonSegment(value: true, label: Text('竖屏'), icon: Icon(Icons.stay_current_portrait)),
                          ],
                          selected: {prefs.portrait},
                          onSelectionChanged: (s) => change(() => prefs.portrait = s.first),
                        ),
                      ),
                    section('分辨率方案（现在：$w×$h）'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final (i, r) in schemes.indexed)
                            InputChip(
                              key: ValueKey('scheme-${r.text}'),
                              label: Text(r.title),
                              selected: prefs.resolution == r,
                              showCheckmark: false,
                              onSelected: editingSchemes ? null : (_) => change(() => prefs.selectScheme(r)),
                              // 编辑时每个方案后面有 ×（"本机"不能删）
                              deleteIcon: const Icon(Icons.close, size: 18),
                              onDeleted: editingSchemes && i > 0 ? () => setSheet(() => prefs.removeScheme(r)) : null,
                            ),
                          if (!editingSchemes)
                            ActionChip(
                              avatar: const Icon(Icons.add, size: 18),
                              label: const Text('保存新方案…'),
                              onPressed: () async {
                                final r = await _askCustom(
                                  context,
                                  prefs.targetSize(phoneIsPortrait: phoneIsPortrait),
                                  scales: info?.virtualScales ?? const [100, 125, 150, 175, 200],
                                );
                                if (r == null) return;
                                change(() {
                                  prefs.addCustom(r.$1);
                                  prefs.selectScheme(r.$1);
                                  // 输入的是竖的（高 > 宽）而且没有跟随手机：方向也改成竖屏
                                  if (!prefs.followPhone) prefs.portrait = r.$2;
                                });
                              },
                            ),
                          ActionChip(
                            key: const ValueKey('edit-schemes'),
                            avatar: Icon(editingSchemes ? Icons.check : Icons.edit, size: 18),
                            label: Text(editingSchemes ? '完成' : '删除方案'),
                            onPressed: () {
                              // 点完成时保存
                              if (editingSchemes) {
                                change(() => editingSchemes = false);
                              } else {
                                setSheet(() => editingSchemes = true);
                              }
                            },
                          ),
                          if (editingSchemes && prefs.hasHiddenPresets)
                            ActionChip(
                              avatar: const Icon(Icons.restore, size: 18),
                              label: const Text('恢复默认方案'),
                              onPressed: () => setSheet(prefs.restorePresets),
                            ),
                        ],
                      ),
                    ),
                    hint(
                      '方案按横屏写（长×短），竖屏时自动对调。第一次用某个新尺寸要等几秒（电脑要重启虚拟屏幕）。'
                      '"保存新方案"可以起名字、顺便记下缩放；工具栏左上角点分辨率也能直接切换方案。',
                    ),
                    section('缩放（电脑上文字和按钮的大小）'),
                    scaleChips(
                      fallback: info?.virtualScales ?? const [100, 125, 150, 175, 200],
                      zeroLabel: '自动',
                      selected: prefs.virtualScale,
                      onSelect: (v) => change(() => prefs.virtualScale = v),
                    ),
                    hint(
                      '数字越大，字和按钮越大，手机上更好点。"自动" = Windows 推荐的大小。'
                      '能选的最大档位由 Windows 按屏幕大小决定。',
                    ),
                  ],
                  if (!useVirtual && main != null) ...[
                    section('主屏分辨率'),
                    chips([
                      ChoiceChip(
                        label: Text('原样 ${main.originalWidth}×${main.originalHeight}'),
                        selected: prefs.mainSize == null,
                        onSelected: (_) => change(() => prefs.mainSize = null),
                      ),
                      for (final m in main.modes)
                        if (m != (main.originalWidth, main.originalHeight))
                          ChoiceChip(
                            label: Text('${m.$1}×${m.$2}'),
                            selected: prefs.mainSize == m,
                            onSelected: (_) => change(() => prefs.mainSize = m),
                          ),
                    ]),
                    section('主屏缩放'),
                    scaleChips(
                      fallback: main.scales,
                      zeroLabel: '原样 ${main.originalScale}%',
                      skip: main.originalScale,
                      selected: prefs.mainScale,
                      onSelect: (v) => change(() => prefs.mainScale = v),
                    ),
                    hint('只是临时改：停止看画面几秒后、或者关掉电脑上的遥控器时，会自动改回原样。'),
                  ],
                  section('操作方式'),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: SegmentedButton<InputMode>(
                      segments: const [
                        ButtonSegment(value: InputMode.touch, label: Text('直接触控'), icon: Icon(Icons.touch_app)),
                        ButtonSegment(value: InputMode.mouse, label: Text('鼠标'), icon: Icon(Icons.mouse)),
                      ],
                      selected: {prefs.inputMode},
                      onSelectionChanged: (s) => change(() => prefs.inputMode = s.first),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: Text(
                      prefs.inputMode == InputMode.touch
                          ? '像用平板：点哪里就是哪里。拖动、双指缩放、滑动滚动都可以，长按 = 右键。'
                          : '手机当触控板：一指滑动移动光标，轻点 = 左键，两指轻点 = 右键，'
                                '两指滑动 = 滚动，点一下再按住拖 = 拖动，两指张合 = 放大手机上的画面。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  if (prefs.inputMode == InputMode.mouse) ...[
                    SwitchListTile(
                      title: const Text('模拟指针'),
                      subtitle: const Text(
                        '指针直接画在手机上，手指一动马上跟着走，不用等电脑的画面传回来；'
                        '这时电脑画面里不画鼠标，只看到手机上这一个指针。'
                        '点击、拖动、滚动时，电脑的鼠标先跳到指针的位置再操作。',
                      ),
                      value: prefs.localPointer,
                      onChanged: (v) => change(() => prefs.localPointer = v),
                    ),
                    if (prefs.localPointer)
                      rangeSlider(
                        title: '指针大小',
                        value: prefs.pointerSize,
                        min: LivePrefs.pointerSizeMin,
                        max: LivePrefs.pointerSizeMax,
                        divisions: 10,
                        low: '小',
                        high: '大',
                        onChanged: (v) => setSheet(() => prefs.pointerSize = v),
                      ),
                    SwitchListTile(
                      title: const Text('滚动滑块'),
                      subtitle: const Text('屏幕边上一个细条：按住往上或往下推就一直滚，推得越远越快，松手停'),
                      value: prefs.scrollStrip,
                      onChanged: (v) => change(() => prefs.scrollStrip = v),
                    ),
                    if (prefs.scrollStrip) ...[
                      CheckboxListTile(
                        key: const ValueKey('strip-invert'),
                        title: const Text('反向滚动'),
                        subtitle: const Text('不勾：往上推 = 手指往上滑（看下面的内容）；勾上就反过来'),
                        value: prefs.stripInvert,
                        onChanged: (v) => change(() => prefs.stripInvert = v ?? false),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                        child: Row(
                          children: [
                            const SizedBox(width: 72, child: Text('放在')),
                            SegmentedButton<bool>(
                              segments: const [
                                ButtonSegment(value: true, label: Text('左边')),
                                ButtonSegment(value: false, label: Text('右边')),
                              ],
                              selected: {prefs.stripLeft},
                              onSelectionChanged: (v) => change(() => prefs.stripLeft = v.first),
                            ),
                          ],
                        ),
                      ),
                      rangeSlider(
                        title: '上下位置',
                        value: prefs.stripPos,
                        min: 0,
                        max: 1,
                        divisions: 10,
                        low: '上',
                        high: '下',
                        format: (v) => '${(v * 100).round()}%',
                        onChanged: (v) => setSheet(() => prefs.stripPos = v),
                      ),
                      rangeSlider(
                        title: '滑块大小',
                        value: prefs.stripSize,
                        min: LivePrefs.stripSizeMin,
                        max: LivePrefs.stripSizeMax,
                        divisions: 14,
                        low: '小',
                        high: '大',
                        onChanged: (v) => setSheet(() => prefs.stripSize = v),
                      ),
                    ],
                    speedSlider(
                      title: '指针速度',
                      value: prefs.pointerSpeed,
                      onChanged: (v) => setSheet(() => prefs.pointerSpeed = v),
                    ),
                    speedSlider(
                      title: '滚动速度',
                      value: prefs.scrollSpeed,
                      onChanged: (v) => setSheet(() => prefs.scrollSpeed = v),
                    ),
                  ],
                  section('网络'),
                  SwitchListTile(
                    key: const ValueKey('remember-rate'),
                    title: const Text('按线路记住画质'),
                    subtitle: const Text(
                      '电脑记下局域网、直连、中转各自上次稳定在哪一档，下次直接从那一档开始，'
                      '差网络下开头不用先卡几秒（网络变好会自动往上加；下次连接时生效）',
                    ),
                    value: prefs.rememberRate,
                    onChanged: (v) => change(() => prefs.rememberRate = v),
                  ),
                  SwitchListTile(
                    key: const ValueKey('fast-recover'),
                    title: const Text('丢包后恢复更快'),
                    subtitle: const Text(
                      '电脑每 1 秒发一个完整画面（平时 2 秒）：网不好把画面弄花后，最多 1 秒就恢复。'
                      '不多用流量，但同样流量下画面会稍微糊一点（下次连接时生效）',
                    ),
                    value: prefs.fastRecover,
                    onChanged: (v) => change(() => prefs.fastRecover = v),
                  ),
                  section('画面上显示'),
                  SwitchListTile(
                    key: const ValueKey('hide-net'),
                    title: const Text('隐藏网络信息'),
                    subtitle: const Text('工具栏第二行和收起后左上角的连接情况都不显示（画面传不过来时仍会说明原因）'),
                    value: !prefs.showNet,
                    onChanged: (v) => change(() => prefs.showNet = !v),
                  ),
                ],
              ),
            ),
          );
        },
      );
    },
  );
}

/// 保存一个自己的分辨率方案（可以起名字、带上缩放）。返回（方案，是不是竖的）
Future<(Resolution, bool)?> _askCustom(BuildContext context, (int, int) current, {List<int> scales = const []}) {
  final wCtrl = TextEditingController(text: '${current.$1}');
  final hCtrl = TextEditingController(text: '${current.$2}');
  final nameCtrl = TextEditingController();
  int? scale; // null = 不改缩放
  String? error;
  return showDialog<(Resolution, bool)>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setDialog) {
        void submit() {
          final w = int.tryParse(wCtrl.text.trim());
          final h = int.tryParse(hCtrl.text.trim());
          if (w == null || h == null || !LivePrefs.validSide(w) || !LivePrefs.validSide(h)) {
            setDialog(() => error = '宽和高都要在 $minSide 到 $maxSide 之间');
            return;
          }
          final name = nameCtrl.text.trim();
          Navigator.of(context).pop((Resolution(w, h, label: name.isEmpty ? null : name, scale: scale), h > w));
        }

        Widget field(TextEditingController c, String label) => Expanded(
          child: TextField(
            controller: c,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: InputDecoration(labelText: label),
            onSubmitted: (_) => submit(),
          ),
        );

        return AlertDialog(
          title: const Text('保存新方案'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                key: const ValueKey('scheme-name'),
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: '名字（可以不填）', hintText: '比如：看视频'),
              ),
              Row(
                children: [
                  field(wCtrl, '宽'),
                  const Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('×')),
                  field(hCtrl, '高'),
                ],
              ),
              const SizedBox(height: 16),
              const Text('选这个方案时，缩放：'),
              Wrap(
                spacing: 6,
                runSpacing: 2,
                children: [
                  ChoiceChip(
                    label: const Text('不改'),
                    selected: scale == null,
                    onSelected: (_) => setDialog(() => scale = null),
                  ),
                  ChoiceChip(
                    label: const Text('自动'),
                    selected: scale == 0,
                    onSelected: (_) => setDialog(() => scale = 0),
                  ),
                  for (final v in scales)
                    ChoiceChip(label: Text('$v%'), selected: scale == v, onSelected: (_) => setDialog(() => scale = v)),
                ],
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
            FilledButton(onPressed: submit, child: const Text('保存并使用')),
          ],
        );
      },
    ),
  );
}

/// 设置面板的外框：顶上一行标题（不跟着滚动），下面是能滚动的内容。
/// 往下拖标题这一行、点面板外面都能关掉。
class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium))],
            ),
          ),
          const Divider(height: 1),
          Flexible(child: child),
        ],
      ),
    );
  }
}
