import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 界面音效和震动：按钮按下"咔"、松开轻一声；滑条拖动时一格一响。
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

  /// 自动测试里不放声音（没有声音插件）
  static bool enabled = !Platform.environment.containsKey('FLUTTER_TEST');

  static AudioPool? _down, _up;
  static final List<AudioPool?> _tick = List.filled(5, null);
  static Future<void>? _loading;

  /// App 启动时调一次：读开关、提前把声音装好（第一次按就不会慢半拍）
  static Future<void> init() async {
    await Future.wait([keys.load(), ticks.load(), haptics.load()]);
    _load();
  }

  static Future<void> _load() => _loading ??= () async {
    if (!enabled) return;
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

    _down = await pool('key-c-down.wav', 3);
    _up = await pool('key-c-up.wav', 3);
    for (var i = 0; i < _tick.length; i++) {
      _tick[i] = await pool('tick-fine-$i.wav', 2);
    }
  }();

  static void _play(AudioPool? p, {double volume = 1}) {
    if (p == null) return;
    unawaited(p.start(volume: volume).then((_) {}, onError: (_) {}));
  }

  /// 按下（手指刚碰到）
  static void press() {
    if (haptics.value) HapticFeedback.lightImpact();
    if (!enabled || !keys.value) return;
    _play(_down);
  }

  /// 松开（真的点下去了）
  static void release() {
    if (!enabled || !keys.value) return;
    _play(_up, volume: 0.8);
  }

  /// 开关拨动：开 = 按下的声音，关 = 松开的声音
  static void toggle(bool on) {
    if (haptics.value) HapticFeedback.selectionClick();
    if (!enabled || !keys.value) return;
    _play(on ? _down : _up);
  }

  /// 滑条走了一格。position 0~1：越往右音调越高
  static void tick(double position) {
    if (haptics.value) HapticFeedback.selectionClick();
    if (!enabled || !ticks.value) return;
    final i = (position.clamp(0.0, 1.0) * (_tick.length - 1)).round();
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
