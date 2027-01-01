import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/app_mode.dart';
import 'package:stableconnect/screens/home_screen.dart';
import 'package:stableconnect/screens/photos_screen.dart';
import 'package:stableconnect/ui/neu.dart';

import '../tool/send_panel.dart';

/// 假的电脑端：只实现 /api/files/...
class FakePc {
  late HttpServer server;
  final inbox = <String, Uint8List>{};

  /// 等手机来取：id → (文件名, 内容)
  final outbox = <String, (String, Uint8List)>{};
  final removed = <String>[];
  var inboxFolder = r'E:\图片\SC\来自手机';
  var _next = 0;

  /// 等手机来取的剪贴板：(编号, 文字)
  (String, String)? clip;

  /// 直接往"等手机来取"里放一个（像界面编辑器加的一样）
  void offer(String name, Uint8List bytes) => outbox['id${_next++}'] = (name, bytes);

  Future<RemoteApi> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) => _handle(req).catchError((Object _) {})); // 手机取消了：连接断掉不算错
    return RemoteApi(host: '127.0.0.1', port: server.port, token: 't');
  }

  static String kindOf(String name) => name.endsWith('.mp4')
      ? 'video'
      : name.endsWith('.jpg')
      ? 'image'
      : 'other';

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
    if (seg.length == 2 && seg[1] == 'status') return json({'host': 'PC', 'clip': clip?.$1});
    if (seg.length >= 3 && seg[1] == 'clipboard' && seg[2] == 'phone') {
      if (req.method == 'POST') {
        clip = ('clip${_next++}', (jsonDecode(await utf8.decodeStream(req)) as Map)['text'] as String);
        return json({'ok': true, 'message': '好'});
      }
      if (req.method == 'DELETE') {
        if (clip?.$1 == seg[3]) clip = null;
        return json({'ok': true});
      }
      if (clip case final c?) return json({'id': c.$1, 'text': c.$2});
      res.statusCode = 204;
      return res.close();
    }
    if (seg[1] != 'files') {
      res.statusCode = 404;
      return res.close();
    }
    if (seg.length == 3 && seg[2] == 'folders') {
      if (req.method == 'PUT') {
        final body = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
        final v = body['inbox'] as String;
        inboxFolder = v.isEmpty ? r'E:\默认\inbox' : v;
      }
      return json({'inbox': inboxFolder, 'inboxDefault': r'E:\默认\inbox'});
    }
    if (seg.length == 3 && seg[2] == 'inbox' && req.method == 'POST') {
      final name = req.uri.queryParameters['name']!;
      final bytes = await req.fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c)).then((b) => b.takeBytes());
      inbox[name] = bytes;
      return json({'ok': true, 'name': name, 'folder': inboxFolder});
    }
    if (seg.length == 4 && seg[3] == 'add' && req.method == 'POST') {
      final body = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
      final paths = (body['paths'] as List).cast<String>();
      for (final p in paths) {
        offer(File(p).uri.pathSegments.last, File(p).readAsBytesSync());
      }
      return json({'ok': true, 'added': paths.length, 'message': '放好了 ${paths.length} 个'});
    }
    if (seg.length == 3 && req.method == 'GET') {
      return json({
        'files': [
          for (final e in outbox.entries)
            {'id': e.key, 'name': e.value.$1, 'size': e.value.$2.length, 'time': 0, 'kind': kindOf(e.value.$1)},
        ],
      });
    }
    if (seg.length == 3 && req.method == 'DELETE') {
      removed.addAll(outbox.values.map((v) => v.$1));
      outbox.clear();
      return json({'ok': true, 'message': '已清空'});
    }
    if (seg.length == 4 && req.method == 'GET') {
      final data = outbox[seg[3]];
      if (data == null) {
        res.statusCode = 404;
        return json({'error': '电脑上没有这个文件了'});
      }
      res.contentLength = data.$2.length;
      res.add(data.$2);
      return res.close();
    }
    if (seg.length == 4 && req.method == 'DELETE') {
      final gone = outbox.remove(seg[3]);
      if (gone != null) removed.add(gone.$1);
      return json({'ok': true, 'message': '已从列表里去掉'});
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
    pc.offer('v.mp4', data(500000));
    final files = await api.outbox();
    expect(files.single.isVideo, isTrue);
    final target = File('${temp.path}/v.mp4');
    var got = 0;
    await api.downloadFile(files.single, target, onProgress: (r, _) => got = r);
    expect(target.readAsBytesSync(), data(500000));
    expect(got, 500000);
    final missing = RemoteFile(id: 'nope', name: '没有.jpg', size: 1, time: DateTime(2026), kind: 'image');
    expect(() => api.downloadFile(missing, File('${temp.path}/x')), throwsA(isA<ApiException>()));
  });

  test('自动存：照片视频都存进相册、从列表去掉；别的文件留着', () async {
    pc.offer('a.jpg', data(1000));
    pc.offer('说明.pdf', data(300));
    pc.offer('b.mp4', data(2000));
    final saver = FakeSaver();
    final (count, problem) = await PcReceiver(api, saver: saver).receiveAllMedia();
    expect((count, problem), (2, null));
    expect(saver.saved.keys, unorderedEquals(['a.jpg', 'b.mp4']));
    expect(saver.saved['b.mp4'], data(2000));
    expect([for (final v in pc.outbox.values) v.$1], ['说明.pdf']);
    // 再来一次：没有新的就什么都不做
    expect(await PcReceiver(api, saver: saver).receiveAllMedia(), (0, null));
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

  Widget receiveApp(FakeSaver saver, {ValueNotifier<bool>? autoSave}) => MaterialApp(
    home: ReceiveScreen(
      api: api,
      saver: saver,
      autoSave: autoSave,
      thumbnail: (f, size) => null, // 测试里不读预览图
      refreshEvery: const Duration(hours: 1),
    ),
  );

  testWidgets('手机"从电脑收"：小图网格，全部存好后从列表去掉；自动存开关', (t) async {
    pc.offer('a.jpg', data(1000));
    pc.offer('b.mp4', data(2000));
    final saver = FakeSaver();
    final auto = ValueNotifier(true);
    await t.pumpWidget(receiveApp(saver, autoSave: auto));
    await settle(t, () => find.byKey(const ValueKey('remote-a.jpg')).evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('remote-a.jpg')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-b.mp4')), findsOneWidget);
    expect(find.textContaining('全部存到手机（2 个'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('auto-save')));
    await t.pump();
    expect(auto.value, isFalse);
    await t.tap(find.byKey(const ValueKey('receive-all')));
    await settle(t, () => pc.removed.length == 2 && find.text('已存好 2 个（相册）').evaluate().isNotEmpty);
    expect(saver.saved['a.jpg'], data(1000));
    expect(saver.saved['b.mp4'], data(2000));
    expect(pc.removed, ['a.jpg', 'b.mp4']);
    expect(find.text('已存好 2 个（相册）'), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-a.jpg')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20)); // 网络连接的空闲计时器
  });

  testWidgets('点小图放大预览：左右滑，单个存进相册，"不要了"只从列表去掉', (t) async {
    pc.offer('a.jpg', data(1000));
    pc.offer('b.jpg', data(1500));
    pc.offer('c.mp4', data(2000));
    final saver = FakeSaver();
    await t.pumpWidget(receiveApp(saver));
    await settle(t, () => find.byKey(const ValueKey('remote-b.jpg')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const ValueKey('remote-b.jpg')));
    await t.pumpAndSettle();
    expect(find.byType(PreviewScreen), findsOneWidget);
    expect(find.text('b.jpg'), findsOneWidget);
    expect(find.textContaining('2 / 3'), findsOneWidget);
    // 存这一张
    await t.tap(find.byKey(const ValueKey('preview-save')));
    await settle(t, () => saver.saved.containsKey('b.jpg') && find.textContaining('2 / 2').evaluate().isNotEmpty);
    expect(saver.saved.keys, ['b.jpg']);
    expect(find.text('c.mp4'), findsOneWidget); // 自动跳到后一个
    // 往右滑回第一张，"不要了"
    await t.fling(find.byType(PageView), const Offset(600, 0), 2000);
    await t.pumpAndSettle();
    expect(find.text('a.jpg'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('preview-remove')));
    await settle(t, () => pc.removed.contains('a.jpg') && find.textContaining('1 / 1').evaluate().isNotEmpty);
    expect(saver.saved.containsKey('a.jpg'), isFalse);
    expect([for (final v in pc.outbox.values) v.$1], ['c.mp4']);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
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

  testWidgets('界面编辑器 ≡ 面板：选的文件加进列表（不复制），× 和清空都不删原文件', (t) async {
    final f = File('${temp.path}/照片.jpg')..writeAsBytesSync(data(4000));
    final g = File('${temp.path}/视频.mp4')..writeAsBytesSync(data(5000));
    var pick = [f.path];
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SendToPhonePanel(loadApi: () async => api, pickFiles: () async => pick),
        ),
      ),
    );
    await settle(t, () => t.widget<NeuButton>(find.byKey(const ValueKey('pick-files'))).onTap != null);
    expect(find.text('没有等手机来取的'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('pick-files')));
    await t.pump();
    await settle(t, () => find.byKey(const ValueKey('outbox-照片.jpg')).evaluate().isNotEmpty);
    expect(pc.outbox.values.single.$2, data(4000));
    await t.tap(find.descendant(of: find.byKey(const ValueKey('outbox-照片.jpg')), matching: find.byIcon(Icons.close)));
    await settle(t, () => find.byKey(const ValueKey('outbox-照片.jpg')).evaluate().isEmpty);
    expect(pc.outbox, isEmpty);
    expect(f.existsSync(), isTrue);
    // 再加两个，"全部不发了"
    pick = [f.path, g.path];
    await t.tap(find.byKey(const ValueKey('pick-files')));
    await t.pump();
    await settle(t, () => find.byKey(const ValueKey('outbox-clear')).evaluate().isNotEmpty);
    expect(find.text('等手机来取（2 个）'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('outbox-clear')));
    await settle(t, () => find.text('没有等手机来取的').evaluate().isNotEmpty);
    expect(pc.outbox, isEmpty);
    expect(f.existsSync() && g.existsSync(), isTrue);
    await t.pumpWidget(const SizedBox()); // 停掉 5 秒刷新
    await t.pump(const Duration(seconds: 20)); // 网络连接的空闲计时器
  });

  /// 假的系统剪贴板
  void mockClipboard(WidgetTester t, String? Function() get, void Function(String) set) {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        final text = get();
        return text == null ? null : {'text': text};
      }
      if (call.method == 'Clipboard.setData') set((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  testWidgets('界面编辑器 ≡ 面板：发送剪贴板，等着时能看到、能不发了；没有文字时说一声', (t) async {
    String? board;
    mockClipboard(t, () => board, (_) {});
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SendToPhonePanel(loadApi: () async => api)),
      ),
    );
    final send = find.byKey(const ValueKey('send-clip'));
    final item = find.byKey(const ValueKey('outbox-clip'));
    await settle(t, () => t.widget<NeuButton>(send).onTap != null);
    await t.tap(send);
    await settle(t, () => find.text('电脑剪贴板里没有文字').evaluate().isNotEmpty);
    expect(pc.clip, isNull);
    board = '第一行\n第二行';
    await t.tap(send);
    await settle(t, () => item.evaluate().isNotEmpty);
    expect(pc.clip!.$2, '第一行\n第二行');
    expect(find.text('第一行 第二行'), findsOneWidget);
    expect(find.text('等手机来取（1 个）'), findsOneWidget);
    expect(find.text('电脑剪贴板里没有文字'), findsNothing);
    await t.tap(find.descendant(of: item, matching: find.byIcon(Icons.close)));
    await settle(t, () => item.evaluate().isEmpty);
    expect(pc.clip, isNull);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('手机开着主页：电脑发来的剪贴板自动放进手机剪贴板，只收一次；电脑上的界面编辑器不收', (t) async {
    final got = <String>[];
    mockClipboard(t, () => null, got.add);
    FlutterSecureStorage.setMockInitialValues({'host': '127.0.0.1', 'port': '${pc.server.port}', 'token': 't'});
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    addTearDown(() => AppMode.onServerPc = false);

    AppMode.onServerPc = true;
    pc.clip = ('a', '电脑上复制的');
    await t.pumpWidget(const MaterialApp(home: HomeScreen()));
    await settle(t, () => false);
    expect(got, isEmpty);
    expect(pc.clip?.$1, 'a');

    AppMode.onServerPc = false;
    await t.pump(const Duration(seconds: 5)); // 下一次问状态
    await settle(t, () => pc.clip == null);
    expect(pc.clip, isNull);
    expect(got, ['电脑上复制的']);
    await t.pump(const Duration(seconds: 5));
    await settle(t, () => false);
    expect(got, ['电脑上复制的']);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  });

  testWidgets('界面编辑器 ≡ 面板：能改手机传来的存到哪，也能恢复默认', (t) async {
    t.view.physicalSize = const Size(400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SendToPhonePanel(loadApi: () async => api, pickFolder: (initial) async => r'D:\手机照片'),
        ),
      ),
    );
    await settle(t, () => find.text(r'E:\图片\SC\来自手机').evaluate().isNotEmpty);
    expect(find.byKey(const ValueKey('folder-outbox-change')), findsNothing); // 发到手机不用文件夹了
    await t.tap(find.byKey(const ValueKey('folder-inbox-change')));
    await settle(t, () => find.text(r'D:\手机照片').evaluate().isNotEmpty);
    expect(pc.inboxFolder, r'D:\手机照片');
    await t.tap(find.byKey(const ValueKey('folders-default')));
    await settle(t, () => find.byKey(const ValueKey('folders-default')).evaluate().isEmpty);
    expect(pc.inboxFolder, r'E:\默认\inbox');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });
}
