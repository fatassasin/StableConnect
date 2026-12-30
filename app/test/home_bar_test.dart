import 'dart:ui' show ImageFilter;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/live/home_bar.dart';
import 'package:stableconnect/live/live_prefs.dart';
import 'package:stableconnect/screens/live_screen.dart';

void main() {
  late List<int> switched;
  late int views, below;

  Future<Offset> show(WidgetTester t, {bool nearOnly = true, double length = 1, double thickness = 5}) async {
    switched = [];
    views = below = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Positioned.fill(
              child: Listener(behavior: HitTestBehavior.opaque, onPointerUp: (_) => below++),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: HomeBar(
                onSwitch: switched.add,
                onTaskView: () => views++,
                nearOnly: nearOnly,
                length: length,
                thickness: thickness,
              ),
            ),
          ],
        ),
      ),
    );
    return t.getCenter(find.byType(HomeBar));
  }

  test('滑多远换第几个；往回滑要多退一点才算', () {
    expect(HomeBar.stepsAt(20, 0), 0);
    expect(HomeBar.stepsAt(40, 0), 1);
    expect(HomeBar.stepsAt(-40, 0), -1);
    expect(HomeBar.stepsAt(110, 1), 2);
    expect(HomeBar.stepsAt(30, 1), 1);
    expect(HomeBar.stepsAt(15, 1), 0);
    expect(HomeBar.stepsAt(-30, -1), -1);
    expect(HomeBar.stepsAt(-40, 1), -1);
  });

  testWidgets('左右滑切换程序，一直滑就接着换，滑回来就换回来', (t) async {
    final c = await show(t);
    final g = await t.startGesture(c);
    await g.moveBy(const Offset(12, 0));
    await t.pump(const Duration(milliseconds: 16));
    expect(switched, isEmpty);
    await g.moveBy(const Offset(30, 0));
    expect(switched, [1]);
    await g.moveBy(const Offset(72, 0));
    expect(switched, [1, 1]);
    await g.moveBy(const Offset(-72, 0));
    expect(switched, [1, 1, -1]);
    await g.up();
    await t.pumpAndSettle(); // 弹回去后动画会停
    await t.dragFrom(c, const Offset(-50, 0));
    expect(switched.last, -1);
    await t.pumpAndSettle();
    expect((views, below), (0, 0)); // 滑动不会漏到下面的画面
  });

  testWidgets('轻轻一甩也算；上滑打开任务视图，一次只开一下', (t) async {
    final c = await show(t);
    await t.flingFrom(c, const Offset(25, 0), 900);
    await t.pumpAndSettle();
    expect(switched, [1]);
    final g = await t.startGesture(c);
    await g.moveBy(const Offset(4, -30));
    expect(views, 0);
    await g.moveBy(const Offset(0, -30));
    await g.moveBy(const Offset(60, -60));
    expect(views, 1);
    await g.up();
    await t.pumpAndSettle();
    expect((views, switched.length, below), (1, 1, 0));
  });

  testWidgets('点一下还给下面的画面', (t) async {
    final c = await show(t);
    await t.tapAt(c);
    await t.pump(const Duration(milliseconds: 60));
    await t.pumpAndSettle();
    expect((below, views, switched.length), (1, 0, 0));
  });

  final ink = find.byType(BackdropFilter); // 看得见的条

  /// 按真实的帧走 [ms] 毫秒
  Future<void> run(WidgetTester t, int ms) async {
    for (var i = 0; i < ms; i += 16) {
      await t.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('手指靠近才显示，离开一会儿又没了；没显示时也能滑', (t) async {
    final c = await show(t);
    await run(t, 500);
    expect(ink, findsOneWidget); // 刚进来先显示一下
    await run(t, 2500);
    expect(ink, findsNothing);
    await t.tapAt(const Offset(20, 20)); // 碰别处不显示
    await run(t, 300);
    expect(ink, findsNothing);

    final g = await t.startGesture(c - const Offset(0, 70)); // 按在附近
    await run(t, 300);
    expect(ink, findsOneWidget);
    await run(t, 5000); // 一直按着就一直在
    expect(ink, findsOneWidget);
    await g.up();
    await run(t, 1500);
    expect(ink, findsNothing);

    await t.dragFrom(c, const Offset(50, 0));
    expect(switched, [1]);
    await run(t, 300);
    expect(ink, findsOneWidget);
    await run(t, 3000);
    expect(ink, findsNothing);
    expect(t.binding.hasScheduledFrame, isFalse); // 藏起来后不再耗电
  });

  testWidgets('不用靠近也显示时：没人碰淡淡留着，碰一下屏幕哪里都显出来', (t) async {
    await show(t, nearOnly: false);
    ImageFilter look() => t.widget<BackdropFilter>(ink).filter!;
    await run(t, 1500);
    final shown = look();
    await run(t, 2500);
    expect(look(), isNot(shown));
    await t.tapAt(const Offset(20, 20));
    await run(t, 1500);
    expect(look(), shown);
    await run(t, 3000);
  });

  testWidgets('长短、粗细按设置来', (t) async {
    await show(t);
    await run(t, 500);
    final a = t.getSize(ink);
    expect(a.height, 5);
    await t.pumpWidget(const SizedBox());
    await show(t, length: 1.5, thickness: 14);
    await run(t, 500);
    final b = t.getSize(ink);
    expect(b.height, moreOrLessEquals(14, epsilon: 0.01));
    expect(b.width, moreOrLessEquals(a.width * 1.5, epsilon: 0.01));
    await t.pumpWidget(const SizedBox());
  });

  test('设置：手机上默认显示，关掉能记住', () {
    expect(LivePrefs().homeBar, isTrue);
    final p = LivePrefs()..homeBar = false;
    expect(LivePrefs.fromJson(p.toJson()).homeBar, isFalse);
    expect(LivePrefs.fromJson({}).homeBar, isTrue);
    expect(LivePrefs.fromJson({}).homeBarNear, isTrue);
    final q = LivePrefs(homeBarNear: false, homeBarLength: 1.4, homeBarThick: 9, homeBarLift: 24);
    final r = LivePrefs.fromJson(q.toJson());
    expect((r.homeBarNear, r.homeBarLength, r.homeBarThick, r.homeBarLift), (false, 1.4, 9, 24));
  });

  testWidgets('实时画面里：在系统横条上方；设置里能关掉', (t) async {
    t.view.physicalSize = const Size(2556, 1179);
    t.view.devicePixelRatio = 3;
    t.view.viewPadding = const FakeViewPadding(left: 177, right: 177, bottom: 63);
    t.view.padding = const FakeViewPadding(left: 177, right: 177, bottom: 63);
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    final bar = find.byKey(const ValueKey('home-bar'));
    expect(t.getCenter(bar), offsetMoreOrLessEquals(const Offset(426, 393 - 21 - 11), epsilon: 1));
    await t.tap(find.byIcon(Icons.settings));
    await t.pumpAndSettle();
    final sw = find.byKey(const ValueKey('home-bar-switch'));
    await t.scrollUntilVisible(sw, 200, scrollable: find.byType(Scrollable).last);
    await t.pumpAndSettle();
    await t.tap(sw);
    await t.pumpAndSettle();
    expect(bar, findsNothing);
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });
}
