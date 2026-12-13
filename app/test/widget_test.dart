import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/settings_screen.dart';
import 'package:stableconnect/settings.dart';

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
}
