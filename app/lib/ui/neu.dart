import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

import 'sfx.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Reach 的"新拟物"界面零件（和 design/ui-mist-control.html、ui-tabs.html 一样）：
//   碳黑雾面底色，只用黑白灰；按钮靠"左上一道亮影 + 右下一道暗影"鼓出来，
//   按下去时两道影子反过来变成凹进去；显示区（画面、滑条槽）是凹进去的。
// ═══════════════════════════════════════════════════════════════════════════

class Neu {
  Neu._();

  /// true = 日间（白灰）；false = 夜间（碳黑）。由 App 最外层按设置切换，切换后整个界面重画
  static bool light = false;

  static NeuPalette get p => light ? NeuPalette.light : NeuPalette.dark;

  static Color get bg => p.bg;
  static Color get text => p.text;
  static Color get sub => p.sub;
  static Color get faint => p.faint;
  static Color get green => p.green;
  static Color get red => p.red;

  /// 最醒目的字和图标（夜间是白，日间是近黑）
  static Color get strong => p.strong;

  /// 鼓起来的面（按钮、卡片）
  static Color get raisedColor => p.raised;

  /// 凹进去的面（显示区、输入框、滑条槽）
  static Color get insetColor => p.inset;

  /// 按下去的面
  static Color get pressedColor => p.pressed;

  /// 凸起：左上一道亮光 + 右下一道暗影。日间的光更大更软（和底色同色的面只靠光影显出凸起来）
  static List<BoxShadow> get raisedShadows => light
      ? [
          BoxShadow(color: p.highlight, offset: const Offset(-9, -9), blurRadius: 20),
          BoxShadow(color: p.shadow, offset: const Offset(10, 10), blurRadius: 24),
        ]
      : [
          BoxShadow(color: p.highlight, offset: const Offset(-6, -6), blurRadius: 14),
          BoxShadow(color: p.shadow, offset: const Offset(8, 9), blurRadius: 20),
        ];

  static LinearGradient get raisedGradient =>
      LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [p.raisedTop, p.raisedBottom]);

  static TextStyle get title => TextStyle(fontSize: 32, fontWeight: FontWeight.w700, color: p.text, height: 1.15);
  static TextStyle get label => TextStyle(fontSize: 13, color: p.label);
}

/// 一套配色。夜间：碳黑雾面；日间：白灰雾面（同样的鼓起 / 凹进，只是亮影更亮、暗影是淡淡的蓝灰）
class NeuPalette {
  const NeuPalette({
    required this.bg,
    required this.text,
    required this.sub,
    required this.faint,
    required this.green,
    required this.red,
    required this.strong,
    required this.label,
    required this.raised,
    required this.raisedTop,
    required this.raisedBottom,
    required this.raisedBorder,
    required this.highlight,
    required this.shadow,
    required this.inset,
    required this.insetDark,
    required this.insetLight,
    required this.pressed,
    required this.pressedDark,
    required this.pressedLight,
    required this.toggleOn,
    required this.knobOn,
    required this.knobOff,
    required this.knobShadow,
    required this.fill,
    required this.groupFill,
    required this.groupBorder,
    required this.divider,
    required this.rowSub,
    required this.pillText,
    required this.glow1,
    required this.glow2,
    required this.dialog,
    required this.sheet,
    required this.card,
    required this.mascotLine,
  });

  final Color bg, text, sub, faint, green, red, strong, label;
  final Color raised, raisedTop, raisedBottom, raisedBorder, highlight, shadow;
  final Color inset, insetDark, insetLight, pressed, pressedDark, pressedLight;
  final Color toggleOn, knobShadow;
  final List<Color> knobOn, knobOff, fill;
  final Color groupFill, groupBorder, divider, rowSub, pillText, glow1, glow2, dialog, sheet, card, mascotLine;

