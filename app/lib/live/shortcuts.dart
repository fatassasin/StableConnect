import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui/neu.dart';
import '../ui/sfx.dart';

/// 实时画面键盘上方的一个快捷键：名字 + 一组按键（比如 ['ctrl', 'shift', 't']）+ 颜色
class Shortcut {
  Shortcut(this.name, this.keys, [this.color = 'green']);

  String name;
  List<String> keys;

  /// green / purple / orange / blue / gray
  String color;

  Map<String, dynamic> toJson() => {'n': name, 'k': keys, 'c': color};

  static Shortcut? fromJson(Object? v) {
    if (v is! Map) return null;
    final keys = [for (final k in (v['k'] as List? ?? [])) '$k'];
    if (keys.isEmpty) return null;
    final c = v['c'] as String? ?? 'green';
    return Shortcut(v['n'] as String? ?? comboLabel(keys), keys, KeyTone.colors.contains(c) ? c : 'green');
  }
}

/// 快捷键列表存在电脑上（data\prefs-keys.json），手机、iPad、界面编辑器共用；手机上也存一份，连不上电脑时用
class ShortcutStore {
  ShortcutStore._();

  static const _name = 'keys';
  static const _storage = FlutterSecureStorage();

  static List<Shortcut> defaults() => [
    Shortcut('复制', ['ctrl', 'c']),
    Shortcut('粘贴', ['ctrl', 'v']),
    Shortcut('撤销', ['ctrl', 'z']),
    Shortcut('全选', ['ctrl', 'a']),
    Shortcut('切窗口', ['alt', 'tab'], 'blue'),
    Shortcut('Del', ['delete'], 'gray'),
    Shortcut('Home', ['home'], 'gray'),
    Shortcut('End', ['end'], 'gray'),
  ];

  /// 上次读到的（打开键盘时先用它，不用等网络）
  static List<Shortcut>? cached;

  static List<Shortcut> _parse(Object? m) {
    final list = m is Map ? m['list'] : null;
    if (list is! List) return defaults();
    return [for (final v in list) ?Shortcut.fromJson(v)];
  }

  static Future<List<Shortcut>> load(RemoteApi? api) async {
    if (api != null) {
      try {
        final m = await api.prefs(_name);
        if (m != null) {
          final l = _parse(m);
          cached = l;
          await _storage.write(key: 'shortcuts', value: jsonEncode(m));
          return l;
        }
      } catch (_) {
        // 连不上电脑：用手机上存的
      }
    }
    try {
      final raw = await _storage.read(key: 'shortcuts');
      if (raw != null) return cached = _parse(jsonDecode(raw));
    } catch (_) {}
    return cached = defaults();
  }

  static Future<void> save(RemoteApi? api, List<Shortcut> list) async {
    cached = list;
    final m = {
      'list': [for (final s in list) s.toJson()],
    };
    try {
      await _storage.write(key: 'shortcuts', value: jsonEncode(m));
    } catch (_) {}
    try {
      await api?.savePrefs(_name, m);
    } catch (_) {}
  }
}

/// 按键名 → 显示的字（ctrl → Ctrl，left → ←，t → T）
String keyLabel(String k) =>
    const {
      'ctrl': 'Ctrl',
      'alt': 'Alt',
      'shift': 'Shift',
      'win': 'Win',
      'esc': 'Esc',
      'tab': 'Tab',
      'enter': 'Enter',
      'space': '空格',
      'backspace': '退格',
      'delete': 'Del',
      'insert': 'Ins',
      'home': 'Home',
      'end': 'End',
      'pageup': 'PgUp',
      'pagedown': 'PgDn',
      'left': '←',
      'right': '→',
      'up': '↑',
      'down': '↓',
      'prtsc': 'PrtSc',
    }[k] ??
    (k.length >= 2 && k.startsWith('f') && int.tryParse(k.substring(1)) != null ? k.toUpperCase() : k.toUpperCase());

String comboLabel(List<String> keys) => keys.map(keyLabel).join(' + ');

