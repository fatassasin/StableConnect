import 'dart:io';

import 'package:flutter/services.dart';

import 'settings.dart';

/// 把电脑地址和令牌交给 iPhone"共享"菜单里的 Reach（共享扩展，ios/ShareExtension），
/// 它在照片 App 里点共享时直接把照片传到电脑。只有 iPhone / iPad 上有。
class ShareBridge {
  static const _channel = MethodChannel('stableconnect/share');

  /// 写好了返回 true；不是 iOS、没连接设置、或者没有共享文件夹权限返回 false
  static Future<bool> saveConnection(ConnectionSettings s) async {
    if (!Platform.isIOS || !s.isComplete) return false;
    try {
      return await _channel.invokeMethod<bool>('saveConnection', {'host': s.host, 'port': s.port, 'token': s.token}) ??
          false;
    } on Exception {
      return false;
    }
  }

  /// 弹出"用其他 App 打开"，把下载好的安装包交给 SideStore 安装。
  /// [origin] 是点的按钮在屏幕上的位置（iPad 上小窗从这里弹出）。
  /// 弹出来了返回 true；手机上没有能打开 .ipa 的 App（没装 SideStore）或不是 iOS 返回 false
  static Future<bool> openInstaller(String path, Rect origin) async {
    if (!Platform.isIOS) return false;
    try {
      return await _channel.invokeMethod<bool>('openInstaller', {
            'path': path,
            'x': origin.left,
            'y': origin.top,
            'w': origin.width,
            'h': origin.height,
          }) ??
          false;
    } on Exception {
      return false;
    }
  }
}
