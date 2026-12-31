import 'dart:io';

import 'package:flutter/services.dart';

/// iPhone / iPad 上实时画面用哪种声音模式
enum SoundMode {
  /// 离开实时画面：界面音效用的"环境音"
  ambient,

  /// 喇叭关着，或者开着"原声播放"：不进"通话"，不影响别的 App 在放的音乐（音色、音量、音量键都照旧），麦克风照样能用
  quiet,

  /// 切到后台、喇叭开着：换成普通的"播放"，把手机音量键还给别的 App
  background,

  /// 喇叭开着：系统的"通话"模式（要靠它消掉手机喇叭传回麦克风的回声；代价是它会自己调放出来的音量）
  call,
}

/// [rawSound]：设置里的"原声播放"。
/// [canQuiet]：这台手机的声音模块能不能不做"通话"处理（见 [NativeAudio.allowVoiceProcessing]）
SoundMode soundMode({
  required bool leaving,
  required bool speaker,
  required bool mic,
  required bool inBackground,
  required bool backgroundSound,
  required bool rawSound,
  required bool canQuiet,
}) {
  if (leaving) return SoundMode.ambient;
  if (!speaker && canQuiet) return SoundMode.quiet;
  if (inBackground && !(backgroundSound && mic)) return SoundMode.background;
  return rawSound && canQuiet ? SoundMode.quiet : SoundMode.call;
}

/// 喇叭关着切到后台：停止录音，把麦克风让给别的 App（开着"后台声音和麦克风"时不停）。
/// 喇叭开着时换成 [SoundMode.background] 本来就会停
bool pauseMic({
  required SoundMode mode,
  required bool mic,
  required bool inBackground,
  required bool backgroundSound,
}) => mode == SoundMode.quiet && mic && inBackground && !backgroundSound;

/// 要不要放那段没有声音的声音（见 [NativeAudio.keepAlive]）。在前台就先放起来：到了后台才开始放，系统不一定让。
/// [enabled]：设置里的"后台无声常驻"；[keepSecs]：设置里后台保持多少秒（0 = 切走就断开，不用撑）；
/// [connected]：还连着电脑（在后台已经断开了就别空耗电）
bool keepSilent({
  required SoundMode mode,
  required bool enabled,
  required int keepSecs,
  required bool inBackground,
  required bool connected,
}) => enabled && keepSecs != 0 && mode != SoundMode.ambient && (connected || !inBackground);

/// 手机系统那边的声音开关（ios/Runner/AppDelegate.swift）
class NativeAudio {
  static const _channel = MethodChannel('stableconnect/audio');

  /// 系统的"通话"声音处理。WebRTC 插件只能读这个开关，不能改。改成了返回 true
  static Future<bool> allowVoiceProcessing(bool on) => _set('allowVoiceProcessing', on);

  /// 一直放一段没有声音的声音：不录音时，iPhone 靠它才不会把后台的 App 挂起
  static Future<bool> keepAlive(bool on) => _set('keepAlive', on);

  /// 那段没有声音的声音是不是真的在放
  static Future<bool> silentPlaying() => _set('silentPlaying', true);

  static Future<bool> _set(String what, bool on) async {
    if (!Platform.isIOS) return false;
    try {
      return await _channel.invokeMethod<bool>(what, on) ?? false;
    } on Exception {
      return false;
    }
  }
}
