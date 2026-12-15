// 界面截图（给开发看效果用，不是自动测试）：把真正的 App 连到本机的遥控器，
// 按 iPhone 16 / iPad Pro / 电脑窗口几种尺寸、日间和夜间，把每一页画成 PNG。
//
// 用法（在 app 目录里，遥控器要开着）：
//   flutter test tool/shots_test.dart
// 图片在 ..\publish\shots\ 里（不提交）。只读电脑上的东西，不改设置。
// 中间隔一层转发：电脑屏幕截图、照片缩略图都换成灰色占位图（截图里不出现电脑上的真实内容）。

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/layout/layout_editor_screen.dart';
import 'package:stableconnect/main.dart';
import 'package:stableconnect/ui/appearance.dart';
import 'package:stableconnect/ui/sfx.dart';

const _out = '../publish/shots';

const _devices = [
  ('iphone16', Size(393, 852), 3.0, TargetPlatform.iOS, EdgeInsets.only(top: 59, bottom: 34)),
  ('ipadpro', Size(1032, 1376), 2.0, TargetPlatform.iOS, EdgeInsets.only(top: 24, bottom: 20)),
  ('ipadpro-land', Size(1376, 1032), 2.0, TargetPlatform.iOS, EdgeInsets.only(top: 24, bottom: 20)),
  ('pc', Size(1280, 800), 1.0, TargetPlatform.windows, EdgeInsets.zero),
];

Future<void> _fonts() async {
  final cjk = File(r'C:\Windows\Fonts\Deng.ttf').readAsBytesSync();
  final cjkBold = File(r'C:\Windows\Fonts\Dengb.ttf').readAsBytesSync();
  for (final family in [
    'Roboto',
    '.SF UI Text',
    '.SF UI Display',
    'CupertinoSystemText',
    'CupertinoSystemDisplay',
    'Segoe UI',
  ]) {
    final l = FontLoader(family)
      ..addFont(Future.value(ByteData.sublistView(cjk)))
      ..addFont(Future.value(ByteData.sublistView(cjkBold)));
    await l.load();
  }
  final icons = File(
    '${Platform.environment['FLUTTER_ROOT'] ?? r'S:\dev\flutter'}'
    r'\bin\cache\artifacts\material_fonts\materialicons-regular.otf',
  ).readAsBytesSync();
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(icons)))).load();
}

/// 转发到本机遥控器；屏幕截图 / 实时画面截图 / 文件缩略图换成灰色占位图
Future<HttpServer> _proxy() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = HttpClient();
  final gray = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAJCAIAAAC0SDtlAAAAFElEQVR4nGPo6plCEmIY1TAoNAAAbXvvofuviKwAAAAASUVORK5CYII=',
  );
  server.listen((req) async {
    final path = req.uri.path;
    final res = req.response;
    try {
      if (path.endsWith('/screenshot') || path.endsWith('/snapshot') || path.endsWith('/thumb')) {
        await req.drain<void>();
        res.headers.contentType = ContentType('image', 'png');
        res.add(gray);
        await res.close();
        return;
      }
      final out = await client.openUrl(req.method, Uri.parse('http://127.0.0.1:18765${req.uri}'));
      req.headers.forEach((k, v) {
        if (k != 'host') out.headers.set(k, v);
      });
      await out.addStream(req);
      final back = await out.close();
      res.statusCode = back.statusCode;
      back.headers.forEach((k, v) {
        if (k != 'transfer-encoding' && k != 'content-length') res.headers.set(k, v);
      });
      await res.addStream(back);
      await res.close();
    } catch (_) {
      try {
        res.statusCode = 502;
        await res.close();
      } catch (_) {}
    }
  });
  return server;
}

String _token() {
  final raw = File('../publish/remote/data/config.json').readAsStringSync();
  final m = jsonDecode(raw.startsWith('\uFEFF') ? raw.substring(1) : raw) as Map<String, dynamic>;
  return (m['Token'] ?? m['token']) as String;
}

