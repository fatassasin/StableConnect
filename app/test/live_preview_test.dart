import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/live/input_layers.dart';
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

  testWidgets('电脑上的预览：点一下画面换背景（拍不到电脑画面就跳过），拖动不换', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    expect(find.byKey(const ValueKey('preview-bg-0')), findsOneWidget);
    final center = t.getCenter(find.byKey(const ValueKey('live-preview')));
    await t.runAsync(() async {
      await t.tapAt(center);
      await Future<void>.delayed(const Duration(milliseconds: 800));
    });
    await t.pump();
    expect(find.byKey(const ValueKey('preview-bg-2')), findsOneWidget);
    await t.tapAt(center);
    await t.pump();
    expect(find.byKey(const ValueKey('preview-bg-3')), findsOneWidget);
    await t.dragFrom(center, const Offset(0, 200));
    await t.pump();
    expect(find.byKey(const ValueKey('preview-bg-3')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('设置读到之前工具栏不放按钮（不会先闪一下默认的按钮和顺序）', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
    expect(find.byKey(const ValueKey('bar-speaker')), findsNothing);
    expect(find.byKey(const ValueKey('bar-mic')), findsNothing);
    expect(find.byTooltip('收起工具栏'), findsOneWidget); // 工具栏本身在，只是先空着
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await t.pump();
    expect(find.byKey(const ValueKey('bar-speaker')), findsOneWidget);
    expect(find.byKey(const ValueKey('bar-mic')), findsOneWidget);
    await t.pump(const Duration(seconds: 4)); // 工具栏自动收起的计时走完
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('实时画面设置里可以选画质，顶部工具栏跟着变', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    // 画质自动：工具栏上是现在的码率算哪一档 + 右上角小 A；
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bar-quality')),
        matching: find.byKey(const ValueKey('bar-quality-auto')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('bar-quality')),
        matching: find.textContaining('清晰', findRichText: true),
      ),
      findsOneWidget,
    );
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    final choice = find.byKey(const ValueKey('quality-choice'));
    await t.scrollUntilVisible(choice, 300, scrollable: find.byType(Scrollable).last);
    expect(find.textContaining('在家最高 20 Mbps'), findsOneWidget);
    await t.tap(find.descendant(of: choice, matching: find.text('清晰')));
    await t.pump();
    expect(find.textContaining('20 Mbps，每小时最多'), findsOneWidget);
    Navigator.of(t.element(choice)).pop();
    await t.pumpAndSettle();
    expect(find.descendant(of: find.byKey(const ValueKey('bar-quality')), matching: find.text('清晰')), findsOneWidget);
    await t.pump(const Duration(seconds: 4)); // 重新连接后工具栏自动收起的计时走完
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('出错提示放在实时画面设置最上面，不盖画面；齿轮和三个点上有小红点；清掉后一天内同样的不再出现', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    bool settingsDot() => t.widget<Badge>(find.byKey(const ValueKey('bar-settings-alert'))).isLabelVisible;
    expect(settingsDot(), isFalse);
    final state = t.state(find.byType(LiveScreen)) as dynamic;
    await t.runAsync(() => state.showNoticeForTest('电脑上还没装虚拟麦克风') as Future<void>);
    await t.pump();
    final notice = find.byKey(const ValueKey('live-notice'));
    expect(notice, findsNothing); // 画面上不显示
    expect(settingsDot(), isTrue);
    // 收起工具栏：三个点上也有小红点
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    expect(find.byKey(const ValueKey('bar-handle-alert')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('bar-handle')));
    await t.pump();
    // 打开设置：最上面就是提示
    await t.tap(find.byKey(const ValueKey('bar-settings')));
    await t.pumpAndSettle();
    expect(notice, findsOneWidget);
    expect(find.text('电脑上还没装虚拟麦克风'), findsOneWidget);
    expect(t.getTopLeft(notice).dy, lessThan(t.getTopLeft(find.text('画质')).dy));
    await t.tap(find.byKey(const ValueKey('live-notice-clear')));
    await t.pump();
    expect(notice, findsNothing);
    expect(settingsDot(), isFalse);
    Navigator.of(t.element(find.text('画质'))).pop();
    await t.pumpAndSettle();
    // 同样的提示再来：不提示；别的提示照常
    await t.runAsync(() => state.showNoticeForTest('电脑上还没装虚拟麦克风') as Future<void>);
    await t.pump();
    expect(settingsDot(), isFalse);
    await t.runAsync(() => state.showNoticeForTest('电脑那边出错了') as Future<void>);
    await t.pump();
    expect(settingsDot(), isTrue);
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('实时画面设置：画质在最上面，帧率紧跟在画质下面，看哪块屏幕在操作方式下面；下面有"手机放声音时电脑静音"', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    final quality = find.byKey(const ValueKey('quality-choice'));
    // 最上面是画质；"看哪块屏幕"在操作方式下面
    expect(t.getTopLeft(quality).dy, lessThan(t.getTopLeft(find.text('操作方式')).dy));
    expect(t.getTopLeft(find.text('看哪块屏幕')).dy, greaterThan(t.getTopLeft(find.text('操作方式')).dy));
    // 帧率紧跟在画质下面，选了就记住
    final fps = find.byKey(const ValueKey('fps-choice'));
    await t.scrollUntilVisible(fps, 300, scrollable: find.byType(Scrollable).last);
    expect(t.getTopLeft(fps).dy, greaterThan(t.getTopLeft(quality).dy));
    expect(t.getTopLeft(fps).dy, lessThan(t.getTopLeft(find.text('操作方式')).dy));
    expect((t.state(find.byType(LiveScreen)) as dynamic).prefsForTest.fps, 0); // 默认自动
    await t.tap(find.descendant(of: fps, matching: find.text('30')));
    await t.pump();
    expect((t.state(find.byType(LiveScreen)) as dynamic).prefsForTest.fps, 30);
    final mute = find.byKey(const ValueKey('pc-mute'));
    await t.scrollUntilVisible(mute, 300, scrollable: find.byType(Scrollable).last);
    expect(find.text('手机放声音时电脑静音'), findsOneWidget);
    await t.tap(mute);
    await t.pump();
    // "静音被控端"开了就用不着"手机放声音时电脑静音"，藏起来
    final muteAll = find.byKey(const ValueKey('mute-all'));
    await t.ensureVisible(muteAll);
    await t.pump();
    await t.tap(muteAll);
    await t.pumpAndSettle();
    expect(mute, findsNothing);
    final pauseBg = find.byKey(const ValueKey('pause-bg'));
    await t.ensureVisible(pauseBg);
    await t.pump();
    await t.tap(pauseBg);
    await t.pump();
    final saved = (t.state(find.byType(LiveScreen)) as dynamic).prefsForTest;
    expect((saved.muteAll, saved.pauseBg), (true, true));
    expect(saved.rawSound, isFalse); // 默认关：手机外放开会要靠"通话"模式消回声
    final raw = find.byKey(const ValueKey('raw-sound'));
    await t.ensureVisible(raw);
    await t.pump();
    await t.tap(raw);
    await t.pump();
    expect(saved.rawSound, isTrue);
    Navigator.of(t.element(muteAll)).pop();
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('实时画面设置里打开"画面上的键盘按钮"：点它打开 / 收起键盘，一直都在', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    expect(find.byKey(const ValueKey('kb-float')), findsNothing); // 默认关着
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('kb-button'));
    await t.scrollUntilVisible(toggle, 300, scrollable: find.byType(Scrollable).last);
    await t.tap(toggle);
    await t.pump();
    expect(find.text('键盘按钮大小'), findsOneWidget);
    expect(find.text('键盘上方按键栏高度'), findsOneWidget);
    expect(find.byKey(const ValueKey('kb-bar-no-close')), findsOneWidget); // 有键盘按钮才出现，默认开
    expect(find.byKey(const ValueKey('bg-keep-60')), findsNothing); // 后台常驻在 App 设置里
    expect((t.state(find.byType(LiveScreen)) as dynamic).prefsForTest.kbButton, isTrue);
    Navigator.of(t.element(toggle)).pop();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('kb-float')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('kb-float')));
    await t.pump();
    expect(find.byType(KeyboardPanel), findsOneWidget);
    expect(find.byTooltip('收起键盘'), findsNothing); // 键盘栏只留小三角
    // 键盘开着时按钮还在（图标变成收起键盘），再点一下收起
    expect(find.byKey(const ValueKey('kb-float')), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(const ValueKey('kb-float')), matching: find.byIcon(Icons.keyboard_hide_rounded)),
      findsOneWidget,
    );
    await t.tap(find.byKey(const ValueKey('kb-float')));
    await t.pump();
    expect(find.byType(KeyboardPanel), findsNothing);
    expect(find.byKey(const ValueKey('kb-float')), findsOneWidget);
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('实时画面设置里关掉"显示网络信息"：工具栏和收起后都不显示连接情况', (t) async {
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
    final hide = find.byKey(const ValueKey('show-net'));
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
    await t.ensureVisible(find.byKey(const ValueKey('bar-speaker'))); // 测试字体很宽，按钮可能滚到外面
    await t.pump();
    await t.tap(find.byKey(const ValueKey('bar-speaker')));
    await t.pump();
    expect(find.byIcon(Icons.volume_off), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('bar-mic'))); // 测试字体很宽，按钮可能滚到外面
    await t.pump();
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
    await t.ensureVisible(find.byKey(const ValueKey('bar-mic-toggle')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('bar-mic-toggle')));
    await t.ensureVisible(find.byKey(const ValueKey('bar-reconnect-toggle')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('bar-reconnect-toggle')));
    await t.pump();
    final grips = find.byWidgetPredicate((w) => w is LIcon && w.icon == LineIcon.grip);
    final g = await t.startGesture(t.getCenter(grips.at(3))); // 第 4 行：喇叭（第 3 行是快捷键）
    await g.moveBy(const Offset(0, -20));
    await t.pump();
    await g.moveBy(const Offset(0, -156)); // 往上三行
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
    await t.ensureVisible(find.byKey(const ValueKey('bar-mic-toggle')));
    await t.pump();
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
    final slider = find.ancestor(of: find.text('收起后三个点的大小'), matching: find.byType(Column)).first;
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

  testWidgets('重置三个点的位置：回到右上角，在状态栏下面', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    t.view.viewPadding = const FakeViewPadding(top: 177, bottom: 102);
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    final state = t.state(find.byType(LiveScreen)) as dynamic;
    state.prefsForTest.handleX = 0.2;
    state.prefsForTest.handleY = 0.0;
    await t.tap(find.byKey(const ValueKey('bar-settings')));
    await t.pumpAndSettle();
    final reset = find.byKey(const ValueKey('handle-reset'));
    await t.scrollUntilVisible(reset, 300, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(reset);
    await t.pumpAndSettle();
    expect(find.text('已在右上角'), findsOneWidget);
    Navigator.of(t.element(reset)).pop();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('收起工具栏'));
    await t.pump();
    final at = t.getCenter(find.byKey(const ValueKey('bar-handle')));
    expect(at.dx, greaterThan(393 - 40));
    expect(at.dy, inInclusiveRange(70, 120));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('顶部工具栏可以缩小：仍然贴着顶部、排满一整行，高度跟着变小；三个点能缩到 0.3 倍', (t) async {
    t.view.physicalSize = const Size(2048, 2732); // iPad
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    final state = t.state(find.byType(LiveScreen)) as dynamic;
    final close = find.byIcon(Icons.close);
    final normal = t.getRect(close);
    state.prefsForTest.barSize = 0.6;
    state.setState(() {});
    await t.pump();
    expect(find.byKey(const ValueKey('bar-scaled')), findsOneWidget);
    final small = t.getRect(close);
    expect(small.height, closeTo(normal.height * 0.6, 0.5));
    expect(small.top, lessThanOrEqualTo(normal.top)); // 还在最上面
    expect(t.getRect(find.byIcon(Icons.expand_less)).right, greaterThan(1000)); // 收起按钮仍在最右边
    await t.tap(find.byIcon(Icons.expand_less));
    await t.pump();
    state.prefsForTest.handleSize = 0.3;
    state.setState(() {});
    await t.pump();
    expect(t.getSize(find.byKey(const ValueKey('bar-handle'))).width, 32);
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('顶部工具栏的帧率：显示数字，点开选 30 就改成 30', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    final fps = find.byKey(const ValueKey('bar-fps'));
    expect(find.descendant(of: fps, matching: find.textContaining('60')), findsOneWidget);
    await t.tap(fps);
    await t.pumpAndSettle();
    await t.tap(find.text('30 帧/秒'));
    await t.pumpAndSettle();
    expect((t.state(find.byType(LiveScreen)) as dynamic).prefsForTest.fps, 30);
    expect(find.descendant(of: fps, matching: find.textContaining('30')), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });
}
