import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api.dart';

/// 操作方式
enum InputMode {
  /// 直接触控：手指点哪里就是哪里，拖动、双指缩放、长按右键都由 Windows 当成触摸屏处理（平板体验）
  touch,

  /// 鼠标：手机屏幕当触控板用，手指滑动移动光标
  mouse,
}

/// 一套分辨率方案。统一用"横着放"的样子保存（长边 × 短边），竖屏时两边对调
class Resolution {
  const Resolution(int a, int b, {this.label, this.scale}) : long = a > b ? a : b, short = a > b ? b : a;

  final int long;
  final int short;
  final String? label;

  /// 自己保存的方案可以带一个缩放（百分比）；选这个方案时缩放也跟着换。null = 不改缩放
  final int? scale;

  /// 方案按钮上显示的字
  String get title => [?label, text, if (scale != null) '$scale%'].join(' ');

  List<Object> toJson() => [long, short, if (label != null || scale != null) label ?? '', ?scale];

  static Resolution? fromJson(Object? v) {
    if (v is! List || v.length < 2 || v[0] is! int || v[1] is! int) return null;
    final label = v.length > 2 && v[2] is String && (v[2] as String).isNotEmpty ? v[2] as String : null;
    final scale = v.length > 3 && v[3] is int ? v[3] as int : null;
    return Resolution(v[0] as int, v[1] as int, label: label, scale: scale);
  }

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

/// 分辨率的简称（工具栏左上角用）：720p / 1080p / 2K / 4K，16:10 的按短边叫 1200p 这样；
/// 不是预设里的大小就写 宽×高
String resolutionShort(int w, int h) {
  final r = Resolution(w, h);
  for (final p in presetResolutions) {
    if (p == r) return p.label == '16:10' ? '${r.short}p' : p.label!;
  }
  return '$w×$h';
}

/// 允许的分辨率范围（和电脑端一致）
const minSide = 320, maxSide = 7680;

/// 实时画面的设置。存在手机上，同时存一份在电脑上（和主页布局一样），
/// 所以在电脑上的界面编辑器里改，手机下次打开实时画面也会用上
class LivePrefs {
  LivePrefs({
    this.virtualScreen = true,
    this.resolution = const Resolution(1920, 1080),
    this.portrait = false,
    this.followPhone = true,
    this.inputMode = InputMode.touch,
    this.quality = '自动',
    this.fps = 0,
    this.customs = const [],
    this.virtualScale = 0,
    this.mainSize,
    this.mainScale = 0,
    this.localPointer = false,
    this.pointerSpeed = 1.0,
    this.scrollSpeed = 1.0,
    this.scrollStrip = true,
    this.resumeLive = true,
    this.showNet = true,
    bool? homeBar,
    this.homeBarNear = true,
    this.homeBarLength = 1.0,
    this.homeBarThick = homeBarThickDefault,
    this.homeBarLift = 0,
    this.homeBarClear = 0,
    this.homeBarPull = homeBarPullDefault,
    this.homeBarTaskbar = true,
    this.rememberRate = true,
    this.pcAudio = true,
    this.mic = false,
    this.pcMute = false,
    this.muteAll = false,
    this.pauseBg = false,
    this.rawSound = false,
    List<String>? barOrder,
    Set<String>? barOff,
    this.barRes = true,
    this.netWhenCollapsed = false,
    this.codec = 'h264',
    this.fastRecover = false,
    this.fec = 0,
    this.stripInvert = false,
    this.stripLeft = false,
    this.stripPos = 0.5,
    this.stripSize = 1.0,
    this.pointerSize = 1.0,
    this.handleX = handleHomeX,
    this.handleY = handleHomeY,
    this.handleSize = 1.0,
    this.barSize = 1.0,
    this.handleAutoHide = false,
    this.handleHideSecs = 5,
    this.bgKeep = 300,
    this.bgAudio = true,
    this.bgSilent = true,
    this.kbButton = false,
    this.kbX = 1.0,
    this.kbY = 0.8,
    this.kbSize = 1.0,
    this.keyBarSize = 1.0,
    this.kbBarNoClose = true,
    this.holdDrag = true,
    this.holdMs = 500,
    Set<String>? hiddenPresets,
  }) : homeBar = homeBar ?? defaultTargetPlatform != TargetPlatform.windows,
       hiddenPresets = hiddenPresets ?? {},
       barOrder = barOrder ?? [...barItems.keys],
       barOff = barOff ?? {...defaultBarOff};

