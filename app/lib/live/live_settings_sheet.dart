import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui/neu.dart';
import 'home_bar.dart';
import 'live_prefs.dart';
import 'toolbar_items.dart';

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
  String? notice,
  VoidCallback? onClearNotice,
  required void Function({bool reconnect}) onChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: Neu.bg,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    useSafeArea: true, // 不钻到刘海 / 状态栏底下，顶上的把手和关闭按钮一定点得到
    // 最多占屏幕 85% 高：上面露出一截画面，点那里也能关
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
    builder: (context) {
      var editingSchemes = false; // 方案后面显示 ×
      var homeBarOpen = false; // 胶囊条那一组展开着
      var shownNotice = notice; // 出错提示（最上面）；点 × 清掉
      return StatefulBuilder(
        builder: (context, setSheet) {
          void change(VoidCallback edit, {bool reconnect = false}) {
            setSheet(edit);
            onChanged(reconnect: reconnect);
          }

          final schemes = prefs.schemes(phone);
          final useVirtual = prefs.virtualScreen && virtualAvailable;

          Widget toggle(String title, String? subtitle, bool value, ValueChanged<bool> onChanged, {Key? key}) => NeuRow(
            title: title,
            subtitle: subtitle,
            trailing: NeuToggle(key: key, value: value, onChanged: onChanged),
          );

          /// 滑动条：拖动时只更新数字，松手才保存、生效
          Widget rangeSlider({
            required String title,
            required double value,
            required double min,
            required double max,
            required ValueChanged<double> onChanged,
            String low = '慢',
            String high = '快',
            int divisions = 10,
            String Function(double)? format,
          }) {
            final text = (format ?? (v) => '×${v.toStringAsFixed(2)}')(value);
            final small = TextStyle(fontSize: 12, color: Neu.sub);
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(title, style: TextStyle(fontSize: 15, color: Neu.text)),
                      ),
                      Text(text, style: TextStyle(fontSize: 13, color: Neu.sub)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text(low, style: small),
                      const SizedBox(width: 14),
                      Expanded(
                        child: NeuSlider(
                          value: ((value - min) / (max - min)).clamp(0.0, 1.0),
                          steps: divisions,
                          // 和原来的滑条一样一格一格走
                          onChanged: (x) => onChanged(min + (x * divisions).round() / divisions * (max - min)),
                          onChangeEnd: (_) => change(() {}),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Text(high, style: small),
                    ],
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
                  _chips([
                    _Chip(zeroLabel, selected: selected == 0, onTap: () => onSelect(0)),
                    for (final v in allowed)
                      if (v != skip) _Chip('$v%', selected: selected == v, onTap: () => onSelect(v)),
                  ]),
                  if (live != null && live.current > 0) _hint('现在 ${live.current}%'),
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
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (shownNotice != null)
                    _NoticeCard(
                      text: shownNotice!,
                      onClear: () {
                        setSheet(() => shownNotice = null);
                        onClearNotice?.call();
                      },
                    ),
                  _label('画质', first: shownNotice == null),
                  NeuSegmented<String>(
                    key: const ValueKey('quality-choice'),
                    items: [for (final q in LivePrefs.qualities.keys) (q, q)],
                    value: LivePrefs.qualities.containsKey(prefs.quality) ? prefs.quality : '自动',
                    onChanged: (v) {
                      if (v != prefs.quality) change(() => prefs.quality = v, reconnect: true);
                    },
                  ),
                  _hint(() {
                    final mbps = LivePrefs.qualities[prefs.quality] ?? 20;
                    String gb(int m) => (m * 0.45).toStringAsFixed(m * 0.45 < 1 ? 1 : 0);
                    if (prefs.autoQuality) {
                      const away = LivePrefs.autoAwayMbps;
                      return '在家最高 $mbps Mbps，在外最高 $away Mbps（每小时约 ${gb(away)} GB）';
                    }
                    return '$mbps Mbps，每小时最多约 ${gb(mbps)} GB';
                  }()),
                  _label('帧率'),
                  NeuSegmented<int>(
                    key: const ValueKey('fps-choice'),
                    items: [for (final f in LivePrefs.fpsChoices) (f, f == 0 ? '自动' : '$f')],
                    value: LivePrefs.fpsChoices.contains(prefs.fps) ? prefs.fps : 0,
                    onChanged: (v) {
                      if (v != prefs.fps) change(() => prefs.fps = v, reconnect: true);
                    },
                  ),
                  if (useVirtual) ...[
                    _label('分辨率'),
                    _chips([
                      for (final (i, r) in schemes.indexed)
                        _Chip(
                          r.title,
                          key: ValueKey('scheme-${r.text}'),
                          selected: !editingSchemes && prefs.resolution == r,
                          // 编辑时每个方案后面有 ×，点一下就删（"本机"不能删）
                          trailing: editingSchemes && i > 0 ? Icons.close : null,
                          onTap: editingSchemes
                              ? (i > 0 ? () => setSheet(() => prefs.removeScheme(r)) : null)
                              : () => change(() => prefs.selectScheme(r)),
                        ),
                      if (!editingSchemes)
                        _Chip(
                          '保存新方案…',
                          leading: Icons.add,
                          onTap: () async {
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
                      _Chip(
                        editingSchemes ? '完成' : '删除方案',
                        key: const ValueKey('edit-schemes'),
                        leading: editingSchemes ? Icons.check : Icons.edit_outlined,
                        onTap: () {
                          // 点完成时保存
                          if (editingSchemes) {
                            change(() => editingSchemes = false);
                          } else {
                            setSheet(() => editingSchemes = true);
                          }
                        },
                      ),
                      if (editingSchemes && prefs.hasHiddenPresets)
                        _Chip('恢复默认方案', leading: Icons.restore, onTap: () => setSheet(prefs.restorePresets)),
                    ]),
                    _label('缩放'),
                    scaleChips(
                      fallback: info?.virtualScales ?? const [100, 125, 150, 175, 200],
                      zeroLabel: '自动',
                      selected: prefs.virtualScale,
                      onSelect: (v) => change(() => prefs.virtualScale = v),
                    ),
                  ],
                  if (!useVirtual && main != null) ...[
                    _label('主屏分辨率'),
                    _chips([
                      _Chip(
                        '原样 ${main.originalWidth}×${main.originalHeight}',
                        selected: prefs.mainSize == null,
                        onTap: () => change(() => prefs.mainSize = null),
                      ),
                      for (final m in main.modes)
                        if (m != (main.originalWidth, main.originalHeight))
                          _Chip(
                            '${m.$1}×${m.$2}',
                            selected: prefs.mainSize == m,
                            onTap: () => change(() => prefs.mainSize = m),
                          ),
                    ]),
                    _label('主屏缩放'),
                    scaleChips(
                      fallback: main.scales,
                      zeroLabel: '原样 ${main.originalScale}%',
                      skip: main.originalScale,
                      selected: prefs.mainScale,
                      onSelect: (v) => change(() => prefs.mainScale = v),
                    ),
                    _hint('看完自动改回原样'),
                  ],
                  _label('操作方式'),
                  NeuSegmented<InputMode>(
                    items: const [(InputMode.touch, '直接触控'), (InputMode.mouse, '鼠标')],
                    value: prefs.inputMode,
                    onChanged: (v) => change(() => prefs.inputMode = v),
                  ),
                  _hint(prefs.inputMode == InputMode.touch ? '长按 = 右键' : '两指轻点 = 右键，两指滑动 = 滚动'),
                  const SizedBox(height: 16),
                  NeuGroup(
                    key: const ValueKey('hold-drag-group'),
                    children: [
                      toggle(
                        '按住再拖',
                        '按住不动一会儿（手机轻震一下）再移动，就是按着鼠标左键拖：拖窗口、选文字、拖文件、拖滑块',
                        prefs.holdDrag,
                        (v) => change(() => prefs.holdDrag = v),
                        key: const ValueKey('hold-drag'),
                      ),
                      if (prefs.holdDrag)
                        rangeSlider(
                          title: '按住多久',
                          value: prefs.holdMs.toDouble(),
                          min: LivePrefs.holdMsMin.toDouble(),
                          max: LivePrefs.holdMsMax.toDouble(),
                          divisions: 14,
                          low: '短',
                          high: '长',
                          format: (v) => '${(v / 1000).toStringAsFixed(1)} 秒',
                          onChanged: (v) => setSheet(() => prefs.holdMs = v.round()),
                        ),
                    ],
                  ),
                  if (prefs.inputMode == InputMode.mouse) ...[
                    const SizedBox(height: 16),
                    NeuGroup(
                      children: [
                        toggle('模拟指针', '指针画在手机上，跟手更快', prefs.localPointer, (v) => change(() => prefs.localPointer = v)),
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
                    ),
                    _label('滚动滑块'),
                    NeuGroup(
                      children: [
                        toggle('滚动滑块', null, prefs.scrollStrip, (v) => change(() => prefs.scrollStrip = v)),
                        if (prefs.scrollStrip) ...[
                          toggle(
                            '反向滚动',
                            null,
                            prefs.stripInvert,
                            (v) => change(() => prefs.stripInvert = v),
                            key: const ValueKey('strip-invert'),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Row(
                              children: [
                                SizedBox(
                                  width: 64,
                                  child: Text('放在', style: TextStyle(fontSize: 15, color: Neu.text)),
                                ),
                                Expanded(
                                  child: NeuSegmented<bool>(
                                    items: const [(true, '左边'), (false, '右边')],
                                    value: prefs.stripLeft,
                                    onChanged: (v) => change(() => prefs.stripLeft = v),
                                  ),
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
                      ],
                    ),
                  ],
                  _label('看哪块屏幕'),
                  NeuSegmented<bool>(
                    items: const [(true, '虚拟屏幕'), (false, '电脑主屏')],
                    value: useVirtual,
                    onChanged: (v) {
                      if (v && !virtualAvailable) return; // 没装驱动：只能看主屏
                      change(() => prefs.virtualScreen = v, reconnect: true);
                    },
                  ),
                  if (!virtualAvailable) _hint('电脑上没装虚拟屏幕驱动，只能看主屏'),
                  if (useVirtual) ...[
                    _label('方向'),
                    NeuGroup(
                      children: [
                        toggle(
                          '跟随手机方向',
                          null,
                          prefs.followPhone,
                          (v) => change(() {
                            prefs.followPhone = v;
                            if (!v) prefs.portrait = phoneIsPortrait;
                          }),
                        ),
                        if (!prefs.followPhone)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: NeuSegmented<bool>(
                              items: const [(false, '横屏'), (true, '竖屏')],
                              value: prefs.portrait,
                              onChanged: (v) => change(() => prefs.portrait = v),
                            ),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 26),
                  NeuGroup(
                    children: [
                      NeuRow(
                        key: const ValueKey('home-bar-fold'),
                        title: '底部胶囊条',
                        subtitle: '左右滑切换程序，上滑打开任务视图',
                        trailing: AnimatedRotation(
                          turns: homeBarOpen ? 0.25 : 0,
                          duration: const Duration(milliseconds: 180),
                          child: Icon(Icons.chevron_right, size: 22, color: Neu.sub),
                        ),
                        onTap: () => setSheet(() => homeBarOpen = !homeBarOpen),
                      ),
                      if (homeBarOpen)
                        toggle(
                          '显示',
                          null,
                          prefs.homeBar,
                          (v) => change(() => prefs.homeBar = v),
                          key: const ValueKey('home-bar-switch'),
                        ),
                      if (homeBarOpen && prefs.homeBar) ...[
                        toggle(
                          '手指靠近才显示',
                          null,
                          prefs.homeBarNear,
                          (v) => change(() => prefs.homeBarNear = v),
                          key: const ValueKey('home-bar-near'),
                        ),
                        toggle(
                          '上滑先出任务栏',
                          '再往上拉才是任务视图',
                          prefs.homeBarTaskbar,
                          (v) => change(() => prefs.homeBarTaskbar = v),
                          key: const ValueKey('home-bar-taskbar'),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: HomeBarSample(
                            length: prefs.homeBarLength,
                            thickness: prefs.homeBarThick,
                            lift: prefs.homeBarLift,
                            clear: prefs.homeBarClear,
                          ),
                        ),
                        rangeSlider(
                          title: '拖动力度',
                          value: prefs.homeBarPull,
                          min: LivePrefs.homeBarPullMin,
                          max: LivePrefs.homeBarPullMax,
                          divisions: 13,
                          low: '轻',
                          high: '重',
                          format: (v) => '拖 ${v.round()} 才切换',
                          onChanged: (v) => setSheet(() => prefs.homeBarPull = v),
                        ),
                        rangeSlider(
                          title: '高度',
                          value: prefs.homeBarLift,
                          min: 0,
                          max: LivePrefs.homeBarLiftMax,
                          divisions: 15,
                          low: '低',
                          high: '高',
                          format: (v) => '${v.round()}',
                          onChanged: (v) => setSheet(() => prefs.homeBarLift = v),
                        ),
                        rangeSlider(
                          title: '粗细',
                          value: prefs.homeBarThick,
                          min: LivePrefs.homeBarThickMin,
                          max: LivePrefs.homeBarThickMax,
                          divisions: 13,
                          low: '细',
                          high: '粗',
                          format: (v) => '${v.round()}',
                          onChanged: (v) => setSheet(() => prefs.homeBarThick = v),
                        ),
                        rangeSlider(
                          title: '长度',
                          value: prefs.homeBarLength,
                          min: LivePrefs.homeBarLengthMin,
                          max: LivePrefs.homeBarLengthMax,
                          divisions: 15,
                          low: '短',
                          high: '长',
                          onChanged: (v) => setSheet(() => prefs.homeBarLength = v),
                        ),
                        rangeSlider(
                          title: '透明度',
                          value: prefs.homeBarClear,
                          min: 0,
                          max: LivePrefs.homeBarClearMax,
                          divisions: 18,
                          low: '实',
                          high: '透',
                          format: (v) => '${(v * 100).round()}%',
                          onChanged: (v) => setSheet(() => prefs.homeBarClear = v),
                        ),
                      ],
                    ],
                  ),
                  _label('画面上显示'),
                  NeuGroup(
                    children: [
                      toggle(
                        '显示网络信息',
                        null,
                        prefs.showNet,
                        (v) => change(() => prefs.showNet = v),
                        key: const ValueKey('show-net'),
                      ),
                      if (prefs.showNet)
                        toggle(
                          '收起工具栏后也显示',
                          null,
                          prefs.netWhenCollapsed,
                          (v) => change(() => prefs.netWhenCollapsed = v),
                          key: const ValueKey('net-collapsed'),
                        ),
                    ],
                  ),
                  _label('工具栏和三个点'),
                  NeuGroup(
                    key: const ValueKey('bar-size'),
                    children: [
                      rangeSlider(
                        title: '顶部工具栏大小',
                        value: prefs.barSize,
                        min: LivePrefs.barSizeMin,
                        max: LivePrefs.barSizeMax,
                        divisions: 9,
                        low: '小',
                        high: '大',
                        onChanged: (v) => setSheet(() => prefs.barSize = v),
                      ),
                      rangeSlider(
                        title: '收起后三个点的大小',
                        value: prefs.handleSize,
                        min: LivePrefs.handleSizeMin,
                        max: LivePrefs.handleSizeMax,
                        divisions: 17,
                        low: '小',
                        high: '大',
                        onChanged: (v) => setSheet(() => prefs.handleSize = v),
                      ),
                      toggle(
                        '不操作时自动隐藏',
                        null,
                        prefs.handleAutoHide,
                        (v) => change(() => prefs.handleAutoHide = v),
                        key: const ValueKey('handle-autohide'),
                      ),
                      if (prefs.handleAutoHide)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: _chips([
                            for (final sec in LivePrefs.handleHideChoices)
                              _Chip(
                                '$sec 秒',
                                key: ValueKey('handle-secs-$sec'),
                                selected: prefs.handleHideSecs == sec,
                                onTap: () => change(() => prefs.handleHideSecs = sec),
                              ),
                          ]),
                        ),
                      NeuRow(
                        key: const ValueKey('handle-reset'),
                        title: '重置三个点的位置',
                        trailing: Text(
                          prefs.handleAtHome ? '已在右上角' : '放回右上角',
                          style: TextStyle(fontSize: 13, color: prefs.handleAtHome ? Neu.faint : Neu.strong),
                        ),
                        onTap: prefs.handleAtHome ? null : () => change(prefs.resetHandle),
                      ),
                    ],
                  ),
                  _label('键盘'),
                  NeuGroup(
                    key: const ValueKey('keyboard-group'),
                    children: [
                      toggle(
                        '画面上的键盘按钮',
                        '点一下打开键盘，按住可拖动',
                        prefs.kbButton,
                        (v) => change(() => prefs.kbButton = v),
                        key: const ValueKey('kb-button'),
                      ),
                      if (prefs.kbButton)
                        rangeSlider(
                          title: '键盘按钮大小',
                          value: prefs.kbSize,
                          min: LivePrefs.kbSizeMin,
                          max: LivePrefs.kbSizeMax,
                          divisions: 15,
                          low: '小',
                          high: '大',
                          onChanged: (v) => setSheet(() => prefs.kbSize = v),
                        ),
                      if (prefs.kbButton)
                        toggle(
                          '键盘栏只留小三角',
                          '不再放"收起键盘"，开关键盘用上面的按钮',
                          prefs.kbBarNoClose,
                          (v) => change(() => prefs.kbBarNoClose = v),
                          key: const ValueKey('kb-bar-no-close'),
                        ),
                      rangeSlider(
                        title: '键盘上方按键栏高度',
                        value: prefs.keyBarSize,
                        min: LivePrefs.keyBarSizeMin,
                        max: LivePrefs.keyBarSizeMax,
                        divisions: 12,
                        low: '矮',
                        high: '高',
                        onChanged: (v) => setSheet(() => prefs.keyBarSize = v),
                      ),
                    ],
                  ),
                  _label('声音'),
                  NeuGroup(
                    children: [
                      toggle(
                        '静音被控端',
                        '喇叭开没开，电脑都不出声',
                        prefs.muteAll,
                        (v) => change(() => prefs.muteAll = v),
                        key: const ValueKey('mute-all'),
                      ),
                      if (!prefs.muteAll)
                        toggle(
                          '手机放声音时电脑静音',
                          null,
                          prefs.pcMute,
                          (v) => change(() => prefs.pcMute = v),
                          key: const ValueKey('pc-mute'),
                        ),
                      toggle(
                        '原声播放',
                        '电脑声音不再忽大忽小；手机外放开会时关掉，免得有回声',
                        prefs.rawSound,
                        (v) => change(() => prefs.rawSound = v),
                        key: const ValueKey('raw-sound'),
                      ),
                      toggle(
                        '自动暂停背景音乐',
                        '进实时画面时暂停电脑上的 YouTube、音乐，退出后接着放',
                        prefs.pauseBg,
                        (v) => change(() => prefs.pauseBg = v),
                        key: const ValueKey('pause-bg'),
                      ),
                    ],
                  ),
                  _label('顶部工具栏'),
                  ToolbarStrip(
                    key: const ValueKey('toolbar-strip'),
                    prefs: prefs,
                    onToggle: (k) =>
                        change(() => k == 'speaker' ? prefs.pcAudio = !prefs.pcAudio : prefs.mic = !prefs.mic),
                    onEdit: () => showToolbarEditor(context, prefs: prefs, onChanged: () => change(() {})),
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

/// 设置最上面的出错提示：红色小图标 + 内容 + ×（清掉后同样的提示一天内不再出现）
class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.text, required this.onClear});

  final String text;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final red = Neu.light ? const Color(0xFFC8402E) : const Color(0xFFFFB4AA);
    return NeuGroup(
      key: const ValueKey('live-notice'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
          child: Row(
            children: [
              Icon(Icons.error_outline, size: 20, color: red),
              const SizedBox(width: 12),
              Expanded(
                child: Text(text, style: TextStyle(fontSize: 13.5, height: 1.4, color: Neu.text)),
              ),
              IconButton(
                key: const ValueKey('live-notice-clear'),
                icon: Icon(Icons.close, size: 20, color: Neu.sub),
                tooltip: '清掉（一天内不再提示）',
                onPressed: onClear,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 一组小标题（灰色小字）
Widget _label(String text, {bool first = false}) => Padding(
  padding: EdgeInsets.fromLTRB(4, first ? 4 : 26, 0, 10),
  child: Text(text, style: Neu.label),
);

/// 说明文字
Widget _hint(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
  child: Text(text, style: TextStyle(fontSize: 12, height: 1.45, color: Neu.p.rowSub)),
);

/// 一排可以换行的小胶囊（留出光影的空间）
Widget _chips(List<Widget> children) => Padding(
  padding: const EdgeInsets.only(top: 2),
  child: Wrap(spacing: 10, runSpacing: 12, children: children),
);

/// 小胶囊按钮：选中的是按下去的样子
class _Chip extends StatelessWidget {
  const _Chip(this.text, {super.key, this.selected = false, this.onTap, this.leading, this.trailing});

  final String text;
  final bool selected;
  final VoidCallback? onTap;
  final IconData? leading, trailing;

  @override
  Widget build(BuildContext context) {
    final color = onTap == null ? Neu.faint : (selected ? Neu.strong : Neu.text);
    return NeuButton(
      onTap: onTap,
      selected: selected,
      height: 38,
      radius: 19,
      padding: const EdgeInsets.symmetric(horizontal: 15),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[Icon(leading, size: 16, color: Neu.sub), const SizedBox(width: 6)],
          Text(
            text,
            style: TextStyle(fontSize: 13.5, color: color, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
          ),
          if (trailing != null) ...[const SizedBox(width: 6), Icon(trailing, size: 16, color: Neu.red)],
        ],
      ),
    );
  }
}

/// 凹进去的输入框
Widget _insetField(
  TextEditingController c, {
  Key? key,
  String? hint,
  bool digits = false,
  ValueChanged<String>? onSubmitted,
}) => NeuBox(
  style: NeuStyle.inset,
  radius: 16,
  padding: const EdgeInsets.symmetric(horizontal: 16),
  child: TextField(
    key: key,
    controller: c,
    keyboardType: digits ? TextInputType.number : null,
    inputFormatters: digits ? [FilteringTextInputFormatter.digitsOnly] : null,
    textAlign: digits ? TextAlign.center : TextAlign.start,
    style: TextStyle(fontSize: 15, color: Neu.text),
    cursorColor: Neu.strong,
    onSubmitted: onSubmitted,
    decoration: InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: Neu.faint),
      border: InputBorder.none,
      contentPadding: const EdgeInsets.symmetric(vertical: 14),
    ),
  ),
);

/// 弹窗底部的文字按钮（鼓起来的胶囊）
Widget _pill(String text, VoidCallback onTap, {bool strong = false}) => NeuButton(
  onTap: onTap,
  height: 44,
  radius: 22,
  padding: const EdgeInsets.symmetric(horizontal: 20),
  child: Center(
    child: Text(
      text,
      style: TextStyle(
        fontSize: 14.5,
        fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
        color: strong ? Neu.strong : Neu.text,
      ),
    ),
  ),
);

/// 保存一个自己的分辨率方案（可以起名字、带上缩放）。返回（方案，是不是竖的）
Future<(Resolution, bool)?> _askCustom(BuildContext context, (int, int) current, {List<int> scales = const []}) {
  final wCtrl = TextEditingController(text: '${current.$1}');
  final hCtrl = TextEditingController(text: '${current.$2}');
  final nameCtrl = TextEditingController();
  int? scale; // null = 不改缩放
  String? error;
  return showDialog<(Resolution, bool)>(
    context: context,
    useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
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

        final small = TextStyle(fontSize: 13, color: Neu.sub);
        return Dialog(
          backgroundColor: Neu.bg,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 22, 22, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '保存新方案',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Neu.text),
                ),
                const SizedBox(height: 18),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text('名字（可以不填）', style: small),
                ),
                _insetField(nameCtrl, key: const ValueKey('scheme-name'), hint: '比如：看视频'),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 8),
                  child: Text('宽 × 高', style: small),
                ),
                Row(
                  children: [
                    Expanded(child: _insetField(wCtrl, digits: true, onSubmitted: (_) => submit())),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text('×', style: TextStyle(fontSize: 16, color: Neu.sub)),
                    ),
                    Expanded(child: _insetField(hCtrl, digits: true, onSubmitted: (_) => submit())),
                  ],
                ),
                const SizedBox(height: 16),
                Padding(
                  padding: const EdgeInsets.only(left: 4, bottom: 10),
                  child: Text('选这个方案时，缩放：', style: small),
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 12,
                  children: [
                    _Chip('不改', selected: scale == null, onTap: () => setDialog(() => scale = null)),
                    _Chip('自动', selected: scale == 0, onTap: () => setDialog(() => scale = 0)),
                    for (final v in scales) _Chip('$v%', selected: scale == v, onTap: () => setDialog(() => scale = v)),
                  ],
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 14, left: 4),
                    child: Text(error!, style: TextStyle(fontSize: 13, color: Neu.red)),
                  ),
                const SizedBox(height: 22),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    _pill('取消', () => Navigator.of(context).pop()),
                    const SizedBox(width: 12),
                    _pill('保存并使用', submit, strong: true),
                  ],
                ),
              ],
            ),
          ),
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
      child: DefaultTextStyle.merge(
        style: TextStyle(color: Neu.text),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
              child: Text(
                title,
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: Neu.text),
              ),
            ),
            // 内容滚到标题底下时淡出，不是一刀切
            Flexible(
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (r) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: const [Colors.transparent, Colors.black, Colors.black, Colors.transparent],
                  stops: r.height <= 40 ? const [0, 0, 1, 1] : [0, 14 / r.height, 1 - 20 / r.height, 1],
                ).createShader(r),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
