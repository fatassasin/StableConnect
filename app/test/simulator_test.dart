import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/app_mode.dart';
import 'package:stableconnect/platform/device_shell.dart';
import 'package:stableconnect/screens/live_screen.dart';

import '../tool/simulator.dart';

/// 被模拟的"App"：记下自己看到的屏幕信息，带一个输入框
class _Probe extends StatelessWidget {
  const _Probe(this.seen);

  final List<MediaQueryData> seen;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Builder(
        builder: (context) {
          seen.add(MediaQuery.of(context));
          return const Scaffold(
            body: Center(child: TextField(key: Key('field'))),
          );
        },
      ),
    );
  }
}

void main() {
  Future<SimulatorAppState> pumpSim(WidgetTester tester, List<MediaQueryData> seen, {int device = 0}) async {
    tester.view.physicalSize = const Size(2400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(SimulatorApp(initialDevice: device, autoToken: false, app: _Probe(seen)));
    await tester.pumpAndSettle();
    return tester.state<SimulatorAppState>(find.byType(SimulatorApp));
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    DeviceShell.orientations.value = const [];
  }

  testWidgets('左侧栏：上次开着的，打开时就是开的；打开、收起都会记下来', (tester) async {
    tester.view.physicalSize = const Size(2400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final saved = <bool>[];
    Future<void> open(bool sidebar) async {
      await tester.pumpWidget(
        SimulatorApp(key: UniqueKey(), autoToken: false, app: _Probe([]), sidebarOpen: sidebar, onSidebar: saved.add),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await open(false);
    expect(find.text('发到手机'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('send-menu')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('发到手机'), findsOneWidget);
    expect(saved, [true]);

    await open(true);
    expect(find.text('发到手机'), findsOneWidget);
    saved.clear();
    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('发到手机'), findsNothing);
    expect(saved, [false]);
    await unmount(tester);
  });

  testWidgets('模拟 iPhone：屏幕大小、像素密度、安全区、旋转', (tester) async {
    final seen = <MediaQueryData>[];
    final sim = await pumpSim(tester, seen);
    expect(seen.last.size, const Size(393, 852));
    expect(seen.last.devicePixelRatio, 3);
    expect(seen.last.padding.top, 59);
    expect(seen.last.orientation, Orientation.portrait);
    expect(defaultTargetPlatform, TargetPlatform.iOS);

    sim.rotate();
    await tester.pumpAndSettle();
    expect(seen.last.size, const Size(852, 393));
    expect(seen.last.padding.left, 59);
    expect(seen.last.orientation, Orientation.landscape);
    await unmount(tester);
  });

  testWidgets('App 锁定竖屏：iPhone 自动转回竖屏，iPad 不听', (tester) async {
    final seen = <MediaQueryData>[];
    final sim = await pumpSim(tester, seen);
    sim.rotate();
    await tester.pumpAndSettle();
    expect(sim.landscape, isTrue);

    DeviceShell.orientations.value = const [DeviceOrientation.portraitUp]; // 同 setPreferredOrientations，但测试里不能等系统回复
    await tester.pumpAndSettle();
    expect(sim.landscape, isFalse);
    sim.rotate(); // 锁住了，转不过去
    await tester.pumpAndSettle();
    expect(sim.landscape, isFalse);

    sim.selectDevice(1); // iPad Pro 11"
    await tester.pumpAndSettle();
    sim.rotate();
    await tester.pumpAndSettle();
    expect(sim.landscape, isTrue);
    expect(seen.last.size, const Size(1210, 834));
    await unmount(tester);
  });

  testWidgets('输入框获得焦点时弹出模拟键盘', (tester) async {
    final seen = <MediaQueryData>[];
    final sim = await pumpSim(tester, seen);
    expect(seen.last.viewInsets.bottom, 0);

    await tester.showKeyboard(find.byKey(const Key('field')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(sim.keyboardUp, isTrue);
    expect(seen.last.viewInsets.bottom, 336);
    expect(seen.last.padding.bottom, 0); // 底部安全区被键盘盖住

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(seen.last.viewInsets.bottom, 0);
    await unmount(tester);
  });

  testWidgets('进了实时画面、退出实时画面后都能换设备', (tester) async {
    AppMode.onServerPc = true;
    addTearDown(() => AppMode.onServerPc = false);
    tester.view.physicalSize = const Size(2400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const SimulatorApp(
        autoToken: false,
        app: MaterialApp(home: Scaffold(body: Text('home'))),
      ),
    );
    await tester.pumpAndSettle();
    final sim = tester.state<SimulatorAppState>(find.byType(SimulatorApp));
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    final seg = find.byKey(const ValueKey('device-choice'));

    // 实时画面打开时会开全屏、锁方向；关掉时恢复。换设备 = App 从头打开 = 实时画面被关掉
    Future<void> openLive() async {
      tester
          .state<NavigatorState>(find.byType(Navigator).last)
          .push(MaterialPageRoute(builder: (_) => LiveScreen(api: api, preview: true)));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> pick(String name) async {
      await tester.tap(find.descendant(of: seg, matching: find.text(name)));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }

    await openLive();
    expect(DeviceShell.immersive.value, isTrue);
    await pick('iPad Pro 11"');
    expect(sim.device.name, 'iPad Pro 11"');
    expect(DeviceShell.immersive.value, isFalse);

    await openLive();
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    await pick('电脑窗口');
    expect(sim.device.name, '电脑窗口');
    await pick('iPhone 16');
    expect(sim.device.name, 'iPhone 16');
    await unmount(tester);
    DeviceShell.immersive.value = false;
  });

  testWidgets('电脑：横着、不转换鼠标、Windows 样式', (tester) async {
    final seen = <MediaQueryData>[];
    await pumpSim(tester, seen, device: devices.indexWhere((d) => d.isPc));
    expect(seen.last.size, const Size(1280, 800));
    expect(seen.last.devicePixelRatio, 1);
    expect(defaultTargetPlatform, TargetPlatform.windows);
    await unmount(tester);
  });

  test('鼠标变手指：Ctrl+拖 = 两指张合', () {
    final emu = TouchEmulator()..isTouchArea = (_) => true;
    final out = <PointerEvent>[];
    const start = Offset(100, 100);
    // 模拟按住 Ctrl
    HardwareKeyboard.instance.handleKeyEvent(
      const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.controlLeft,
        logicalKey: LogicalKeyboardKey.controlLeft,
        timeStamp: Duration.zero,
      ),
    );
    expect(
      emu.handle(const PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: start), out.add),
      isTrue,
    );
    HardwareKeyboard.instance.handleKeyEvent(
      const KeyUpEvent(
        physicalKey: PhysicalKeyboardKey.controlLeft,
        logicalKey: LogicalKeyboardKey.controlLeft,
        timeStamp: Duration.zero,
      ),
    );
    expect(out.length, 2);
    expect(out.every((e) => e is PointerDownEvent && e.kind == PointerDeviceKind.touch), isTrue);
    expect(out[0].pointer, isNot(out[1].pointer));
    final gap0 = (out[0].position - out[1].position).distance;

    out.clear();
    emu.handle(const PointerMoveEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: Offset(130, 100)), out.add);
    expect(out.length, 2);
    expect((out[0].position - out[1].position).distance, greaterThan(gap0)); // 往外拖 = 分开
    expect((out[0].position + out[1].position) / 2, start); // 以按下的位置为中心

    out.clear();
    emu.handle(const PointerUpEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: Offset(130, 100)), out.add);
    expect(out.whereType<PointerUpEvent>().length, 2);
    expect(emu.fingers.value, isEmpty);
  });

  test('鼠标变手指：屏幕外和右键不处理 / 忽略', () {
    final emu = TouchEmulator()..isTouchArea = (p) => p.dx < 50;
    final out = <PointerEvent>[];
    expect(
      emu.handle(const PointerDownEvent(pointer: 1, kind: PointerDeviceKind.mouse, position: Offset(80, 10)), out.add),
      isFalse,
    );
    expect(
      emu.handle(
        const PointerDownEvent(
          pointer: 2,
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryButton,
          position: Offset(10, 10),
        ),
        out.add,
      ),
      isTrue,
    );
    expect(out, isEmpty);
  });

  test('解析电脑端的屏幕信息', () {
    final info = StreamInfo.fromJson({
      'virtualDisplay': true,
      'virtualScales': [100, 125, 150],
      'main': {
        'width': 3840,
        'height': 2160,
        'scale': 225,
        'scales': [100, 125, 150, 175, 200, 225],
        'modes': [
          [3840, 2160],
          [1920, 1080],
        ],
        'changed': false,
        'originalWidth': 3840,
        'originalHeight': 2160,
        'originalScale': 225,
      },
    });
    expect(info.virtualDisplay, isTrue);
    expect(info.virtualScales, [100, 125, 150]);
    expect(info.main!.modes, [(3840, 2160), (1920, 1080)]);
    expect(info.main!.originalScale, 225);
    expect(StreamInfo.fromJson({'virtualDisplay': false}).main, isNull);
  });
}
