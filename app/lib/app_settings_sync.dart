import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'api.dart';
import 'ui/appearance.dart';
import 'ui/mascot.dart';
import 'ui/sfx.dart';

/// 手机和电脑上的界面编辑器共用的 App 设置：外观（日间 / 夜间）、吉祥物、按键声音、滑条刻度声音、震动。
///
/// 和实时画面设置一样存在电脑上（data\prefs-app.json）；每台设备也各留一份，连不上电脑时用自己的。
/// 什么时候同步：
///   - 连上电脑时、App 回到前台时、打开设置页时，从电脑取一次；
///   - 在任何一边改了开关，马上存到电脑上。
/// 只跟这台手机有关的设置（连接地址和令牌、自动存相册、新照片自动传电脑）不共用。
class AppSettingsSync {
  AppSettingsSync._();

  static const _name = 'app';
  static RemoteApi? _api;

  /// 从电脑取到新设置后加一，设置页据此刷新开关
  static final revision = ValueNotifier<int>(0);

  static Map<String, dynamic> get _current => {
    'mascot': Mascot.enabled.value,
    'sfxKeys': Sfx.keys.value,
    'sfxTicks': Sfx.ticks.value,
    'haptics': Sfx.haptics.value,
    'appearance': Appearance.mode.value,
    'sfxSound': Sfx.sound.value,
  };

  /// 从电脑取设置（电脑上还没有 = 把这台设备的设置传上去，当作大家的起点）
  static Future<void> pull(RemoteApi api) async {
    _api = api;
    try {
      await Future.wait([
        Mascot.load(),
        Sfx.keys.load(),
        Sfx.ticks.load(),
        Sfx.haptics.load(),
        Appearance.load(),
        Sfx.loadSound(),
      ]);
      final m = await api.prefs(_name);
      if (m == null) {
        await api.savePrefs(_name, _current);
        return;
      }
      await apply(m);
    } catch (_) {
      // 连不上电脑：先用这台设备上存的
    }
  }

  /// 把电脑上的设置用到这台设备上（同时存一份在本机）
  static Future<void> apply(Map<String, dynamic> m) async {
    bool changed = false;
    Future<void> one(String key, bool current, Future<void> Function(bool) set) async {
      final v = m[key];
      if (v is bool && v != current) {
        await set(v);
        changed = true;
      }
    }

    await one('mascot', Mascot.enabled.value, Mascot.set);
    await one('sfxKeys', Sfx.keys.value, Sfx.keys.set);
    await one('sfxTicks', Sfx.ticks.value, Sfx.ticks.set);
    await one('haptics', Sfx.haptics.value, Sfx.haptics.set);
    final snd = m['sfxSound'];
    if (snd is String && snd != Sfx.sound.value && Sfx.sounds.any((e) => e.$1 == snd)) {
      await Sfx.setSound(snd);
      changed = true;
    }
    final look = m['appearance'];
    if (look is String && Appearance.modes.contains(look) && look != Appearance.mode.value) {
      await Appearance.set(look);
      changed = true;
    }
    if (changed) revision.value++;
  }

  /// 这边改了开关：存到电脑上（不等结果，连不上也没关系，下次改的时候再存）
  static void push() {
    final api = _api;
    if (api == null) return;
    unawaited(api.savePrefs(_name, _current).then((_) {}, onError: (_) {}));
  }
}