  /// true = 看虚拟屏幕（分辨率可调）；false = 看电脑主屏
  bool virtualScreen;
  Resolution resolution;

  /// 手动选的方向（followPhone 关掉时用）
  bool portrait;

  /// 跟随手机方向：手机横过来，电脑的虚拟屏幕也变成横的
  bool followPhone;
  InputMode inputMode;
  String quality;

  /// 帧率：0 = 自动（网快 60 帧，网慢自动降帧率时一起降到 30 / 20 / 15）；
  /// 其他 = 一直按这个帧数（网慢时只降清晰度，帧数不变）
  int fps;

  /// 用户输入过的自定义分辨率（最多记 5 个）
  List<Resolution> customs;

  /// 虚拟屏幕的 Windows 缩放（百分比）。0 = 自动（Windows 推荐值）
  int virtualScale;

  /// 看电脑主屏时临时换成的分辨率（宽, 高）。null = 保持原样
  (int, int)? mainSize;

  /// 看电脑主屏时临时换成的缩放（百分比）。0 = 保持原样
  int mainScale;

  /// 鼠标模式下用"模拟指针"：指针画在手机上，手指一动马上跟着走（不用等电脑的画面传回来），
  /// 点击、拖动、滚动时电脑的鼠标先跳到指针的位置再操作
  bool localPointer;

  /// 鼠标模式的灵敏度倍数：指针移动、滚动（1 = 默认）
  double pointerSpeed;
  double scrollSpeed;

  /// 鼠标模式右边显示一个滚动条（按住上下拖就能滚动）
  bool scrollStrip;

  /// 记住实时画面：上次关 App 时停在实时画面，下次打开直接进去
  bool resumeLive;

  /// 实时画面上显示连接情况（工具栏第二行、收起后左上角的小标签）
  bool showNet;

  /// 按线路记住画质：电脑记下每条线路（局域网、直连、中转）上次稳定在哪一档，下次从那一档开始，
  /// 不用每次从最高画质往下试（差网络下开头那几秒不卡）
  bool rememberRate;

  /// 喇叭：电脑正在放的声音也在手机上放（多用约 0.1 Mbps）。按钮藏起来也记着开没开
  bool pcAudio;

  /// 麦克风：手机录的声音传到电脑，电脑上当麦克风用（多用约 0.1 Mbps）。按钮藏起来也记着开没开
  bool mic;

  /// 手机放电脑声音（喇叭开着）时，电脑自己静音；关掉喇叭或退出实时画面后恢复
  bool pcMute;

  /// 静音被控端：喇叭开没开，电脑自己都不出声；退出实时画面后恢复
  bool muteAll;

  /// 自动暂停背景音乐：进实时画面时暂停电脑上在放的 YouTube、音乐，完全退出后接着放
  bool pauseBg;

  /// 画面底部的胶囊条（左右滑切换程序，上滑打开任务视图）。电脑上用不着，默认不显示
  bool homeBar;

  /// 手指靠近胶囊条才显示
  bool homeBarNear;

  /// 胶囊条的长短（倍数）、粗细（点）、比最低处高多少（点）
  double homeBarLength, homeBarThick, homeBarLift;
  static const homeBarLengthMin = 0.5, homeBarLengthMax = 2.0;
  static const homeBarThickMin = 3.0, homeBarThickMax = 16.0, homeBarThickDefault = 5.0;
  static const homeBarLiftMax = 60.0;

  /// 胶囊条的透明度（0 = 不透明）
  double homeBarClear;
  static const homeBarClearMax = 0.9;

  /// 胶囊条左右拖多远（点）才换程序
  double homeBarPull;
  static const homeBarPullMin = 20.0, homeBarPullMax = 150.0, homeBarPullDefault = 40.0;

  /// 胶囊条往上滑一点先出任务栏，再往上拉才是任务视图；关掉就直接打开任务视图
  bool homeBarTaskbar;

  /// 原声播放：喇叭开着时也不用系统的"通话"模式，电脑声音不会忽大忽小；手机不再消回声、降噪
  bool rawSound;

