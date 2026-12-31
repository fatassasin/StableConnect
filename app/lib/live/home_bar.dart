import 'dart:async';
import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'live_prefs.dart';

/// 画面底部的胶囊条，手势和 iPhone 的横条一样：
///   左右滑   切换电脑上的程序：往右 = 上一个用过的，往左 = 反过来；滑一次只换一个，松手再滑才换下一个；
///            没松手又往回拖，就换回一开始那个
///   上滑     打开任务视图；设置里开着"上滑先出任务栏"时，滑一点先出任务栏，再往上拉才是任务视图
/// 点一下不算手势，照样点到它下面的画面（任务栏图标就在这附近）。
///
/// 颜色跟着情况变：
///   手指不在附近时没有颜色（[nearOnly] 关掉的话淡淡留着），手指靠近就显出来，按在它上面时最实；
///   下面的画面深就是白的，画面浅就是灰的（每一小段看自己下面，画面一变马上跟着变）。
/// 看不见的时候照样能滑。按上去会变粗，跟着手指走、朝滑的方向拉长，松手弹回去。
class HomeBar extends StatefulWidget {
  const HomeBar({
    super.key,
    required this.onSwitch,
    required this.onTaskView,
    this.onTaskbar,
    this.length = 1,
    this.thickness = LivePrefs.homeBarThickDefault,
    this.clear = 0,
    this.pull = LivePrefs.homeBarPullDefault,
    this.nearOnly = true,
  });

  /// [way]：1 = 往右滑，-1 = 往左滑；[back] = 同一次滑动里又拖回来，换回一开始那个
  final void Function(int way, bool back) onSwitch;
  final VoidCallback onTaskView;

  /// 上滑一点先叫出任务栏；null = 不要这一段，上滑直接打开任务视图
  final VoidCallback? onTaskbar;

  /// 长短（倍数）、粗细（点）
  final double length, thickness;

  /// 透明度：0 不透明
  final double clear;

  /// 左右拖多远才换程序（点）
  final double pull;

  /// 手指靠近才显示；关掉就一直淡淡留着，碰一下屏幕别处也会显出来
  final bool nearOnly;

  /// 上滑多高打开任务视图；先出任务栏时，任务栏、任务视图各要多高
  static const liftStep = 44.0, barStep = 20.0, farStep = 90.0;

  /// 到了任务栏那一段先等一下：一口气往上拉的直接打开任务视图，不闪一下任务栏
  static const barWait = Duration(milliseconds: 120);

  /// 任务栏刚叫出来就接着拉：隔这么久再开任务视图，不然任务栏后到，会把任务视图顶掉
  static const barGap = Duration(milliseconds: 250);

  /// 点得到的地方有多高（条在正中间）
  static double touchHeight(double thickness) => max(34, thickness + 24);

  /// 平时的长短：手机约三分之一屏宽，平板不再变长；再乘上设置里的倍数
  static double widthFor(Size screen, [double length = 1]) =>
      min((screen.shortestSide * 0.35).clamp(120.0, 220.0) * length, screen.width - 64);

  /// 离条多近算"靠近"：左右、上面（下面一直到屏幕底边）
  static const nearSide = 60.0, nearAbove = 90.0;

  @override
  State<HomeBar> createState() => _HomeBarState();
}

enum _Axis { none, side, up }

/// 一次左右滑动里换到哪了：最多离一开始那个程序一格
class HomeBarSlide {
  HomeBarSlide(this.pull);

  /// 拖多远才换；往回拖不用那么远就换回来
  final double pull;
  double get backPull => pull.clamp(24.0, 60.0);

  /// 0 = 一开始那个，1 / -1 = 换到右滑 / 左滑的那个
  int at = 0;
  bool moved = false; // 这次滑动里换过

  double _far = 0; // 换过去之后拖到的最远处
  double _right = 0, _left = 0; // 往右 / 往左要从哪开始算

  /// 手指离按下的地方 [dx]。换了返回往哪边（1 / -1），没换返回 0；换完 [at] == 0 就是换回来了
  int move(double dx) {
    if (at != 0) {
      _far = at > 0 ? max(_far, dx) : min(_far, dx);
      if ((_far - dx) * at < backPull) return 0;
      final way = -at;
      // 接着往原来那边拖：从这里重新算；拖到另一边去：要过了按下的地方再算
      _right = at > 0 ? dx : max(0, dx);
      _left = at > 0 ? min(0, dx) : dx;
      at = 0;
      return way;
    }
    if (moved) {
      if (_right != 0) _right = min(_right, max(dx, 0));
      if (_left != 0) _left = max(_left, min(dx, 0));
    }
    if (dx - _right >= pull) return go(1, dx);
    if (_left - dx >= pull) return go(-1, dx);
    return 0;
  }

