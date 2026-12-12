import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'live_prefs.dart';

/// 实时画面的设置面板（从底部弹出）。每改一项就立刻通知外面生效。
///
/// [phone] 是手机自己的分辨率（物理像素），会作为"本机"方案放在第一个。
Future<void> showLiveSettings(
  BuildContext context, {
  required LivePrefs prefs,
  required Resolution phone,
  required bool phoneIsPortrait,
  required bool virtualAvailable,
  required void Function({bool reconnect}) onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => StatefulBuilder(
      builder: (context, setSheet) {
        void change(VoidCallback edit, {bool reconnect = false}) {
          setSheet(edit);
          onChanged(reconnect: reconnect);
        }

        final theme = Theme.of(context);
        final (w, h) = prefs.targetSize(phoneIsPortrait: phoneIsPortrait);
        final schemes = <Resolution>{
          Resolution(phone.long, phone.short, label: '本机'),
          ...presetResolutions,
          ...prefs.customs,
        }.toList();

        Widget section(String title) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
              child: Text(title, style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary)),
            );

        return SafeArea(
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
                            : '直接看电脑现在的主屏，分辨率不变。',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                if (prefs.virtualScreen && virtualAvailable) ...[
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
                        for (final r in schemes)
                          ChoiceChip(
                            label: Text(r.label != null ? '${r.label} ${r.text}' : r.text),
                            selected: prefs.resolution == r,
                            onSelected: (_) => change(() => prefs.resolution = r),
                          ),
                        ActionChip(
                          avatar: const Icon(Icons.edit, size: 18),
                          label: const Text('自定义…'),
                          onPressed: () async {
                            final r = await _askCustom(context, prefs.targetSize(phoneIsPortrait: phoneIsPortrait));
                            if (r == null) return;
                            change(() {
                              prefs.addCustom(r.$1);
                              prefs.resolution = r.$1;
                              // 输入的是竖的（高 > 宽）而且没有跟随手机：方向也改成竖屏
                              if (!prefs.followPhone) prefs.portrait = r.$2;
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                    child: Text(
                      '方案按横屏写（长×短），竖屏时自动对调。第一次用某个新尺寸要等几秒（电脑要重启虚拟屏幕）。',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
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
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// 输入自定义分辨率。返回（方案，是不是竖的）
Future<(Resolution, bool)?> _askCustom(BuildContext context, (int, int) current) {
  final wCtrl = TextEditingController(text: '${current.$1}');
  final hCtrl = TextEditingController(text: '${current.$2}');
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
          Navigator.of(context).pop((Resolution(w, h), h > w));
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
          title: const Text('自定义分辨率'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                field(wCtrl, '宽'),
                const Padding(padding: EdgeInsets.symmetric(horizontal: 12), child: Text('×')),
                field(hCtrl, '高'),
              ]),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
            FilledButton(onPressed: submit, child: const Text('用这个')),
          ],
        );
      },
    ),
  );
}
