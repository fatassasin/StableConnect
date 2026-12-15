import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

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

  /// 点击音：'paper' 纸 / 'wood' 木珠（默认）/ 'drop' 水滴（设置里选，手机和界面编辑器共用）
  static const sounds = [('paper', '纸'), ('wood', '木珠'), ('drop', '水滴')];
  static final sound = ValueNotifier<String>('wood');
  static const _soundKey = 'sfxSound';
  static const _files = {'paper': 'tap-1-paper.wav', 'wood': 'tap-2-wood.wav', 'drop': 'tap-3-drop.wav'};

  static Future<void> loadSound() async {
    try {
      final v = await const FlutterSecureStorage().read(key: _soundKey);
      if (v != null && _files.containsKey(v)) sound.value = v;
    } catch (_) {}
  }

  static Future<void> setSound(String v) async {
    if (!_files.containsKey(v)) return;
    sound.value = v;
    try {
      await const FlutterSecureStorage().write(key: _soundKey, value: v);
    } catch (_) {}
  }

  /// 自动测试里不放声音（没有声音插件）
  static bool enabled = !Platform.environment.containsKey('FLUTTER_TEST');

  static final Map<String, AudioPool?> _taps = {};
  static final List<AudioPool?> _tick = List.filled(5, null);
  static Future<void>? _loading;

  /// App 启动时调一次：读开关、提前把声音装好（第一次按就不会慢半拍）
  static Future<void> init() async {
    await Future.wait([keys.load(), ticks.load(), haptics.load(), loadSound()]);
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

    for (final e in _files.entries) {
      _taps[e.key] = await pool(e.value, 3);
    }
    for (var i = 0; i < _tick.length; i++) {
      _tick[i] = await pool('tick-fine-$i.wav', 2);
    }
  }();

  static void _play(AudioPool? p, {double volume = 1}) {
    if (p == null) return;
    unawaited(p.start(volume: volume).then((_) {}, onError: (_) {}));
  }

  /// 按下（手指刚碰到）：轻轻一声
  static void press() {
    if (haptics.value) HapticFeedback.lightImpact();
    if (!enabled || !keys.value) return;
    _play(_taps[sound.value]);
  }

  /// 松开：不出声（只在按下时响一次，没有回弹声）
  static void release() {}

  /// 开关拨动：开 = 正常一声，关 = 轻一点的同一声
  static void toggle(bool on) {
    if (haptics.value) HapticFeedback.selectionClick();
    if (!enabled || !keys.value) return;
    _play(_taps[sound.value], volume: on ? 1 : 0.7);
  }

  /// 试听（设置里换了点击音时）
  static void preview() {
    if (!enabled) return;
    _play(_taps[sound.value]);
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
