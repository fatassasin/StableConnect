// 开发用：在 Windows 上直接打开"实时画面"页面，测试手机端的 WebRTC 代码。
// 用法：flutter run -d windows -t tool/live_preview.dart --dart-define=HOST=127.0.0.1 --dart-define=PORT=18799 --dart-define=TOKEN=xxx
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/live_screen.dart';

void main() {
  const host = String.fromEnvironment('HOST', defaultValue: '127.0.0.1');
  const port = int.fromEnvironment('PORT', defaultValue: 18765);
  const token = String.fromEnvironment('TOKEN');
  runApp(
    MaterialApp(
      home: LiveScreen(
        api: RemoteApi(host: host, port: port, token: token),
      ),
    ),
  );
}
