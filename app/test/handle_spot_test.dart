import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/handle_spot.dart';

void main() {
  const dots = Size(31, 7);
  const phone = Size(393, 852);
  const phoneSafe = EdgeInsets.only(top: 59, bottom: 34);
  Offset at(double fx, double fy, {Size screen = phone, EdgeInsets safe = phoneSafe}) =>
      handleSpot(screen: screen, safe: safe, dots: dots, fx: fx, fy: fy);

  test('右上角、右下角能贴到屏幕边，不被安全区挡住', () {
    expect(at(1, 0).dy, lessThan(15));
    expect(at(1, 1).dy, greaterThan(852 - 15));
    expect(at(0, 0).dy, lessThan(15));
  });

  test('四个角都让开屏幕圆角，但仍在灵动岛旁边', () {
    for (final fx in [0.0, 1.0]) {
      final p = at(fx, 0);
      expect(p.dx, inInclusiveRange(30, 393 - 30));
      expect((p.dx - 393 / 2).abs(), greaterThan(63 + 31 / 2));
    }
  });

  test('不会藏到灵动岛后面、不压底部横条', () {
    for (var fx = 0.0; fx <= 1; fx += 0.01) {
      final p = at(fx, 0);
      final hit = Rect.fromCenter(
        center: p,
        width: 31,
        height: 7,
      ).overlaps(Rect.fromCenter(center: const Offset(393 / 2, 29.5), width: 126, height: 37));
      expect(hit, isFalse, reason: 'fx=$fx $p');
    }
    expect(at(0.5, 1).dy, lessThan(852 - 20));
  });

  test('横着拿：两边中间让开灵动岛，上下照样贴边', () {
    const screen = Size(852, 393);
    const safe = EdgeInsets.only(left: 59, right: 59, bottom: 21);
    expect(at(0, 0.5, screen: screen, safe: safe).dx, greaterThan(48 + 15));
    expect(at(1, 0.5, screen: screen, safe: safe).dx, lessThan(852 - 48 - 15));
    expect(at(1, 0, screen: screen, safe: safe).dy, lessThan(15));
  });

  test('iPad、电脑、很小的窗口', () {
    expect(at(1, 0, screen: const Size(834, 1194), safe: const EdgeInsets.only(top: 24, bottom: 20)).dy, lessThan(15));
    expect(at(1, 1, screen: const Size(1280, 720), safe: EdgeInsets.zero).dy, greaterThan(720 - 15));
    final tiny = at(1, 1, screen: const Size(20, 10), safe: EdgeInsets.zero);
    expect(tiny.dx.isFinite && tiny.dy.isFinite, isTrue);
  });
}
