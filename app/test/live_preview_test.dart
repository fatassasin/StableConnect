import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/live_screen.dart';
import 'package:stableconnect/ui/line_icons.dart';
import 'package:stableconnect/ui/neu.dart';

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

    // 设置最下面"顶部工具栏"：横着一排图标，点麦克风直接关掉
    await t.tap(find.byKey(const ValueKey('bar-settings')));
    await t.pumpAndSettle();
    final strip = find.byKey(const ValueKey('toolbar-strip'));
    await t.scrollUntilVisible(strip, 300, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('strip-mic')));
    await t.pump();
    expect(find.descendant(of: strip, matching: find.byIcon(Icons.mic_off)), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('strip-mic')));
    await t.pump();
    expect(find.descendant(of: strip, matching: find.byIcon(Icons.mic)), findsOneWidget);

    // ✎ 编辑页：藏起麦克风、加上重新连接，把喇叭拖到最前面
    await t.drag(find.descendant(of: strip, matching: find.byType(Scrollable)), const Offset(-400, 0));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('strip-edit')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('bar-mic-toggle')));
    await t.tap(find.byKey(const ValueKey('bar-reconnect-toggle')));
    await t.pump();
    final grips = find.byWidgetPredicate((w) => w is LIcon && w.icon == LineIcon.grip);
    final g = await t.startGesture(t.getCenter(grips.at(2))); // 第 3 行：喇叭
    await g.moveBy(const Offset(0, -20));
    await t.pump();
    await g.moveBy(const Offset(0, -100)); // 往上两行
    await t.pump();
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('toolbar-done')));
    await t.pumpAndSettle();
    // 设置里的那一排也变了：没有麦克风
    expect(find.byKey(const ValueKey('strip-mic')), findsNothing);
    Navigator.of(t.element(strip)).pop();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('bar-mic')), findsNothing);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    // 喇叭现在在最前面（关闭、分辨率后面第一个）
    final xs = [
      for (final k in ['bar-speaker', 'bar-input', 'bar-keyboard', 'bar-settings'])
        t.getCenter(find.byKey(ValueKey(k))).dx,
    ];
    expect(xs, orderedEquals([...xs]..sort()));

    // 再放回来：麦克风还是开着
    await t.tap(find.byKey(const ValueKey('bar-settings')));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(strip, 300, scrollable: find.byType(Scrollable).first);
    await t.drag(find.descendant(of: strip, matching: find.byType(Scrollable)), const Offset(-400, 0));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('strip-edit')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('bar-mic-toggle')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('toolbar-done')));
    await t.pumpAndSettle();
    Navigator.of(t.element(strip)).pop();
    await t.pumpAndSettle();
    expect(find.byIcon(Icons.mic), findsOneWidget);
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('三个点：打开自动隐藏后，不操作几秒淡出，碰一下屏幕或动鼠标又出来', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    double opacity() => t.widget<AnimatedOpacity>(find.byKey(const ValueKey('bar-handle-fade'))).opacity;

    // 设置里打开自动隐藏，选 3 秒
    await t.tap(find.byKey(const ValueKey('bar-settings')));
    await t.pumpAndSettle();
    final auto = find.byKey(const ValueKey('handle-autohide'));
    await t.scrollUntilVisible(auto, 300, scrollable: find.byType(Scrollable).first);
    await t.tap(auto);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('handle-secs-3')));
    await t.pumpAndSettle();
    Navigator.of(t.element(auto)).pop();
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    expect(opacity(), 1);
    await t.pump(const Duration(seconds: 2));
    expect(opacity(), 1);
    await t.pump(const Duration(seconds: 2));
    expect(opacity(), 0); // 3 秒没操作：淡出
    // 淡出时三个点点不到：点那里不会打开工具栏，只是让它露出来
    await t.tap(find.byKey(const ValueKey('bar-handle')), warnIfMissed: false);
    await t.pump();
    expect(opacity(), 1);
    expect(find.byTooltip('收起工具栏'), findsNothing);
    // 移动鼠标也算操作
    await t.pump(const Duration(seconds: 4));
    expect(opacity(), 0);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(200, 400));
    await mouse.moveTo(const Offset(220, 420));
    await t.pump();
    expect(opacity(), 1);
    await mouse.removePointer();
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('三个点可以调大小；默认不自动隐藏', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    final before = t.getSize(find.byKey(const ValueKey('bar-handle')));
    await t.tap(find.byKey(const ValueKey('bar-handle')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('bar-settings')));
    await t.pumpAndSettle();
    final slider = find.ancestor(of: find.text('大小'), matching: find.byType(Column)).first;
    await t.scrollUntilVisible(slider, 300, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    final track = find.descendant(of: slider, matching: find.byType(NeuSlider));
    await t.tapAt(t.getTopRight(track) + const Offset(-4, 4)); // 拖到最大
    await t.pumpAndSettle();
    Navigator.of(t.element(slider)).pop();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    final after = t.getSize(find.byKey(const ValueKey('bar-handle')));
    expect(after.width, greaterThan(before.width * 1.5));
    await t.pump(const Duration(seconds: 40));
    expect(t.widget<AnimatedOpacity>(find.byKey(const ValueKey('bar-handle-fade'))).opacity, 1);
    await t.pumpWidget(const SizedBox());
  });
}