  static const dark = NeuPalette(
    bg: Color(0xFF1A1B1F),
    text: Color(0xFFE8E8EA),
    sub: Color(0xFF8E8E96),
    faint: Color(0xFF6F6F77),
    green: Color(0xFF5EE08A),
    red: Color(0xFFFF7A6B),
    strong: Color(0xFFFFFFFF),
    label: Color(0xFF8D8D95),
    raised: Color(0xFF1F2024),
    raisedTop: Color(0xFF242529),
    raisedBottom: Color(0xFF1B1C20),
    raisedBorder: Color(0x0AFFFFFF),
    highlight: Color(0x0BFFFFFF),
    shadow: Color(0x9E000000),
    inset: Color(0xFF16171A),
    insetDark: Color(0x99000000),
    insetLight: Color(0x0AFFFFFF),
    pressed: Color(0xFF1C1D21),
    pressedDark: Color(0x9E000000),
    pressedLight: Color(0x0BFFFFFF),
    toggleOn: Color(0x33FFFFFF),
    knobOn: [Color(0xFFFFFFFF), Color(0xFFD5D5DA)],
    knobOff: [Color(0xFF3A3B41), Color(0xFF26272C)],
    knobShadow: Color(0x99000000),
    fill: [Color(0xFFCFCFD5), Color(0xFFFFFFFF)],
    groupFill: Color(0x06FFFFFF),
    groupBorder: Color(0x0AFFFFFF),
    divider: Color(0x0DFFFFFF),
    rowSub: Color(0xFF85858D),
    pillText: Color(0xFFC9C9D0),
    glow1: Color(0x2AA0AAC8),
    glow2: Color(0x1F788CBE),
    dialog: Color(0xFF222328),
    sheet: Color(0xFF1E1F23),
    card: Color(0xFF1F2024),
    mascotLine: Color(0xFF15161A),
  );

  /// 日间：中性浅灰，凸起的面和底色几乎一样，只靠光影（左上白光、右下柔和灰影）显出形状，没有描边
  static const light = NeuPalette(
    bg: Color(0xFFE0E0E3),
    text: Color(0xFF3A3A3F),
    sub: Color(0xFF85858B),
    faint: Color(0xFFA5A5AB),
    green: Color(0xFF2EAA5E),
    red: Color(0xFFD9503D),
    strong: Color(0xFF2A2A2E),
    label: Color(0xFF8A8A90),
    raised: Color(0xFFE0E0E3),
    raisedTop: Color(0xFFE5E5E8),
    raisedBottom: Color(0xFFDDDDE0),
    raisedBorder: Color(0x00FFFFFF),
    highlight: Color(0xFFFFFFFF),
    shadow: Color(0x99A3A3AA),
    inset: Color(0xFFDCDCDF),
    insetDark: Color(0x99A3A3AA),
    insetLight: Color(0xFFFFFFFF),
    pressed: Color(0xFFDDDDE0),
    pressedDark: Color(0xA6A3A3AA),
    pressedLight: Color(0xF2FFFFFF),
    toggleOn: Color(0xFF3A3A3F),
    knobOn: [Color(0xFFF4F4F5), Color(0xFFE3E3E5)],
    knobOff: [Color(0xFFEDEDEF), Color(0xFFDCDCDE)],
    knobShadow: Color(0x66A3A3AA),
    fill: [Color(0xFF6A6A70), Color(0xFF3A3A3F)],
    groupFill: Color(0x26FFFFFF),
    groupBorder: Color(0x59FFFFFF),
    divider: Color(0x0F000000),
    rowSub: Color(0xFF8A8A90),
    pillText: Color(0xFF55555B),
    glow1: Color(0x33FFFFFF),
    glow2: Color(0x00FFFFFF),
    dialog: Color(0xFFE6E6E8),
    sheet: Color(0xFFE0E0E3),
    card: Color(0xFFE0E0E3),
    mascotLine: Color(0xFF3A3A3F),
  );
}

enum NeuStyle { raised, inset, pressed }

/// 一块鼓起 / 凹进 / 按下的面
class NeuBox extends StatelessWidget {
  const NeuBox({
    super.key,
    this.style = NeuStyle.raised,
    this.radius = 22,
    this.padding,
    this.width,
    this.height,
    this.child,
  });

