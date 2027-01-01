import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api.dart';

/// 连接设置：电脑的 Tailscale 地址、端口、访问令牌。
/// 都存在系统钥匙串里（iOS Keychain / Windows 凭据管理器），令牌不会以明文落盘。
class ConnectionSettings {
  const ConnectionSettings({required this.host, required this.port, required this.token});

  static const defaults = ConnectionSettings(host: '100.121.210.75', port: 18765, token: '');

  final String host;
  final int port;
  final String token;

  bool get isComplete => host.isNotEmpty && port > 0 && token.isNotEmpty;

  RemoteApi toApi() => RemoteApi(host: host, port: port, token: token);
}

class SettingsStore {
  static const _storage = FlutterSecureStorage();
  static const _kHost = 'host', _kPort = 'port', _kToken = 'token';

  static Future<ConnectionSettings> load() async {
    final values = await _storage.readAll();
    return ConnectionSettings(
      host: values[_kHost] ?? ConnectionSettings.defaults.host,
      port: int.tryParse(values[_kPort] ?? '') ?? ConnectionSettings.defaults.port,
      token: values[_kToken] ?? '',
    );
  }

  /// 上次从电脑拿到的主页布局（JSON 文本），没连上电脑时先用它，免得按钮闪一下变样
  static Future<String?> loadLayout() => _storage.read(key: _kLayout);

  static Future<void> saveLayout(String? json) =>
      json == null ? _storage.delete(key: _kLayout) : _storage.write(key: _kLayout, value: json);

  static const _kLayout = 'layout';

  /// 电脑发来的照片视频自动存进相册（默认开）
  static Future<bool> loadAutoSave() async {
    try {
      return await _storage.read(key: _kAutoSave) != '0';
    } on Exception {
      return true;
    }
  }

  static Future<void> saveAutoSave(bool on) async {
    try {
      await _storage.write(key: _kAutoSave, value: on ? '1' : '0');
    } on Exception {
      // 存不了：下次打开还是默认
    }
  }

  static const _kAutoSave = 'autoSave';

  /// 新拍的照片自动传到电脑：传到哪个时间了（null = 没打开）
  static Future<DateTime?> loadPhotoSyncSince() async {
    try {
      final v = int.tryParse(await _storage.read(key: _kPhotoSync) ?? '');
      return v == null ? null : DateTime.fromMillisecondsSinceEpoch(v);
    } on Exception {
      return null;
    }
  }

  static Future<void> savePhotoSyncSince(DateTime? t) async {
    try {
      if (t == null) {
        await _storage.delete(key: _kPhotoSync);
      } else {
        await _storage.write(key: _kPhotoSync, value: '${t.millisecondsSinceEpoch}');
      }
    } on Exception {
      // 存不了：下次打开再说
    }
  }

  static const _kPhotoSync = 'photoSyncSince';

  /// 界面编辑器左侧栏上次是不是开着
  static Future<bool> loadSidebarOpen() async {
    try {
      return await _storage.read(key: _kSidebar) == '1';
    } on Exception {
      return false;
    }
  }

  static Future<void> saveSidebarOpen(bool open) async {
    try {
      await _storage.write(key: _kSidebar, value: open ? '1' : '0');
    } on Exception {
      // 存不了：下次打开是收起的
    }
  }

  static const _kSidebar = 'editorSidebar';

  static Future<void> save(ConnectionSettings s) async {
    await _storage.write(key: _kHost, value: s.host);
    await _storage.write(key: _kPort, value: '${s.port}');
    await _storage.write(key: _kToken, value: s.token);
  }
}
