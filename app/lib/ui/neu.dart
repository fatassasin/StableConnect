import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'sfx.dart';

// ═══════════════════════════════════════════════════════════════════════════
// Reach 的"新拟物"界面零件（和 design/ui-mist-control.html、ui-tabs.html 一样）：
//   碳黑雾面底色，只用黑白灰；按钮靠"左上一道亮影 + 右下一道暗影"鼓出来，
//   按下去时两道影子反过来变成凹进去；显示区（画面、滑条槽）是凹进去的。
// ═══════════════════════════════════════════════════════════════════════════

class Neu {
  Neu._();

  static const bg = Color(0xFF1A1B1F);
  static const text = Color(0xFFE8E8EA);
  static const sub = Color(0xFF8E8E96);
  static const faint = Color(0xFF6F6F77);
  static const green = Color(0xFF5EE08A);
  static const red = Color(0xFFFF7A6B);

  /// 鼓起来的面（按钮、卡片）
  static const raisedColor = Color(0xFF1F2024);

  /// 凹进去的面（显示区、输入框、滑条槽）
  static const insetColor = Color(0xFF16171A);

  /// 按下去的面
  static const pressedColor = Color(0xFF1C1D21);

  static const raisedShadows = [
    BoxShadow(color: Color(0x0BFFFFFF), offset: Offset(-6, -6), blurRadius: 14),
    BoxShadow(color: Color(0x9E000000), offset: Offset(8, 9), blurRadius: 20),
  ];

  static const raisedGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF242529), Color(0xFF1B1C20)],
  );

  static const title = TextStyle(fontSize: 32, fontWeight: FontWeight.w700, color: text, height: 1.15);
  static const label = TextStyle(fontSize: 13, color: Color(0xFF8D8D95));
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
          border: Border.all(color: const Color(0x0AFFFFFF), width: 0.8),
        ),
        child: content,
      ),
      NeuStyle.inset => _Inset(
        width: width,
        height: height,
        radius: radius,
        color: Neu.insetColor,
        dark: const _Shade(Offset(4, 4), 9, Color(0x99000000)),
        light: const _Shade(Offset(-3, -3), 8, Color(0x0AFFFFFF)),
        child: content,
      ),
      NeuStyle.pressed => _Inset(
        width: width,
        height: height,
        radius: radius,
        color: Neu.pressedColor,
        dark: const _Shade(Offset(5, 5), 11, Color(0x9E000000)),
        light: const _Shade(Offset(-4, -4), 9, Color(0x0BFFFFFF)),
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
  bool shouldRepaint(_InsetPainter old) => old.radius != radius || old.color != color;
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
          child: widget.child,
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
                        decoration: BoxDecoration(
                          color: const Color(0x33FFFFFF),
                          borderRadius: BorderRadius.circular(16),
                        ),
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
                      colors: value
                          ? const [Color(0xFFFFFFFF), Color(0xFFD5D5DA)]
                          : const [Color(0xFF3A3B41), Color(0xFF26272C)],
                    ),
                    boxShadow: const [BoxShadow(color: Color(0x99000000), offset: Offset(2, 3), blurRadius: 6)],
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
                        child: Text(text, style: const TextStyle(fontSize: 14, color: Colors.white)),
                      ),
                    )
                  : Center(
                      child: Text(text, style: const TextStyle(fontSize: 14, color: Neu.sub)),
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
                  gradient: const LinearGradient(colors: [Color(0xFFCFCFD5), Colors.white]),
                ),
              ),
              Positioned(
                left: w * v - 9,
                child: Container(
                  width: 18,
                  height: 18,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.white, Color(0xFFD8D8DD)],
                    ),
                    boxShadow: [BoxShadow(color: Color(0x80000000), offset: Offset(0, 2), blurRadius: 4)],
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
      color: const Color(0x06FFFFFF),
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: const Color(0x0AFFFFFF)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const Divider(height: 1, thickness: 1, color: Color(0x0DFFFFFF)),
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
                  Text(title, style: const TextStyle(fontSize: 15, color: Neu.text)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: const TextStyle(fontSize: 11.5, color: Color(0xFF85858D))),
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
  const NeuPill({super.key, required this.text, this.dot = Neu.green});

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
        if (dot != null) ...[
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dot,
              boxShadow: [BoxShadow(color: dot!, blurRadius: 8)],
            ),
          ),
          const SizedBox(width: 7),
        ],
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, color: Color(0xFFC9C9D0)),
          ),
        ),
      ],
    ),
  );
}

/// 雾面背景：碳黑底 + 两团模糊的灰蓝光
class MistBackground extends StatelessWidget {
  const MistBackground({super.key, required this.child, this.color = Neu.bg});

  final Widget child;
  final Color color;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: color,
    child: Stack(
      children: [
        const Positioned(left: -180, top: -120, child: _Glow(size: 420, color: Color(0x2AA0AAC8))),
        const Positioned(right: -170, top: 380, child: _Glow(size: 360, color: Color(0x1F788CBE))),
        Positioned.fill(child: child),
      ],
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
  const NeuPage({super.key, required this.child, this.color = Neu.bg});

  final Widget child;
  final Color color;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: DefaultTextStyle.merge(
      style: const TextStyle(color: Neu.text),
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
