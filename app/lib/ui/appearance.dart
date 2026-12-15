import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';

/// 外观：日间（白灰）/ 夜间（碳黑）/ 跟随系统。
/// 手机和电脑上的界面编辑器共用（跟按键声音那些一起存在电脑上），每台设备也各留一份。
class Appearance {
  Appearance._();

  static const modes = ['system', 'light', 'dark'];

  /// 'system' / 'light' / 'dark'（默认夜间，和以前一样）
  static final mode = ValueNotifier<String>('dark');

  static const _key = 'appearance';
  static const _storage = FlutterSecureStorage();

  static Future<void> load() async {
    try {
      final v = await _storage.read(key: _key);
      if (v != null && modes.contains(v)) mode.value = v;
    } catch (_) {}
  }

  static Future<void> set(String v) async {
    if (!modes.contains(v)) return;
    mode.value = v;
    try {
      await _storage.write(key: _key, value: v);
    } catch (_) {}
  }

  /// 现在该不该用日间配色
  static bool isLight(Brightness system) => switch (mode.value) {
    'light' => true,
    'system' => system == Brightness.light,
    _ => false,
  };
}
