import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/input_layers.dart';
import 'package:stableconnect/live/live_prefs.dart';

void main() {
  const rect = Rect.fromLTWH(0, 100, 400, 225);

  Future<List<Map<String, Object?>>> pump(WidgetTester t,
      {bool strip = true, double pointerSpeed = 1, double scrollSpeed = 1}) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(MaterialApp(
      home: SizedBox(
        width: 400,
        height: 425,
        child: MouseInputLayer(
          videoRect: rect,
          screenWidth: 1920,
          zoom: 1,
          localPointer: false,
          pointerSpeed: pointerSpeed,
          scrollSpeed: scrollSpeed,
          scrollStrip: strip,
          send: sent.add,
          onPinch: (_, _, _) {},
        ),
      ),
    ));
    return sent;
  }

  double sum(List<Map<String, Object?>> s, String type, String key) => s
      .where((m) => m['t'] == type)
      .fold(0.0, (a, m) => a + ((m[key] as num?)?.toDouble() ?? 0));

  testWidgets('右侧滚动条：上下拖就发滚轮', (t) async {
    final sent = await pump(t);
    final strip = find.byKey(const ValueKey('scroll-strip'));
    expect(strip, findsOneWidget);
    await t.drag(strip, const Offset(0, -60));
    await t.pump(const Duration(milliseconds: 100));
    expect(sent.where((m) => m['t'] == 'wheel'), isNotEmpty);
    expect(sent.where((m) => m['t'] == 'move'), isEmpty);
  });

  testWidgets('滚动条可以关掉', (t) async {
    await pump(t, strip: false);
    expect(find.byKey(const ValueKey('scroll-strip')), findsNothing);
  });

  testWidgets('指针速度翻倍，移动距离也翻倍', (t) async {
    Future<double> moved(double speed) async {
      final sent = await pump(t, pointerSpeed: speed, strip: false);
      final g = await t.startGesture(const Offset(150, 200));
      for (var i = 0; i < 5; i++) {
        await g.moveBy(const Offset(10, 0));
      }
      await g.up();
      await t.pump(const Duration(seconds: 1));
      return sum(sent, 'move', 'dx');
    }

    final slow = await moved(1);
    final fast = await moved(2);
    expect(slow, greaterThan(0));
    expect(fast / slow, closeTo(2, 0.35));
  });

  test('设置存成 JSON 再读回来，新加的几项不丢；超范围的速度会被夹住', () {
    final p = LivePrefs.fromJson({
      ...LivePrefs().toJson(),
      'pspd': 0.7,
      'sspd': 9.0,
      'strip': false,
      'resume': false,
    });
    final back = LivePrefs.fromJson(p.toJson());
    expect(back.pointerSpeed, 0.7);
    expect(back.scrollSpeed, LivePrefs.speedMax);
    expect(back.scrollStrip, isFalse);
    expect(back.resumeLive, isFalse);

    final d = LivePrefs.fromJson({});
    expect(d.pointerSpeed, 1.0);
    expect(d.scrollStrip, isTrue);
    expect(d.resumeLive, isTrue);
  });
}
