import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui/line_icons.dart';
import '../ui/neu.dart';
import '../ui/sfx.dart';

/// 键盘栏上的一个键：名字 + 一组按键（比如 ['ctrl', 'shift', 't']）。
/// Esc、Tab、方向键、Ctrl 这些基本键也是一条，和自己建的快捷键一起排序、删除。
class Shortcut {
  Shortcut(this.name, this.keys);

  String name;
  List<String> keys;

  /// 只有一个修饰键（Ctrl / Alt / Shift / Win）：在键盘栏上是"按住"开关，下一个键会带上它
  bool get isModifier => keys.length == 1 && modifierKeys.contains(keys.first);

  /// 没改过名字的方向键、退格、回车画成图标
  LineIcon? get icon => keys.length == 1 && name == keyLabel(keys.first) ? keyIcon(keys.first) : null;

  Map<String, dynamic> toJson() => {'n': name, 'k': keys};

  static Shortcut? fromJson(Object? v) {
    if (v is! Map) return null;
    final keys = [for (final k in (v['k'] as List? ?? [])) '$k'];
    if (keys.isEmpty) return null;
    final n = (v['n'] as String? ?? '').trim();
    return Shortcut(n.isEmpty ? comboLabel(keys) : n, keys);
  }

  Shortcut copy() => Shortcut(name, [...keys]);
}

/// 列表存在电脑上（data\prefs-keys.json），手机、iPad、界面编辑器共用；手机上也存一份，连不上电脑时用
class ShortcutStore {
  ShortcutStore._();

  static const _name = 'keys';
  static const _storage = FlutterSecureStorage();

  /// 基本键：以前固定在栏左边，现在和快捷键放在同一个列表里
  static List<Shortcut> basics() => [
    for (final k in const ['esc', 'tab', 'ctrl', 'alt', 'shift', 'win', 'left', 'up', 'down', 'right'])
      Shortcut(keyLabel(k), [k]),
  ];

  static List<Shortcut> defaults() => [
    ...basics(),
    Shortcut('复制', ['ctrl', 'c']),
    Shortcut('粘贴', ['ctrl', 'v']),
    Shortcut('撤销', ['ctrl', 'z']),
    Shortcut('全选', ['ctrl', 'a']),
    Shortcut('切窗口', ['alt', 'tab']),
    Shortcut('Del', ['delete']),
    Shortcut('Home', ['home']),
    Shortcut('End', ['end']),
  ];

  /// 上次读到的（打开键盘时先用它，不用等网络）
  static List<Shortcut>? cached;

