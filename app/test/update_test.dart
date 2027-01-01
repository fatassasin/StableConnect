import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/update.dart';

void main() {
  const json = {
    'build': 9,
    'title': '加了模拟指针',
    'time': '2026-12-13T12:26:59Z',
    'size': 31457280,
    'url': 'http://100.1.2.3:18765/dl/abc/StableConnect-9.ipa',
  };

  test('读电脑返回的新版信息，判断要不要提示', () {
    final u = UpdateInfo.fromJson(json);
    expect(u.build, 9);
    expect(u.isNewerThan(8, platform: TargetPlatform.iOS), isTrue);
    expect(u.isNewerThan(9, platform: TargetPlatform.iOS), isFalse); // 已经是最新
    expect(u.isNewerThan(0, platform: TargetPlatform.iOS), isFalse); // 开发版不提示
    expect(u.isNewerThan(8, platform: TargetPlatform.windows), isFalse); // 只在 iPhone/iPad 上提示
    expect(UpdateInfo.fromJson({'build': 0}).isNewerThan(8, platform: TargetPlatform.iOS), isFalse);
  });

  test('AltStore 来源：有地址才给添加链接', () {
    expect(UpdateInfo.fromJson(json).addSourceUri, isNull);
    const source = 'https://pc.ts.net:18766/dl/abc/source.json';
    final uri = UpdateInfo.fromJson({...json, 'source': source}).addSourceUri!;
    expect((uri.scheme, uri.host, uri.queryParameters['url']), ('altstore', 'source', source));
  });

  test('下载下来的文件名用地址里的，取不到就用 Reach-第几版.ipa', () {
    expect(UpdateInfo.fromJson(json).fileName, 'StableConnect-9.ipa');
    expect(UpdateInfo.fromJson({'build': 3, 'url': 'https://pc/dl/abc/'}).fileName, 'Reach-3.ipa');
    expect(UpdateInfo.fromJson({'build': 4}).fileName, 'Reach-4.ipa');
  });

  group('下载安装包', () {
    late HttpServer server;
    late Directory dir;
    var status = 200;
    final body = List<int>.generate(300000, (i) => i % 251);

    setUp(() async {
      HttpOverrides.global = null; // flutter test 默认把所有网络请求都回 400，这里要真连本机的假电脑
      status = 200;
      dir = await Directory.systemTemp.createTemp('reach-update-test');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.statusCode = status;
        if (status == 200) {
          req.response.contentLength = body.length;
          req.response.add(body);
        }
        await req.response.close();
      });
    });
    tearDown(() async {
      await server.close(force: true);
      await dir.delete(recursive: true);
    });

    UpdateInfo info() => UpdateInfo(build: 9, url: 'http://127.0.0.1:${server.port}/dl/key/StableConnect-9.ipa');

    test('下载完整、报告进度、清掉以前的安装包', () async {
      await File('${dir.path}/StableConnect-8.ipa').writeAsString('old');
      final progress = <double>[];
      final f = await downloadUpdate(info(), dir, onProgress: progress.add);
      expect(f.path, endsWith('StableConnect-9.ipa'));
      expect(await f.readAsBytes(), body);
      expect(progress.last, 1.0);
      final names = dir.listSync().map((e) => e.uri.pathSegments.last).toList();
      expect(names, ['StableConnect-9.ipa']); // 旧的删了，也没留下 .part
    });

    test('电脑回复出错时报错，不留下半截文件', () async {
      status = 404;
      await expectLater(downloadUpdate(info(), dir), throwsA(isA<HttpException>()));
      expect(dir.listSync(), isEmpty);
    });
  });

  testWidgets('提示条：AltStore（在家）/ SideStore（在外面）/ 以后再说', (t) async {
    var updated = 0, later = 0, alt = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateBanner(
            info: UpdateInfo.fromJson(json),
            onUpdate: (_) => updated++,
            onAltStore: () => alt++,
            onLater: () => later++,
          ),
        ),
      ),
    );
    expect(find.textContaining('第 9 版'), findsOneWidget);
    expect(find.textContaining('30.0 MB'), findsOneWidget);
    expect(find.text('加了模拟指针'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('update-sidestore')));
    await t.tap(find.byKey(const ValueKey('update-altstore')));
    await t.tap(find.text('以后再说'));
    expect((updated, alt, later), (1, 1, 1));
    expect(UpdateInfo.fromJson(json).altStoreUri.scheme, 'altstore');
    expect(UpdateInfo.fromJson(json).altStoreUri.queryParameters['url'], UpdateInfo.fromJson(json).url);

    // 下载中：显示进度，"更新"按钮点了没反应
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateBanner(
            info: UpdateInfo.fromJson(json),
            progress: 0.42,
            onUpdate: (_) => updated++,
            onAltStore: () => alt++,
            onLater: () {},
          ),
        ),
      ),
    );
    expect(find.textContaining('42%'), findsOneWidget);
    await t.tap(find.text('下载中'));
    await t.tap(find.byKey(const ValueKey('update-altstore')));
    expect((updated, alt), (1, 1));
  });
}
