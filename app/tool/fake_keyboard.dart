import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// 界面编辑器里的假软键盘：长得像 iPhone 的键盘（深色），点按键真的往 App 里正在打字的输入框里打字。
/// 电脑键盘照样能打（中文用电脑上的输入法）。
class FakeKeyboard extends StatefulWidget {
  const FakeKeyboard({super.key, required this.onHide, required this.wide});

  final VoidCallback onHide;

  /// iPad：两边留宽一点
  final bool wide;

  @override
  State<FakeKeyboard> createState() => _FakeKeyboardState();
}

class _FakeKeyboardState extends State<FakeKeyboard> {
  static const _letters = ['qwertyuiop', 'asdfghjkl', 'zxcvbnm'];
  static const _numbers = ['1234567890', '-/:;()¥&@"', '.,?!\''];

  bool _shift = false;
  bool _numbersMode = false;

  // ── 往正在打字的输入框里打 ──────────────────────────────────────────────

  /// App 里现在正在打字的输入框
  static EditableTextState? _target() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return null;
    if (ctx is StatefulElement && ctx.state is EditableTextState) return ctx.state as EditableTextState;
    return ctx.findAncestorStateOfType<EditableTextState>();
  }

  static TextSelection _selection(TextEditingValue v) =>
      v.selection.isValid ? v.selection : TextSelection.collapsed(offset: v.text.length);

  static void _type(String t) {
    final e = _target();
    if (e == null) return;
    final v = e.textEditingValue;
    final sel = _selection(v);
    e.userUpdateTextEditingValue(
      TextEditingValue(
        text: v.text.replaceRange(sel.start, sel.end, t),
        selection: TextSelection.collapsed(offset: sel.start + t.length),
      ),
      SelectionChangedCause.keyboard,
    );
  }

  static void _backspace() {
    final e = _target();
    if (e == null) return;
    final v = e.textEditingValue;
    final sel = _selection(v);
    int start = sel.start, end = sel.end;
    if (sel.isCollapsed) {
      if (start == 0) return;
      // 删一个完整的字（emoji、中文都按一个算）
      final before = v.text.substring(0, start).characters;
      start -= before.last.length;
    }
    e.userUpdateTextEditingValue(
      TextEditingValue(
        text: v.text.replaceRange(start, end, ''),
        selection: TextSelection.collapsed(offset: start),
      ),
      SelectionChangedCause.keyboard,
    );
  }

  static void _return() {
    final e = _target();
    if (e == null) return;
    final w = e.widget;
    final multiline = w.maxLines != 1;
    final action = w.textInputAction ?? (multiline ? TextInputAction.newline : TextInputAction.done);
    if (action == TextInputAction.newline && multiline) {
      _type('\n');
    } else {
      e.performAction(action);
    }
  }

  void _letter(String c) {
    _type(_shift ? c.toUpperCase() : c);
    if (_shift) setState(() => _shift = false);
  }

  // ── 样子 ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final rows = _numbersMode ? _numbers : _letters;
    Widget letters(String row) => Row(
      children: [
        for (final c in row.split(''))
          _Key(
            key: ValueKey('fake-key-$c'),
            flex: 2,
            label: _shift && !_numbersMode ? c.toUpperCase() : c,
            onTap: () => _numbersMode ? _type(c) : _letter(c),
          ),
      ],
    );
    // TextFieldTapRegion：点键盘不算"点到输入框外面"，输入框不会失去焦点（键盘不会自己收起来）
    return TextFieldTapRegion(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {}, // 点在键盘上不会穿透到下面的 App
        child: Container(
          color: const Color(0xFF2B2B2D),
          padding: EdgeInsets.fromLTRB(widget.wide ? 60 : 3, 0, widget.wide ? 60 : 3, 0),
          child: Column(
            children: [
              // 上面一条（iPhone 上放联想词的地方）：右边是收起键盘
              SizedBox(
                height: 38,
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '  电脑键盘也能打',
                        style: TextStyle(color: Colors.white30, fontSize: 12),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    GestureDetector(
                      key: const ValueKey('fake-key-hide'),
                      onTap: widget.onHide,
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Icon(Icons.keyboard_hide_outlined, color: Colors.white60, size: 22),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(child: letters(rows[0])),
              Expanded(
                child: _numbersMode
                    ? letters(rows[1])
                    : Row(
                        children: [
                          const Spacer(),
                          Expanded(flex: 18, child: letters(rows[1])),
                          const Spacer(),
                        ],
                      ),
              ),
              Expanded(
                child: Row(
                  children: [
                    _Key(
                      key: const ValueKey('fake-key-shift'),
                      flex: 3,
                      dark: !_shift,
                      lit: _shift,
                      icon: _shift ? Icons.keyboard_capslock : Icons.arrow_upward_rounded,
                      onTap: _numbersMode ? null : () => setState(() => _shift = !_shift),
                    ),
                    const Spacer(),
                    Expanded(flex: 14, child: letters(rows[2])),
                    const Spacer(),
                    _Key(
                      key: const ValueKey('fake-key-backspace'),
                      flex: 3,
                      dark: true,
                      icon: Icons.backspace_outlined,
                      onTap: _backspace,
                      repeat: true,
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Row(
                  children: [
                    _Key(
                      key: const ValueKey('fake-key-mode'),
                      flex: 5,
                      dark: true,
                      label: _numbersMode ? 'ABC' : '123',
                      fontSize: 15,
                      onTap: () => setState(() {
                        _numbersMode = !_numbersMode;
                        _shift = false;
                      }),
                    ),
                    _Key(
                      key: const ValueKey('fake-key-space'),
                      flex: 15,
                      label: '空格',
                      fontSize: 15,
                      onTap: () => _type(' '),
                    ),
                    _Key(
                      key: const ValueKey('fake-key-return'),
                      flex: 5,
                      dark: true,
                      label: '换行',
                      fontSize: 15,
                      onTap: _return,
                    ),
                  ],
                ),
              ),
              // 最下面一条：地球（换输入法）和麦克风，只是样子
              const SizedBox(
                height: 34,
                child: Row(
                  children: [
                    SizedBox(width: 14),
                    Icon(Icons.language, color: Colors.white54, size: 22),
                    Spacer(),
                    Icon(Icons.mic_none_rounded, color: Colors.white54, size: 22),
                    SizedBox(width: 14),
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

/// 一个按键：字母键浅一点，功能键（Shift、删除、123、换行）深一点；按下时变亮。删除键按住会连删
class _Key extends StatefulWidget {
  const _Key({
    super.key,
    required this.flex,
    this.label,
    this.icon,
    this.onTap,
    this.dark = false,
    this.lit = false,
    this.fontSize = 22,
    this.repeat = false,
  });

  final int flex;
  final String? label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool dark, lit, repeat;
  final double fontSize;

  @override
  State<_Key> createState() => _KeyState();
}

class _KeyState extends State<_Key> {
  bool _down = false;
  Timer? _repeat;

  void _setDown(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  void _stopRepeat() {
    _repeat?.cancel();
    _repeat = null;
  }

  @override
  void dispose() {
    _stopRepeat();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.lit
        ? const Color(0xFFEBEBF0)
        : _down
        ? const Color(0xFF9A9A9F)
        : widget.dark
        ? const Color(0xFF4A4A4E)
        : const Color(0xFF6E6E73);
    final fg = widget.lit ? Colors.black : Colors.white;
    return Expanded(
      flex: widget.flex,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _setDown(true),
        onTapCancel: () => _setDown(false),
        onTap: () {
          _setDown(false);
          widget.onTap?.call();
        },
        onLongPressStart: widget.repeat
            ? (_) {
                _setDown(true);
                widget.onTap?.call();
                _repeat = Timer.periodic(const Duration(milliseconds: 90), (_) => widget.onTap?.call());
              }
            : null,
        onLongPressEnd: widget.repeat
            ? (_) {
                _stopRepeat();
                _setDown(false);
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 5),
          child: Container(
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(8),
              boxShadow: const [BoxShadow(color: Color(0x80000000), offset: Offset(0, 1))],
            ),
            child: widget.icon != null
                ? Icon(widget.icon, color: fg, size: 20)
                : Text(
                    widget.label ?? '',
                    maxLines: 1,
                    style: TextStyle(color: fg, fontSize: widget.fontSize, fontWeight: FontWeight.w400),
                  ),
          ),
        ),
      ),
    );
  }
}
