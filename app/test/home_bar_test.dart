import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/live/home_bar.dart';
import 'package:stableconnect/live/live_prefs.dart';
import 'package:stableconnect/screens/live_screen.dart';

void main() {
  late List<int> switched;
  late List<bool> backs;
  late int views, bars, below;

  Future<Offset> show(
    WidgetTester t, {
    bool nearOnly = true,
    double length = 1,
    double thickness = 5,
    double clear = 0,
    bool taskbar = false,
  }) async {
    switched = [];
    backs = [];
    views = bars = below = 0;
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
                onSwitch: (way, back) {
                  switched.add(way);
                  backs.add(back);
                },
                onTaskView: () => views++,
                onTaskbar: taskbar ? () => bars++ : null,
                nearOnly: nearOnly,
                length: length,
                thickness: thickness,
                clear: clear,
              ),
            ),
          ],
        ),
      ),
    );
    return t.getCenter(find.byType(HomeBar));
  }

  testWidgets('左右滑切换程序：一次最多换一个，没松手拖回来就换回一开始那个', (t) async {
    final c = await show(t);
    final g = await t.startGesture(c);
    await g.moveBy(const Offset(12, 0));
    await t.pump(const Duration(milliseconds: 16));
    expect(switched, isEmpty);
    await g.moveBy(const Offset(30, 0));
    expect(switched, [1]);
    await g.moveBy(const Offset(200, 0));
    expect(switched, [1]); // 一直滑也不接着换
    await g.moveBy(const Offset(-20, 0));
    expect(switched, [1]); // 抖一下不算
    await g.moveBy(const Offset(-30, 0));
    expect(switched, [1, -1]);
    expect(backs.last, true); // 往回拖就换回来，不用拖到底
    await g.moveBy(const Offset(-100, 0));
    expect(switched, [1, -1]); // 没过按下的地方，不会换到另一边去
    await g.moveBy(const Offset(45, 0));
    expect(switched, [1, -1, 1]);
    expect(backs.last, false); // 又拖过去
    await g.up();
    await t.pumpAndSettle(); // 弹回去后动画会停
    expect(switched, [1, -1, 1]);
    await t.dragFrom(c, const Offset(-50, 0));
    expect((switched.last, backs.last), (-1, false));
    await t.pumpAndSettle();
    expect((views, below), (0, 0)); // 滑动不会漏到下面的画面
  });

  test('拖动力度：调重了要拖得更远，拖回来也能换回来', () {
    for (final way in [1, -1]) {
      final s = HomeBarSlide(120);
      expect(s.move(110.0 * way), 0);
      expect((s.move(125.0 * way), s.at), (way, way));
      expect(s.move(80.0 * way), 0);
      expect((s.move(60.0 * way), s.at), (-way, 0));
      expect(s.move(-100.0 * way), 0);
      expect((s.move(-125.0 * way), s.at), (-way, -way)); // 一直拖到另一边：换那边的
    }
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

  testWidgets('上滑先出任务栏：滑一点出任务栏，再往上拉才是任务视图', (t) async {
    final c = await show(t, taskbar: true);
    final g = await t.startGesture(c);
    await g.moveBy(const Offset(0, -12));
    await t.pump(const Duration(milliseconds: 300));
    expect((bars, views), (0, 0));
    await g.moveBy(const Offset(0, -20));
    await t.pump(HomeBar.barWait);
    expect((bars, views), (1, 0));
    await g.moveBy(const Offset(0, -40));
    await t.pump(const Duration(milliseconds: 300));
    expect((bars, views), (1, 0)); // 还不够高
    await g.moveBy(const Offset(0, -30));
    await t.pump(HomeBar.barGap);
    expect((bars, views), (1, 1));
    await g.moveBy(const Offset(0, -100));
    await g.up();
    await t.pumpAndSettle();
    expect((bars, views, switched.length, below), (1, 1, 0, 0));
  });

  testWidgets('上滑先出任务栏：一口气拉上去只开任务视图；轻轻一挑、没停就松手也出任务栏', (t) async {
    final c = await show(t, taskbar: true);
    final g = await t.startGesture(c);
    await g.moveBy(const Offset(0, -30));
    await t.pump(const Duration(milliseconds: 40));
    await g.moveBy(const Offset(0, -80));
    await g.up();
    await t.pumpAndSettle();
    expect((bars, views), (0, 1));
    await t.dragFrom(c, const Offset(0, -40));
    await t.pumpAndSettle();
    expect((bars, views), (1, 1));
    await t.flingFrom(c, const Offset(0, -15), 900);
    await t.pumpAndSettle();
    expect((bars, views), (2, 1));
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

  testWidgets('上滑时不会变得很粗', (t) async {
    final c = await show(t);
    await run(t, 500);
    final g = await t.startGesture(c);
    var most = 0.0;
    for (var i = 0; i < 40; i++) {
      await g.moveBy(const Offset(0, -4));
      await t.pump(const Duration(milliseconds: 16));
      most = max(most, t.getSize(ink).height);
    }
    expect(views, 1);
    expect(most, lessThan(5 * 1.45));
    expect(t.getSize(ink).height, lessThan(5 * 1.2));
    await g.up();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('透明度按设置来', (t) async {
    Future<ImageFilter> look(double clear) async {
      await t.pumpWidget(const SizedBox());
      await show(t, clear: clear);
      await run(t, 1500);
      return t.widget<BackdropFilter>(ink).filter!;
    }

    expect(await look(0.5), isNot(await look(0)));
    expect(await look(0.5), await look(0.5));
    await t.pumpWidget(const SizedBox());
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
    final q = LivePrefs(
      homeBarNear: false,
      homeBarLength: 1.4,
      homeBarThick: 9,
      homeBarLift: 24,
      homeBarClear: 0.4,
      homeBarPull: 90,
      homeBarTaskbar: false,
    );
    final r = LivePrefs.fromJson(q.toJson());
    expect((LivePrefs.fromJson({}).homeBarTaskbar, r.homeBarTaskbar), (true, false));
    expect(
      (r.homeBarNear, r.homeBarLength, r.homeBarThick, r.homeBarLift, r.homeBarClear, r.homeBarPull),
      (false, 1.4, 9, 24, 0.4, 90),
    );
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
    final fold = find.byKey(const ValueKey('home-bar-fold'));
    await t.scrollUntilVisible(fold, 200, scrollable: find.byType(Scrollable).last);
    await t.pumpAndSettle();
    expect(sw, findsNothing); // 平时折叠着
    await t.tap(fold);
    await t.pumpAndSettle();
    await t.ensureVisible(sw);
    await t.pumpAndSettle();
    await t.tap(sw);
    await t.pumpAndSettle();
    expect(bar, findsNothing);
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });
}
