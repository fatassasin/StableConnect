import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui/line_icons.dart';
import 'shortcuts.dart';

/// 发给电脑的一条操作消息（会被转成 JSON 经数据通道发出去）
typedef SendInput = void Function(Map<String, Object?> message);

/// 直接触控：手指在画面上的位置原样变成电脑屏幕上的触摸点。
/// 拖动、双指缩放、长按（= 右键）、滑动滚动，全部由 Windows 按触摸屏处理，和平板一样。
///
/// 按住再拖（holdDrag）：Windows 把手指拖动当成"滚动页面"，选文字、拖文件、拖窗口都拖不起来。
/// 一根手指按住不动 holdMs 毫秒（手机轻震一下）再移动，就把这次触摸取消，改成按着鼠标左键从按住的地方拖过去；
/// 按住了但没移动就抬起，照旧是触摸长按（= 右键）。
class TouchInputLayer extends StatefulWidget {
  const TouchInputLayer({
    super.key,
    required this.videoRect,
    required this.send,
    this.holdDrag = false,
    this.holdMs = 500,
  });

  /// 画面在这个控件里的位置（用来把手指位置换算成 0~1 的比例）
  final Rect videoRect;
  final SendInput send;
  final bool holdDrag;
  final int holdMs;

  @override
  State<TouchInputLayer> createState() => _TouchInputLayerState();
}

class _TouchInputLayerState extends State<TouchInputLayer> {
  static const _slop = 10.0; // 手指挪动不到这么多（逻辑像素）算没动
  final _points = <int, Offset>{};

  // 按住再拖
  Timer? _holdTimer;
  int? _holdPointer; // 按着的那根手指
  Offset _holdStart = Offset.zero; // 按下的位置（这个控件里的坐标）
  bool _holdArmed = false; // 按够时间了，再移动就是拖
  bool _mouseDrag = false; // 正按着鼠标左键拖

  @override
  void dispose() {
    _holdTimer?.cancel();
    if (_mouseDrag) widget.send({'t': 'btn', 'b': 'left', 'd': false});
    super.dispose();
  }

  void _cancelHold() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _holdArmed = false;
  }

  void _moveMouse(Offset local) {
    final p = _normalize(local);
    widget.send({'t': 'moveTo', 'x': _round(p.dx), 'y': _round(p.dy)});
  }

  Offset _normalize(Offset local) {
    final r = widget.videoRect;
    if (r.width <= 0 || r.height <= 0) return const Offset(0.5, 0.5);
    return Offset(((local.dx - r.left) / r.width).clamp(0.0, 1.0), ((local.dy - r.top) / r.height).clamp(0.0, 1.0));
  }

  void _emit(int changed, String state) {
    widget.send({
      't': 'touch',
      'p': [
        for (final e in _points.entries)
          {'id': e.key, 'x': _round(e.value.dx), 'y': _round(e.value.dy), 's': e.key == changed ? state : 'move'},
      ],
    });
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) {
        if (_mouseDrag) return; // 正在用鼠标拖：别的手指不管
        if (_points.length >= 10) return;
        _cancelHold();
        if (_points.isEmpty && widget.holdDrag) {
          _holdPointer = e.pointer;
          _holdStart = e.localPosition;
          _holdTimer = Timer(Duration(milliseconds: widget.holdMs), () {
            if (_points.length != 1 || !_points.containsKey(_holdPointer)) return;
            _holdArmed = true;
            HapticFeedback.mediumImpact();
          });
        }
        _points[e.pointer] = _normalize(e.localPosition);
        _emit(e.pointer, 'down');
      },
      onPointerMove: (e) {
        if (_mouseDrag) {
          if (e.pointer == _holdPointer) _moveMouse(e.localPosition);
          return;
        }
        if (!_points.containsKey(e.pointer)) return;
        final moved = (e.localPosition - _holdStart).distance > _slop;
        if (_holdArmed && e.pointer == _holdPointer && moved) {
          // 按够了时间再移动：取消这次触摸（Windows 不会把它当点击 / 右键），改成鼠标从按住的地方拖
          _holdArmed = false;
          _emit(e.pointer, 'cancel');
          _points.remove(e.pointer);
          _mouseDrag = true;
          _moveMouse(_holdStart);
          widget.send({'t': 'btn', 'b': 'left', 'd': true});
          _moveMouse(e.localPosition);
          return;
        }
        // 没按够时间就动了，或者又来了一根手指：照常是触摸（滚动、缩放）
        if (_holdTimer != null && (moved || _points.length > 1)) _cancelHold();
        _points[e.pointer] = _normalize(e.localPosition);
        _emit(e.pointer, 'move');
      },
      onPointerUp: (e) => _end(e.pointer, e.localPosition),
      onPointerCancel: (e) => _end(e.pointer, null),
    );
  }

  void _end(int pointer, Offset? local) {
    if (_mouseDrag && pointer == _holdPointer) {
      if (local != null) _moveMouse(local);
      widget.send({'t': 'btn', 'b': 'left', 'd': false});
      _mouseDrag = false;
      _holdPointer = null;
      return;
    }
    if (pointer == _holdPointer) _cancelHold();
    if (!_points.containsKey(pointer)) return;
    if (local != null) _points[pointer] = _normalize(local);
    _emit(pointer, 'up');
    _points.remove(pointer);
  }
}

