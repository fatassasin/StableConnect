// 电脑上的"手机模拟器"：在 Windows 上运行真正的 StableConnect App，
// 但让它以为自己跑在 iPhone / iPad Pro 11" / 另一台电脑上（屏幕大小、刘海安全区、方向、软键盘都模拟出来），
// 方便直接在电脑上改界面、试新的操作方式。
//
// 用法（在 app 目录里）：
//   flutter run -d windows -t tool/simulator.dart
// 改完代码按 r 热重载，界面马上更新，不用重新打开。
//
// 鼠标在"手机屏幕"上会变成手指：
//   拖动             = 一根手指滑动
//   Ctrl + 拖动      = 两指张合（以按下的位置为中心，往外拖放大、往里拖缩小）
//   Shift + 拖动     = 两根手指一起滑动
//   滚轮             = 照常滚动
// 选"电脑"时鼠标就是鼠标。

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/app_mode.dart';
import 'package:stableconnect/main.dart';
import 'package:stableconnect/platform/device_shell.dart';
import 'package:stableconnect/settings.dart';
import 'package:stableconnect/ui/appearance.dart';
import 'package:stableconnect/ui/neu.dart';

import 'send_panel.dart';

Future<void> main() async {
  // 模拟器 / 界面编辑器就跑在被遥控的电脑上：不能看自己的实时画面
  AppMode.onServerPc = true;
  // 打开时就是 iPhone 16 的主页（不再直接跳进"编辑主页"，要改布局点主页右上角的编辑）
  SimBinding();
  await Appearance.load(); // 先读深色 / 浅色，外面这一圈一打开就是对的颜色
  MistBackground.glow.value = false; // 编辑器里不要左上角那团光（窗口大，看着像漏光）
  runApp(const SimulatorApp());
}

// ═══════════════════════════════════════════════════════════════════════════
// 设备
// ═══════════════════════════════════════════════════════════════════════════

class SimDevice {
  const SimDevice({
    required this.name,
    required this.icon,
    required this.size,
    required this.dpr,
    required this.platform,
    this.touch = true,
    this.portraitPadding = EdgeInsets.zero,
    this.landscapePadding = EdgeInsets.zero,
    this.keyboard = (0, 0),
    this.corner = 0,
    this.bezel = 0,
    this.island = false,
    this.honorsLock = true,
    this.rotatable = true,
  });

  final String name;
  final IconData icon;

  /// 竖着拿时的屏幕大小（逻辑像素，App 里看到的 MediaQuery.size）
  final Size size;
  final double dpr;
  final TargetPlatform platform;

  /// 鼠标要不要变成手指
  final bool touch;

  /// 系统安全区（刘海、底部横条）
  final EdgeInsets portraitPadding, landscapePadding;

  /// 软键盘高度（竖屏, 横屏），0 = 没有软键盘
  final (double, double) keyboard;
  final double corner, bezel;

  /// 屏幕顶部的"灵动岛"
  final bool island;

  /// App 锁定方向时系统听不听。iPad 支持分屏多任务的 App 锁不住方向
  final bool honorsLock;
  final bool rotatable;

  bool get isPc => !touch;

  /// iPad：软键盘可以切成小键盘（浮动键盘）
  bool get tablet => touch && size.shortestSide >= 600;
}

const devices = [
  SimDevice(
    name: 'iPhone 16',
    icon: Icons.phone_iphone,
    size: Size(393, 852),
    dpr: 3,
    platform: TargetPlatform.iOS,
    portraitPadding: EdgeInsets.only(top: 59, bottom: 34),
    landscapePadding: EdgeInsets.only(left: 59, right: 59, bottom: 21),
    keyboard: (336, 209),
    corner: 55,
    bezel: 12,
    island: true,
  ),
  SimDevice(
    name: 'iPad Pro 11"',
    icon: Icons.tablet,
    size: Size(834, 1210),
    dpr: 2,
    platform: TargetPlatform.iOS,
    portraitPadding: EdgeInsets.only(top: 24, bottom: 20),
    landscapePadding: EdgeInsets.only(top: 24, bottom: 20),
    keyboard: (380, 490),
    corner: 28,
    bezel: 16,
    honorsLock: false,
  ),
  SimDevice(
    name: '电脑窗口',
    icon: Icons.laptop_windows,
    size: Size(800, 1280), // 竖着写；电脑默认横着
    dpr: 1,
    platform: TargetPlatform.windows,
    touch: false,
    bezel: 0,
    corner: 8,
    rotatable: false,
  ),
];

