import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 操作方式
enum InputMode {
  /// 直接触控：手指点哪里就是哪里，拖动、双指缩放、长按右键都由 Windows 当成触摸屏处理（平板体验）
  touch,

  /// 鼠标：手机屏幕当触控板用，手指滑动移动光标
  mouse,
}

/// 一套分辨率方案。统一用"横着放"的样子保存（长边 × 短边），竖屏时两边对调
class Resolution {
  const Resolution(int a, int b, {this.label})
      : long = a > b ? a : b,
        short = a > b ? b : a;

  final int long;
  final int short;
  final String? label;

  (int, int) sized({required bool portrait}) => portrait ? (short, long) : (long, short);

  String get text => '$long×$short';

  @override
  bool operator ==(Object other) => other is Resolution && other.long == long && other.short == short;

  @override
  int get hashCode => Object.hash(long, short);
}

/// 预设方案
const presetResolutions = [
  Resolution(1280, 720, label: '720p'),
  Resolution(1600, 900, label: '900p'),
  Resolution(1920, 1080, label: '1080p'),
  Resolution(2560, 1440, label: '2K'),
  Resolution(3840, 2160, label: '4K'),
  Resolution(1280, 800, label: '16:10'),
  Resolution(1920, 1200, label: '16:10'),
  Resolution(2560, 1600, label: '16:10'),
];

/// 允许的分辨率范围（和电脑端一致）
const minSide = 320, maxSide = 7680;

/// 实时画面的设置，存在手机上，下次打开还是这样
class LivePrefs {
  LivePrefs({
    this.virtualScreen = true,
    this.resolution = const Resolution(1920, 1080),
    this.portrait = false,
    this.followPhone = true,
    this.inputMode = InputMode.touch,
    this.quality = '标准',
    this.customs = const [],
    this.virtualScale = 0,
    this.mainSize,
    this.mainScale = 0,
    this.virtualOnly = true,
    this.localPointer = false,
  });

  /// true = 看虚拟屏幕（分辨率可调）；false = 看电脑主屏
  bool virtualScreen;
  Resolution resolution;

  /// 手动选的方向（followPhone 关掉时用）
  bool portrait;

  /// 跟随手机方向：手机横过来，电脑的虚拟屏幕也变成横的
  bool followPhone;
  InputMode inputMode;
  String quality;

  /// 用户输入过的自定义分辨率（最多记 5 个）
  List<Resolution> customs;

  /// 虚拟屏幕的 Windows 缩放（百分比）。0 = 自动（Windows 推荐值）
  int virtualScale;

  /// 看电脑主屏时临时换成的分辨率（宽, 高）。null = 保持原样
  (int, int)? mainSize;

  /// 看电脑主屏时临时换成的缩放（百分比）。0 = 保持原样
  int mainScale;

  /// 只用虚拟屏：看虚拟屏幕时暂时关掉电脑的其他显示器，所有窗口都挪到虚拟屏幕上
  bool virtualOnly;

  /// 鼠标模式下用"模拟指针"：指针画在手机上，手指一动马上跟着走（不用等电脑的画面传回来），
  /// 点击、拖动、滚动时电脑的鼠标先跳到指针的位置再操作
  bool localPointer;

  static const _storage = FlutterSecureStorage();
  static const _key = 'live_prefs';

  static Future<LivePrefs> load() async {
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return LivePrefs();
      final m = jsonDecode(raw) as Map<String, dynamic>;
      Resolution res(List<dynamic> v) => Resolution(v[0] as int, v[1] as int);
      return LivePrefs(
        virtualScreen: m['virtual'] as bool? ?? true,
        resolution: m['res'] is List ? res(m['res'] as List) : const Resolution(1920, 1080),
        portrait: m['portrait'] as bool? ?? false,
        followPhone: m['follow'] as bool? ?? true,
        inputMode: m['input'] == 'mouse' ? InputMode.mouse : InputMode.touch,
        quality: m['quality'] as String? ?? '标准',
        customs: [for (final c in (m['customs'] as List? ?? [])) res(c as List)],
        virtualScale: m['vscale'] as int? ?? 0,
        mainSize: m['msize'] is List ? ((m['msize'] as List)[0] as int, (m['msize'] as List)[1] as int) : null,
        mainScale: m['mscale'] as int? ?? 0,
        virtualOnly: m['solo'] as bool? ?? true,
        localPointer: m['lptr'] as bool? ?? false,
      );
    } catch (_) {
      return LivePrefs();
    }
  }

  Future<void> save() => _storage.write(
        key: _key,
        value: jsonEncode({
          'virtual': virtualScreen,
          'res': [resolution.long, resolution.short],
          'portrait': portrait,
          'follow': followPhone,
          'input': inputMode.name,
          'quality': quality,
          'customs': [for (final c in customs) [c.long, c.short]],
          'vscale': virtualScale,
          if (mainSize != null) 'msize': [mainSize!.$1, mainSize!.$2],
          'mscale': mainScale,
          'solo': virtualOnly,
          'lptr': localPointer,
        }),
      );

  void addCustom(Resolution r) {
    customs = [r, ...customs.where((c) => c != r)].take(5).toList();
  }

  /// 本次要用的电脑分辨率（宽, 高）
  (int, int) targetSize({required bool phoneIsPortrait}) =>
      resolution.sized(portrait: followPhone ? phoneIsPortrait : portrait);

  static bool validSide(int v) => v >= minSide && v <= maxSide;

  static int clampSide(int v) => max(minSide, min(maxSide, v));
}
