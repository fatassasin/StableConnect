import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/input_layers.dart';

void main() {
  const rect = Rect.fromLTWH(0, 100, 400, 225);

  Future<List<Map<String, Object?>>> pump(WidgetTester t, {required bool local}) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 425,
          child: MouseInputLayer(
            videoRect: rect,
            screenWidth: 1920,
            zoom: 1,
            localPointer: local,
            send: sent.add,
            onPinch: (_, _, _) {},
          ),
        ),
      ),
    );
    return sent;
  }

  testWidgets('模拟指针：移动只动手机上的指针，抬起和点击时电脑鼠标跳过去', (t) async {
    final sent = await pump(t, local: true);
    expect(find.byKey(const ValueKey('local-pointer')), findsOneWidget);

    // 一根手指滑一下：不发 move，只在抬起时同步一次位置
    final g = await t.startGesture(const Offset(200, 200));
    await g.moveBy(const Offset(40, 0));
    await g.moveBy(const Offset(40, 0));
    expect(sent.where((m) => m['t'] == 'move'), isEmpty);
    expect(sent, isEmpty);
    await g.up();
    expect(sent.single['t'], 'moveTo');
    final x = sent.single['x'] as double;
    expect(x, greaterThan(0.5)); // 往右挪了
    expect(sent.single['y'], 0.5);

    // 轻点：先 moveTo 再按下/松开左键
    sent.clear();
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(const Offset(100, 300));
    await t.pump(const Duration(seconds: 1));
    expect(sent.map((m) => m['t']).toList(), ['moveTo', 'btn', 'btn']);
    expect(sent.first['x'], x); // 点击不移动指针
  });

  testWidgets('普通鼠标模式还是发 move', (t) async {
    final sent = await pump(t, local: false);
    expect(find.byKey(const ValueKey('local-pointer')), findsNothing);
    final g = await t.startGesture(const Offset(200, 200));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    expect(sent.where((m) => m['t'] == 'move'), isNotEmpty);
    expect(sent.where((m) => m['t'] == 'moveTo'), isEmpty);
  });
}