// ═══════════════════════════════════════════════════════════════════════════
// 鼠标 → 手指
// ═══════════════════════════════════════════════════════════════════════════

/// 自己的 Flutter "底座"：所有鼠标、触摸事件都先经过这里。
/// 鼠标在模拟的手机屏幕上按下时，换成假的触摸事件再交给 App。
class SimBinding extends WidgetsFlutterBinding {
  SimBinding() {
    _instance = this;
  }

  static SimBinding? _instance;
  static SimBinding get instance => _instance!;

  /// 正在分发的事件（给 _MouseShield 判断用）
  static PointerEvent? currentEvent;

  final touch = TouchEmulator();

  @override
  void handlePointerEvent(PointerEvent event) {
    if (touch.handle(event, _dispatch)) return;
    _dispatch(event);
  }

  void _dispatch(PointerEvent event) {
    final previous = currentEvent;
    currentEvent = event;
    try {
      super.handlePointerEvent(event);
    } finally {
      currentEvent = previous;
    }
  }
}

enum _Gesture { one, pinch, pan }

class TouchEmulator {
  /// 这个位置（全局坐标）是不是在"会把鼠标变成手指"的屏幕上
  bool Function(Offset global)? isTouchArea;

  /// 屏幕从逻辑像素到窗口像素的放大倍数（两指间距按这个算）
  double Function()? screenScale;

  /// 现在按着的手指（全局坐标），用来画小圆点
  final fingers = ValueNotifier<List<Offset>>(const []);

  int? _mouse; // 正在拖的鼠标指针
  _Gesture _gesture = _Gesture.one;
  Offset _start = Offset.zero;
  List<int> _ids = const [];
  List<Offset> _last = const [];
  int _nextId = 1 << 20;

  List<Offset> _positions(Offset p) {
    final s = screenScale?.call() ?? 1;
    switch (_gesture) {
      case _Gesture.one:
        return [p];
      case _Gesture.pinch:
        // 以按下的位置为中心：两根手指一开始相距 80，往外拖分开（放大），往里拖靠拢（缩小）
        final half = Offset(40 * s, 0);
        final d = p - _start;
        return [_start + half + d, _start - half - d];
      case _Gesture.pan:
        return [p, p + Offset(60 * s, 0)];
    }
  }