  /// 顶部工具栏里按钮的顺序（全部按钮，藏起来的也在）；关闭、分辨率（可以关掉）、收起总在两头
  List<String> barOrder;

  /// 顶部工具栏里藏起来的按钮
  Set<String> barOff;

  /// 顶部工具栏最左边（关闭按钮右边）显示现在的分辨率，点一下换方案。位置固定，不参与排序
  bool barRes;

  /// 顶部工具栏能放的按钮和名字（这个顺序也是默认顺序）
  static const barItems = {
    'input': '触控 / 鼠标',
    'keyboard': '键盘',
    'shortcuts': '快捷键',
    'speaker': '喇叭',
    'mic': '麦克风',
    'pcvol': '电脑音量',
    'settings': '实时画面设置',
    'quality': '画质',
    'fps': '帧率',
    'reconnect': '重新连接',
  };

  /// 默认藏起来的（快捷键、电脑音量要自己在"顶部工具栏"里打开）
  static const defaultBarOff = {'reconnect', 'shortcuts', 'pcvol'};

  /// 不能藏的（藏了就打不开设置、改不回来了）
  static const barFixed = {'settings'};

  /// 顶部工具栏现在显示的按钮（按顺序）
  List<String> get bar => [
    for (final k in barOrder)
      if (!barOff.contains(k)) k,
  ];

  bool onBar(String item) => !barOff.contains(item);

  void setOnBar(String item, bool on) {
    if (barFixed.contains(item)) return;
    on ? barOff.remove(item) : barOff.add(item);
  }

  void resetBar() {
    barOrder = [...barItems.keys];
    barOff = {...defaultBarOff};
    barRes = true;
  }

  /// 存的顺序里去掉不认识的、补上新加的按钮
  static List<String> _fixOrder(Object? v) {
    final list = [
      if (v is List)
        for (final k in v)
          if (barItems.containsKey(k)) k as String,
    ];
    final seen = <String>{};
    final out = [
      for (final k in list)
        if (seen.add(k)) k,
    ];
    // 新加的按钮（以前存的顺序里没有）：插在默认顺序里它前一个按钮的后面，比如帧率跟在画质后面
    final all = barItems.keys.toList();
    for (final (i, k) in all.indexed) {
      if (seen.contains(k)) continue;
      final before = i == 0 ? -1 : out.indexOf(all[i - 1]);
      out.insert(before + 1, k);
      seen.add(k);
    }
    return out;
  }

  /// 存的"藏起来的按钮"；以前存设置时还没有的按钮按默认（默认藏的新按钮不会自己冒出来）
  static Set<String>? _readBarOff(Object? off, Object? order) {
    if (off is! List) return null;
    final known = order is List ? order.toSet() : const <Object?>{};
    return {
      for (final k in off)
        if (barItems.containsKey(k) && !barFixed.contains(k)) k as String,
      for (final k in defaultBarOff)
        if (!known.contains(k)) k,
    };
  }

  /// 收起工具栏（三个点）后左上角也显示网络信息小标签
  bool netWhenCollapsed;

  /// 视频格式：'h264'（兼容最好）或 'h265'（同样清晰省 30–40% 流量）
  String codec;

  /// 丢包后恢复更快：电脑每 1 秒发一个完整画面（默认 2 秒）。丢包把画面弄花后最多 1 秒就恢复；
  /// 流量不变，但同样流量下画面稍糊一点，所以默认关
  bool fastRecover;

  /// 纠错包：电脑多发百分之几的流量当"备用零件"，丢了包手机自己拼回来，不用等电脑重发。
  /// 0 = 关，-1 = 自动（电脑按丢包、延迟、线路、码率在 0 / 15 / 30 / 50% 之间随时调）
  int fec;
  static const fecAuto = -1;
  static const fecLevels = [fecAuto, 0, 15, 30];

  /// 滚动滑块：反过来滚；放在左边；上下位置（0 = 最上，1 = 最下）；大小倍数
  bool stripInvert;
  bool stripLeft;
  double stripPos;
  double stripSize;

  /// 模拟指针的大小倍数
  double pointerSize;

  /// 工具栏收起后"三个点"按钮的位置（0–1：左→右、上→下，按整块屏幕算，见 handleSpot），默认右上角
  double handleX, handleY;

