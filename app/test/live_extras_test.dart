import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/input_layers.dart';
import 'package:stableconnect/live/live_prefs.dart';
import 'package:stableconnect/live/live_settings_sheet.dart';
import 'package:stableconnect/live/toolbar_items.dart';

void main() {
  const rect = Rect.fromLTWH(0, 100, 400, 225);

  Future<List<Map<String, Object?>>> pump(
    WidgetTester t, {
    bool strip = true,
    double pointerSpeed = 1,
    double scrollSpeed = 1,
  }) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 425,
          child: MouseInputLayer(
            videoRect: rect,
            screenWidth: 1920,
            zoom: 1,
            localPointer: false,
            pointerSpeed: pointerSpeed,
            scrollSpeed: scrollSpeed,
            scrollStrip: strip,
            send: sent.add,
            onPinch: (_, _, _) {},
          ),
        ),
      ),
    );
    return sent;
  }

  double sum(List<Map<String, Object?>> s, String type, String key) =>
      s.where((m) => m['t'] == type).fold(0.0, (a, m) => a + ((m[key] as num?)?.toDouble() ?? 0));

  testWidgets('右侧滚动滑块：推开就一直滚，推得越远越快，松手停', (t) async {
    final sent = await pump(t);
    final strip = find.byKey(const ValueKey('scroll-strip'));
    expect(strip, findsOneWidget);
    expect(t.getSize(strip).height, lessThan(100)); // 比原来小一半

    Future<double> hold(double dy) async {
      sent.clear();
      final g = await t.startGesture(t.getCenter(strip));
      await g.moveBy(Offset(0, dy.sign * 20)); // 先越过拖动的起步距离
      await g.moveBy(Offset(0, dy - dy.sign * 20));
      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(milliseconds: 33));
      }
      final total = sum(sent, 'wheel', 'dy');
      await g.up();
      await t.pump(const Duration(milliseconds: 100));
      sent.clear();
      await t.pump(const Duration(milliseconds: 500));
      expect(sent, isEmpty, reason: '松手后不再滚');
      return total;
    }

    final small = await hold(-12);
    final big = await hold(-31);
    expect(small, lessThan(0)); // 往上推 = 和手指往上滑一样
    expect(big, lessThan(small * 3)); // 推到头快得多
    expect(await hold(31), greaterThan(0));
    expect(sent.where((m) => m['t'] == 'move'), isEmpty);
  });

  testWidgets('滚动滑块：勾了反向就反过来滚', (t) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 425,
          child: MouseInputLayer(
            videoRect: rect,
            screenWidth: 1920,
            zoom: 1,
            scrollStrip: true,
            stripInvert: true,
            stripLeft: true,
            send: sent.add,
            onPinch: (_, _, _) {},
          ),
        ),
      ),
    );
    final strip = find.byKey(const ValueKey('scroll-strip'));
    expect(t.getCenter(strip).dx, lessThan(100)); // 在左边
    final g = await t.startGesture(t.getCenter(strip));
    await g.moveBy(const Offset(0, -20));
    await g.moveBy(const Offset(0, -20));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 33));
    }
    await g.up();
    expect(sum(sent, 'wheel', 'dy'), greaterThan(0)); // 往上推，反向 = 正数
  });

  testWidgets('滚动条可以关掉', (t) async {
    await pump(t, strip: false);
    expect(find.byKey(const ValueKey('scroll-strip')), findsNothing);
  });

  testWidgets('指针速度翻倍，移动距离也翻倍', (t) async {
    Future<double> moved(double speed) async {
      final sent = await pump(t, pointerSpeed: speed, strip: false);
      final g = await t.startGesture(const Offset(150, 200));
      for (var i = 0; i < 5; i++) {
        await g.moveBy(const Offset(10, 0));
      }
      await g.up();
      await t.pump(const Duration(seconds: 1));
      return sum(sent, 'move', 'dx');
    }

    final slow = await moved(1);
    final fast = await moved(2);
    expect(slow, greaterThan(0));
    expect(fast / slow, closeTo(2, 0.35));
  });

  test('设置存成 JSON 再读回来，新加的几项不丢；超范围的速度会被夹住', () {
    final p = LivePrefs.fromJson({...LivePrefs().toJson(), 'pspd': 0.7, 'sspd': 9.0, 'strip': false, 'resume': false});
    final back = LivePrefs.fromJson(p.toJson());
    expect(back.pointerSpeed, 0.7);
    expect(back.scrollSpeed, LivePrefs.speedMax);
    expect(back.scrollStrip, isFalse);
    expect(back.resumeLive, isFalse);

    final d = LivePrefs.fromJson({});
    expect(d.pointerSpeed, 1.0);
    expect(d.scrollStrip, isTrue);
    expect(d.resumeLive, isTrue);
  });

  Future<LivePrefs> openSheet(WidgetTester t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final prefs = LivePrefs();
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showLiveSettings(
                context,
                prefs: prefs,
                phone: const Resolution(2556, 1179),
                phoneIsPortrait: true,
                virtualAvailable: true,
                onChanged: ({bool reconnect = false}) {},
              ),
              child: const Text('打开设置'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开设置'));
    await t.pumpAndSettle();
    return prefs;
  }

  testWidgets('实时画面设置：点面板外面就关掉（不需要 ×）', (t) async {
    await openSheet(t);
    expect(find.text('实时画面设置'), findsOneWidget);
    final top = t.getTopLeft(find.byType(BottomSheet)).dy;
    expect(top, greaterThan(50)); // 上面露出一截画面
    await t.tapAt(Offset(200, top / 2));
    await t.pumpAndSettle();
    expect(find.text('实时画面设置'), findsNothing);
  });

  testWidgets('分辨率方案：可以删掉预设、再恢复', (t) async {
    final prefs = await openSheet(t);
    expect(find.byKey(const ValueKey('scheme-1280×720')), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('edit-schemes')));
    await t.tap(find.byKey(const ValueKey('edit-schemes')));
    await t.pumpAndSettle();
    // 720p 后面的 ×
    await t.ensureVisible(find.byKey(const ValueKey('scheme-1280×720')));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const ValueKey('scheme-1280×720')), matching: find.byIcon(Icons.close)));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('scheme-1280×720')), findsNothing);
    expect(prefs.hiddenPresets, contains('1280×720'));
    await t.ensureVisible(find.text('恢复默认方案'));
    await t.tap(find.text('恢复默认方案'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('scheme-1280×720')), findsOneWidget);
  });

  test('自己保存的方案带名字和缩放，选它时缩放也换', () {
    final p = LivePrefs();
    p.addCustom(const Resolution(1920, 1080, label: '看视频', scale: 150));
    final back = LivePrefs.fromJson(p.toJson());
    final r = back.customs.single;
    expect((r.label, r.scale, r.title), ('看视频', 150, '看视频 1920×1080 150%'));
    // 同样大小的预设被自己的方案替换
    expect(back.schemes(const Resolution(2556, 1179)).where((s) => s.text == '1920×1080').single.label, '看视频');
    back.selectScheme(r);
    expect(back.virtualScale, 150);
    back.removeScheme(r);
    expect(back.customs, isEmpty);
    // 老格式 [长, 短] 也能读
    expect(
      LivePrefs.fromJson({
        'customs': [
          [1000, 800],
        ],
      }).customs.single.text,
      '1000×800',
    );
  });

  test('滑块和指针的新设置能存能读，超范围会被夹住', () {
    final p = LivePrefs.fromJson({'sinv': true, 'sleft': true, 'spos': 0.2, 'ssize': 9, 'ptsz': 0.1});
    final back = LivePrefs.fromJson(p.toJson());
    expect(back.stripInvert, isTrue);
    expect(back.stripLeft, isTrue);
    expect(back.stripPos, 0.2);
    expect(back.stripSize, LivePrefs.stripSizeMax);
    expect(back.pointerSize, LivePrefs.pointerSizeMin);
  });

  test('顶部工具栏有帧率按钮：以前存的顺序里没有时，插在画质后面', () {
    expect(LivePrefs().bar, contains('fps'));
    final old = LivePrefs.fromJson({
      'barOrder': ['speaker', 'quality', 'input', 'keyboard', 'mic', 'settings', 'reconnect'],
    });
    expect(old.barOrder.indexOf('fps'), old.barOrder.indexOf('quality') + 1);
    expect(old.bar, contains('fps'));
  });

  test('画质默认"自动"；以前开着"网差时自动降低清晰度"的换成"自动"，关着的保留原来的画质', () {
    expect(LivePrefs().quality, '自动');
    expect(LivePrefs.fromJson({'quality': '标准', 'aq': true}).quality, '自动');
    expect(LivePrefs.fromJson({'quality': '标准'}).quality, '标准');
    expect(LivePrefs.fromJson({'quality': '清晰', 'aq': false}).quality, '清晰');
    expect(LivePrefs.fromJson(LivePrefs(quality: '流畅').toJson()).quality, '流畅');
  });

  test('分辨率简称：本机 / 1080p / 2K / 4K / 宽×高；画质自动时显示哪一档', () {
    expect(resolutionShort(1920, 1080), '1080p');
    expect(resolutionShort(1440, 2560), '2K');
    expect(resolutionShort(3840, 2160), '4K');
    expect(resolutionShort(1920, 1200), '1200p');
    expect(resolutionShort(1000, 800), '1000×800');
    final p = LivePrefs.fromJson({});
    const phone = Resolution(2556, 1179);
    expect(p.resolutionName(phone, 1080, 1920), '1080p');
    p.selectScheme(phone);
    expect(p.resolutionName(phone, 1179, 2556), '本机');
    p.selectScheme(const Resolution(1000, 800, label: '我的'));
    expect(p.resolutionName(phone, 800, 1000), '800×1000');
    expect(LivePrefs.qualityTier(20000), '清晰');
    expect(LivePrefs.qualityTier(15000), '标准');
    expect(LivePrefs.qualityTier(6000), '流畅');
    expect(LivePrefs.qualityTier(1500), '省流');
  });

  test('按线路记住画质默认开；视频格式默认 H.264，只认 h264/h265', () {
    final d = LivePrefs.fromJson({});
    expect(d.rememberRate, isTrue);
    expect(d.codec, 'h264');
    final back = LivePrefs.fromJson(LivePrefs.fromJson({'rmem': false, 'codec': 'h265'}).toJson());
    expect(back.rememberRate, isFalse);
    expect(back.codec, 'h265');
    expect(LivePrefs.fromJson({'codec': 'vp9'}).codec, 'h264');
  });

  test('丢包后恢复更快默认关，存了能读回来', () {
    expect(LivePrefs.fromJson({}).fastRecover, isFalse);
    expect(LivePrefs.fromJson(LivePrefs.fromJson({'kf': true}).toJson()).fastRecover, isTrue);
  });

  test('纠错包默认关，只认 自动/0/15/30，存了能读回来', () {
    expect(LivePrefs.fromJson(LivePrefs.fromJson({'fec': -1}).toJson()).fec, LivePrefs.fecAuto);
    expect(LivePrefs.fromJson({}).fec, 0);
    expect(LivePrefs.fromJson(LivePrefs.fromJson({'fec': 30}).toJson()).fec, 30);
    expect(LivePrefs.fromJson({'fec': 99}).fec, 0);
    expect(LivePrefs.fromJson({'fec': 'x'}).fec, 0);
  });

  testWidgets('实时画面设置里不再有"按线路记住画质""丢包后恢复更快"（搬到了 App 设置页）', (t) async {
    await openSheet(t);
    expect(find.byKey(const ValueKey('remember-rate')), findsNothing);
    expect(find.byKey(const ValueKey('fast-recover')), findsNothing);
    expect(find.text('网络'), findsNothing);
  });

  testWidgets('模拟器里（外面还套着一个 App）："保存新方案"窗口在手机屏幕里面弹，不跑到外面', (t) async {
    t.view.physicalSize = const Size(1500, 1300);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final prefs = LivePrefs.fromJson({});
    final phoneKey = GlobalKey();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              key: phoneKey,
              width: 393,
              height: 852,
              child: MaterialApp(
                home: Builder(
                  builder: (c) => Scaffold(
                    body: Center(
                      child: TextButton(
                        onPressed: () => showLiveSettings(
                          c,
                          prefs: prefs,
                          phone: const Resolution(2556, 1179),
                          phoneIsPortrait: true,
                          virtualAvailable: true,
                          onChanged: ({bool reconnect = false}) {},
                        ),
                        child: const Text('go'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final add = find.text('保存新方案…');
    await t.scrollUntilVisible(add, 200, scrollable: find.byType(Scrollable).last);
    await t.tap(add);
    await t.pumpAndSettle();
    final phone = t.getRect(find.byKey(phoneKey));
    final dialog = t.getRect(find.descendant(of: find.byType(Dialog), matching: find.byType(Material)).first);
    expect(phone.expandToInclude(dialog), phone, reason: '$dialog 不在 $phone 里');
  });

  testWidgets('顶部工具栏编辑页：分辨率可以关掉（固定在最左边，开关和下面对齐），恢复默认又打开', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final prefs = LivePrefs.fromJson({});
    expect(prefs.barRes, isTrue);
    var changed = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () => showToolbarEditor(c, prefs: prefs, onChanged: () => changed++),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final res = find.byKey(const ValueKey('bar-res-toggle'));
    expect(t.getRect(res).right, closeTo(t.getRect(find.byKey(const ValueKey('bar-input-toggle'))).right, 0.5));
    await t.tap(res);
    await t.pump();
    expect(prefs.barRes, isFalse);
    expect(changed, 1);
    expect(LivePrefs.fromJson(prefs.toJson()).barRes, isFalse);
    await t.tap(find.byKey(const ValueKey('toolbar-reset')));
    await t.pump();
    expect(prefs.barRes, isTrue);
  });

  test('切到后台保持多久、键盘按钮、键盘栏高度：存了再读一样，默认值', () {
    final d = LivePrefs();
    expect((d.bgKeep, d.kbButton, d.kbSize, d.keyBarSize, d.kbBarNoClose), (300, false, 1.0, 1.0, true));
    expect(LivePrefs.fromJson({...LivePrefs().toJson(), 'kbnc': false}).kbBarNoClose, isFalse);
    final p = LivePrefs.fromJson({
      ...LivePrefs().toJson(),
      'bgk': -1,
      'kbb': true,
      'kbx': 0.25,
      'kby': 0.5,
      'kbsz': 1.4,
      'kbar': 1.2,
    });
    final back = LivePrefs.fromJson(p.toJson());
    expect(
      (back.bgKeep, back.kbButton, back.kbX, back.kbY, back.kbSize, back.keyBarSize),
      (-1, true, 0.25, 0.5, 1.4, 1.2),
    );
    // 不认识的时长、超范围的大小
    final bad = LivePrefs.fromJson({...LivePrefs().toJson(), 'bgk': 7, 'kbar': 9.0});
    expect((bad.bgKeep, bad.keyBarSize), (300, LivePrefs.keyBarSizeMax));
  });

  for (final (name, inset, safe) in [('iPad 小键盘', 0.0, 20.0), ('普通键盘', 300.0, 0.0)]) {
    testWidgets('键盘栏（$name）：上下留一样的空，不给底部横条多留空白；栏高设置让按键一起变', (t) async {
      t.view.physicalSize = const Size(1668, 2388);
      t.view.devicePixelRatio = 2;
      t.view.padding = FakeViewPadding(bottom: safe * 2);
      t.view.viewInsets = FakeViewPadding(bottom: inset * 2);
      addTearDown(t.view.reset);
      for (final k in [1.0, 1.3]) {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              resizeToAvoidBottomInset: false,
              body: Align(
                alignment: Alignment.bottomCenter,
                child: KeyboardPanel(key: ValueKey(k), send: (_) {}, onClose: () {}, scale: k),
              ),
            ),
          ),
        );
        await t.pump();
        final panel = t.getRect(find.byType(KeyboardPanel));
        final cap = t.getRect(find.byKey(const ValueKey('shortcut-edit')));
        expect(cap.height, closeTo(34 * k, 0.5));
        expect(cap.top - panel.top, closeTo(panel.bottom - cap.bottom, 1.0), reason: '上下空白一样（上面多一条 0.8 的边线）');
      }
    });
  }

  testWidgets('键盘栏只留小三角：不放"收起键盘"，收起键盘栏后也只剩展开的小三角', (t) async {
    Future<void> show(bool showClose) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: KeyboardPanel(key: ValueKey(showClose), send: (_) {}, onClose: () {}, showClose: showClose),
          ),
        ),
      ),
    );
    await show(true);
    expect(find.byTooltip('收起键盘'), findsOneWidget);
    await show(false);
    expect(find.byTooltip('收起键盘'), findsNothing);
    expect(find.byKey(const ValueKey('shortcut-collapse')), findsOneWidget);
    await t.pump();
    final field = t.state(find.byType(EditableText));
    expect(t.testTextInput.isVisible, isTrue);
    await t.tap(find.byKey(const ValueKey('shortcut-collapse')));
    await t.pump();
    expect(find.byKey(const ValueKey('shortcut-expand')), findsOneWidget);
    expect(find.byTooltip('收起键盘'), findsNothing);
    // 收起、展开键盘栏不能把手机键盘也收起来（接字的输入框不能被重建）
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
    expect(t.testTextInput.isVisible, isTrue);
    await t.tap(find.byKey(const ValueKey('shortcut-expand')));
    await t.pump();
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
    expect(t.testTextInput.isVisible, isTrue);
  });

  test('电脑画面只在鼠标模式、不用模拟指针时带鼠标指针；触控时不带', () {
    expect(LivePrefs(inputMode: InputMode.touch).showRemoteCursor, isFalse);
    expect(LivePrefs(inputMode: InputMode.touch, localPointer: true).showRemoteCursor, isFalse);
    expect(LivePrefs(inputMode: InputMode.mouse).showRemoteCursor, isTrue);
    expect(LivePrefs(inputMode: InputMode.mouse, localPointer: true).showRemoteCursor, isFalse);
  });
}