  /// 返回 true = 这个事件已经处理掉了（换成了手指，或者手机上不该有的事件）
  bool handle(PointerEvent e, void Function(PointerEvent) dispatch) {
    if (e.kind != PointerDeviceKind.mouse) return false;

    if (_mouse != null && e.pointer == _mouse) {
      if (e is PointerMoveEvent) {
        final next = _positions(e.position);
        for (var i = 0; i < _ids.length; i++) {
          dispatch(
            PointerMoveEvent(
              timeStamp: e.timeStamp,
              pointer: _ids[i],
              device: 9000 + i,
              kind: PointerDeviceKind.touch,
              position: next[i],
              delta: next[i] - _last[i],
              buttons: kPrimaryButton,
              viewId: e.viewId,
            ),
          );
        }
        _last = next;
        fingers.value = next;
        return true;
      }
      if (e is PointerUpEvent || e is PointerCancelEvent) {
        for (var i = 0; i < _ids.length; i++) {
          dispatch(
            e is PointerUpEvent
                ? PointerUpEvent(
                    timeStamp: e.timeStamp,
                    pointer: _ids[i],
                    device: 9000 + i,
                    kind: PointerDeviceKind.touch,
                    position: _last[i],
                    viewId: e.viewId,
                  )
                : PointerCancelEvent(
                    timeStamp: e.timeStamp,
                    pointer: _ids[i],
                    device: 9000 + i,
                    kind: PointerDeviceKind.touch,
                    position: _last[i],
                    viewId: e.viewId,
                  ),
          );
        }
        _mouse = null;
        fingers.value = const [];
        return true;
      }
    }

    if (e is PointerDownEvent && (isTouchArea?.call(e.position) ?? false)) {
      // 手机没有右键、中键：直接忽略
      if (e.buttons != kPrimaryButton) return true;
      final keys = HardwareKeyboard.instance;
      _gesture = keys.isControlPressed
          ? _Gesture.pinch
          : keys.isShiftPressed
          ? _Gesture.pan
          : _Gesture.one;
      _start = e.position;
      _mouse = e.pointer;
      _last = _positions(e.position);
      _ids = [for (final _ in _last) _nextId++];
      for (var i = 0; i < _ids.length; i++) {
        dispatch(
          PointerDownEvent(
            timeStamp: e.timeStamp,
            pointer: _ids[i],
            device: 9000 + i,
            kind: PointerDeviceKind.touch,
            position: _last[i],
            buttons: kPrimaryButton,
            viewId: e.viewId,
          ),
        );
      }
      fingers.value = _last;
      return true;
    }
    return false;
  }
}

/// 盖在模拟屏幕上：鼠标（悬停、点击）碰不到 App，只有假手指能碰到。滚轮照常放行。
/// 这样 App 里不会出现"鼠标悬停"效果（手机上没有）。
class _MouseShield extends SingleChildRenderObjectWidget {
  const _MouseShield({required this.active, super.child});

  final bool active;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderMouseShield(active);

  @override
  void updateRenderObject(BuildContext context, _RenderMouseShield renderObject) => renderObject.active = active;
}

class _RenderMouseShield extends RenderProxyBox {
  _RenderMouseShield(this.active);

  bool active;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final e = SimBinding.currentEvent;
    final fromFinger = e != null && e.kind != PointerDeviceKind.mouse;
    final isWheel = e is PointerSignalEvent;
    if (active && !fromFinger && !isWheel && size.contains(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return super.hitTest(result, position: position);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 模拟器界面
// ═══════════════════════════════════════════════════════════════════════════

class SimulatorApp extends StatefulWidget {
  const SimulatorApp({super.key, this.initialDevice = 0, this.autoToken = true, this.app});

  final int initialDevice;

  /// 第一次打开、App 里还没填令牌时，从本机遥控器的配置文件里读（令牌只在本机内部传，不显示出来）
  final bool autoToken;

  /// 要模拟的 App（测试时可以换成别的）
  final Widget? app;

  @override
  State<SimulatorApp> createState() => SimulatorAppState();
}

class SimulatorAppState extends State<SimulatorApp> {
  late int _deviceIndex = widget.initialDevice;
  bool _landscape = false;
  bool _showFingers = true;
  bool _keyboardUp = false;
  bool _floatingKeyboard = false; // iPad 的小键盘（浮动键盘）
  int _appGeneration = 0; // 改了这个数，App 就从头打开
  String? _note;
  final _screenKey = GlobalKey();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  SimDevice get device => devices[_deviceIndex];
  bool get landscape => _landscape;
  bool get keyboardUp => _keyboardUp;
  bool get floatingKeyboard => _floatingKeyboard && device.tablet;

  @override
  void initState() {
    super.initState();
    _landscape = device.isPc;
    _applyPlatform();
    DeviceShell.orientations.addListener(_onLockChanged);
    DeviceShell.immersive.addListener(_rebuild);
    Appearance.mode.addListener(_afterAppearance);
    FocusManager.instance.addListener(_onFocusChanged);
    final touch = SimBinding._instance?.touch;
    if (touch != null) {
      touch.isTouchArea = _isTouchArea;
      touch.screenScale = _screenScale;
    }
    if (widget.autoToken) _loadLocalToken();
  }

  @override
  void dispose() {
    DeviceShell.orientations.removeListener(_onLockChanged);
    DeviceShell.immersive.removeListener(_rebuild);
    Appearance.mode.removeListener(_afterAppearance);
    FocusManager.instance.removeListener(_onFocusChanged);
    if (kDebugMode) debugDefaultTargetPlatformOverride = null;
    super.dispose();
  }

  void _rebuild() => _later(() {});

  /// App 里的页面在打开 / 关掉的那一刻（正在搭界面）改了全屏、方向锁：这时不能马上刷新外面这一圈
  /// （Flutter 会报错，打包好的编辑器里之后点设备就切不过去了），等这一帧画完再刷新
  void _later(VoidCallback change) {
    if (!mounted) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks || phase == SchedulerPhase.midFrameMicrotasks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(change);
      });
    } else {
      setState(change);
    }
  }