  /// 默认（重置后）的位置：右上角往下一点。贴着最上沿的话，一拖就拉出苹果的控制中心，拖不动它
  static const handleHomeX = 1.0, handleHomeY = 0.1;

  bool get handleAtHome => handleX == handleHomeX && handleY == handleHomeY;

  void resetHandle() {
    handleX = handleHomeX;
    handleY = handleHomeY;
  }

  /// "三个点"的大小倍数
  double handleSize;

  /// 顶部工具栏的大小倍数（图标、文字一起缩放，始终贴着屏幕顶部）
  double barSize;

  /// 一段时间不操作（不点、不移动鼠标）"三个点"自动淡出，一碰屏幕又出来
  bool handleAutoHide;

  /// 不操作多少秒后淡出
  int handleHideSecs;

  /// 后台常驻：切到别的 App / 锁屏后保持连接多少秒（这段时间画面暂停不耗流量，回来不用重连）。
  /// 0 = 马上断开，-1 = 一直保持。在 App 设置里改
  int bgKeep;

  /// 切到后台（实时画面保持着）时声音还通不通。关 = 电脑先不发声音（省流量）、手机麦克风也停，回来接着用
  bool bgAudio;

  /// 后台无声常驻：一直放一段没有声音的声音，iPhone / iPad 才不会在切走约半分钟后把 App 挂起、断开连接
  bool bgSilent;
  static const bgKeepChoices = [0, 60, 300, 900, 1800, 3600, -1];

  static String bgKeepLabel(int seconds) => switch (seconds) {
    0 => '马上断开',
    -1 => '一直保持',
    < 3600 => '${seconds ~/ 60} 分钟',
    _ => '${seconds ~/ 3600} 小时',
  };

  /// 画面上一个可以拖动的键盘按钮，点一下打开 / 收起键盘
  bool kbButton;

  /// 键盘按钮的位置（0–1：左→右、上→下，在安全区里算）和大小倍数
  double kbX, kbY, kbSize;
  static const kbSizeMin = 0.3, kbSizeMax = 1.8;

  /// 键盘上方那一排按键的高度倍数（按键跟着一起变大变小）
  double keyBarSize;
  static const keyBarSizeMin = 0.3, keyBarSizeMax = 1.5;

  /// 画面上有键盘按钮时，键盘栏右边不再放"收起键盘"，只留展开 / 收起键盘栏的小三角（开关键盘用那个按钮）
  bool kbBarNoClose;

  /// 按住不动一会儿再移动 = 按着鼠标左键拖（拖窗口、选文字、拖文件、拖滑块）。触控、鼠标模式都能用
  bool holdDrag;

  /// 按住多久（毫秒）才算"按住"
  int holdMs;

  static const holdMsMin = 100, holdMsMax = 1500;

  /// 画质档位 → 码率上限（Mbps）。
  /// "自动"：按网速自己调（网差先变糊一点保证不卡），在家最高 20 Mbps，不在家最高 6 Mbps（电脑那边封顶，省流量）；
  /// 其他档：一直按这个码率发（网好时最清楚，网差会卡、会花，但不会变糊）
  static const qualities = {'自动': 20, '省流': 2, '流畅': 6, '标准': 12, '清晰': 20};

  /// 画质"自动"不在家时最高几 Mbps（和电脑端 StreamRate.AwayTopKbps 一致）
  static const autoAwayMbps = 6;

  bool get autoQuality => quality == '自动';

  /// 画质自动时，电脑现在的码率算哪一档（工具栏上显示这个名字）
  static String qualityTier(int kbps) {
    for (final e in qualities.entries.where((e) => e.key != '自动').toList()..sort((a, b) => b.value - a.value)) {
      if (kbps >= e.value * 1000) return e.key;
    }
    return '省流';
  }

  /// 能选的帧率
  static const fpsChoices = [0, 15, 20, 30, 45, 60];

  static const handleHideChoices = [3, 5, 10, 30];
  static const handleSizeMin = 0.3, handleSizeMax = 2.0;
  static const barSizeMin = 0.6, barSizeMax = 1.5;

  /// 不想看到的预设方案（"长×短"）
  Set<String> hiddenPresets;

  static const speedMin = 0.25, speedMax = 3.0;
  static const stripSizeMin = 0.6, stripSizeMax = 2.0;
  static const pointerSizeMin = 0.5, pointerSizeMax = 3.0;

