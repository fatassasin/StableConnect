import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/input_layers.dart';
import 'package:stableconnect/live/live_prefs.dart';
import 'package:stableconnect/live/live_settings_sheet.dart';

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

  testWidgets('右侧滚动滑块：推开就一直滚，推得越远越快，松手停', (t) async {
    final sent = await pump(t);
    final strip = find.byKey(const ValueKey('scroll-strip'));
    expect(strip, findsOneWidget);
    expect(t.getSize(strip).height, lessThan(100)); // 比原来小一半

    Future<double> hold(double dy) async {
      sent.clear();
      final g = await t.startGesture(t.getCenter(strip));
      await g.moveBy(Offset(0, dy.sign * 20)); // 先越过拖动的起步距离
      await g.moveBy(Offset(0, dy - dy.sign * 20));
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 33));
      }
      final total = sum(sent, 'wheel', 'dy');
      await g.up();
      await t.pump(const Duration(milliseconds: 100));
      sent.clear();
      await t.pump(const Duration(milliseconds: 500));
      expect(sent, isEmpty, reason: '松手后不再滚');
      return total;
    }

    final small = await hold(-12);
    final big = await hold(-31);
    expect(small, lessThan(0)); // 往上推 = 和手指往上滑一样
    expect(big, lessThan(small * 3)); // 推到头快得多
    expect(await hold(31), greaterThan(0));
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

  testWidgets('实时画面设置：右上角有关闭按钮，点了就回到画面', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () => showLiveSettings(
              context,
              prefs: LivePrefs(),
              phone: const Resolution(2556, 1179),
              phoneIsPortrait: true,
              virtualAvailable: true,
              onChanged: ({bool reconnect = false}) {},
            ),
            child: const Text('打开设置'),
          ),
        ),
      ),
    ));
    await t.tap(find.text('打开设置'));
    await t.pumpAndSettle();
    expect(find.text('实时画面设置'), findsOneWidget);
    // 面板不会盖满整个屏幕（上面露出一截，点那里也能关）
    expect(t.getTopLeft(find.byType(BottomSheet)).dy, greaterThan(50));
    await t.tap(find.byKey(const ValueKey('live-settings-close')));
    await t.pumpAndSettle();
    expect(find.text('实时画面设置'), findsNothing);
  });
}