  static List<Shortcut> _parse(Object? m) {
    final list = m is Map ? m['list'] : null;
    if (list is! List) return defaults();
    final parsed = [for (final v in list) ?Shortcut.fromJson(v)];
    // 旧版只存了右边的快捷键：前面补上基本键
    return m is Map && m['v'] == 2 ? parsed : [...basics(), ...parsed];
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
      'v': 2,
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
    k.toUpperCase();

/// 画成图标的键
LineIcon? keyIcon(String k) => switch (k) {
  'left' => LineIcon.arrowLeft,
  'right' => LineIcon.arrowRight,
  'up' => LineIcon.arrowUp,
  'down' => LineIcon.arrowDown,
  'enter' => LineIcon.enter,
  'backspace' => LineIcon.backspace,
  _ => null,
};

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

// ── 键帽 ─────────────────────────────────────────────────────────────────────
// 键盘栏盖在电脑画面上，不跟日间/夜间走，一直是深色：微微上亮下暗，按下去变暗、下沉一点。
// 没有彩色：按住的修饰键变成浅色。

class _Tone {
  const _Tone(this.top, this.bottom, this.border, this.text);

  final Color top, bottom, border, text;

  static const normal = _Tone(Color(0xFF3A3C42), Color(0xFF303237), Color(0xFF46484F), Color(0xFFE4E6EA));
  static const held = _Tone(Color(0xFFEDEFF2), Color(0xFFDADDE2), Color(0xFFF5F6F8), Color(0xFF1B1C1F));
  static const ghost = _Tone(Color(0x00000000), Color(0x00000000), Color(0x00000000), Color(0xFFB9BCC3));
}

/// 键帽的大小：手机 / iPad 小键盘时紧凑，iPad 普通键盘时大一点
enum KeySize { compact, regular }

class KeyCap extends StatefulWidget {
  const KeyCap({
    super.key,
    this.label,
    this.icon,
    required this.onTap,
    this.held = false,
    this.size = KeySize.compact,
    this.ghost = false,
    this.tooltip,
  });

  /// 按 Shortcut 画：方向键画箭头，其余写名字
  factory KeyCap.of(
    Shortcut s, {
    Key? key,
    required VoidCallback onTap,
    bool held = false,
    KeySize size = KeySize.compact,
  }) => KeyCap(key: key, label: s.name, icon: s.icon, onTap: onTap, held: held, size: size);

  final String? label;
  final LineIcon? icon;
  final VoidCallback onTap;
  final bool held;
  final KeySize size;

  /// 没有底、没有边框，只有图标（栏上的 ✎、收起、收键盘）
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
    final t = widget.ghost ? _Tone.ghost : (widget.held ? _Tone.held : _Tone.normal);
    final big = widget.size == KeySize.regular;
    final h = big ? 40.0 : 34.0;
    final child = widget.icon != null
        ? LIcon(widget.icon!, size: big ? 20 : 18, color: t.text, weight: 2)
        : Text(
            widget.label ?? '',
            maxLines: 1,
            style: TextStyle(
              color: t.text,
              fontSize: big ? 14.5 : 13.5,
              fontWeight: widget.held ? FontWeight.w600 : FontWeight.w500,
              letterSpacing: 0.2,
              height: 1.1,
            ),
          );
    final cap = AnimatedContainer(
      duration: const Duration(milliseconds: 90),
      height: h,
      constraints: BoxConstraints(minWidth: widget.ghost ? h : (big ? 46 : 40)),
      padding: EdgeInsets.symmetric(horizontal: widget.ghost ? 0 : (big ? 14 : 11)),
      transform: Matrix4.translationValues(0, _down ? 1 : 0, 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(h / 2 - 6),
        color: widget.ghost && _down ? const Color(0x22FFFFFF) : null,
        gradient: widget.ghost
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: _down ? [t.bottom, t.bottom] : [t.top, t.bottom],
              ),
        border: widget.ghost ? null : Border.all(color: t.border, width: 0.8),
        boxShadow: widget.ghost || _down
            ? null
            : const [BoxShadow(color: Color(0x55000000), offset: Offset(0, 1), blurRadius: 1.5)],
      ),
      // 只占字的宽度（放进 Wrap 里也不会被拉满一整行），最窄 minWidth 时字居中
      child: Center(widthFactor: 1, child: child),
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

// ── 编辑页用的颜色（跟着日间 / 夜间） ────────────────────────────────────────

Color get _cardFill => Neu.light ? const Color(0x66FFFFFF) : const Color(0x0EFFFFFF);
Color get _cardBorder => Neu.light ? const Color(0x80FFFFFF) : const Color(0x12FFFFFF);
Color get _line => Neu.light ? const Color(0x14000000) : const Color(0x10FFFFFF);

/// 一个扁平的圆角按钮（编辑页、录入窗口用）：primary = 实心
class _FlatButton extends StatelessWidget {
  const _FlatButton({super.key, required this.onTap, required this.child, this.primary = false, this.height = 46});

  final VoidCallback onTap;
  final Widget child;
  final bool primary;
  final double height;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () {
      Sfx.press();
      onTap();
    },
    child: Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: primary ? Neu.text : _cardFill,
        borderRadius: BorderRadius.circular(height / 2),
        border: primary ? null : Border.all(color: _cardBorder),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: primary ? Neu.bg : Neu.text,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
        child: IconTheme.merge(
          data: IconThemeData(color: primary ? Neu.bg : Neu.text),
          child: child,
        ),
      ),
    ),
  );
}

// ── 编辑键盘栏 ───────────────────────────────────────────────────────────────

