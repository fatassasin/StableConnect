// 冒烟测试：用 App 里同一套接口代码去连电脑端遥控器，只做不会改变电脑状态的读操作。
// 用法：dart run tool/smoke_test.dart <config.json 路径> [地址]
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';

import 'package:stableconnect/api.dart';

Future<void> main(List<String> args) async {
  final config = jsonDecode(File(args[0]).readAsStringSync()) as Map<String, dynamic>;
  final host = args.length > 1 ? args[1] : '127.0.0.1';
  final api = RemoteApi(host: host, port: config['Port'] as int, token: config['Token'] as String);

  final s = await api.status();
  print('status: host=${s.host} cpu=${s.cpuPercent}% mem=${s.memoryPercent}% uptime=${s.uptime}');
  print('apps: ${await api.apps()}');
  final img = await api.screenshot();
  print('screenshot: ${img.length} bytes, jpeg=${img[0] == 0xFF && img[1] == 0xD8}');

  try {
    await RemoteApi(host: host, port: config['Port'] as int, token: 'wrong').status();
    print('wrong token: NOT rejected (bad)');
  } on ApiException catch (e) {
    print('wrong token rejected: $e');
  }
  exit(0);
}
