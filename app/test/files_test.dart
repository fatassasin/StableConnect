import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/screens/photos_screen.dart';

import '../tool/send_panel.dart';

/// 假的电脑端：只实现 /api/files/...
class FakePc {
  late HttpServer server;
  final inbox = <String, Uint8List>{};
  final outbox = <String, Uint8List>{};
  final deleted = <String>[];
  var folders = {'inbox': r'E:\图片\SC\来自手机', 'outbox': r'E:\图片\SC\发到手机'};

  Future<RemoteApi> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => _handle(req).catchError((Object _) {})); // 手机取消了：连接断掉不算错
    return RemoteApi(host: '127.0.0.1', port: server.port, token: 't');
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    final seg = req.uri.pathSegments;
    Future<void> json(Object o) async {
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(o));
      await res.close();
    }

    if (req.headers.value('X-Token') != 't') {
      res.statusCode = 401;
      return json({'error': '令牌错误'});
    }
    if (seg.length == 3 && seg[2] == 'folders') {
      if (req.method == 'PUT') {
        final body = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
        for (final e in body.entries) {
          folders[e.key] = (e.value as String).isEmpty ? r'E:\默认\' + e.key : e.value as String;
        }
      }
      return json({...folders, 'inboxDefault': r'E:\默认\inbox', 'outboxDefault': r'E:\默认\outbox'});
    }
    if (seg.length == 3 && req.method == 'POST') {
      final name = req.uri.queryParameters['name']!;
      final bytes = await req.fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c)).then((b) => b.takeBytes());
      (seg[2] == 'inbox' ? inbox : outbox)[name] = bytes;
      return json({'ok': true, 'name': name, 'folder': folders[seg[2]]});
    }
    if (seg.length == 3 && req.method == 'GET') {
      return json({
        'folder': 'x',
        'files': [
          for (final e in outbox.entries)
            {'name': e.key, 'size': e.value.length, 'time': 0, 'kind': e.key.endsWith('.mp4') ? 'video' : 'image'},
        ],
      });
    }
    if (seg.length == 4 && req.method == 'GET') {
      final data = outbox[seg[3]];
      if (data == null) {
        res.statusCode = 404;
        return json({'error': '电脑上没有这个文件了'});
      }
      res.contentLength = data.length;
      res.add(data);
      return res.close();
    }
    if (seg.length == 4 && req.method == 'DELETE') {
      outbox.remove(seg[3]);
      deleted.add(seg[3]);
      return json({'ok': true, 'message': '删了'});
    }
    res.statusCode = 404;
    await res.close();
  }

  Future<void> stop() => server.close(force: true);
}

/// 真的网络读写和界面要轮流推进（widget 测试里时间是假的）
Future<void> settle(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 60 && !done(); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump();
  }
  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
  await t.pump();
}

Uint8List data(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) i * 7 % 256]);

class FakeSaver implements PhoneSaver {
  final saved = <String, Uint8List>{};
  @override
  Future<String> save(File file, RemoteFile info) async {
    saved[info.name] = await file.readAsBytes();
    return '相册';
  }
}

