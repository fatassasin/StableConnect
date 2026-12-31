import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/settings_screen.dart';
import 'package:stableconnect/settings.dart';
import 'package:stableconnect/ui/neu.dart';

void main() {
  test('PcStatus 能解析电脑端返回的 JSON', () {
    final s = PcStatus.fromJson({
      'host': 'PC',
      'user': 'me',
      'time': '2026-12-13 10:00:00',
      'uptime': '1天2小时',
      'cpuPercent': 12.5,
      'memoryPercent': 40,
      'memoryTotalGB': 63.8,
    });
    expect(s.host, 'PC');
    expect(s.cpuPercent, 12.5);
    expect(s.memoryPercent, 40);
    expect(s.memoryTotalGB, 63.8);
  });

  test('设置不完整时不能连接', () {
    expect(const ConnectionSettings(host: '100.1.2.3', port: 18765, token: '').isComplete, isFalse);
    expect(const ConnectionSettings(host: '100.1.2.3', port: 18765, token: 'abcd').isComplete, isTrue);
  });

  testWidgets('设置页空令牌会提示', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: SettingsScreen(initial: ConnectionSettings.defaults, firstRun: true)),
    );
    await tester.tap(find.text('测试连接'));
    await tester.pump();
    expect(find.text('请填写令牌'), findsOneWidget);
  });

  testWidgets('App 设置里有"后台常驻"：七个档位，默认 5 分钟，点了就选上', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: SettingsScreen(initial: ConnectionSettings.defaults)));
    await t.pump();
    final group = find.byKey(const ValueKey('bg-keep'));
    await t.scrollUntilVisible(group, 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('后台常驻'), findsOneWidget);
    for (final label in ['马上断开', '1 分钟', '5 分钟', '15 分钟', '30 分钟', '1 小时', '一直保持']) {
      expect(
        find.descendant(of: group, matching: find.text(label)),
        findsOneWidget,
        reason: label,
      );
    }
    NeuButton btn(int s) => t.widget<NeuButton>(find.byKey(ValueKey('bg-keep-$s')));
    expect(btn(300).selected, isTrue);
    await t.tap(find.byKey(const ValueKey('bg-keep-900')));
    await t.pump();
    expect((btn(900).selected, btn(300).selected), (true, false));
    final silent = find.byKey(const ValueKey('bg-silent'));
    expect(t.widget<NeuToggle>(silent).value, isTrue);
    await t.ensureVisible(silent);
    await t.pumpAndSettle();
    await t.tap(silent);
    await t.pump();
    expect(t.widget<NeuToggle>(silent).value, isFalse);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  });
}