const modifierKeys = ['ctrl', 'alt', 'shift', 'win'];

/// 实体键盘上的键 → 电脑端认的按键名；修饰键本身、认不出的返回 null
String? hardwareKeyName(LogicalKeyboardKey k) {
  final named = <LogicalKeyboardKey, String>{
    LogicalKeyboardKey.enter: 'enter',
    LogicalKeyboardKey.numpadEnter: 'enter',
    LogicalKeyboardKey.escape: 'esc',
    LogicalKeyboardKey.tab: 'tab',
    LogicalKeyboardKey.space: 'space',
    LogicalKeyboardKey.backspace: 'backspace',
    LogicalKeyboardKey.delete: 'delete',
    LogicalKeyboardKey.insert: 'insert',
    LogicalKeyboardKey.home: 'home',
    LogicalKeyboardKey.end: 'end',
    LogicalKeyboardKey.pageUp: 'pageup',
    LogicalKeyboardKey.pageDown: 'pagedown',
    LogicalKeyboardKey.arrowLeft: 'left',
    LogicalKeyboardKey.arrowRight: 'right',
    LogicalKeyboardKey.arrowUp: 'up',
    LogicalKeyboardKey.arrowDown: 'down',
    LogicalKeyboardKey.printScreen: 'prtsc',
    LogicalKeyboardKey.f1: 'f1',
    LogicalKeyboardKey.f2: 'f2',
    LogicalKeyboardKey.f3: 'f3',
    LogicalKeyboardKey.f4: 'f4',
    LogicalKeyboardKey.f5: 'f5',
    LogicalKeyboardKey.f6: 'f6',
    LogicalKeyboardKey.f7: 'f7',
    LogicalKeyboardKey.f8: 'f8',
    LogicalKeyboardKey.f9: 'f9',
    LogicalKeyboardKey.f10: 'f10',
    LogicalKeyboardKey.f11: 'f11',
    LogicalKeyboardKey.f12: 'f12',
  };
  if (named[k] case final n?) return n;
  final label = k.keyLabel;
  return label.length == 1 && label.trim().isNotEmpty ? label.toLowerCase() : null;
}

// ── 键帽的样子 ───────────────────────────────────────────────────────────────
// 键盘栏盖在电脑画面上，不跟日间/夜间走，一直是深色：上亮下暗的凸起键帽，按下去变暗、下沉一点

class KeyTone {
  const KeyTone(this.top, this.bottom, this.border, this.text);

  final Color top, bottom, border, text;

  static const colors = ['green', 'purple', 'orange', 'blue', 'gray'];
  static const names = {'green': '绿', 'purple': '紫', 'orange': '橙', 'blue': '蓝', 'gray': '灰'};

  static const normal = KeyTone(Color(0xFF35373D), Color(0xFF27292E), Color(0xFF41444B), Color(0xFFDCDEE3));
  static const held = KeyTone(Color(0xFF5288F0), Color(0xFF3566D2), Color(0xFF79A3F5), Color(0xFFFFFFFF));

  static KeyTone of(String color) => switch (color) {
    'green' => const KeyTone(Color(0xFF2F4B40), Color(0xFF223A31), Color(0xFF3F6354), Color(0xFFC6EDDA)),
    'purple' => const KeyTone(Color(0xFF463555), Color(0xFF372943), Color(0xFF5E4775), Color(0xFFE8D5F5)),
    'orange' => const KeyTone(Color(0xFF4F3D27), Color(0xFF3E2F1D), Color(0xFF6C5434), Color(0xFFF4DEBD)),
    'blue' => const KeyTone(Color(0xFF2C3D59), Color(0xFF223047), Color(0xFF3D557A), Color(0xFFD0E1FB)),
    _ => normal,
  };

  /// 颜色选择里那个圆点的颜色
  Color get swatch => Color.lerp(top, border, 0.5)!;
}

/// 一个键帽
class KeyCap extends StatefulWidget {
  const KeyCap({
    super.key,
    this.label,
    this.icon,
    this.leading,
    required this.onTap,
    this.tone = KeyTone.normal,
    this.compact = false,
    this.ghost = false,
    this.tooltip,
  });

