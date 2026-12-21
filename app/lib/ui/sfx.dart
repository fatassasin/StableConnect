import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'step_loader.dart';
import 'win_sound.dart';

/// 界面音效和震动：按钮按下时轻轻一声（没有松开的回弹声）；滑条拖动时一格一响。
///
/// 声音文件在 assets/sounds/（由 design/make_sounds.py 合成）。
/// iPhone 上用"环境音"方式播放：侧边静音开关拨下时不响，也不会打断正在听的音乐。
/// 三个开关（按键声音、刻度声音、震动）在设置页里，存在手机上。
class Sfx {
  Sfx._();

  /// 按键声音
  static final keys = _Pref('sfxKeys');

  /// 滑条刻度声音
  static final ticks = _Pref('sfxTicks');

  /// 震动
  static final haptics = _Pref('sfxHaptics');

  /// 点击音：小木珠碰一下（assets/sounds/tap-wood.wav）
  static const _tapFile = 'tap-wood.wav';

  /// 自动测试里不放声音（没有声音插件）
  static bool enabled = !Platform.environment.containsKey('FLUTTER_TEST');

  static AudioPool? _tap;
  static final List<AudioPool?> _tick = List.filled(5, null);
  static Future<void>? _loading;
  static StepLoader? _loader;

  // 电脑上（界面编辑器）用 Windows 自带的放音，见 win_sound.dart
  static WinSound? _winTap, _winTapSoft;
  static final List<WinSound?> _winTick = List.filled(5, null);

  /// App 启动时调一次：读开关、提前把声音装好（第一次按就不会慢半拍）
  static Future<void> init() async {
    await Future.wait([keys.load(), ticks.load(), haptics.load()]);
    _load();
  }

  static Future<void> _load() => _loading ??= () async {
    if (!enabled) return;
    if (Platform.isWindows) {
      Future<WinSound?> win(String file, double volume) async {
        try {
          final data = await rootBundle.load('assets/sounds/$file');
          return WinSound.fromWav(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), volume: volume);
        } catch (_) {
          return null;
        }
      }

      _winTap = await win(_tapFile, 1);
      _winTapSoft = await win(_tapFile, 0.7);
      for (var i = 0; i < _winTick.length; i++) {
        _winTick[i] = await win('tick-fine-$i.wav', 0.9);
      }
      return;
    }
    final context = AudioContext(
      iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
      android: const AudioContextAndroid(
        usageType: AndroidUsageType.assistanceSonification,
        contentType: AndroidContentType.sonification,
        audioFocus: AndroidAudioFocus.none,
      ),
    );
    Future<AudioPool?> pool(String file, int max) async {
      try {
        return await AudioPool.create(source: AssetSource('sounds/$file'), maxPlayers: max, audioContext: context);
      } catch (_) {
        return null; // 这台设备放不了声音：就安安静静的
      }
    }

    // 每装一个声音，放音效的插件都会把手机的声音模式改成"只放环境音"。实时画面开着时不能装：
    // 录音和放电脑声音的模块要"边录边放"，被改掉就整个起不来（App 一打开就自动回到实时画面时正好撞上，
    // 之后麦克风一包都发不出去、电脑的声音也放不出来）。没装完的等离开实时画面再接着装
    _loader = StepLoader([
      () async => _tap = await pool(_tapFile, 3),
      for (var i = 0; i < _tick.length; i++) () async => _tick[i] = await pool('tick-fine-$i.wav', 2),
    ], paused: () => live && Platform.isIOS);
    await _loader!.run();
  }();

  /// 进实时画面、设声音模式之前调（先把 [live] 设成 true）：等正在装的那一个声音装完，之后就不会再有人改声音模式。
  /// 最多等 2 秒，装不完也不耽误看画面
  static Future<void> quiet() async => _loader?.idle.timeout(const Duration(seconds: 2), onTimeout: () {});

  /// 实时画面开着时（iPhone / iPad）不放界面音效，只震动。
  /// 放音效的插件每放完一声就把手机的"声音通道"关掉，会把正在放的电脑声音和麦克风一起掐断
  static bool live = false;

  static void _play(AudioPool? p, {double volume = 1}) {
    if (p == null || (live && Platform.isIOS)) return;
    unawaited(p.start(volume: volume).then((_) {}, onError: (_) {}));
  }

  /// 实时画面放电脑声音时把声音模式换成了"播放"，离开后换回"环境音"（静音开关拨下时界面音效不响）
  static Future<void> restoreSession() async {
    if (!Platform.isIOS) return;
    try {
      await AudioPlayer.global.setAudioContext(
        AudioContext(iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient)),
      );
    } catch (_) {}
    unawaited(_loader?.run()); // 进实时画面时没装完的声音：接着装
  }

  /// 按下（手指刚碰到）：轻轻一声
  static void press() {
    if (haptics.value) HapticFeedback.lightImpact();
    if (!enabled || !keys.value) return;
    if (Platform.isWindows) return _winTap?.play();
    _play(_tap);
  }

  /// 松开：不出声（只在按下时响一次，没有回弹声）
  static void release() {}

  /// 开关拨动：开 = 正常一声，关 = 轻一点的同一声
  static void toggle(bool on) {
    if (haptics.value) HapticFeedback.selectionClick();
    if (!enabled || !keys.value) return;
    if (Platform.isWindows) return (on ? _winTap : _winTapSoft)?.play();
    _play(_tap, volume: on ? 1 : 0.7);
  }

  /// 滑条走了一格。position 0~1：越往右音调越高
  static void tick(double position) {
    if (haptics.value) HapticFeedback.selectionClick();
    if (!enabled || !ticks.value) return;
    final i = (position.clamp(0.0, 1.0) * (_tick.length - 1)).round();
    if (Platform.isWindows) return _winTick[i]?.play();
    _play(_tick[i], volume: 0.9);
  }
}

/// 一个存在手机上的开关（默认开）
class _Pref {
  _Pref(this._key);

  final String _key;
  static const _storage = FlutterSecureStorage();

  bool value = true;

  Future<void> load() async {
    try {
      value = await _storage.read(key: _key) != '0';
    } catch (_) {
      value = true;
    }
  }

  Future<void> set(bool on) async {
    value = on;
    try {
      await _storage.write(key: _key, value: on ? '1' : '0');
    } catch (_) {
      // 存不了：这次打开 App 期间还是按新的来
    }
  }
}
