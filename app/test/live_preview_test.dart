import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/live_screen.dart';

void main() {
  testWidgets('电脑上的预览：有工具栏、黑屏、不连画面', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    expect(find.byKey(const ValueKey('live-preview')), findsOneWidget);
    expect(find.text('正在连接…'), findsNothing);
    await t.pump(const Duration(seconds: 4)); // 工具栏自动收起的计时
    await t.pumpWidget(const SizedBox());
  });
}
