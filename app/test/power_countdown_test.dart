import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/live_prefs.dart';
import 'package:stableconnect/live/power_countdown.dart';

void main() {
  test('倒计时秒数：默认 5，存了再读一样，不设上限，坏值回到 5', () {
    expect(LivePrefs().powerDelay, 5);
    final p = LivePrefs()..powerDelay = 86400;
    expect(LivePrefs.fromJson(p.toJson()).powerDelay, 86400);
    expect(LivePrefs.fromJson({'pwd': 0}).powerDelay, 0);
    expect(LivePrefs.fromJson({'pwd': -3}).powerDelay, 5);
    expect(LivePrefs.fromJson({'pwd': 'x'}).powerDelay, 5);
  });

  test('倒计时文字', () {
    expect(powerCountdownText(5), '5 秒');
    expect(powerCountdownText(90), '1:30');
    expect(powerCountdownText(3725), '1:02:05');
  });

  Future<void> open(WidgetTester t, Widget w) => t.pumpWidget(
    MaterialApp(
      home: Scaffold(body: Center(child: w)),
    ),
  );

  testWidgets('倒计时一秒一秒往下走，到 0 自己收起（电脑那边到点自己关）', (t) async {
    var cancelled = 0, now = 0;
    var clock = DateTime(2026);
    Future<void> wait(Duration d) async {
      clock = clock.add(d);
      await t.pump(d);
    }

    await open(
      t,
      Builder(
        builder: (c) => TextButton(
          onPressed: () => showDialog<String>(
            context: c,
            builder: (_) => PowerCountdown(
              name: '关机',
              seconds: 3,
              onCancel: () async => '${++cancelled}',
              onNow: () async => '${++now}',
              now: () => clock,
            ),
          ),
          child: const Text('go'),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pump();
    expect(find.text('3 秒后关机'), findsOneWidget);
    await wait(const Duration(milliseconds: 1100));
    expect(find.text('2 秒后关机'), findsOneWidget);
    // App 在后台、计时器停了一阵：回来按真实时间算，已经到点就直接收起
    clock = clock.add(const Duration(seconds: 2));
    await wait(const Duration(milliseconds: 250));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('power-countdown')), findsNothing);
    expect((cancelled, now), (0, 0));
  });

  testWidgets('点取消 / 马上关机：各调一次就收起', (t) async {
    var cancelled = 0, now = 0;
    for (final key in ['power-cancel', 'power-now']) {
      await open(
        t,
        Builder(
          builder: (c) => TextButton(
            onPressed: () => showDialog<String>(
              context: c,
              builder: (_) => PowerCountdown(
                name: '重启',
                seconds: 60,
                onCancel: () async => '${++cancelled}',
                onNow: () async => '${++now}',
              ),
            ),
            child: const Text('go'),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pump();
      expect(find.text('1:00后重启'), findsOneWidget);
      await t.tap(find.byKey(ValueKey(key)));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('power-countdown')), findsNothing);
    }
    expect((cancelled, now), (1, 1));
  });

  testWidgets('秒数框：只收数字，改了就回报', (t) async {
    final got = <int>[];
    await open(t, Material(child: PowerDelayField(seconds: 5, onChanged: got.add)));
    expect(find.text('5'), findsOneWidget);
    await t.enterText(find.byType(TextField), '120');
    await t.enterText(find.byType(TextField), '12a');
    expect(got, [120, 12]);
  });
}