/// 鼠标模式：整个手机屏幕当笔记本触控板用。
///   一指滑动      移动光标
///   一指轻点      左键单击（连点两下 = 双击）
///   点一下再按住拖  按住左键拖动（选文字、拖窗口）
///   按住不动再拖    同上（holdDrag：按住 holdMs 毫秒，手机轻震一下，再移动）
///   两指轻点      右键
///   两指上下左右滑  滚动
///   两指张合      放大 / 缩小手机上的画面（只是看得更清楚，不改电脑）
///
/// 模拟指针（localPointer）：手指移动时只动手机上画的指针，不发给电脑，所以没有延迟；
/// 点击、拖动、滚动之前先让电脑的鼠标跳到指针的位置（moveTo），再照常操作。
/// 一次滑动结束（手指抬起）时也同步一次，这样电脑上的悬停效果（提示、菜单）也能出来。
class MouseInputLayer extends StatefulWidget {
  const MouseInputLayer({
    super.key,
    required this.videoRect,
    required this.screenWidth,
    required this.zoom,
    this.pan = Offset.zero,
    this.localPointer = false,
    this.pointerSpeed = 1.0,
    this.scrollSpeed = 1.0,
    this.scrollStrip = false,
    this.stripInvert = false,
    this.stripLeft = false,
    this.stripPos = 0.5,
    this.stripSize = 1.0,
    this.pointerSize = 1.0,
    this.holdDrag = false,
    this.holdMs = 500,
    required this.send,
    required this.onPinch,
  });

  final Rect videoRect;

  /// 电脑屏幕的宽度（像素），用来换算手指移动多少 = 光标移动多少
  final int screenWidth;

  /// 手机上画面的放大倍数和平移（画模拟指针时要跟着画面走）
  final double zoom;
  final Offset pan;
  final bool localPointer;

  /// 灵敏度倍数（设置里调，1 = 默认）
  final double pointerSpeed;
  final double scrollSpeed;

  /// 边上显示一个滚动滑块：按住上下推就一直滚
  final bool scrollStrip;

  /// 滑块：反过来滚、放在左边、上下位置（0 最上 … 1 最下）、大小倍数
  final bool stripInvert;
  final bool stripLeft;
  final double stripPos;
  final double stripSize;

  /// 模拟指针的大小倍数
  final double pointerSize;

  /// 按住不动一会儿再移动 = 按着左键拖
  final bool holdDrag;
  final int holdMs;
  final SendInput send;

  /// 两指缩放：焦点、这一下的缩放倍数、焦点移动了多少
  final void Function(Offset focal, double scale, Offset pan) onPinch;

  @override
  State<MouseInputLayer> createState() => _MouseInputLayerState();
}

enum _TwoFinger { undecided, scroll, pinch }

class _MouseInputLayerState extends State<MouseInputLayer> {
  static const _baseSpeed = 1.15; // 光标比手指稍快一点
  static const _tapSlop = 10.0;
  static const _baseWheel = 6.0; // 手指滑 1 像素 ≈ 滚动 6 个滚轮单位（120 = 一格）

  double get _speed => _baseSpeed * widget.pointerSpeed;
  double get _wheelPerPixel => _baseWheel * widget.scrollSpeed;

  final _points = <int, Offset>{};
  final _starts = <int, Offset>{};
  DateTime _gestureStart = DateTime.now();
  int _maxPointers = 0;
  bool _moved = false;
  bool _dragging = false; // 正按着左键拖
  bool _maybeDrag = false; // 刚点过一下，这次按下如果移动就是拖动
  Timer? _holdTimer; // 按住不动够了时间：这次按下如果移动就是拖动（同 _maybeDrag）
  DateTime? _lastTapUp;
  Offset? _lastTapPos;
  _TwoFinger _two = _TwoFinger.undecided;
  double? _startDistance;
  double? _lastDistance;
  Offset? _lastFocal;