  final NeuStyle style;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double? width, height;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final content = Padding(padding: padding ?? EdgeInsets.zero, child: child);
    return switch (style) {
      NeuStyle.raised => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: r,
          gradient: Neu.raisedGradient,
          boxShadow: Neu.raisedShadows,
          border: Border.all(color: Neu.p.raisedBorder, width: 0.8),
        ),
        child: content,
      ),
      NeuStyle.inset => _Inset(
        width: width,
        height: height,
        radius: radius,
        color: Neu.insetColor,
        dark: _Shade(const Offset(4, 4), 9, Neu.p.insetDark),
        light: _Shade(const Offset(-3, -3), 8, Neu.p.insetLight),
        child: content,
      ),
      NeuStyle.pressed => _Inset(
        width: width,
        height: height,
        radius: radius,
        color: Neu.pressedColor,
        dark: _Shade(const Offset(5, 5), 11, Neu.p.pressedDark),
        light: _Shade(const Offset(-4, -4), 9, Neu.p.pressedLight),
        child: content,
      ),
    };
  }
}

class _Shade {
  const _Shade(this.offset, this.blur, this.color);
  final Offset offset;
  final double blur;
  final Color color;
}

/// 凹进去：底色 + 里面一圈影子（Flutter 自带的影子只能往外投，这里自己画）
class _Inset extends StatelessWidget {
  const _Inset({
    required this.radius,
    required this.color,
    required this.dark,
    required this.light,
    required this.child,
    this.width,
    this.height,
  });

  final double radius;
  final Color color;
  final _Shade dark, light;
  final Widget child;
  final double? width, height;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _InsetPainter(radius, color, dark, light),
    child: SizedBox(width: width, height: height, child: child),
  );
}

class _InsetPainter extends CustomPainter {
  _InsetPainter(this.radius, this.color, this.dark, this.light);

  final double radius;
  final Color color;
  final _Shade dark, light;

  @override
  void paint(Canvas canvas, Size size) {
    final rr = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    canvas.drawRRect(rr, Paint()..color = color);
    canvas.save();
    canvas.clipRRect(rr);
    for (final s in [dark, light]) {
      final grow = s.blur * 2 + s.offset.distance;
      final path = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(rr.outerRect.inflate(grow))
        ..addRRect(rr.shift(s.offset));
      canvas.drawPath(
        path,
        Paint()
          ..color = s.color
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, s.blur / 2),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_InsetPainter old) =>
      old.radius != radius || old.color != color || old.dark.color != dark.color || old.light.color != light.color;
}

/// 鼓起来的按钮：手指一碰就凹进去、"咔"一声（+ 轻震），松开弹回、轻一声。
/// 手指滑走（比如在滚动页面）就不算按，也不出第二声
class NeuButton extends StatefulWidget {
  const NeuButton({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.radius = 22,
    this.padding,
    this.width,
    this.height,
    this.selected = false,
  });

  final Widget child;
  final VoidCallback? onTap, onLongPress;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double? width, height;

  /// 一直是按下去的样子（底部导航里当前那一页）
  final bool selected;

  @override
  State<NeuButton> createState() => _NeuButtonState();
}

class _NeuButtonState extends State<NeuButton> {
  bool _down = false;

  /// 按下 / 弹起时外面的底板会换一种（鼓起 ↔ 凹下），里面的内容用这个钥匙"搬过去"而不是重建。
  /// 不然按钮里面的小按钮（比如编辑主页每行右边的眼睛）一按下就被重建、这次点击作废，
  /// 松开时点击算到外面这个大按钮上（弹出改名改图标）
  final _contentKey = GlobalKey();

  void _set(bool v) {
    if (mounted && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return Listener(
      onPointerDown: enabled
          ? (_) {
              _set(true);
              Sfx.press();
            }
          : null,
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap == null
            ? null
            : () {
                Sfx.release();
                widget.onTap!();
              },
        onTapCancel: () => _set(false),
        onLongPress: widget.onLongPress,
        child: NeuBox(
          style: _down || widget.selected ? NeuStyle.pressed : NeuStyle.raised,
          radius: widget.radius,
          padding: widget.padding,
          width: widget.width,
          height: widget.height,
          child: KeyedSubtree(key: _contentKey, child: widget.child),
        ),
      ),
    );
  }
}

/// 没有底板的按钮（播放卡片里的上一首 / 播放 / 下一首）：按下时缩一下
class NeuIconTap extends StatefulWidget {
  const NeuIconTap({super.key, required this.child, required this.onTap});

  final Widget child;
  final VoidCallback onTap;