  int go(int way, double dx) {
    moved = true;
    _far = dx;
    return at = way;
  }
}

class _HomeBarState extends State<HomeBar> with SingleTickerProviderStateMixin {
  final _look = _Look();
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;

  int? _pointer;
  Offset _start = Offset.zero;
  _Axis _axis = _Axis.none;
  late HomeBarSlide _slide;
  bool _lifted = false; // 这一次已经开过任务视图了
  bool _barred = false; // 这一次已经叫过任务栏了
  Timer? _barTimer, _viewTimer;
  final _sinceBar = Stopwatch();
  VelocityTracker? _speed;
  DateTime _downAt = DateTime.now();

  final _gate = _Gate(); // 正在把"点一下"还给下面的画面：这时自己不接

  final _near = <int>{}; // 现在按在附近的手指
  Timer? _rest;

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_watch);
    _show(); // 刚进画面先显示一下，知道它在哪
  }

  /// 屏幕上所有手指（鼠标、触控笔悬着也算）的动静
  void _watch(PointerEvent e) {
    final gone = e is PointerUpEvent || e is PointerCancelEvent || e is PointerRemovedEvent;
    final here = !widget.nearOnly || _isNear(e.position);
    if (here && (e is PointerDownEvent || e is PointerMoveEvent)) _near.add(e.pointer);
    if (gone || !here) _near.remove(e.pointer);
    if (here && !gone) _show();
  }

  bool _isNear(Offset at) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    final r = box.localToGlobal(Offset.zero) & box.size;
    return at.dx > r.left - HomeBar.nearSide && at.dx < r.right + HomeBar.nearSide && at.dy > r.top - HomeBar.nearAbove;
  }

  void _show() {
    if (!_look.awake) {
      _look.awake = true;
      _wake();
    } else if (_sinceShow.elapsedMilliseconds < 200) {
      return; // 手指一直在动：不用每次都重新计时
    }
    _sinceShow.reset();
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 1800), _hide);
  }

  final _sinceShow = Stopwatch()..start();

  void _hide() {
    if (_near.isNotEmpty || _pointer != null) {
      _rest = Timer(const Duration(milliseconds: 600), _hide); // 还按着
      return;
    }
    _look.awake = false;
    _wake();
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_watch);
    _rest?.cancel();
    _barTimer?.cancel();
    _viewTimer?.cancel();
    _ticker.dispose();
    _look.dispose();
    super.dispose();
  }

  void _wake() {
    if (_ticker.isActive) return;
    _last = Duration.zero;
    _ticker.start();
  }

  void _tick(Duration now) {
    final dt = _last == Duration.zero ? 1 / 60 : (now - _last).inMicroseconds / 1e6;
    _last = now;
    if (!_look.advance(min(dt, 0.05)) && _pointer == null) _ticker.stop();
  }

  void _down(PointerDownEvent e) {
    if (_pointer != null) return;
    _pointer = e.pointer;
    _start = e.position;
    _downAt = DateTime.now();
    _axis = _Axis.none;
    _slide = HomeBarSlide(widget.pull);
    _lifted = _barred = false;
    _speed = VelocityTracker.withKind(e.kind)..addPosition(e.timeStamp, e.position);
    _look.press = 1;
    _wake();
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    _speed?.addPosition(e.timeStamp, e.position);
    final d = e.position - _start;
    if (_axis == _Axis.none && d.distance > 8) {
      _axis = -d.dy > d.dx.abs() ? _Axis.up : _Axis.side;
    }
    switch (_axis) {
      case _Axis.side:
        _look.drag = d.dx;
        final way = _slide.move(d.dx);
        if (way != 0) _switch(way, back: _slide.at == 0);
      case _Axis.up:
        _look.lift = max(0.0, -d.dy);
        final two = widget.onTaskbar != null;
        if (!_lifted && -d.dy >= (two ? HomeBar.farStep : HomeBar.liftStep)) {
          _lift();
        } else if (two && !_lifted && !_barred && -d.dy >= HomeBar.barStep) {
          _barTimer ??= Timer(HomeBar.barWait, _bar);
        }
      case _Axis.none:
        break;
    }
  }

  void _switch(int way, {bool back = false}) {
    widget.onSwitch(way, back);
    _look.pulse();
    unawaited(HapticFeedback.selectionClick());
  }

  void _lift() {
    _lifted = true;
    _barTimer?.cancel();
    _barTimer = null;
    unawaited(HapticFeedback.mediumImpact());
    final wait = _sinceBar.isRunning ? HomeBar.barGap - _sinceBar.elapsed : Duration.zero;
    if (wait <= Duration.zero) return widget.onTaskView();
    _viewTimer?.cancel();
    _viewTimer = Timer(wait, () => widget.onTaskView());
  }

  void _bar() {
    _barTimer?.cancel();
    _barTimer = null;
    _barred = true;
    _sinceBar
      ..reset()
      ..start();
    widget.onTaskbar?.call();
    unawaited(HapticFeedback.selectionClick());
  }

  void _up(PointerEvent e) {
    if (e.pointer != _pointer) return;
    final d = e.position - _start;
    final v = _speed?.getVelocity().pixelsPerSecond ?? Offset.zero;
    if (e is PointerUpEvent) {
      if (_axis == _Axis.none) {
        // 没滑：是想点下面的画面
        if (DateTime.now().difference(_downAt) < const Duration(milliseconds: 500)) unawaited(_passTap(e));
      } else if (_axis == _Axis.side && !_slide.moved && v.dx * d.dx > 0) {
        // 甩一下，没滑够距离也算；力度调重了，也要甩得更远更快
        final hard = widget.pull / LivePrefs.homeBarPullDefault;
        if (d.dx.abs() > 11 * hard && v.dx.abs() > 250 * hard) _switch(_slide.go(d.dx > 0 ? 1 : -1, d.dx));
      } else if (_axis == _Axis.up && !_lifted && !_barred) {
        if (widget.onTaskbar == null) {
          if (v.dy < -250) _lift();
        } else if (_barTimer != null || v.dy < -250) {
          _bar();
        }
      }
    }
    _barTimer?.cancel();
    _barTimer = null;
    _pointer = null;
    _speed = null;
    _look.release();
    _wake();
  }

  /// 在同一个地方重新按一下、抬起，这次自己让开
  Future<void> _passTap(PointerUpEvent e) async {
    final id = 1 << 20 | e.pointer;
    void send(PointerEvent x) {
      _gate.open = true;
      try {
        GestureBinding.instance.handlePointerEvent(x);
      } finally {
        _gate.open = false;
      }
    }

    send(PointerDownEvent(viewId: e.viewId, pointer: id, position: _start, kind: e.kind, timeStamp: e.timeStamp));
    await Future<void>.delayed(const Duration(milliseconds: 40));
    send(PointerUpEvent(viewId: e.viewId, pointer: id, position: _start, kind: e.kind, timeStamp: e.timeStamp));
  }

  @override
  Widget build(BuildContext context) {
    final width = HomeBar.widthFor(MediaQuery.sizeOf(context), widget.length);
    final size = Size(width + 32, HomeBar.touchHeight(widget.thickness));
    return _GatedHit(
      gate: _gate,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: SizedBox.fromSize(
          size: size,
          child: ListenableBuilder(
            listenable: _look,
            builder: (context, _) => Stack(
              clipBehavior: Clip.none,
              children: [
                ?_look.bar(
                  size: size,
                  width: width,
                  thickness: widget.thickness,
                  rest: widget.nearOnly ? 0 : 0.2,
                  clear: widget.clear,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Gate {
  bool open = false;
}

/// [gate] 打开时当自己不存在，点击落到下面去
class _GatedHit extends SingleChildRenderObjectWidget {
  const _GatedHit({required this.gate, super.child});

  final _Gate gate;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGatedHit(gate);

  @override
  void updateRenderObject(BuildContext context, _RenderGatedHit renderObject) => renderObject.gate = gate;
}

class _RenderGatedHit extends RenderProxyBox {
  _RenderGatedHit(this.gate);

  _Gate gate;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !gate.open && super.hitTest(result, position: position);
}

/// 一个弹簧：朝 [to] 弹过去
class _Spring {
  _Spring(this.stiffness, this.damping);

  final double stiffness, damping;
  double at = 0, to = 0, speed = 0;

  /// 往前走 [dt] 秒，还没停下返回 true
  bool advance(double dt) {
    const step = 1 / 240;
    for (var left = dt; left > 0; left -= step) {
      final h = min(step, left);
      speed += (stiffness * (to - at) - damping * speed) * h;
      at += speed * h;
    }
    if ((to - at).abs() < 0.002 && speed.abs() < 0.02) {
      at = to;
      speed = 0;
      return false;
    }
    return true;
  }
}

/// 胶囊条现在的样子
class _Look extends ChangeNotifier {
  final _grow = _Spring(420, 24); // 0 平时，1 按着
  final _lead = _Spring(520, 30); // 朝前那一头走了多远（跟手）
  final _trail = _Spring(170, 19); // 后面那一头（慢半拍，中间就拉长了）
  final _rise = _Spring(380, 24); // 往上提了多高
  final _pop = _Spring(520, 18); // 换了一个程序：鼓一下
  final _shown = _Spring(110, 21); // 0 手指不在附近，1 显出来

  bool get awake => _shown.to == 1;
  set awake(bool v) => _shown.to = v ? 1 : 0;

  set press(double v) => _grow.to = v;

  /// 越拖越沉，最多走 [most]
  static double _rubber(double d, double most) => d.sign * most * (1 - 1 / (d.abs() / (most * 1.8) + 1));

  set drag(double d) => _lead.to = _trail.to = _rubber(d, 64);

  set lift(double d) => _rise.to = _rubber(d, 26);

  void pulse() => _pop.speed += 9;

  void release() {
    _grow.to = _lead.to = _trail.to = _rise.to = 0;
  }

  bool advance(double dt) {
    var moving = false;
    for (final s in [_grow, _lead, _trail, _rise, _pop, _shown]) {
      if (s.advance(dt)) moving = true;
    }
    notifyListeners();
    return moving;
  }

  /// 画出来的条。[size] 是整块点得到的地方，[width]、[thickness] 是平时的长短粗细，[rest] 是没人碰时的浓淡，[clear] 是透明度。
  /// 完全没颜色时什么都不放（null）
  Widget? bar({
    required Size size,
    required double width,
    required double thickness,
    required double rest,
    required double clear,
  }) {
    final press = _grow.at.clamp(0.0, 1.0);
    final shown = rest + (0.92 - rest) * _shown.at.clamp(0.0, 1.0);
    final alpha = (shown + (1 - shown) * press) * (1 - clear);
    if (alpha < 0.01) return null;
    final r = _shape(size, width, thickness);
    return Positioned.fromRect(
      rect: r,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(r.height / 2),
        child: BackdropFilter(filter: _color(alpha, press), child: const SizedBox.expand()),
      ),
    );
  }

  Rect _shape(Size size, double width, double thickness) {
    final grow = _grow.at, rise = _rise.at;
    // 提起来时变短，按下时的变粗收回去一大半
    final up = (rise / 26).clamp(0.0, 1.2);
    final w = width * (1 + 0.05 * grow - 0.22 * up);
    final h = thickness * (1 + (0.6 * grow + 0.5 * _pop.at.clamp(-0.6, 1.5)) * (1 - 0.8 * min(up * 2, 1)));
    final mid = size.width / 2, y = size.height / 2 - rise;
    final left = mid - w / 2 + min(_lead.at, _trail.at), right = mid + w / 2 + max(_lead.at, _trail.at);
    // 拉长时稍微变细，体积看着没变
    final thin = h * (1 - ((right - left - w) / w).clamp(0.0, 0.3));
    return Rect.fromLTRB(left, y - thin / 2, right, y + thin / 2);
  }

  /// 把下面的画面变成条的颜色：先糊开（不让一个个字透上来），再按深浅分成两边——深的变白，浅的变灰
  static ImageFilter _color(double alpha, double press) {
    final gray = 128 - 20 * press;
    return ImageFilter.compose(
      outer: ColorFilter.matrix(_mono((gray - 255) / 255, 255, alpha)),
      inner: ImageFilter.compose(
        outer: ColorFilter.matrix(_mono(_edge, 128 - _middle * _edge, 1)),
        inner: ImageFilter.blur(sigmaX: 10, sigmaY: 10, tileMode: TileMode.mirror),
      ),
    );
  }

  static const _middle = 160.0; // 比这亮算浅色画面
  static const _edge = 6.0; // 分界有多干脆

  /// 亮度 × [k] + [add]，三个颜色一样，不透明度 [alpha]
  static List<double> _mono(double k, double add, double alpha) => [
    for (var i = 0; i < 3; i++) ...[0.2126 * k, 0.7152 * k, 0.0722 * k, 0, add],
    0,
    0,
    0,
    alpha,
    0,
  ];
}

/// 设置里的样子：屏幕底边那一小截（左边深色画面、右边浅色画面），条按真实大小、高低摆在上面
class HomeBarSample extends StatelessWidget {
  const HomeBarSample({
    super.key,
    required this.length,
    required this.thickness,
    required this.lift,
    required this.clear,
  });

  final double length, thickness, lift, clear;

  @override
  Widget build(BuildContext context) {
    final width = HomeBar.widthFor(MediaQuery.sizeOf(context), length);
    final size = Size(width + 32, HomeBar.touchHeight(thickness));
    final look = _Look().._shown.at = 1;
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: SizedBox(
        height: LivePrefs.homeBarLiftMax + 40,
        child: Stack(
          alignment: Alignment.bottomCenter,
          children: [
            const Positioned.fill(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: ColoredBox(color: Color(0xFF26282C))),
                  Expanded(child: ColoredBox(color: Color(0xFFF4F5F7))),
                ],
              ),
            ),
            Positioned(
              bottom: lift,
              width: size.width,
              height: size.height,
              child: Stack(
                children: [?look.bar(size: size, width: width, thickness: thickness, rest: 0, clear: clear)],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