  /// 模拟指针的位置（0~1，按电脑屏幕宽高的比例）
  Offset _pointer = const Offset(0.5, 0.5);

  /// 指针在这个控件里画在哪（画面被放大、平移过也对得上）
  Offset get _pointerOnPhone {
    final r = widget.videoRect;
    final inVideo = Offset(r.left + _pointer.dx * r.width, r.top + _pointer.dy * r.height);
    return widget.pan + inVideo * widget.zoom;
  }

  /// 让电脑的鼠标跳到模拟指针的位置
  void _syncPointer() {
    if (!widget.localPointer) return;
    widget.send({'t': 'moveTo', 'x': _round(_pointer.dx), 'y': _round(_pointer.dy)});
  }

  void _movePointer(Offset fingerDelta) {
    final r = widget.videoRect;
    if (r.width <= 0 || r.height <= 0) return;
    final k = _speed / widget.zoom;
    setState(() {
      _pointer = Offset(
        (_pointer.dx + fingerDelta.dx * k / r.width).clamp(0.0, 1.0),
        (_pointer.dy + fingerDelta.dy * k / r.height).clamp(0.0, 1.0),
      );
    });
  }

  double get _pixelsPerPoint {
    final w = widget.videoRect.width;
    if (w <= 0) return 1;
    return widget.screenWidth / w / widget.zoom * _speed;
  }

  void _click(String button) {
    _syncPointer();
    widget.send({'t': 'btn', 'b': button, 'd': true});
    widget.send({'t': 'btn', 'b': button, 'd': false});
  }

  Offset _focal() {
    var sum = Offset.zero;
    for (final p in _points.values) {
      sum += p;
    }
    return sum / _points.length.toDouble();
  }

  double _distance() {
    final list = _points.values.take(2).toList();
    return (list[0] - list[1]).distance;
  }

  /// 右边滚动滑块：滑块推开时一直在滚，推得越远滚得越快（往上推 = 和手指往上滑一样）
  static const _stripMaxPerSecond = 2400.0; // 推到头：每秒约 20 格滚轮

  void _stripScroll(int units) {
    widget.send({'t': 'wheel', 'dx': 0, 'dy': widget.stripInvert ? -units : units});
  }

