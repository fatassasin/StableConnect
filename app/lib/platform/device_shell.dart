import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 和手机系统界面有关的设置（锁定方向、隐藏状态栏）统一从这里调用。
///
/// 在真手机上就是直接交给系统；在电脑上的"手机模拟器"（tool/simulator.dart）里，
/// 模拟器会监听这两个值，模拟出转屏锁定和全屏的效果。
class DeviceShell {
  DeviceShell._();

  /// App 允许的屏幕方向（空 = 不限制）
  static final orientations = ValueNotifier<List<DeviceOrientation>>(const []);

  /// 是否全屏（隐藏状态栏和底部横条）
  static final immersive = ValueNotifier<bool>(false);

  static Future<void> setPreferredOrientations(List<DeviceOrientation> value) async {
    orientations.value = List.unmodifiable(value);
    try {
      await SystemChrome.setPreferredOrientations(value);
    } catch (_) {
      // 电脑上没有"方向"这回事，忽略
    }
  }

  static Future<void> setImmersive(bool on) async {
    immersive.value = on;
    try {
      await SystemChrome.setEnabledSystemUIMode(on ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
    } catch (_) {}
  }
}