  /// 能选的方案：本机 + 没删掉的预设 + 自己保存的（同样大小的以自己保存的为准）
  List<Resolution> schemes(Resolution phone) {
    final list = <Resolution>[Resolution(phone.long, phone.short, label: '本机')];
    for (final r in [
      ...presetResolutions.where((p) => !hiddenPresets.contains(p.text) && !customs.contains(p)),
      ...customs,
    ]) {
      if (!list.contains(r)) list.add(r);
    }
    return list;
  }

  /// 删掉一个方案：自己保存的直接删，预设的藏起来（可以恢复）
  void removeScheme(Resolution r) {
    if (customs.contains(r)) {
      customs = customs.where((c) => c != r).toList();
    } else {
      hiddenPresets = {...hiddenPresets, r.text};
    }
  }

  bool get hasHiddenPresets => hiddenPresets.isNotEmpty;

  void restorePresets() => hiddenPresets = {};

  /// 现在选的方案的简称：本机 / 1080p / 2K / 4K，别的写 宽×高（[w]、[h] 是现在实际的宽高，竖屏时宽小）
  String resolutionName(Resolution phone, int w, int h) => resolution == phone ? '本机' : resolutionShort(w, h);

  /// 选一个方案：分辨率换过去；方案带缩放的话缩放也换
  void selectScheme(Resolution r) {
    resolution = r;
    if (r.scale != null) virtualScale = r.scale!;
  }

  /// 电脑画面里要不要画鼠标指针：只有鼠标模式、而且不用模拟指针时才画。
  /// 用模拟指针时不画，免得手机上看到两个指针；触控时也不画——手指点哪就是哪，用不着箭头，
  /// 而且 Windows 要等收到几下触摸才把鼠标藏起来，画的话开头几下会看到一个箭头
  bool get showRemoteCursor => inputMode == InputMode.mouse && !localPointer;

  static const _storage = FlutterSecureStorage();
  static const _key = 'live_prefs';
  static const _lastKey = 'live_last';

  /// 读设置：有 api 时先问电脑要最新的（几秒内没回就用手机上存的）
  static Future<LivePrefs> load({RemoteApi? api}) async {
    if (api != null) {
      try {
        final m = await api.prefs('live');
        if (m != null) {
          final p = fromJson(m);
          await p._saveLocal();
          return p;
        }
      } catch (_) {
        // 连不上电脑就用手机上存的
      }
    }
    try {
      final raw = await _storage.read(key: _key);
      if (raw == null) return LivePrefs();
      return fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return LivePrefs();
    }
  }

  static double _speed(Object? v) => ((v as num?)?.toDouble() ?? 1.0).clamp(speedMin, speedMax);