  @override
  Widget build(BuildContext context) {
    final pad = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: (e) => _up(e.pointer, e.localPosition),
      onPointerCancel: (e) => _up(e.pointer, e.localPosition),
      child: widget.localPointer
          ? IgnorePointer(
              child: CustomPaint(
                key: const ValueKey('local-pointer'),
                size: Size.infinite,
                painter: _PointerPainter(_pointerOnPhone, widget.pointerSize),
              ),
            )
          : null,
    );
    if (!widget.scrollStrip) return pad;
    return Stack(
      children: [
        Positioned.fill(child: pad),
        Positioned.fill(
          child: SafeArea(
            child: Align(
              alignment: Alignment(widget.stripLeft ? -1 : 1, widget.stripPos.clamp(0.0, 1.0) * 2 - 1),
              child: ScrollStrip(
                scale: widget.stripSize,
                onStart: _syncPointer,
                maxPerSecond: _stripMaxPerSecond * widget.scrollSpeed,
                onScroll: _stripScroll,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    if (_dragging) widget.send({'t': 'btn', 'b': 'left', 'd': false});
    super.dispose();
  }

  void _down(PointerDownEvent e) {
    _holdTimer?.cancel();
    if (_points.isEmpty && widget.holdDrag) {
      _holdTimer = Timer(Duration(milliseconds: widget.holdMs), () {
        if (_points.length != 1 || _maxPointers != 1 || _moved || _dragging) return;
        _maybeDrag = true;
        HapticFeedback.mediumImpact();
      });
    }
    if (_points.isEmpty) {
      _gestureStart = DateTime.now();
      _maxPointers = 0;
      _moved = false;
      _two = _TwoFinger.undecided;
      final last = _lastTapUp;
      _maybeDrag =
          last != null &&
          DateTime.now().difference(last) < const Duration(milliseconds: 300) &&
          _lastTapPos != null &&
          (_lastTapPos! - e.localPosition).distance < 40;
    }
    _points[e.pointer] = e.localPosition;
    _starts[e.pointer] = e.localPosition;
    _maxPointers = max(_maxPointers, _points.length);
    if (_points.length == 2) {
      _startDistance = _lastDistance = _distance();
      _lastFocal = _focal();
      if (_dragging) {
        widget.send({'t': 'btn', 'b': 'left', 'd': false});
        _dragging = false;
      }
    }
  }

  void _move(PointerMoveEvent e) {
    if (!_points.containsKey(e.pointer)) return;
    _points[e.pointer] = e.localPosition;
    if ((e.localPosition - _starts[e.pointer]!).distance > _tapSlop) {
      _moved = true;
      _holdTimer?.cancel(); // 还没按够时间就动了：是移动光标
    }

    if (_points.length == 1 && _maxPointers == 1) {
      if (_maybeDrag && _moved && !_dragging) {
        _dragging = true;
        _syncPointer();
        widget.send({'t': 'btn', 'b': 'left', 'd': true});
      }
      if (widget.localPointer) {
        // 只动手机上的指针；按着左键拖的时候电脑的鼠标要跟着（拖窗口、选文字）
        _movePointer(e.delta);
        if (_dragging) _syncPointer();
      } else {
        final d = e.delta * _pixelsPerPoint;
        if (d != Offset.zero) widget.send({'t': 'move', 'dx': _round(d.dx), 'dy': _round(d.dy)});
      }
    } else if (_points.length == 2) {
      final focal = _focal();
      final dist = _distance();
      final focalDelta = focal - (_lastFocal ?? focal);
      if (_two == _TwoFinger.undecided) {
        final ratio = dist / (_startDistance ?? dist);
        if ((ratio - 1).abs() > 0.08) {
          _two = _TwoFinger.pinch;
        } else if (_moved) {
          _two = _TwoFinger.scroll;
          _syncPointer(); // 滚动的是指针下面的那个窗口
        }
      }
      if (_two == _TwoFinger.scroll) {
        widget.send({
          't': 'wheel',
          'dx': _round(-focalDelta.dx * _wheelPerPixel),
          'dy': _round(focalDelta.dy * _wheelPerPixel),
        });
      } else if (_two == _TwoFinger.pinch) {
        final last = _lastDistance ?? dist;
        widget.onPinch(focal, last > 0 ? dist / last : 1, focalDelta);
      }
      _lastFocal = focal;
      _lastDistance = dist;
    }
  }

  void _up(int pointer, Offset position) {
    _holdTimer?.cancel();
    if (!_points.containsKey(pointer)) return;
    _points.remove(pointer);
    _starts.remove(pointer);
    if (_points.length == 1) {
      // 两指变一指：不要把剩下那根手指当成移动光标，等全部抬起
      _lastFocal = null;
    }
    if (_points.isNotEmpty) return;

    final quick = DateTime.now().difference(_gestureStart) < const Duration(milliseconds: 300);
    if (_dragging) {
      widget.send({'t': 'btn', 'b': 'left', 'd': false});
      _dragging = false;
      _lastTapUp = null;
    } else if (_maxPointers == 1 && !_moved && quick) {
      _click('left');
      _lastTapUp = DateTime.now();
      _lastTapPos = position;
    } else if (_maxPointers == 2 && !_moved && quick && _two == _TwoFinger.undecided) {
      _click('right');
      _lastTapUp = null;
    } else {
      // 一次滑动结束：电脑的鼠标跟过来（悬停提示、菜单才会出来）
      if (_maxPointers == 1 && _moved) _syncPointer();
      _lastTapUp = null;
    }
    _maybeDrag = false;
  }
}

double _round(double v) => (v * 10000).roundToDouble() / 10000;

/// 鼠标模式右边的小滚动条：按住上下拖就是滚轮
class ScrollStrip extends StatefulWidget {
  const ScrollStrip({
    super.key,
    required this.onStart,
    required this.maxPerSecond,
    required this.onScroll,
    this.scale = 1.0,
  });

  /// 开始拖之前（模拟指针模式下先把电脑鼠标挪到指针那里，滚的是指针下面的窗口）
  final VoidCallback onStart;

  /// 滑块推到头时每秒滚多少（120 = 一格滚轮）
  final double maxPerSecond;

  /// 要滚多少（整数；负数 = 和手指往上滑一样）
  final void Function(int units) onScroll;

  /// 大小倍数（设置里调，1 = 18×80）
  final double scale;

  double get width => 18 * scale;
  double get height => 80 * scale;
  double get knob => 18 * scale;

  /// 滑块最多离开中间多远
  double get travel => (height - knob) / 2;

  @override
  State<ScrollStrip> createState() => _ScrollStripState();
}

/// 变速滚动滑块：按住往上 / 往下推，松手弹回中间。离中间越远滚得越快（平方曲线：小推慢慢滚，推到头飞快）
class _ScrollStripState extends State<ScrollStrip> {
  static const _tick = Duration(milliseconds: 33);

  double _offset = 0; // 滑块离中间多远（-travel … travel，负数 = 往上）
  Timer? _timer;
  double _carry = 0; // 不到 1 的零头留着下次一起发

  double get _n => (_offset / widget.travel).clamp(-1.0, 1.0);

  void _start() {
    widget.onStart();
    _carry = 0;
    _timer?.cancel();
    _timer = Timer.periodic(_tick, (_) => _step());
    setState(() {});
  }

  void _step() {
    // 每一跳固定滚一份（不看实际过了多久：卡顿时不会一下滚一大截）
    const dt = 0.033;
    final n = _n;
    _carry += n.sign * n * n * widget.maxPerSecond * dt;
    final units = _carry.truncate();
    if (units != 0) {
      _carry -= units;
      widget.onScroll(units);
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    setState(() => _offset = 0);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _timer != null;
    final white = Colors.white.withValues(alpha: active ? 0.9 : 0.6);
    // 看得见的部分很细，能按的范围宽一点，手指好按
    return GestureDetector(
      key: const ValueKey('scroll-strip'),
      behavior: HitTestBehavior.opaque,
      onVerticalDragStart: (_) => _start(),
      onVerticalDragUpdate: (d) => setState(() {
        _offset = (_offset + d.delta.dy).clamp(-widget.travel * 1.5, widget.travel * 1.5);
      }),
      onVerticalDragEnd: (_) => _stop(),
      onVerticalDragCancel: _stop,
      child: SizedBox(
        width: widget.width + 16,
        height: widget.height + 16,
        child: Center(
          child: Container(
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: active ? 0.5 : 0.28),
              borderRadius: BorderRadius.circular(widget.width / 2),
              border: Border.all(color: Colors.white.withValues(alpha: active ? 0.6 : 0.3)),
            ),
            child: Transform.translate(
              offset: Offset(0, _n * widget.travel),
              child: Center(
                child: Container(
                  key: const ValueKey('scroll-knob'),
                  width: widget.knob - 4,
                  height: widget.knob - 4,
                  decoration: BoxDecoration(color: white, shape: BoxShape.circle),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 模拟指针：白色箭头、黑边，尖端在 tip（和 Windows 默认指针差不多）
class _PointerPainter extends CustomPainter {
  _PointerPainter(this.tip, [this.size = 1.0]);

  final Offset tip;
  final double size;

  static final Path _arrow = Path()
    ..moveTo(0, 0)
    ..lineTo(0, 17)
    ..lineTo(4.2, 13)
    ..lineTo(7, 19.5)
    ..lineTo(9.6, 18.4)
    ..lineTo(6.9, 12.1)
    ..lineTo(12.4, 12.1)
    ..close();

  @override
  void paint(Canvas canvas, Size area) {
    final path = _arrow.transform((Matrix4.identity()..scaleByDouble(size, size, 1, 1)).storage).shift(tip);
    canvas.drawShadow(path, Colors.black, 2, false);
    canvas.drawPath(path, Paint()..color = Colors.white);
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_PointerPainter old) => old.tip != tip || old.size != size;
}

/// 键盘面板：键盘上方一排按键（自己排顺序），打的字直接发到电脑（用手机自带输入法，中文也可以）
class KeyboardPanel extends StatefulWidget {
  const KeyboardPanel({
    super.key,
    required this.send,
    required this.onClose,
    this.api,
    this.scale = 1,
    this.showClose = true,
    this.showInput = true,
    this.onInputChanged,
    this.readField = false,
    this.pcField,
    this.onReadChanged,
  });

  final SendInput send;
  final VoidCallback onClose;

  /// 键盘栏高度倍数（设置里调），按键跟着一起变
  final double scale;

  /// 右边要不要放"收起键盘"（画面上有键盘按钮时可以在设置里关掉，只留小三角）
  final bool showClose;

  /// 打字时快捷键换成输入框（看得见正在拼的拼音和刚打的字），停下来一会儿换回快捷键
  final bool showInput;

  /// 在"编辑键盘栏"页里改了"打字时显示输入框"
  final ValueChanged<bool>? onInputChanged;

  /// 读取电脑输入框：输入框里显示电脑上那个输入框光标前面已经有的字（打字后问电脑 {"t":"field"}），
  /// 电脑回的字放进 [pcField]（读不到 = null，就只显示这次打的字）
  final bool readField;
  final ValueNotifier<String?>? pcField;

  /// 在"编辑键盘栏"页里改了"读取电脑输入框"
  final ValueChanged<bool>? onReadChanged;

  /// 读、存快捷键列表（存在电脑上，各设备共用）
  final RemoteApi? api;

  @override
  State<KeyboardPanel> createState() => _KeyboardPanelState();
}

/// 打字时键盘上方的快捷键栏。打的字直接出现在电脑上正在用的输入框里；
/// 打字时（设置里"打字时显示输入框"开着）快捷键那一排换成一个输入框，看得见正在拼的拼音和刚打出去的字
/// （字照样边打边发），停下来 [typingIdle] 后换回快捷键。
/// 键盘栏可以收起成右边两个小按钮，不挡电脑上的输入框；按键高度手机、iPad 都一样（设置里可调），放不下就左右滑
class _KeyboardPanelState extends State<KeyboardPanel> {
  // 输入框里永远留一个看不见的字符：这样输入框"空了"还能按删除键，我们就知道要发退格
  static const _sentinel = '\u200B';
  final _controller = TextEditingController(text: _sentinel);
  final _focus = FocusNode();
  // 接字的输入框换位置（显示 / 不显示输入框、展开 / 收起键盘栏）时不能重建，不然手机键盘会收起来
  final _fieldKey = GlobalKey();
  bool _resetting = false;
  String _echo = ''; // 刚打出去的字（输入框里灰色显示，最多留一小段）
  bool _typing = false; // 正在打字：快捷键换成输入框
  Timer? _idle;
  // 读取电脑输入框：电脑回来的字（光标前面一段）+ 问过之后又打的字
  String? _pcText;
  String _sinceRead = '';
  Timer? _readTimer;

  /// 打字停下来多久问一次电脑输入框里有什么（电脑那边要先把字打进去）
  static const readDelay = Duration(milliseconds: 250);

  /// 停下来多久换回快捷键
  static const typingIdle = Duration(milliseconds: 2500);
  final _held = <String>{}; // 按住的修饰键（Ctrl / Alt / Shift / Win），下一个按键会带上它们
  List<Shortcut> _shortcuts = ShortcutStore.cached ?? ShortcutStore.defaults();

  /// 快捷键栏展开着（这次打开 App 期间记住）
  static bool _open = true;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    widget.pcField?.addListener(_onPcField);
    _reset();
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
    ShortcutStore.load(widget.api).then((l) {
      if (mounted) setState(() => _shortcuts = l);
    });
  }

  @override
  void dispose() {
    _idle?.cancel();
    _readTimer?.cancel();
    widget.pcField?.removeListener(_onPcField);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(KeyboardPanel old) {
    super.didUpdateWidget(old);
    if (old.pcField != widget.pcField) {
      old.pcField?.removeListener(_onPcField);
      widget.pcField?.addListener(_onPcField);
    }
  }

  void _onPcField() {
    if (!mounted || !_typing || !widget.readField) return;
    setState(() => _pcText = widget.pcField!.value);
  }

  /// 过一会儿问电脑：那个输入框里光标前面有什么
  void _scheduleRead() {
    if (!widget.readField || !widget.showInput || widget.pcField == null) return;
    _readTimer?.cancel();
    _readTimer = Timer(readDelay, () {
      if (!mounted || !_typing) return;
      _sinceRead = '';
      widget.send({'t': 'field'});
    });
  }

  void _reset() {
    _resetting = true;
    _controller.value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: _sentinel.length),
    );
    _resetting = false;
  }

  void _onChanged() {
    if (_resetting) return;
    final v = _controller.value;
    // 正在用输入法拼字（比如拼音还没选字）：先不发，输入框亮出来看得见拼音
    if (v.composing.isValid && !v.composing.isCollapsed) {
      _startTyping(hold: true);
      return;
    }
    final text = v.text;
    if (text == _sentinel) {
      // 拼到一半全删掉了：之前打的字也没了就马上换回快捷键，不然过一会儿再换
      if (_typing) _echo.isEmpty ? _stopTyping() : _startTyping();
      return;
    }
    if (!text.contains(_sentinel)) {
      // 看不见的字符被删掉了 = 按了退格
      final typed = text;
      if (typed.isEmpty) {
        _key(['backspace']);
      } else {
        _typeText(typed);
      }
    } else {
      final typed = text.replaceAll(_sentinel, '');
      if (typed.isNotEmpty) _typeText(typed);
    }
    _reset();
  }

  void _typeText(String s) {
    if (_held.isNotEmpty && s.length == 1) {
      // 按住了 Ctrl 之类：当组合键发（比如 Ctrl + A）
      _key([s.toLowerCase()]);
    } else {
      widget.send({'t': 'text', 's': s});
      _addEcho(s);
      _startTyping();
      _scheduleRead();
    }
  }

  void _key(List<String> keys) {
    final combo = _held.isNotEmpty;
    final all = [..._held, ...keys.where((k) => !_held.contains(k))];
    widget.send({'t': 'key', 'k': all});
    if (combo) setState(_held.clear);
    // 输入框里刚打的字跟着变：退格删一个；回车 / 组合键（复制粘贴之类）就清掉、换回快捷键
    if (!widget.showInput) return;
    if (!combo && keys.length == 1 && keys.first == 'backspace') {
      if (_echo.isNotEmpty) setState(() => _echo = _echo.characters.skipLast(1).toString());
      if (_sinceRead.isNotEmpty) {
        _sinceRead = _sinceRead.characters.skipLast(1).toString();
      } else if (_pcText case final t? when t.isNotEmpty) {
        setState(() => _pcText = t.characters.skipLast(1).toString());
      }
      _scheduleRead();
      // 打的字全删光了：马上换回快捷键
      if (_typing) _echo.isEmpty ? _stopTyping() : _startTyping();
    } else {
      _stopTyping();
    }
  }

  /// 输入框亮出来（快捷键藏起来）；停下来一会儿再换回去。hold = 正在拼字，拼完之前不换回去
  void _startTyping({bool hold = false}) {
    if (!widget.showInput) return;
    _idle?.cancel();
    if (!hold) _idle = Timer(typingIdle, _stopTyping);
    if (!_typing) setState(() => _typing = true);
  }

  void _stopTyping() {
    _idle?.cancel();
    if (!mounted || (!_typing && _echo.isEmpty)) return;
    // 还在拼字：等拼完
    final v = _controller.value;
    if (v.composing.isValid && !v.composing.isCollapsed) return;
    _readTimer?.cancel();
    setState(() {
      _typing = false;
      _echo = '';
      _pcText = null;
      _sinceRead = '';
    });
  }

  void _addEcho(String s) {
    if (!widget.showInput) return;
    _sinceRead += s;
    final all = (_echo + s).replaceAll('\n', ' ').characters;
    setState(() => _echo = all.length > 60 ? all.skip(all.length - 60).toString() : all.toString());
  }

  Future<void> _edit() async {
    final r = await showShortcutEditor(
      context,
      widget.api,
      _shortcuts,
      showInput: widget.showInput,
      onShowInput: widget.onInputChanged,
      readField: widget.onReadChanged == null ? null : widget.readField,
      onReadField: widget.onReadChanged,
    );
    if (!mounted) return;
    if (r != null) setState(() => _shortcuts = r);
    _focus.requestFocus(); // 编辑时键盘给了编辑页，回来接着打字
  }

  void _setOpen(bool v) {
    setState(() => _open = v);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final tablet = media.size.shortestSide >= 600;
    // iPad 的小键盘（浮动键盘）不占屏幕底部：这时键盘栏贴在屏幕最下面，上下留一样的空，
    // 不再给底部横条（安全区）多留一截空白
    final floating = tablet && media.viewInsets.bottom < 120;
    final k = widget.scale;
    final h = 34.0 * k;
    final pad = 5.0 * k;

    Widget cap(Shortcut s) => KeyCap.of(
      s,
      scale: k,
      held: s.isModifier && _held.contains(s.keys.first),
      onTap: s.isModifier
          ? () => setState(() => _held.contains(s.keys.first) ? _held.remove(s.keys.first) : _held.add(s.keys.first))
          : () => _key(s.keys),
    );
    // 栏右边的小按钮只有图标、没有外框；收起后浮在画面上也一样，尽量不起眼
    Widget side(LineIcon icon, String tip, VoidCallback onTap, {Key? key}) =>
        KeyCap(key: key, icon: icon, tooltip: tip, scale: k, ghost: true, onTap: onTap);

    // 真正收字的输入框。没在打字时 1×1 看不见；打字时占掉快捷键那一排（键盘栏收起时也出来，浮在画面上），
    // 前面灰色的是刚打出去的字
    final boxed = widget.showInput && _typing;
    final fontSize = 15.0 * k.clamp(0.7, 1.3);
    final field = TextField(
      key: _fieldKey,
      controller: _controller,
      focusNode: _focus,
      autocorrect: false,
      enableSuggestions: false,
      showCursor: boxed,
      cursorColor: Colors.white,
      style: TextStyle(color: Colors.white, fontSize: fontSize),
      decoration: const InputDecoration.collapsed(hintText: ''),
      keyboardType: TextInputType.multiline,
      maxLines: 1,
      textInputAction: TextInputAction.send,
      onSubmitted: (_) {
        _key(['enter']);
        _focus.requestFocus();
      },
    );
    // 两种样子之间换来换去，输入框靠 _fieldKey 原样搬过去，键盘不会收
    final echoStyle = TextStyle(color: Colors.white60, fontSize: fontSize);
    // 读到了电脑输入框：显示电脑那边光标前面的字（加上刚打、电脑还没回的）；读不到就显示这次打的字
    final pc = widget.readField ? _pcText : null;
    final echoText = (pc != null ? pc + _sinceRead : _echo).replaceAll('\n', ' ');
    final inputBox = Container(
      key: const ValueKey('keyboard-input'),
      height: h,
      padding: EdgeInsets.symmetric(horizontal: 8 * k),
      decoration: BoxDecoration(
        // 半透明黑（和顶部工具栏一样），一圈淡淡的边
        color: Colors.black54,
        borderRadius: BorderRadius.circular(7 * k),
        border: Border.all(color: const Color(0x1FFFFFFF), width: 0.8),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          final tp = TextPainter(
            text: TextSpan(text: echoText, style: echoStyle),
            textDirection: TextDirection.ltr,
            maxLines: 1,
          )..layout();
          final long = tp.width > c.maxWidth * 0.6;
          tp.dispose();
          final echo = Text(
            echoText,
            key: const ValueKey('keyboard-echo'),
            maxLines: 1,
            softWrap: false,
            style: echoStyle,
          );
          return Row(
            children: [
              // 刚打出去的字：短的话拼音紧跟在后面；太长时只看得到最后一段
              if (long)
                Expanded(
                  child: ClipRect(
                    child: OverflowBox(alignment: Alignment.centerRight, maxWidth: double.infinity, child: echo),
                  ),
                )
              else
                echo,
              // 正在拼的拼音显示在这里（光标也在这）
              if (long) IntrinsicWidth(child: field) else Expanded(child: field),
            ],
          );
        },
      ),
    );

    return Container(
      // 收起时没有底色，只剩右边的小按钮浮在画面上，不挡电脑上的输入框。
      // 收起时也要给一个（透明的）底：给 null 的话 Container 少一层，里面接字的输入框整个被重建，
      // 手机键盘跟着就收起来了
      decoration: _open
          ? const BoxDecoration(
              // 和顶部工具栏一样的半透明黑
              color: Colors.black54,
              border: Border(top: BorderSide(color: Color(0x1FFFFFFF), width: 0.8)),
            )
          : const BoxDecoration(),
      child: SafeArea(
        top: false,
        bottom: !floating,
        child: Padding(
          padding: EdgeInsets.fromLTRB(8, pad, 6, pad),
          child: Row(
            children: [
              Expanded(
                child: boxed
                    ? inputBox
                    : _open
                    // 一整排按自己排的顺序；放不下就左右滑，✎ 在最后面
                    ? SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          spacing: 6 * k,
                          children: [
                            for (final s in _shortcuts) cap(s),
                            side(LineIcon.pencil, '编辑键盘栏', _edit, key: const ValueKey('shortcut-edit')),
                          ],
                        ),
                      )
                    : SizedBox(height: h),
              ),
              const SizedBox(width: 4),
              if (!boxed) SizedBox(width: 1, height: 1, child: Opacity(opacity: 0, child: field)),
              if (_open)
                side(LineIcon.chevronDown, '收起键盘栏', () => _setOpen(false), key: const ValueKey('shortcut-collapse'))
              else
                side(LineIcon.chevronUp, '展开键盘栏', () => _setOpen(true), key: const ValueKey('shortcut-expand')),
              if (widget.showClose) ...[const SizedBox(width: 4), side(LineIcon.keyboardHide, '收起键盘', widget.onClose)],
            ],
          ),
        ),
      ),
    );
  }
}

class Debouncer {
  Debouncer(this.delay);
  final Duration delay;
  Timer? _timer;

  void call(VoidCallback action) {
    _timer?.cancel();
    _timer = Timer(delay, action);
  }

  void cancel() => _timer?.cancel();
}