void main() {
  late FakePc pc;
  late RemoteApi api;
  late Directory temp;

  // flutter_test 默认把所有网络请求都拦下来返回 400；这里要连本机的假电脑
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  setUp(() async {
    pc = FakePc();
    api = await pc.start();
    temp = await Directory.systemTemp.createTemp('sc-test');
  });
  tearDown(() async {
    await pc.stop();
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // Windows 上文件刚关可能还被占着，留给系统清理
    }
  });

  test('传到电脑：内容一字不差，进度到 100%', () async {
    final f = File('${temp.path}/a.jpg')..writeAsBytesSync(data(3 * 1024 * 1024 + 17));
    var last = 0, total = 0;
    final r = await api.uploadFile(f, name: 'a.jpg', onProgress: (s, t) => (last, total) = (s, t));
    expect(r.name, 'a.jpg');
    expect(r.folder, r'E:\图片\SC\来自手机');
    expect(pc.inbox['a.jpg'], data(3 * 1024 * 1024 + 17));
    expect((last, total), (3 * 1024 * 1024 + 17, 3 * 1024 * 1024 + 17));
  });

  test('从电脑收：内容一字不差；电脑上没有了会说', () async {
    pc.outbox['v.mp4'] = data(500000);
    final files = await api.outbox();
    expect(files.single.isVideo, isTrue);
    final target = File('${temp.path}/v.mp4');
    var got = 0;
    await api.downloadFile('v.mp4', target, onProgress: (r, _) => got = r);
    expect(target.readAsBytesSync(), data(500000));
    expect(got, 500000);
    expect(() => api.downloadFile('没有.jpg', File('${temp.path}/x')), throwsA(isA<ApiException>()));
  });

  test('取消上传', () async {
    final f = File('${temp.path}/big.mov')..writeAsBytesSync(data(8 * 1024 * 1024));
    final cancel = Completer<void>();
    final future = api.uploadFile(
      f,
      name: 'big.mov',
      cancel: cancel.future,
      onProgress: (s, _) {
        if (!cancel.isCompleted) cancel.complete();
      },
    );
    await expectLater(future, throwsA(isA<ApiException>().having((e) => e.message, 'message', '已取消')));
  });

  test('选择器给的临时名字换成 IMG_日期', () {
    expect(uploadName('image_picker_1A2B.jpg', '20261213_101500', 0, 1), 'IMG_20261213_101500.jpg');
    expect(
      uploadName('3F2504E0-4F89-11D3-9A0C-0305E82C3301.MOV', '20261213_101500', 1, 3),
      'IMG_20261213_101500_2.mov',
    );
    expect(uploadName('旅行.png', '20261213_101500', 0, 2), '旅行.png');
  });

  testWidgets('手机"从电脑收照片"：全部存好，存完从电脑删掉', (t) async {
    pc.outbox['a.jpg'] = data(1000);
    pc.outbox['b.mp4'] = data(2000);
    final saver = FakeSaver();
    await t.pumpWidget(
      MaterialApp(
        home: ReceiveScreen(api: api, saver: saver),
      ),
    );
    await settle(t, () => find.byKey(const ValueKey('remote-a.jpg')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('remote-a.jpg')), findsOneWidget);
    expect(find.textContaining('全部存到手机（2 个'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('receive-all')));
    await settle(t, () => pc.deleted.length == 2 && find.text('已存好 2 个（相册）').evaluate().isNotEmpty);
    expect(saver.saved['a.jpg'], data(1000));
    expect(saver.saved['b.mp4'], data(2000));
    expect(pc.deleted, ['a.jpg', 'b.mp4']);
    expect(find.text('已存好 2 个（相册）'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-a.jpg')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20)); // 网络连接的空闲计时器
  });

  testWidgets('进度框在界面编辑器里（App 外面还套一层）也能自己关掉', (t) async {
    final done = Completer<void>();
    late BuildContext inner;
    await t.pumpWidget(
      MaterialApp(
        home: MaterialApp(
          home: Builder(
            builder: (c) {
              inner = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    final result = runWithProgress<int>(
      inner,
      title: '正在传到电脑',
      work: (p, cancel) async {
        await done.future;
        return 7;
      },
    );
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('正在传到电脑'), findsOneWidget);
    done.complete();
    await t.pump(const Duration(milliseconds: 500));
    expect(await result, 7);
    expect(find.text('正在传到电脑'), findsNothing);
  });

  testWidgets('界面编辑器 ≡ 面板：选文件就放进"发到手机"，能删', (t) async {
    final f = File('${temp.path}/照片.jpg')..writeAsBytesSync(data(4000));
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SendToPhonePanel(loadApi: () async => api, pickFiles: () async => [f.path]),
        ),
      ),
    );
    await settle(t, () => t.widget<ButtonStyleButton>(find.byKey(const ValueKey('pick-files'))).onPressed != null);
    expect(find.text('没有等手机来取的文件'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('pick-files')));
    await t.pump();
    await settle(t, () => find.byKey(const ValueKey('outbox-照片.jpg')).evaluate().isNotEmpty);
    expect(pc.outbox.keys, ['照片.jpg']);
    expect(pc.outbox['照片.jpg'], data(4000));
    expect(find.byKey(const ValueKey('outbox-照片.jpg')), findsOneWidget);
    await t.tap(find.descendant(of: find.byKey(const ValueKey('outbox-照片.jpg')), matching: find.byIcon(Icons.close)));
    await settle(t, () => find.byKey(const ValueKey('outbox-照片.jpg')).evaluate().isEmpty);
    expect(pc.outbox, isEmpty);
    expect(find.byKey(const ValueKey('outbox-照片.jpg')), findsNothing);
    await t.pumpWidget(const SizedBox()); // 停掉 5 秒刷新
    await t.pump(const Duration(seconds: 20)); // 网络连接的空闲计时器
  });

  testWidgets('界面编辑器 ≡ 面板：能改电脑上的文件夹，也能恢复默认', (t) async {
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SendToPhonePanel(loadApi: () async => api, pickFolder: (initial) async => r'D:\手机照片'),
      ),
    ));
    await settle(t, () => find.text(r'E:\图片\SC\来自手机').evaluate().isNotEmpty);
    expect(find.text(r'E:\图片\SC\发到手机'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('folder-inbox-change')));
    await settle(t, () => find.text(r'D:\手机照片').evaluate().isNotEmpty);
    expect(pc.folders['inbox'], r'D:\手机照片');
    expect(pc.folders['outbox'], r'E:\图片\SC\发到手机'); // 另一个没动
    await t.tap(find.byKey(const ValueKey('folders-default')));
    await settle(t, () => find.byKey(const ValueKey('folders-default')).evaluate().isEmpty);
    expect(pc.folders['inbox'], r'E:\默认\inbox');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });
}