  final String? label;
  final IconData? icon;

  /// 字前面的小图标（比如"快捷键"前面的向上箭头）
  final IconData? leading;
  final VoidCallback onTap;
  final KeyTone tone;
  final bool compact;

  /// 只有边框没有底（栏右边的 ✎、收起）
  final bool ghost;
  final String? tooltip;

  @override
  State<KeyCap> createState() => _KeyCapState();
}

class _KeyCapState extends State<KeyCap> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tone;
    final h = widget.compact ? 32.0 : 36.0;
    final child = widget.icon != null
        ? Icon(widget.icon, size: widget.compact ? 17 : 18, color: t.text)
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 3,
            children: [
              if (widget.leading != null) Icon(widget.leading, size: widget.compact ? 16 : 17, color: t.text),
              Text(
                widget.label ?? '',
                style: TextStyle(color: t.text, fontSize: widget.compact ? 12.5 : 13.5, fontWeight: FontWeight.w500),
              ),
            ],
          );
    final cap = AnimatedContainer(
      duration: const Duration(milliseconds: 80),
      height: h,
      constraints: BoxConstraints(minWidth: widget.compact ? 34 : 40),
      padding: EdgeInsets.symmetric(horizontal: widget.compact ? 9 : 12),
      alignment: Alignment.center,
      transform: Matrix4.translationValues(0, _down ? 1 : 0, 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        gradient: widget.ghost
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: _down ? [t.bottom, t.bottom] : [t.top, t.bottom],
              ),
        border: Border.all(color: t.border, width: 1),
        boxShadow: widget.ghost || _down
            ? null
            : const [BoxShadow(color: Color(0x66000000), offset: Offset(0, 1.5), blurRadius: 2)],
      ),
      child: child,
    );
    final g = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => _set(true),
      onTapCancel: () => _set(false),
      onTapUp: (_) => _set(false),
      onTap: () {
        Sfx.press();
        widget.onTap();
      },
      child: cap,
    );
    return widget.tooltip == null ? g : Tooltip(message: widget.tooltip!, child: g);
  }
}

/// 一组键帽放在一个凹下去的小槽里
class KeyGroup extends StatelessWidget {
  const KeyGroup({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFF131417),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: const Color(0xFF2A2C31)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, spacing: 4, children: children),
    );
  }
}

// ── 编辑快捷键 ───────────────────────────────────────────────────────────────

/// 打开编辑页：拖动排顺序、删除、点一个改、新建（录入组合键）。返回改好的列表（没改 = null）
Future<List<Shortcut>?> showShortcutEditor(BuildContext context, RemoteApi? api, List<Shortcut> list) {
  return showModalBottomSheet<List<Shortcut>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Neu.bg,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (_) => _ShortcutEditor(api: api, initial: list),
  );
}

class _ShortcutEditor extends StatefulWidget {
  const _ShortcutEditor({required this.api, required this.initial});

  final RemoteApi? api;
  final List<Shortcut> initial;

  @override
  State<_ShortcutEditor> createState() => _ShortcutEditorState();
}

class _ShortcutEditorState extends State<_ShortcutEditor> {
  late final _list = [
    for (final s in widget.initial) Shortcut(s.name, [...s.keys], s.color),
  ];
  bool _changed = false;

  void _save() {
    _changed = true;
    ShortcutStore.save(widget.api, _list);
  }