  /// 换了深色 / 浅色：等 App 先换好配色，外面这一圈再跟着换
  void _afterAppearance() => WidgetsBinding.instance.addPostFrameCallback((_) => _rebuild());

  void _applyPlatform() {
    // 只有开发版（flutter run）能改；打包好的界面编辑器靠 StableConnectApp(platform:) 换主题
    if (kDebugMode) debugDefaultTargetPlatformOverride = device.platform;
  }

  // ── 方向 ────────────────────────────────────────────────────────────────

  bool _allowed(bool landscape) {
    final o = DeviceShell.orientations.value;
    if (o.isEmpty || !device.honorsLock) return true;
    return landscape
        ? o.contains(DeviceOrientation.landscapeLeft) || o.contains(DeviceOrientation.landscapeRight)
        : o.contains(DeviceOrientation.portraitUp) || o.contains(DeviceOrientation.portraitDown);
  }

  /// App 锁了方向：现在的方向不允许的话，像真手机一样自动转过去
  void _onLockChanged() => _later(() {
    // 等到真的刷新时再看现在的方向允不允许（中间可能又换了设备、又改了锁）
    if (device.rotatable && !_allowed(_landscape) && _allowed(!_landscape)) _landscape = !_landscape;
  });

  void rotate() {
    if (!device.rotatable || !_allowed(!_landscape)) return;
    setState(() => _landscape = !_landscape);
  }

  void selectDevice(int index) {
    setState(() {
      _deviceIndex = index;
      _landscape = device.isPc ? true : (_allowed(false) ? false : true);
      _applyPlatform();
      _appGeneration++; // 换设备 = 换一台机器重新打开 App
    });
  }

  // ── 软键盘：有输入框获得焦点时弹出 ───────────────────────────────────────

