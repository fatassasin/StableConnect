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
    // 竖着拿手机：连接情况在工具栏第二行，整行看得到；设置按钮是齿轮
    expect(find.byKey(const ValueKey('net-badge')), findsOneWidget);
    expect(find.textContaining('预览（不传画面）'), findsOneWidget);
    expect(find.byIcon(Icons.settings), findsOneWidget);
    expect(find.byIcon(Icons.aspect_ratio), findsNothing);
    await t.pump(const Duration(seconds: 4)); // 工具栏自动收起的计时
    // 工具栏收起后，左上角还留着小小的连接情况
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    expect(find.byKey(const ValueKey('net-badge')), findsNothing);
    expect(find.byKey(const ValueKey('net-badge-floating')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
