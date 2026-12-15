import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// 一套自己画的线条图标：24×24 的格子，圆头圆角、线条粗细一致，看着圆润、简约。
/// 键盘栏、快捷键编辑页都用这一套，不混用系统图标。
enum LineIcon {
  pencil,
  chevronUp,
  chevronDown,
  keyboardHide,
  grip,
  close,
  plus,
  minus,
  reset,
  check,
  arrowLeft,
  arrowUp,
  arrowDown,
  arrowRight,
  enter,
  backspace,
}

class LIcon extends StatelessWidget {
  const LIcon(this.icon, {super.key, this.size = 20, this.color, this.weight = 1.9});

  final LineIcon icon;
  final double size;
  final Color? color;

  /// 线条粗细（按 24 格算，图标画小了线也跟着细）
  final double weight;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.square(size),
    painter: _LinePainter(icon, color ?? IconTheme.of(context).color ?? Colors.white, weight),
  );
}

class _LinePainter extends CustomPainter {
  _LinePainter(this.icon, this.color, this.weight);

  final LineIcon icon;
  final Color color;
  final double weight;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = weight
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    void line(double x1, double y1, double x2, double y2) => canvas.drawLine(Offset(x1, y1), Offset(x2, y2), pen);
    void poly(List<double> xy, {bool close = false}) {
      final p = Path()..moveTo(xy[0], xy[1]);
      for (var i = 2; i < xy.length; i += 2) {
        p.lineTo(xy[i], xy[i + 1]);
      }
      if (close) p.close();
      canvas.drawPath(p, pen);
    }

    void rotated(double turns, void Function() draw) {
      canvas.save();
      canvas.translate(12, 12);
      canvas.rotate(turns * 2 * math.pi);
      canvas.translate(-12, -12);
      draw();
      canvas.restore();
    }

    void arrowLeft() {
      line(19, 12, 5.5, 12);
      poly([11, 6.5, 5.5, 12, 11, 17.5]);
    }

    switch (icon) {
      case LineIcon.pencil:
        // 一支斜着的铅笔：圆头笔杆 + 笔尖 + 笔帽分隔线
        canvas.save();
        canvas.translate(12.6, 11.4);
        canvas.rotate(math.pi / 4);
        canvas.drawRRect(RRect.fromLTRBR(-3, -9, 3, 4.5, const Radius.circular(2.2)), pen);
        final tip = Path()
          ..moveTo(-3, 4.5)
          ..lineTo(0, 9.5)
          ..lineTo(3, 4.5);
        canvas.drawPath(tip, pen);
        canvas.drawLine(const Offset(-3, -5), const Offset(3, -5), pen);
        canvas.restore();
      case LineIcon.chevronUp:
        poly([6.5, 14.5, 12, 9, 17.5, 14.5]);
      case LineIcon.chevronDown:
        poly([6.5, 9.5, 12, 15, 17.5, 9.5]);
      case LineIcon.keyboardHide:
        canvas.drawRRect(RRect.fromLTRBR(3, 3.5, 21, 15, const Radius.circular(3.2)), pen);
        final dot = Paint()..color = color;
        for (final y in const [7.2, 10.2]) {
          for (final x in const [7.0, 10.3, 13.7, 17.0]) {
            canvas.drawCircle(Offset(x, y), weight * 0.55, dot);
          }
        }
        line(9, 12.6, 15, 12.6);
        poly([9.5, 18.2, 12, 20.7, 14.5, 18.2]);
      case LineIcon.grip:
        line(6, 8, 18, 8);
        line(6, 12, 18, 12);
        line(6, 16, 18, 16);
      case LineIcon.close:
        line(7, 7, 17, 17);
        line(17, 7, 7, 17);
      case LineIcon.plus:
        line(12, 5.5, 12, 18.5);
        line(5.5, 12, 18.5, 12);
      case LineIcon.minus:
        line(6, 12, 18, 12);
      case LineIcon.reset:
        // 逆时针转回去的箭头：从左边往下绕一大圈到顶上，再弯回左上角，箭头是一个直角
        final p = Path()
          ..addArc(Rect.fromCircle(center: const Offset(12.5, 12.5), radius: 7.5), math.pi, -1.5 * math.pi)
          ..quadraticBezierTo(8.6, 5, 5.6, 8);
        canvas.drawPath(p, pen);
        poly([5.2, 4, 5.2, 8.4, 9.6, 8.4]);
      case LineIcon.check:
        poly([5.5, 12.5, 10, 17, 18.5, 7.5]);
      case LineIcon.arrowLeft:
        arrowLeft();
      case LineIcon.arrowUp:
        rotated(0.25, arrowLeft);
      case LineIcon.arrowRight:
        rotated(0.5, arrowLeft);
      case LineIcon.arrowDown:
        rotated(0.75, arrowLeft);
      case LineIcon.enter:
        final p = Path()
          ..moveTo(18.5, 5.5)
          ..lineTo(18.5, 10.5)
          ..quadraticBezierTo(18.5, 13.5, 15.5, 13.5)
          ..lineTo(5.5, 13.5);
        canvas.drawPath(p, pen);
        poly([10, 9, 5.5, 13.5, 10, 18]);
      case LineIcon.backspace:
        final p = Path()
          ..moveTo(9, 5.5)
          ..lineTo(18.5, 5.5)
          ..quadraticBezierTo(21, 5.5, 21, 8)
          ..lineTo(21, 16)
          ..quadraticBezierTo(21, 18.5, 18.5, 18.5)
          ..lineTo(9, 18.5)
          ..lineTo(3, 12)
          ..close();
        canvas.drawPath(p, pen);
        line(11.5, 9.5, 16, 14.5);
        line(16, 9.5, 11.5, 14.5);
    }
  }

  @override
  bool shouldRepaint(_LinePainter old) => old.icon != icon || old.color != color || old.weight != weight;
}
