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
    // 工具栏收起后，默认左上角不再显示连接情况（设置里"收起工具栏后也显示"才有）
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    expect(find.byKey(const ValueKey('net-badge')), findsNothing);
    expect(find.byKey(const ValueKey('net-badge-floating')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('实时画面设置里勾上"隐藏网络信息"：工具栏和收起后都不显示连接情况', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    expect(find.byKey(const ValueKey('net-badge')), findsOneWidget);
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    final hide = find.byKey(const ValueKey('hide-net'));
    await t.scrollUntilVisible(hide, 300, scrollable: find.byType(Scrollable).last);
    await t.tap(hide);
    await t.pump();
    Navigator.of(t.element(hide)).pop();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('net-badge')), findsNothing);
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    expect(find.byKey(const ValueKey('net-badge-floating')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('顶部工具栏：有喇叭、麦克风，没有刷新；设置里藏起麦克风后还记得开着', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(find.byIcon(Icons.volume_up), findsOneWidget); // 喇叭默认开
    expect(find.byIcon(Icons.mic_off), findsOneWidget); // 麦克风默认关
    await t.tap(find.byKey(const ValueKey('bar-speaker')));
    await t.pump();
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('bar-mic')));
    await t.pump();
    expect(find.byIcon(Icons.mic), findsOneWidget);

    // 设置最下面"顶部工具栏"：藏起麦克风、加上重新连接
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    final micToggle = find.byKey(const ValueKey('bar-mic-toggle'));
    await t.scrollUntilVisible(micToggle, 300, scrollable: find.byType(Scrollable).last);
    await t.tap(micToggle);
    await t.tap(find.byKey(const ValueKey('bar-reconnect-toggle')));
    await t.pump();
    Navigator.of(t.element(micToggle)).pop();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('bar-mic')), findsNothing);
    expect(find.byIcon(Icons.refresh), findsOneWidget);

    // 再放回来：还是开着
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(micToggle, 300, scrollable: find.byType(Scrollable).last);
    await t.tap(micToggle);
    await t.pump();
    Navigator.of(t.element(micToggle)).pop();
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