  static LivePrefs fromJson(Map<String, dynamic> m) {
    Resolution res(List<dynamic> v) => Resolution.fromJson(v) ?? Resolution(v[0] as int, v[1] as int);
    double range(Object? v, double lo, double hi, double def) => ((v as num?)?.toDouble() ?? def).clamp(lo, hi);
    try {
      return LivePrefs(
        virtualScreen: m['virtual'] as bool? ?? true,
        resolution: m['res'] is List ? res(m['res'] as List) : const Resolution(1920, 1080),
        portrait: m['portrait'] as bool? ?? false,
        followPhone: m['follow'] as bool? ?? true,
        inputMode: m['input'] == 'mouse' ? InputMode.mouse : InputMode.touch,
        // 以前的"网差时自动降低清晰度"开关（aq）开着 = 现在的"自动"（只换一次：新存的设置里没有 aq）
        quality: m.containsKey('aq') && m['aq'] != false ? '自动' : m['quality'] as String? ?? '自动',
        fps: fpsChoices.contains(m['fps']) ? m['fps'] as int : 0,
        customs: [for (final c in (m['customs'] as List? ?? [])) ?Resolution.fromJson(c)],
        virtualScale: m['vscale'] as int? ?? 0,
        mainSize: m['msize'] is List ? ((m['msize'] as List)[0] as int, (m['msize'] as List)[1] as int) : null,
        mainScale: m['mscale'] as int? ?? 0,
        localPointer: m['lptr'] as bool? ?? false,
        pointerSpeed: _speed(m['pspd']),
        scrollSpeed: _speed(m['sspd']),
        scrollStrip: m['strip'] as bool? ?? true,
        resumeLive: m['resume'] as bool? ?? true,
        showNet: m['net'] as bool? ?? true,
        homeBar: m['homebar'] as bool?,
        homeBarNear: m['hbnear'] as bool? ?? true,
        homeBarLength: range(m['hblen'], homeBarLengthMin, homeBarLengthMax, 1.0),
        homeBarThick: range(m['hbthick'], homeBarThickMin, homeBarThickMax, homeBarThickDefault),
        homeBarLift: range(m['hblift'], 0, homeBarLiftMax, 0),
        homeBarClear: range(m['hbclear'], 0, homeBarClearMax, 0),
        homeBarPull: range(m['hbpull'], homeBarPullMin, homeBarPullMax, homeBarPullDefault),
        homeBarTaskbar: m['hbtask'] as bool? ?? true,
        rememberRate: m['rmem'] as bool? ?? true,
        pcAudio: m['audio'] as bool? ?? true,
        mic: m['mic'] as bool? ?? false,
        pcMute: m['pcmute'] as bool? ?? false,
        muteAll: m['muteall'] as bool? ?? false,
        pauseBg: m['pausebg'] as bool? ?? false,
        rawSound: m['rawsound'] as bool? ?? false,
        barOrder: _fixOrder(m['barOrder']),
        barOff: _readBarOff(m['barOff'], m['barOrder']),
        barRes: m['barRes'] as bool? ?? true,
        netWhenCollapsed: m['netf'] as bool? ?? false,
        codec: m['codec'] == 'h265' ? 'h265' : 'h264',
        fastRecover: m['kf'] as bool? ?? false,
        fec: fecLevels.contains(m['fec']) ? m['fec'] as int : 0,
        stripInvert: m['sinv'] as bool? ?? false,
        stripLeft: m['sleft'] as bool? ?? false,
        stripPos: range(m['spos'], 0, 1, 0.5),
        stripSize: range(m['ssize'], stripSizeMin, stripSizeMax, 1.0),
        pointerSize: range(m['ptsz'], pointerSizeMin, pointerSizeMax, 1.0),
        handleX: range(m['hx'], 0, 1, handleHomeX),
        handleY: range(m['hy'], 0, 1, handleHomeY),
        handleSize: range(m['hsz'], handleSizeMin, handleSizeMax, 1.0),
        barSize: range(m['bsz'], barSizeMin, barSizeMax, 1.0),
        handleAutoHide: m['hhide'] as bool? ?? false,
        handleHideSecs: handleHideChoices.contains(m['hsec']) ? m['hsec'] as int : 5,
        bgKeep: bgKeepChoices.contains(m['bgk']) ? m['bgk'] as int : 300,
        bgAudio: m['bga'] as bool? ?? true,
        bgSilent: m['bgs'] as bool? ?? true,
        kbButton: m['kbb'] as bool? ?? false,
        kbX: range(m['kbx'], 0, 1, 1.0),
        kbY: range(m['kby'], 0, 1, 0.8),
        kbSize: range(m['kbsz'], kbSizeMin, kbSizeMax, 1.0),
        keyBarSize: range(m['kbar'], keyBarSizeMin, keyBarSizeMax, 1.0),
        kbBarNoClose: m['kbnc'] as bool? ?? true,
        holdDrag: m['hdrag'] as bool? ?? true,
        holdMs: range(m['hms'], holdMsMin.toDouble(), holdMsMax.toDouble(), 500).round(),
        hiddenPresets: {
          for (final h in (m['hide'] as List? ?? []))
            if (h is String) h,
        },
      );
    } catch (_) {
      return LivePrefs();
    }
  }

  /// 保存：手机上存一份；有 api 时也存到电脑上（不等结果，连不上也没关系）
  Future<void> save({RemoteApi? api}) async {
    await _saveLocal();
    if (api != null) unawaited(api.savePrefs('live', toJson()).catchError((_) => ''));
  }

  Future<void> _saveLocal() => _storage.write(key: _key, value: jsonEncode(toJson()));

  /// 记下"现在在不在实时画面"，下次打开 App 时用
  // ── 实时画面里清掉的提示：同样的提示一天内不再显示（存在手机上） ──