  @override
  State<NeuIconTap> createState() => _NeuIconTapState();
}

class _NeuIconTapState extends State<NeuIconTap> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) {
      setState(() => _down = true);
      Sfx.press();
    },
    onPointerUp: (_) => setState(() => _down = false),
    onPointerCancel: (_) => setState(() => _down = false),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        Sfx.release();
        widget.onTap();
      },
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: AnimatedScale(
          scale: _down ? 0.86 : 1,
          duration: const Duration(milliseconds: 90),
          child: AnimatedOpacity(
            opacity: _down ? 0.7 : 1,
            duration: const Duration(milliseconds: 90),
            child: widget.child,
          ),
        ),
      ),
    ),
  );
}

/// 开关：凹槽 + 鼓起的圆钮；开的时候槽变亮、钮变白
class NeuToggle extends StatelessWidget {
  const NeuToggle({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      toggled: value,
      button: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null
            ? null
            : () {
                Sfx.toggle(!value);
                onChanged!(!value);
              },
        child: SizedBox(
          width: 54,
          height: 32,
          child: Stack(
            children: [
              Positioned.fill(
                child: value
                    ? DecoratedBox(
                        decoration: BoxDecoration(color: Neu.p.toggleOn, borderRadius: BorderRadius.circular(16)),
                      )
                    : const NeuBox(style: NeuStyle.inset, radius: 16),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOut,
                left: value ? 26 : 4,
                top: 4,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: value ? Neu.p.knobOn : Neu.p.knobOff,
                    ),
                    boxShadow: [BoxShadow(color: Neu.p.knobShadow, offset: const Offset(2, 3), blurRadius: 6)],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分段选择：凹槽里一个鼓起的滑块
class NeuSegmented<T> extends StatelessWidget {
  const NeuSegmented({super.key, required this.items, required this.value, required this.onChanged});

  final List<(T, String)> items;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => NeuBox(
    style: NeuStyle.inset,
    radius: 21,
    height: 42,
    padding: const EdgeInsets.all(4),
    child: Row(
      children: [
        for (final (v, text) in items)
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (v == value) return;
                Sfx.toggle(true);
                onChanged(v);
              },
              child: v == value
                  ? NeuBox(
                      radius: 17,
                      child: Center(
                        child: Text(text, style: TextStyle(fontSize: 14, color: Neu.strong)),
                      ),
                    )
                  : Center(
                      child: Text(text, style: TextStyle(fontSize: 14, color: Neu.sub)),
                    ),
            ),
          ),
      ],
    ),
  );
}

/// 滑条：凹槽 + 白色填充 + 白色圆钮。每走一格（5%）"嗒"一声，越往右音调越高
class NeuSlider extends StatefulWidget {
  const NeuSlider({super.key, required this.value, required this.onChanged, this.onChangeEnd, this.steps = 20});

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final int steps;

  @override
  State<NeuSlider> createState() => _NeuSliderState();
}

class _NeuSliderState extends State<NeuSlider> {
  int? _lastStep;

  void _update(double dx, double width) {
    final v = (dx / width).clamp(0.0, 1.0);
    final step = (v * widget.steps).round();
    if (_lastStep != null && step != _lastStep) Sfx.tick(v);
    _lastStep = step;
    widget.onChanged(v);
  }

  void _end() {
    _lastStep = null;
    widget.onChangeEnd?.call(widget.value);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final w = c.maxWidth;
      final v = widget.value.clamp(0.0, 1.0);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (d) {
          _lastStep = (v * widget.steps).round();
          _update(d.localPosition.dx, w);
        },
        onHorizontalDragUpdate: (d) => _update(d.localPosition.dx, w),
        onHorizontalDragEnd: (_) => _end(),
        onTapUp: (d) {
          _lastStep = (v * widget.steps).round();
          _update(d.localPosition.dx, w);
          _end();
        },
        child: SizedBox(
          height: 28,
          child: Stack(
            alignment: Alignment.centerLeft,
            clipBehavior: Clip.none,
            children: [
              const NeuBox(style: NeuStyle.inset, radius: 4, height: 8),
              Container(
                width: w * v,
                height: 8,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  gradient: LinearGradient(colors: Neu.p.fill),
                ),
              ),
              Positioned(
                left: w * v - 9,
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: Neu.p.knobOn,
                    ),
                    boxShadow: [BoxShadow(color: Neu.p.knobShadow, offset: const Offset(0, 2), blurRadius: 4)],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 设置页那种平的底板（里面一行行，按钮和开关才是鼓起来的，避免按钮套按钮）
class NeuGroup extends StatelessWidget {
  const NeuGroup({super.key, required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding ?? const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    decoration: BoxDecoration(
      color: Neu.p.groupFill,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: Neu.p.groupBorder),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) Divider(height: 1, thickness: 1, color: Neu.p.divider),
          children[i],
        ],
      ],
    ),
  );
}

/// 底板里的一行：标题（+ 小字说明）+ 右边的东西（开关、箭头……）
class NeuRow extends StatelessWidget {
  const NeuRow({super.key, required this.title, this.subtitle, this.trailing, this.onTap});

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap == null
        ? null
        : () {
            Sfx.press();
            onTap!();
          },
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: TextStyle(fontSize: 15, color: Neu.text)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: TextStyle(fontSize: 11.5, color: Neu.p.rowSub)),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 12), trailing!],
          ],
        ),
      ),
    ),
  );
}

