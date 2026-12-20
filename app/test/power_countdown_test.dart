import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/pc_shortcuts.dart';
import 'package:stableconnect/live/power_countdown.dart';

void main() {
  test('倒计时秒数存在关机 / 重启快捷键里：默认 5，存了再读一样，不设上限，坏值回到 5', () {
    PcShortcut read(Map<String, Object?> m) => PcShortcut.fromJson(m)!;
    expect(PcShortcut.op('shutdown').powerDelay, 5);
    final s = PcShortcut.op('restart', delay: 86400);
    expect(read(s.toJson()).powerDelay, 86400);
    expect(read({'o': 'shutdown', 'd': 0}).powerDelay, 0);
    expect(read({'o': 'shutdown', 'd': -3}).powerDelay, 5);
    expect(read({'o': 'shutdown', 'd': 'x'}).powerDelay, 5);
    expect(read({'o': 'lock', 'd': 30}).delay, isNull); // 别的操作没有倒计时
    // 菜单右边的灰字带上倒计时
    expect(PcShortcut.op('shutdown').combo, '电源 · 5 秒后');
    expect(PcShortcut.op('shutdown', delay: 0).combo, '电源 · 马上');
    expect(PcShortcut.op('restart', delay: 90).combo, '电源 · 1:30后');
    expect(PcShortcut.op('lock').combo, '电源');
  });

  testWidgets('修改关机快捷键：窗口里填倒计时秒数，保存后存进这个快捷键；别的操作没有这一栏', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    Object? result;
    Future<void> openWith(PcShortcut s) async {
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => result = await showDialog<Object>(
                context: context,
                builder: (_) => PcShortcutDialog(initial: s),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
    }

    await openWith(PcShortcut.op('lock'));
    expect(find.byKey(const ValueKey('pcs-delay')), findsNothing);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();

    await openWith(PcShortcut.op('shutdown', delay: 5));
    final field = find.descendant(of: find.byKey(const ValueKey('pcs-delay')), matching: find.byType(TextField));
    expect(find.descendant(of: field, matching: find.text('5')), findsOneWidget);
    await t.enterText(field, '600');
    await t.ensureVisible(find.byKey(const ValueKey('pcs-save')));
    await t.tap(find.byKey(const ValueKey('pcs-save')));
    await t.pumpAndSettle();
    final saved = (result as dynamic).shortcut as PcShortcut;
    expect((saved.op, saved.powerDelay), ('shutdown', 600));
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