void main() {
  late HttpServer proxy;
  setUpAll(() async {
    HttpOverrides.global = null; // 测试默认把网络请求都换成假的 400，这里要连真的遥控器
    Sfx.enabled = false;
    await _fonts();
    proxy = await _proxy();
  });
  tearDownAll(() => proxy.close(force: true));

  final only = Platform.environment['SHOTS']; // 只画某几种：SHOTS=iphone16,pc
  for (final (name, size, dpr, platform, pad) in _devices) {
    if (only != null && !only.split(',').contains(name)) continue;
    for (final mode in ['dark', 'light']) {
      testWidgets('$name $mode', (tester) async {
        // ignore: invalid_use_of_visible_for_testing_member
        FlutterSecureStorage.setMockInitialValues({
          'host': '127.0.0.1',
          'port': '${proxy.port}',
          'token': _token(),
          'appearance': mode,
        });
        HttpOverrides.global = null;
        debugDisableShadows = false; // 测试默认把影子画成没有模糊的硬边，这里要看真实的光影
        Appearance.mode.value = mode;
        tester.view.physicalSize = size * dpr;
        tester.view.devicePixelRatio = dpr;
        tester.view.padding = FakeViewPadding(
          left: pad.left * dpr,
          top: pad.top * dpr,
          right: pad.right * dpr,
          bottom: pad.bottom * dpr,
        );
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() {
          tester.view.reset();
          debugDefaultTargetPlatformOverride = null;
        });

        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: StableConnectApp(platform: platform),
          ),
        );
        Future<void> settle([int ms = 2500]) async {
          for (var i = 0; i < ms ~/ 100; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        Future<void> shot(String page) async {
          await settle(600);
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final bytes = await tester.runAsync(() async {
            final img = await boundary.toImage(pixelRatio: dpr > 2 ? 2 : dpr);
            final png = await img.toByteData(format: ui.ImageByteFormat.png);
            return png!.buffer.asUint8List();
          });
          File('$_out/$name-$mode-$page.png').writeAsBytesSync(bytes!);
        }

        await settle(4000);
        await shot('home');
        for (final (i, page) in [(1, 'screen'), (2, 'photos'), (3, 'settings')]) {
          final tab = find.byKey(ValueKey('tab-$i'));
          if (tab.evaluate().isEmpty) break;
          await tester.tap(tab);
          await settle(1500);
          await shot(page);
        }
        // 编辑主页、管理程序、改一个按钮（只在 SHOTS_EDITOR=1 时拍，免得每次都开电脑上的程序列表）
        final edit = find.text('编辑主页');
        if (Platform.environment['SHOTS_EDITOR'] == '1') {
          await tester.scrollUntilVisible(
            edit,
            300,
            scrollable: find.descendant(of: find.byType(ListView).first, matching: find.byType(Scrollable)).first,
          );
          await tester.tap(edit);
          await settle(1500);
          await shot('editor');
          await tester.tap(find.text('锁屏').first);
          await settle(1000);
          await shot('editor-button');
          Navigator.of(tester.element(find.text('还原'))).pop(); // 关掉
          await settle(800);
          final manage = find.byTooltip('管理程序');
          await tester.scrollUntilVisible(
            manage,
            400,
            scrollable: find.descendant(of: find.byType(LayoutEditorScreen), matching: find.byType(Scrollable)).first,
          );
          await settle(800);
          await shot('editor-bottom');
          {
            await tester.tap(manage.first);
            await settle(2500);
            await shot('editor-apps');
          }
        }
        // 不让计时器留到下一个测试
        await tester.pumpWidget(const SizedBox());
        await settle(300);
        await tester.pump(const Duration(seconds: 20)); // 网络连接空闲 15 秒才关
        await tester.pump(const Duration(minutes: 2));
        debugDisableShadows = true; // 还原，测试框架会检查
      });
    }
  }
}