  static const _mutedKey = 'live_muted_notices';
  static const muteFor = Duration(days: 1);
  static Map<String, int>? _muted; // 提示内容 → 清掉的时间（毫秒）

  static Future<Map<String, int>> _loadMuted() async {
    if (_muted != null) return _muted!;
    final m = <String, int>{};
    try {
      final raw = await _storage.read(key: _mutedKey);
      if (raw != null) {
        (jsonDecode(raw) as Map<String, dynamic>).forEach((k, v) => m[k] = (v as num).toInt());
      }
    } catch (_) {}
    return _muted ??= m;
  }

  /// 这条提示是不是一天内被清掉过
  static Future<bool> noticeMuted(String text) async {
    final at = (await _loadMuted())[text];
    return at != null && DateTime.now().millisecondsSinceEpoch - at < muteFor.inMilliseconds;
  }

  /// 清掉这条提示：一天内不再显示（顺便扔掉过期的记录）
  static Future<void> muteNotice(String text) async {
    final m = await _loadMuted();
    final now = DateTime.now().millisecondsSinceEpoch;
    m.removeWhere((_, at) => now - at >= muteFor.inMilliseconds);
    m[text] = now;
    try {
      await _storage.write(key: _mutedKey, value: jsonEncode(m));
    } catch (_) {}
  }

  static Future<void> markLive(bool live) async {
    try {
      await _storage.write(key: _lastKey, value: live ? '1' : '0');
    } catch (_) {}
  }

  static Future<bool> wasLive() async {
    try {
      return await _storage.read(key: _lastKey) == '1';
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic> toJson() => {
    'virtual': virtualScreen,
    'res': [resolution.long, resolution.short],
    'portrait': portrait,
    'follow': followPhone,
    'input': inputMode.name,
    'quality': quality,
    'fps': fps,
    'customs': [for (final c in customs) c.toJson()],
    'vscale': virtualScale,
    if (mainSize != null) 'msize': [mainSize!.$1, mainSize!.$2],
    'mscale': mainScale,
    'lptr': localPointer,
    'pspd': pointerSpeed,
    'sspd': scrollSpeed,
    'strip': scrollStrip,
    'resume': resumeLive,
    'net': showNet,
    'rmem': rememberRate,
    'audio': pcAudio,
    'mic': mic,
    'pcmute': pcMute,
    'muteall': muteAll,
    'pausebg': pauseBg,
    'rawsound': rawSound,
    'homebar': homeBar,
    'hbnear': homeBarNear,
    'hblen': homeBarLength,
    'hbthick': homeBarThick,
    'hblift': homeBarLift,
    'hbclear': homeBarClear,
    'hbpull': homeBarPull,
    'hbtask': homeBarTaskbar,
    'barOrder': barOrder,
    'barOff': [...barOff],
    'barRes': barRes,
    'netf': netWhenCollapsed,
    'codec': codec,
    'kf': fastRecover,
    'fec': fec,
    'sinv': stripInvert,
    'sleft': stripLeft,
    'spos': stripPos,
    'ssize': stripSize,
    'ptsz': pointerSize,
    'hx': handleX,
    'hy': handleY,
    'hsz': handleSize,
    'bsz': barSize,
    'hhide': handleAutoHide,
    'hsec': handleHideSecs,
    'bgk': bgKeep,
    'bga': bgAudio,
    'bgs': bgSilent,
    'kbb': kbButton,
    'kbx': kbX,
    'kby': kbY,
    'kbsz': kbSize,
    'kbar': keyBarSize,
    'kbnc': kbBarNoClose,
    'hdrag': holdDrag,
    'hms': holdMs,
    'hide': hiddenPresets.toList(),
  };

  /// 保存一个自己的方案（同样大小的会被替换），最多记 12 个
  void addCustom(Resolution r) {
    customs = [...customs.where((c) => c != r), r].reversed.take(12).toList().reversed.toList();
    hiddenPresets = {...hiddenPresets}..remove(r.text);
  }

  /// 本次要用的电脑分辨率（宽, 高）
  (int, int) targetSize({required bool phoneIsPortrait}) =>
      resolution.sized(portrait: followPhone ? phoneIsPortrait : portrait);

  static bool validSide(int v) => v >= minSide && v <= maxSide;

  static int clampSide(int v) => max(minSide, min(maxSide, v));
}