  Future<void> _edit([int? index]) async {
    final r = await showDialog<Shortcut>(
      context: context,
      builder: (_) => ShortcutRecorder(initial: index == null ? null : _list[index]),
    );
    if (r == null || !mounted) return;
    setState(() {
      if (index == null) {
        _list.add(r);
      } else {
        _list[index] = r;
      }
    });
    _save();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (_, _) {},
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: media.size.height * 0.85),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 18, 12, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '快捷键',
                        style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: Neu.text),
                      ),
                    ),
                    NeuButton(
                      key: const ValueKey('shortcut-done'),
                      height: 38,
                      radius: 19,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      onTap: () => Navigator.pop(context, _changed ? _list : null),
                      child: Center(
                        child: Text(
                          '完成',
                          style: TextStyle(color: Neu.text, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 0, 22, 10),
                child: Text('按住 ≡ 拖动排顺序，点一个可以改；手机、iPad 和电脑上的界面编辑器共用', style: TextStyle(color: Neu.sub, fontSize: 12.5)),
              ),
              Flexible(
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  itemCount: _list.length,
                  onReorderItem: (a, b) {
                    setState(() {
                      _list.insert(b, _list.removeAt(a));
                    });
                    _save();
                  },
                  proxyDecorator: (child, _, _) => Material(color: Colors.transparent, child: child),
                  itemBuilder: (context, i) {
                    final s = _list[i];
                    return Padding(
                      key: ObjectKey(s),
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: NeuBox(
                        radius: 18,
                        padding: const EdgeInsets.fromLTRB(4, 4, 4, 4),
                        child: Row(
                          children: [
                            ReorderableDragStartListener(
                              index: i,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                                child: Icon(Icons.drag_handle, color: Neu.faint, size: 20),
                              ),
                            ),
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => _edit(i),
                                child: Row(
                                  children: [
                                    KeyCap(
                                      label: s.name,
                                      tone: KeyTone.of(s.color),
                                      compact: true,
                                      onTap: () => _edit(i),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        comboLabel(s.keys),
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: Neu.sub, fontSize: 13),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: '删除',
                              icon: Icon(Icons.close, color: Neu.red, size: 19),
                              onPressed: () {
                                setState(() => _list.removeAt(i));
                                _save();
                              },
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 18, 16),
                child: Row(
                  spacing: 12,
                  children: [
                    Expanded(
                      child: NeuButton(
                        key: const ValueKey('shortcut-add'),
                        height: 48,
                        radius: 24,
                        onTap: () => _edit(),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 6,
                          children: [
                            Icon(Icons.add, color: Neu.text, size: 20),
                            Text(
                              '新建快捷键',
                              style: TextStyle(color: Neu.text, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ),
                    NeuButton(
                      height: 48,
                      radius: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      onTap: () {
                        setState(() {
                          _list
                            ..clear()
                            ..addAll(ShortcutStore.defaults());
                        });
                        _save();
                      },
                      child: Center(
                        child: Text('恢复默认', style: TextStyle(color: Neu.sub)),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 新建 / 修改一个快捷键：录入组合键（点修饰键 + 在键盘上按一个键；接了实体键盘直接按组合键），起名字、选颜色
class ShortcutRecorder extends StatefulWidget {
  const ShortcutRecorder({super.key, this.initial});

  final Shortcut? initial;

  @override
  State<ShortcutRecorder> createState() => _ShortcutRecorderState();
}

class _ShortcutRecorderState extends State<ShortcutRecorder> {
  static const _sentinel = '​';

  late final Set<String> _mods = {...?widget.initial?.keys.where(modifierKeys.contains)};
  late String? _main = widget.initial?.keys.where((k) => !modifierKeys.contains(k)).firstOrNull;
  late final _name = TextEditingController(text: widget.initial?.name ?? '');
  late String _color = widget.initial?.color ?? 'purple';
  final _capture = TextEditingController(text: _sentinel);
  final _captureFocus = FocusNode();
  bool _resetting = false;

  /// 名字是自己填的（没填 = 跟着组合键走）
  late bool _namedByUser = widget.initial != null && widget.initial!.name != comboLabel(widget.initial!.keys);

  List<String> get _keys => [...modifierKeys.where(_mods.contains), ?_main];

  @override
  void initState() {
    super.initState();
    _capture.addListener(_onCapture);
    HardwareKeyboard.instance.addHandler(_onHardware);
    if (widget.initial == null) WidgetsBinding.instance.addPostFrameCallback((_) => _captureFocus.requestFocus());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardware);
    _capture.dispose();
    _captureFocus.dispose();
    _name.dispose();
    super.dispose();
  }

  void _setMain(String k) {
    setState(() => _main = k);
    _syncName();
  }

  void _syncName() {
    if (!_namedByUser) _name.text = _keys.isEmpty ? '' : comboLabel(_keys);
  }

  /// 屏幕键盘：录入框里打了一个字 = 主键；删掉看不见的字符 = 退格键
  void _onCapture() {
    if (_resetting) return;
    final v = _capture.value;
    if (v.composing.isValid && !v.composing.isCollapsed) return;
    final text = v.text;
    if (text == _sentinel) return;
    if (!text.contains(_sentinel) && text.isEmpty) {
      _setMain('backspace');
    } else {
      final typed = text.replaceAll(_sentinel, '');
      if (typed.isNotEmpty) {
        final ch = typed.characters.last;
        _setMain(ch == ' ' ? 'space' : ch.toLowerCase());
      }
    }
    _resetting = true;
    _capture.value = const TextEditingValue(text: _sentinel, selection: TextSelection.collapsed(offset: 1));
    _resetting = false;
  }

  /// 实体键盘：直接按组合键（Ctrl / Alt / Shift / ⌘ 当 Win）
  bool _onHardware(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    final k = hardwareKeyName(e.logicalKey);
    if (k == null) return false;
    final hw = HardwareKeyboard.instance;
    final mods = {
      if (hw.isControlPressed) 'ctrl',
      if (hw.isAltPressed) 'alt',
      if (hw.isShiftPressed) 'shift',
      if (hw.isMetaPressed) 'win',
    };
    // 在填名字时不带修饰键地打字：是在打名字，不抢
    if (mods.isEmpty && !_captureFocus.hasFocus) return false;
    setState(() {
      if (mods.isNotEmpty) {
        _mods
          ..clear()
          ..addAll(mods);
      }
      _main = k;
    });
    _syncName();
    return true;
  }

  Widget _mod(String k) => _Pick(
    label: keyLabel(k),
    big: true,
    selected: _mods.contains(k),
    onTap: () {
      setState(() => _mods.contains(k) ? _mods.remove(k) : _mods.add(k));
      _syncName();
    },
  );

  Widget _special(String k) => _Pick(label: keyLabel(k), selected: _main == k, onTap: () => _setMain(k));

  @override
  Widget build(BuildContext context) {
    final keys = _keys;
    return Dialog(
      backgroundColor: Neu.p.dialog,
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.initial == null ? '新建快捷键' : '修改快捷键',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Neu.text),
              ),
              const SizedBox(height: 14),
              // 录入框：点一下弹出键盘，按的键显示在这里
              GestureDetector(
                onTap: () => _captureFocus.requestFocus(),
                child: AnimatedBuilder(
                  animation: _captureFocus,
                  builder: (context, _) => NeuBox(
                    key: const ValueKey('shortcut-capture'),
                    style: NeuStyle.inset,
                    radius: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // 真正收字的输入框，看不见
                        Positioned(
                          left: 0,
                          top: 0,
                          width: 1,
                          height: 1,
                          child: Opacity(
                            opacity: 0,
                            child: TextField(
                              controller: _capture,
                              focusNode: _captureFocus,
                              autocorrect: false,
                              enableSuggestions: false,
                              showCursor: false,
                            ),
                          ),
                        ),
                        Text(
                          keys.isEmpty ? (_captureFocus.hasFocus ? '按下组合键…' : '点这里录入组合键') : comboLabel(keys),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: keys.isEmpty ? 15 : 20,
                            fontWeight: keys.isEmpty ? FontWeight.w400 : FontWeight.w700,
                            color: keys.isEmpty ? Neu.faint : Neu.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text('先点修饰键，再在键盘上按一个键；接了实体键盘直接按组合键。键盘上没有的键在下面选', style: TextStyle(color: Neu.sub, fontSize: 12)),
              const SizedBox(height: 14),
              Wrap(spacing: 10, runSpacing: 10, children: [for (final k in modifierKeys) _mod(k)]),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final k in const [
                    'enter',
                    'esc',
                    'tab',
                    'space',
                    'backspace',
                    'delete',
                    'insert',
                    'home',
                    'end',
                    'pageup',
                    'pagedown',
                    'left',
                    'up',
                    'down',
                    'right',
                    'prtsc',
                  ])
                    _special(k),
                  for (var i = 1; i <= 12; i++) _special('f$i'),
                ],
              ),
              const SizedBox(height: 16),
              Text('名字', style: Neu.label),
              const SizedBox(height: 6),
              NeuBox(
                style: NeuStyle.inset,
                radius: 16,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: TextField(
                  key: const ValueKey('shortcut-name'),
                  controller: _name,
                  onChanged: (v) => _namedByUser = v.trim().isNotEmpty,
                  style: TextStyle(color: Neu.text),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: '比如：新标签页',
                    hintStyle: TextStyle(color: Neu.faint),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text('颜色', style: Neu.label),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final c in KeyTone.colors)
                    GestureDetector(
                      onTap: () => setState(() => _color = c),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: KeyTone.of(c).swatch,
                          border: Border.all(color: _color == c ? Neu.text : Colors.transparent, width: 2.5),
                        ),
                      ),
                    ),
                ],
              ),
              if (keys.isNotEmpty) ...[
                const SizedBox(height: 14),
                Row(
                  spacing: 10,
                  children: [
                    Text('键盘栏上是这样：', style: Neu.label),
                    Flexible(
                      child: KeyCap(
                        label: _name.text.trim().isEmpty ? comboLabel(keys) : _name.text.trim(),
                        tone: KeyTone.of(_color),
                        onTap: () {},
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 18),
              Row(
                spacing: 12,
                children: [
                  Expanded(
                    child: NeuButton(
                      height: 46,
                      radius: 23,
                      onTap: () => Navigator.pop(context),
                      child: Center(
                        child: Text('取消', style: TextStyle(color: Neu.sub)),
                      ),
                    ),
                  ),
                  Expanded(
                    child: NeuButton(
                      key: const ValueKey('shortcut-save'),
                      height: 46,
                      radius: 23,
                      onTap: () {
                        if (keys.isEmpty) {
                          _captureFocus.requestFocus();
                          return;
                        }
                        final name = _name.text.trim();
                        Navigator.pop(context, Shortcut(name.isEmpty ? comboLabel(keys) : name, keys, _color));
                      },
                      child: Center(
                        child: Text(
                          '保存',
                          style: TextStyle(color: keys.isEmpty ? Neu.faint : Neu.text, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 录入窗口里的小选择键：比大按钮矮、光影小，排得密也不会糊在一起；选中 = 凹下去 + 一圈描边
class _Pick extends StatelessWidget {
  const _Pick({required this.label, required this.selected, required this.onTap, this.big = false});

  final String label;
  final bool selected, big;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Neu.p;
    return GestureDetector(
      onTap: () {
        Sfx.press();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: big ? 40 : 34,
        constraints: BoxConstraints(minWidth: big ? 64 : 44),
        padding: EdgeInsets.symmetric(horizontal: big ? 16 : 11),
        decoration: BoxDecoration(
          color: selected ? Color.alphaBlend(p.text.withValues(alpha: 0.14), p.inset) : null,
          gradient: selected
              ? null
              : LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [p.raisedTop, p.raisedBottom],
                ),
          borderRadius: BorderRadius.circular(big ? 20 : 17),
          border: Border.all(color: selected ? p.text.withValues(alpha: 0.55) : p.divider, width: selected ? 1.5 : 1),
          boxShadow: selected
              ? null
              : [BoxShadow(color: p.shadow.withValues(alpha: 0.35), offset: const Offset(0, 2), blurRadius: 4)],
        ),
        child: Center(
          widthFactor: 1,
          child: Text(
            label,
            style: TextStyle(
              color: selected ? p.strong : p.text,
              fontSize: big ? 14 : 13,
              fontWeight: big || selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}