  void _onFocusChanged() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    final editing = ctx != null && ctx.findAncestorStateOfType<EditableTextState>() != null;
    if (editing != _keyboardUp && mounted) {
      // 焦点变化可能发生在 build 过程中，下一帧再更新
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _keyboardUp = editing);
      });
    }
  }

  void _hideKeyboard() => FocusManager.instance.primaryFocus?.unfocus();

  // ── 鼠标 → 手指需要的信息 ────────────────────────────────────────────────

  RenderBox? get _screenBox => _screenKey.currentContext?.findRenderObject() as RenderBox?;

  bool _isTouchArea(Offset global) {
    final box = _screenBox;
    if (!device.touch || box == null || !box.attached) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(global));
  }

  double _screenScale() {
    final box = _screenBox;
    if (box == null || !box.attached || box.size.width == 0) return 1;
    return (box.localToGlobal(Offset(box.size.width, 0)) - box.localToGlobal(Offset.zero)).dx / box.size.width;
  }

  // ── 令牌 ────────────────────────────────────────────────────────────────

  /// App 里还没有令牌时，从本机遥控器的 data\config.json 读出来存进 App 的设置（Windows 凭据管理器）
  Future<void> _loadLocalToken({bool force = false}) async {
    try {
      final current = await SettingsStore.load();
      // 从托盘"打开界面编辑器"打开时，遥控器会告诉我们它的配置文件在哪：以它为准
      final fromTray = Platform.environment['SC_REMOTE_CONFIG'];
      final trayFile = fromTray != null && File(fromTray).existsSync() ? File(fromTray) : null;
      if (current.token.isNotEmpty && !force && trayFile == null) return;
      final file = trayFile ?? _findServerConfig();
      if (file == null) {
        _say('没找到本机遥控器的配置文件，请在 App 设置里手动填令牌');
        return;
      }
      final cfg = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final token = cfg['Token'] as String? ?? '';
      if (token.isEmpty) return;
      final port = (cfg['Port'] as num?)?.toInt() ?? current.port;
      if (token == current.token && port == current.port && !force) return; // 已经是对的
      await SettingsStore.save(
        ConnectionSettings(
          host: current.host.isNotEmpty ? current.host : ConnectionSettings.defaults.host,
          port: port,
          token: token,
        ),
      );
      _say('已从本机遥控器读取连接设置');
      if (mounted) setState(() => _appGeneration++);
    } catch (e) {
      _say('读取本机遥控器设置失败：$e');
    }
  }

  static File? _findServerConfig() {
    for (Directory? dir = Directory.current; dir != null; dir = dir.parent) {
      // 装好的遥控器（tools\install-remote.ps1）优先
      final installed = File('${dir.path}/publish/remote/data/config.json');
      if (installed.existsSync()) return installed;
      final bin = Directory('${dir.path}/src/StableConnect.Remote/bin');
      if (bin.existsSync()) {
        final found =
            bin
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.path.replaceAll('\\', '/').endsWith('/data/config.json'))
                .toList()
              ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
        if (found.isNotEmpty) return found.first;
      }
      if (dir.parent.path == dir.path) break;
    }
    return null;
  }

  void _say(String text) {
    if (mounted) setState(() => _note = text);
    Future.delayed(const Duration(seconds: 4), () {
      if (mounted && _note == text) setState(() => _note = null);
    });
  }

  // ── 界面 ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // 和 App 里一样算深色 / 浅色（App 在里面，外面这一圈先画，不能等 App 设好）
    final light = Appearance.isLight(WidgetsBinding.instance.platformDispatcher.platformBrightness);
    Neu.light = light;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Neu.strong,
          brightness: light ? Brightness.light : Brightness.dark,
          surface: Neu.bg,
        ),
        scaffoldBackgroundColor: Neu.bg,
        tooltipTheme: TooltipThemeData(
          decoration: BoxDecoration(color: Neu.p.raised, borderRadius: BorderRadius.circular(10)),
          textStyle: TextStyle(color: Neu.text, fontSize: 12),
        ),
      ),
      home: Scaffold(
        key: _scaffoldKey,
        backgroundColor: Neu.bg,
        // 左上角 ≡：发文件到手机
        drawer: Drawer(
          width: 380,
          backgroundColor: Neu.bg,
          shape: const RoundedRectangleBorder(borderRadius: BorderRadius.horizontal(right: Radius.circular(28))),
          child: NeuPage(
            child: SendToPhonePanel(
              loadApi: () async {
                final s = await SettingsStore.load();
                return s.isComplete ? s.toApi() : null;
              },
            ),
          ),
        ),
        body: NeuPage(
          child: Column(
            children: [
              _toolbar(),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                  child: Center(
                    child: FittedBox(fit: BoxFit.scaleDown, child: _deviceFrame(context)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 工具栏上的圆形图标按钮
  Widget _roundButton({Key? key, required String tip, required IconData icon, VoidCallback? onTap}) => Tooltip(
    message: tip,
    child: NeuButton(
      key: key,
      onTap: onTap,
      width: 42,
      height: 42,
      radius: 21,
      child: Center(child: Icon(icon, size: 20, color: onTap == null ? Neu.faint : Neu.strong)),
    ),
  );

  /// 工具栏上的文字按钮（selected = 一直按下去的样子）
  Widget _pillButton({required String text, required IconData icon, VoidCallback? onTap, bool selected = false}) =>
      NeuButton(
        onTap: onTap,
        selected: selected,
        height: 42,
        radius: 21,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: onTap == null ? Neu.faint : (selected ? Neu.strong : Neu.sub)),
            const SizedBox(width: 8),
            Text(
              text,
              style: TextStyle(fontSize: 13.5, color: onTap == null ? Neu.faint : (selected ? Neu.strong : Neu.text)),
            ),
          ],
        ),
      );

  Widget _toolbar() {
    final rotateAllowed = device.rotatable && _allowed(!_landscape);
    final locked = device.rotatable && !rotateAllowed;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
        child: Column(
          children: [
            LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth > 980;
                return Row(
                  children: [
                    _roundButton(
                      key: const ValueKey('send-menu'),
                      tip: '发文件到手机',
                      icon: Icons.menu_rounded,
                      onTap: () => _scaffoldKey.currentState?.openDrawer(),
                    ),
                    if (wide) ...[
                      const SizedBox(width: 16),
                      Text(
                        '界面编辑器',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Neu.text),
                      ),
                    ],
                    const SizedBox(width: 18),
                    SizedBox(
                      width: (box.maxWidth - 420).clamp(220.0, 128.0 * devices.length),
                      child: NeuSegmented<int>(
                        key: const ValueKey('device-choice'),
                        items: [for (var i = 0; i < devices.length; i++) (i, devices[i].name)],
                        value: _deviceIndex,
                        onChanged: selectDevice,
                      ),
                    ),
                    if (device.rotatable) ...[
                      const SizedBox(width: 14),
                      Tooltip(
                        message: locked ? 'App 锁定了方向' : '旋转',
                        child: _pillButton(
                          text: _landscape ? '横屏' : '竖屏',
                          icon: locked ? Icons.screen_lock_rotation_rounded : Icons.screen_rotation_rounded,
                          onTap: rotateAllowed ? rotate : null,
                        ),
                      ),
                    ],
                    if (device.tablet) ...[
                      const SizedBox(width: 12),
                      Tooltip(
                        message: 'iPad 软键盘切成小键盘（浮动键盘）的样子',
                        child: _pillButton(
                          text: '小键盘',
                          icon: Icons.keyboard_alt_outlined,
                          selected: _floatingKeyboard,
                          onTap: () => setState(() => _floatingKeyboard = !_floatingKeyboard),
                        ),
                      ),
                    ],
                    if (device.touch) ...[
                      const SizedBox(width: 12),
                      _pillButton(
                        text: '显示手指',
                        icon: Icons.touch_app_outlined,
                        selected: _showFingers,
                        onTap: () => setState(() => _showFingers = !_showFingers),
                      ),
                    ],
                    const Spacer(),
                    _roundButton(
                      tip: 'App 从头打开',
                      icon: Icons.restart_alt_rounded,
                      onTap: () => setState(() => _appGeneration++),
                    ),
                    const SizedBox(width: 12),
                    _roundButton(
                      tip: '重新读取本机遥控器的令牌',
                      icon: Icons.key_rounded,
                      onTap: () => _loadLocalToken(force: true),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            Text(
              _note ?? (device.touch ? '拖动 = 手指 · Ctrl+拖 = 两指张合 · Shift+拖 = 两指滑动' : '鼠标就是鼠标'),
              style: TextStyle(color: Neu.faint, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  /// 现在 App 看到的屏幕信息
  MediaQueryData simulatedMediaQuery(MediaQueryData base) {
    final d = device;
    final size = _landscape ? d.size.flipped : d.size;
    final safe = _landscape ? d.landscapePadding : d.portraitPadding;
    // 小键盘浮在屏幕上，不占底部：App 看到的键盘高度是 0（iPad 上就是这样报的）
    final kb = _keyboardUp && !floatingKeyboard ? (_landscape ? d.keyboard.$2 : d.keyboard.$1) : 0.0;
    return base.copyWith(
      size: size,
      devicePixelRatio: d.dpr,
      // 键盘弹出后，底部安全区被键盘盖住（iOS 就是这样报的）
      padding: safe.copyWith(bottom: max(0, safe.bottom - kb)),
      viewPadding: safe,
      viewInsets: EdgeInsets.only(bottom: kb),
    );
  }

  Widget _deviceFrame(BuildContext context) {
    final d = device;
    final mq = simulatedMediaQuery(MediaQuery.of(context));
    final size = mq.size;
    final immersive = DeviceShell.immersive.value;

    final app = KeyedSubtree(
      key: ValueKey('app-$_appGeneration'),
      child: widget.app ?? StableConnectApp(platform: d.platform),
    );

    final screen = SizedBox(
      key: _screenKey,
      width: size.width,
      height: size.height,
      child: MediaQuery(
        data: mq,
        child: _MouseShield(
          active: d.touch,
          child: MouseRegion(
            cursor: d.touch ? SystemMouseCursors.precise : MouseCursor.defer,
            child: Stack(
              fit: StackFit.expand,
              children: [
                app,
                if (d.touch && !immersive) _StatusBar(device: d, landscape: _landscape),
                if (d.island) _Island(landscape: _landscape),
                if (d.touch) _HomeIndicator(landscape: _landscape, dim: immersive),
                if (_keyboardUp && floatingKeyboard)
                  Positioned(
                    left: (size.width - 320) / 2,
                    width: 320,
                    bottom: 90,
                    height: 250,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: _FakeKeyboard(onHide: _hideKeyboard, wide: false),
                    ),
                  )
                else if (_keyboardUp && d.keyboard.$1 > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: mq.viewInsets.bottom,
                    child: _FakeKeyboard(onHide: _hideKeyboard, wide: size.width > 600),
                  ),
                if (_showFingers && d.touch) const _FingerDots(),
              ],
            ),
          ),
        ),
      ),
    );

    return Container(
      padding: EdgeInsets.all(d.bezel),
      decoration: BoxDecoration(
        color: d.isPc ? const Color(0xFF3A3C41) : const Color(0xFF0E0E10),
        borderRadius: BorderRadius.circular(d.corner + d.bezel),
        // 和 App 里的按钮一样的光影：左上一点亮、右下一片影子，整台设备像放在桌面上
        boxShadow: [
          BoxShadow(color: Neu.p.highlight, offset: const Offset(-10, -10), blurRadius: 26),
          BoxShadow(
            color: Neu.light ? const Color(0x66000000) : Colors.black87,
            offset: const Offset(14, 18),
            blurRadius: 36,
          ),
        ],
        border: Border.all(color: const Color(0xFF4A4C52), width: d.isPc ? 1 : 1.5),
      ),
      child: ClipRRect(borderRadius: BorderRadius.circular(d.corner), child: screen),
    );
  }
}

// ── 屏幕上的装饰：状态栏、灵动岛、底部横条、假键盘、手指圆点 ─────────────────

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.device, required this.landscape});

  final SimDevice device;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    // iPhone 横屏时不显示状态栏
    if (device.island && landscape) return const SizedBox.shrink();
    final h = device.portraitPadding.top;
    // 浅色时用黑字（和真 iPhone 一样跟着 App 的颜色），深色时白字
    final ink = Neu.light ? const Color(0xFF1C1C1E) : Colors.white;
    final style = TextStyle(
      color: ink,
      fontSize: 15,
      fontWeight: FontWeight.w600,
      shadows: Neu.light ? null : const [Shadow(color: Colors.black87, blurRadius: 3)],
    );
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: h,
      child: IgnorePointer(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: device.island ? 34 : 20),
          child: Row(
            children: [
              Text('9:41', style: style),
              const Spacer(),
              Icon(Icons.signal_cellular_alt, size: 16, color: ink, shadows: style.shadows),
              const SizedBox(width: 5),
              Icon(Icons.wifi, size: 16, color: ink, shadows: style.shadows),
              const SizedBox(width: 5),
              Icon(Icons.battery_full, size: 18, color: ink, shadows: style.shadows),
            ],
          ),
        ),
      ),
    );
  }
}

class _Island extends StatelessWidget {
  const _Island({required this.landscape});

  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final pill = Container(
      width: landscape ? 37 : 126,
      height: landscape ? 126 : 37,
      decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(19)),
    );
    return IgnorePointer(
      child: landscape
          ? Align(
              alignment: Alignment.centerLeft,
              child: Padding(padding: const EdgeInsets.only(left: 11), child: pill),
            )
          : Align(
              alignment: Alignment.topCenter,
              child: Padding(padding: const EdgeInsets.only(top: 11), child: pill),
            ),
    );
  }
}