/// 打开编辑页：拖动排顺序、删除、点一个改、新建（录入组合键）。返回改好的列表（没改 = null）
Future<List<Shortcut>?> showShortcutEditor(BuildContext context, RemoteApi? api, List<Shortcut> list) {
  return showModalBottomSheet<List<Shortcut>>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Neu.p.sheet,
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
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
  late final _list = [for (final s in widget.initial) s.copy()];
  bool _changed = false;

  // ── 拖动排序 ──
  // 不用 Flutter 自带的 ReorderableListView：它按整块屏幕的坐标算位置，界面编辑器里手机是缩小显示的，
  // 拖起来的那一行会比鼠标跑得快、对不上。这里按列表自己的坐标算，缩小了也跟得住
  static const _rowH = 56.0;
  final _scroll = ScrollController();
  final _viewportKey = GlobalKey();
  int? _dragFrom; // 正在拖的那一行（拖之前的位置）
  double _dragDy = 0; // 往下拖了多少（列表里的长度）
  double _dragStartY = 0;
  Offset _pointer = Offset.zero;
  Timer? _autoScroll;

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// 手指在列表内容里的高度（算上已经滚过去的部分）
  double _listY(Offset global) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return 0;
    return box.globalToLocal(global).dy + (_scroll.hasClients ? _scroll.offset : 0);
  }

  int get _dragTo => (_dragFrom! + (_dragDy / _rowH).round()).clamp(0, _list.length - 1);

  void _dragStart(int i, Offset global) {
    Sfx.press();
    _pointer = global;
    setState(() {
      _dragFrom = i;
      _dragDy = 0;
      _dragStartY = _listY(global);
    });
    _autoScroll?.cancel();
    _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) => _edgeScroll());
  }

  void _dragUpdate(Offset global) {
    _pointer = global;
    final before = _dragFrom == null ? null : _dragTo;
    setState(() => _dragDy = _listY(global) - _dragStartY);
    if (before != null && before != _dragTo) Sfx.tick(0.5); // 换到新位置时轻轻一响
  }

  /// 拖到列表上下边缘：列表跟着慢慢滚
  void _edgeScroll() {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (_dragFrom == null || box == null || !_scroll.hasClients) return;
    final y = box.globalToLocal(_pointer).dy;
    const edge = 48.0, fastest = 9.0;
    final h = box.size.height;
    final v = y < edge
        ? -fastest * ((edge - y) / edge).clamp(0.0, 1.0)
        : y > h - edge
        ? fastest * ((y - (h - edge)) / edge).clamp(0.0, 1.0)
        : 0.0;
    if (v == 0) return;
    final pos = _scroll.position;
    final next = (pos.pixels + v).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (next == pos.pixels) return;
    _scroll.jumpTo(next);
    setState(() => _dragDy = _listY(_pointer) - _dragStartY);
  }

  void _dragEnd() {
    _autoScroll?.cancel();
    final from = _dragFrom;
    if (from == null) return;
    final to = _dragTo;
    setState(() {
      if (to != from) _list.insert(to, _list.removeAt(from));
      _dragFrom = null;
      _dragDy = 0;
    });
    if (to != from) _save();
  }

  /// 拖动时其它行让位后在第几格
  double _slot(int i) {
    final from = _dragFrom;
    if (from == null || i == from) return i.toDouble();
    final to = _dragTo;
    if (from < to && i > from && i <= to) return i - 1.0;
    if (to < from && i >= to && i < from) return i + 1.0;
    return i.toDouble();
  }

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

  Widget _row(int i) {
    final s = _list[i];
    final combo = comboLabel(s.keys);
    final lifted = _dragFrom == i;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      height: _rowH,
      // 拿起来的那一行：浮起来、带影子；其它行上面一条细线（最上面那格没有）
      decoration: lifted
          ? BoxDecoration(
              color: Neu.p.dialog,
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))],
            )
          : BoxDecoration(
              border: _slot(i) == 0 ? null : Border(top: BorderSide(color: _line, width: 0.8)),
            ),
      child: Row(
        children: [
          // 删除：红色圆圈里一道横线
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              Sfx.press();
              setState(() => _list.removeAt(i));
              _save();
            },
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(color: Neu.red, shape: BoxShape.circle),
                child: const Center(child: LIcon(LineIcon.minus, size: 16, color: Colors.white, weight: 2.6)),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _edit(i),
              child: Row(
                children: [
                  IgnorePointer(child: KeyCap.of(s, onTap: () {})),
                  const SizedBox(width: 12),
                  if (combo != s.name)
                    Expanded(
                      child: Text(
                        combo,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Neu.sub, fontSize: 13.5, letterSpacing: 0.2),
                      ),
                    )
                  else
                    const Spacer(),
                ],
              ),
            ),
          ),
          // 按住 ≡ 上下拖
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onVerticalDragStart: (d) => _dragStart(i, d.globalPosition),
            onVerticalDragUpdate: (d) => _dragUpdate(d.globalPosition),
            onVerticalDragEnd: (_) => _dragEnd(),
            onVerticalDragCancel: _dragEnd,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 16, 16, 16),
              child: LIcon(LineIcon.grip, size: 22, color: Neu.faint),
            ),
          ),
        ],
      ),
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
            // 顶上的小横条
            Center(
              child: Container(
                margin: const EdgeInsets.only(top: 8),
                width: 36,
                height: 5,
                decoration: BoxDecoration(
                  color: Neu.faint.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 16, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '键盘栏',
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: Neu.text, letterSpacing: 0.5),
                    ),
                  ),
                  _FlatButton(
                    key: const ValueKey('shortcut-done'),
                    height: 36,
                    onTap: () => Navigator.pop(context, _changed ? _list : null),
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 2, 22, 12),
              child: Text(
                '按住右边的 ≡ 上下拖排顺序，点一行修改。手机、iPad 和界面编辑器共用',
                style: TextStyle(color: Neu.sub, fontSize: 12.5, height: 1.4),
              ),
            ),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Container(
                  decoration: BoxDecoration(
                    color: _cardFill,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: _cardBorder),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    key: _viewportKey,
                    controller: _scroll,
                    physics: _dragFrom == null ? null : const NeverScrollableScrollPhysics(),
                    child: SizedBox(
                      height: _list.length * _rowH,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          // 拿起来的那一行放最后画，盖在别的行上面
                          for (final i in [
                            for (var j = 0; j < _list.length; j++)
                              if (j != _dragFrom) j,
                            ?_dragFrom,
                          ])
                            AnimatedPositioned(
                              key: ObjectKey(_list[i]),
                              // 拖着的那一行紧跟手指；其它行让位、松手归位时滑一下
                              duration: i == _dragFrom ? Duration.zero : const Duration(milliseconds: 180),
                              curve: Curves.easeOutCubic,
                              left: 0,
                              right: 0,
                              top: i == _dragFrom
                                  ? (i * _rowH + _dragDy).clamp(-_rowH * 0.3, (_list.length - 0.7) * _rowH)
                                  : _slot(i) * _rowH,
                              height: _rowH,
                              child: _row(i),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: _FlatButton(
                      key: const ValueKey('shortcut-add'),
                      primary: true,
                      onTap: () => _edit(),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 6,
                        children: [LIcon(LineIcon.plus, size: 18, weight: 2.2), Text('新建快捷键')],
                      ),
                    ),
                  ),
                  _FlatButton(
                    onTap: () {
                      setState(() {
                        _list
                          ..clear()
                          ..addAll(ShortcutStore.defaults());
                      });
                      _save();
                    },
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [LIcon(LineIcon.reset, size: 18), Text('恢复默认')],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 新建 / 修改快捷键 ────────────────────────────────────────────────────────

/// 录入组合键：点修饰键 + 在键盘上按一个键；接了实体键盘直接按组合键。可以起名字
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
  final _capture = TextEditingController(text: _sentinel);
  final _captureFocus = FocusNode();
  bool _resetting = false;

  /// 名字是自己填的（没填 = 跟着组合键走）
  late bool _namedByUser = widget.initial != null && widget.initial!.name != comboLabel(widget.initial!.keys);

  List<String> get _keys => [...modifierKeys.where(_mods.contains), ?_main];

  static const _specials = [
    'esc',
    'tab',
    'enter',
    'space',
    'backspace',
    'delete',
    'insert',
    'home',
    'end',
    'pageup',
    'pagedown',
    'prtsc',
    'left',
    'up',
    'down',
    'right',
    'f1',
    'f2',
    'f3',
    'f4',
    'f5',
    'f6',
    'f7',
    'f8',
    'f9',
    'f10',
    'f11',
    'f12',
  ];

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

  void _setMain(String? k) {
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

  Widget _section(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 18, 0, 8),
    child: Text(
      text,
      style: TextStyle(color: Neu.sub, fontSize: 12.5, fontWeight: FontWeight.w600, letterSpacing: 0.6),
    ),
  );

  /// 录入框里显示的：一个个小键帽，中间用 + 连起来
  Widget _comboView(List<String> keys) => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    spacing: 6,
    runSpacing: 6,
    children: [
      for (var i = 0; i < keys.length; i++) ...[
        if (i > 0) LIcon(LineIcon.plus, size: 14, color: Neu.faint, weight: 2.2),
        IgnorePointer(
          child: KeyCap(label: keyLabel(keys[i]), icon: keyIcon(keys[i]), size: KeySize.regular, onTap: () {}),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final keys = _keys;
    return Dialog(
      backgroundColor: Neu.p.dialog,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.initial == null ? '新建快捷键' : '修改快捷键',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Neu.text, letterSpacing: 0.5),
              ),
              const SizedBox(height: 16),
              // 录入框：点一下弹出键盘，按的键显示在这里
              GestureDetector(
                onTap: () => _captureFocus.requestFocus(),
                child: AnimatedBuilder(
                  animation: _captureFocus,
                  builder: (context, _) => AnimatedContainer(
                    key: const ValueKey('shortcut-capture'),
                    duration: const Duration(milliseconds: 150),
                    constraints: const BoxConstraints(minHeight: 88),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                    decoration: BoxDecoration(
                      color: Neu.p.inset,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: _captureFocus.hasFocus ? Neu.text.withValues(alpha: 0.35) : _cardBorder,
                        width: 1.2,
                      ),
                    ),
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
                        if (keys.isEmpty)
                          Text(
                            _captureFocus.hasFocus ? '按下组合键' : '点这里，然后按组合键',
                            style: TextStyle(fontSize: 15, color: Neu.faint, letterSpacing: 0.3),
                          )
                        else
                          _comboView(keys),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '先点修饰键，再在键盘上按一个键；接了实体键盘可以直接按组合键',
                textAlign: TextAlign.center,
                style: TextStyle(color: Neu.faint, fontSize: 12, height: 1.4),
              ),
              _section('修饰键'),
              Row(
                spacing: 8,
                children: [
                  for (final k in modifierKeys)
                    Expanded(
                      child: _Choice(
                        label: keyLabel(k),
                        selected: _mods.contains(k),
                        height: 42,
                        onTap: () {
                          setState(() => _mods.contains(k) ? _mods.remove(k) : _mods.add(k));
                          _syncName();
                        },
                      ),
                    ),
                ],
              ),
              _section('键盘上没有的键'),
              LayoutBuilder(
                builder: (context, box) {
                  const cols = 6, gap = 6.0;
                  final w = (box.maxWidth - gap * (cols - 1)) / cols;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final k in _specials)
                        SizedBox(
                          width: w,
                          child: _Choice(
                            label: keyLabel(k),
                            icon: keyIcon(k),
                            selected: _main == k,
                            onTap: () => _setMain(_main == k ? null : k),
                          ),
                        ),
                    ],
                  );
                },
              ),
              _section('名字'),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: _cardFill,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _cardBorder),
                ),
                child: TextField(
                  key: const ValueKey('shortcut-name'),
                  controller: _name,
                  onChanged: (v) => _namedByUser = v.trim().isNotEmpty,
                  style: TextStyle(color: Neu.text, fontSize: 15),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: '比如：新标签页',
                    hintStyle: TextStyle(color: Neu.faint),
                  ),
                ),
              ),
              const SizedBox(height: 22),
              Row(
                spacing: 10,
                children: [
                  Expanded(
                    child: _FlatButton(onTap: () => Navigator.pop(context), child: const Text('取消')),
                  ),
                  Expanded(
                    child: Opacity(
                      opacity: keys.isEmpty ? 0.4 : 1,
                      child: _FlatButton(
                        key: const ValueKey('shortcut-save'),
                        primary: true,
                        onTap: () {
                          if (keys.isEmpty) {
                            _captureFocus.requestFocus();
                            return;
                          }
                          final name = _name.text.trim();
                          Navigator.pop(context, Shortcut(name.isEmpty ? comboLabel(keys) : name, keys));
                        },
                        child: const Text('保存'),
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

/// 录入窗口里的选择键：扁平小方块，选中 = 实心反色
class _Choice extends StatelessWidget {
  const _Choice({required this.label, required this.selected, required this.onTap, this.icon, this.height = 38});

  final String label;
  final LineIcon? icon;
  final bool selected;
  final VoidCallback onTap;
  final double height;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? Neu.bg : Neu.text;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        Sfx.press();
        onTap();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? Neu.text : _cardFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? Neu.text : _cardBorder),
        ),
        child: icon != null
            ? LIcon(icon!, size: 17, color: fg, weight: 2)
            : FittedBox(
                fit: BoxFit.scaleDown,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: fg,
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ),
      ),
    );
  }
}