/// 小标签：绿点 + 文字（"DESKTOP 已连接"）
class NeuPill extends StatelessWidget {
  const NeuPill({super.key, required this.text, this.dot = _green});

  static const _green = Color(0x00000001); // 记号：用当前配色的绿

  final String text;
  final Color? dot;

  @override
  Widget build(BuildContext context) => NeuBox(
    style: NeuStyle.inset,
    radius: 15,
    height: 30,
    padding: const EdgeInsets.symmetric(horizontal: 13),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (dot case final dot?) ...[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dot == _green ? Neu.green : dot,
              boxShadow: [BoxShadow(color: dot == _green ? Neu.green : dot, blurRadius: 8)],
            ),
          ),
          const SizedBox(width: 7),
        ],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, color: Neu.p.pillText),
          ),
        ),
      ],
    ),
  );
}

/// 雾面背景：碳黑底 + 两团模糊的灰蓝光
class MistBackground extends StatelessWidget {
  const MistBackground({super.key, required this.child, this.color});

  final Widget child;
  final Color? color;

  /// 设置页"外观 → 背景光晕"开关（默认开，只在这台手机上，不和电脑共用）。
  /// 电脑上的界面编辑器一直关着（窗口大，左上、右下两团光看着像漏光）
  static final glow = ValueNotifier<bool>(true);
  static const _key = 'glow';
  static const _storage = FlutterSecureStorage();

  static Future<void> load() async {
    try {
      glow.value = await _storage.read(key: _key) != '0';
    } catch (_) {}
  }

  static Future<void> set(bool on) async {
    glow.value = on;
    try {
      await _storage.write(key: _key, value: on ? '1' : '0');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: color ?? Neu.bg,
    child: ValueListenableBuilder(
      valueListenable: glow,
      builder: (context, on, child) => Stack(
        children: [
          if (on) ...[
            Positioned(left: -180, top: -120, child: _Glow(size: 420, color: Neu.p.glow1)),
            Positioned(right: -170, top: 380, child: _Glow(size: 360, color: Neu.p.glow2)),
          ],
          Positioned.fill(child: child!),
        ],
      ),
      child: child,
    ),
  );
}

class _Glow extends StatelessWidget {
  const _Glow({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
      ),
    ),
  );
}

/// 一个页面的统一外壳：雾面背景 + 默认文字样式（白字）
class NeuPage extends StatelessWidget {
  const NeuPage({super.key, required this.child, this.color});

  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: DefaultTextStyle.merge(
      style: TextStyle(color: Neu.text),
      child: MistBackground(color: color, child: child),
    ),
  );
}

/// 定时器小工具：防止滑条拖动时一秒发几十个请求
class Throttle {
  Throttle(this.interval);

  final Duration interval;
  Timer? _timer;
  void Function()? _pending;
  DateTime _last = DateTime(2000);

  void run(void Function() f) {
    final wait = interval - DateTime.now().difference(_last);
    if (wait <= Duration.zero) {
      _last = DateTime.now();
      f();
    } else {
      _pending = f;
      _timer ??= Timer(wait, () {
        _timer = null;
        _last = DateTime.now();
        _pending?.call();
        _pending = null;
      });
    }
  }

  void dispose() => _timer?.cancel();
}