class _HomeIndicator extends StatelessWidget {
  const _HomeIndicator({required this.landscape, required this.dim});

  final bool landscape, dim;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Container(
            width: landscape ? 200 : 134,
            height: 5,
            decoration: BoxDecoration(
              color: (Neu.light ? Colors.black : Colors.white).withValues(alpha: dim ? 0.25 : 0.7),
              borderRadius: BorderRadius.circular(3),
              boxShadow: Neu.light ? null : const [BoxShadow(color: Colors.black45, blurRadius: 2)],
            ),
          ),
        ),
      ),
    );
  }
}

/// 假的软键盘：只占位置、让 App 看到"键盘弹出来了"。打字直接用电脑键盘。
class _FakeKeyboard extends StatelessWidget {
  const _FakeKeyboard({required this.onHide, required this.wide});

  final VoidCallback onHide;
  final bool wide;

  static const _rows = ['QWERTYUIOP', 'ASDFGHJKL', 'ZXCVBNM'];

  @override
  Widget build(BuildContext context) {
    Widget key(String label, {int flex = 2}) => Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(color: const Color(0xFF6B6B6F), borderRadius: BorderRadius.circular(6)),
          child: Text(label, style: const TextStyle(color: Colors.white, fontSize: 16)),
        ),
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {}, // 点在键盘上不会穿透到下面的 App
      child: Container(
        color: const Color(0xFF2C2C2E),
        padding: EdgeInsets.fromLTRB(wide ? 60 : 3, 6, wide ? 60 : 3, 26),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '模拟键盘：直接用电脑键盘打字',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  GestureDetector(
                    onTap: onHide,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 8),
                      child: Icon(Icons.keyboard_hide, color: Colors.white70, size: 22),
                    ),
                  ),
                ],
              ),
            ),
            for (final row in _rows) Expanded(child: Row(children: [for (final c in row.split('')) key(c)])),
            Expanded(child: Row(children: [key('123', flex: 3), key('空格', flex: 12), key('换行', flex: 5)])),
          ],
        ),
      ),
    );
  }
}

class _FingerDots extends StatelessWidget {
  const _FingerDots();

  @override
  Widget build(BuildContext context) {
    final notifier = SimBinding._instance?.touch.fingers;
    if (notifier == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: ValueListenableBuilder<List<Offset>>(
        valueListenable: notifier,
        builder: (context, fingers, _) {
          // 手指位置是窗口坐标，换算成屏幕里的坐标（屏幕可能被缩小显示）
          final box = context.findRenderObject() as RenderBox?;
          return CustomPaint(
            size: Size.infinite,
            painter: _DotsPainter([
              if (box != null && box.attached)
                for (final f in fingers) box.globalToLocal(f),
            ]),
          );
        },
      ),
    );
  }
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.points);

  final List<Offset> points;

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = Colors.white.withValues(alpha: 0.35);
    final ring = Paint()
      ..color = Colors.black.withValues(alpha: 0.5)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    for (final p in points) {
      canvas.drawCircle(p, 18, fill);
      canvas.drawCircle(p, 18, ring);
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => !listEquals(old.points, points);
}
