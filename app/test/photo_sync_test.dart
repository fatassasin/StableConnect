import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/photo_sync.dart';
import 'package:stableconnect/settings.dart';

import 'files_test.dart' show FakePc, data;

/// 假相册：photos 里是 (拍摄时间, 文件名, 内容)
class FakePhotos implements PhotoSource {
  FakePhotos(this.dir);
  final Directory dir;
  final photos = <(DateTime, String, List<int>)>[];
  String access = 'full';

  @override
  Future<String> requestAccess() async => access;

  @override
  Future<List<NewPhoto>> takenAfter(DateTime after, {int limit = 200}) async => [
    for (final (t, name, bytes) in photos..sort((a, b) => a.$1.compareTo(b.$1)))
      if (t.isAfter(after))
        NewPhoto(taken: t, load: () async => (File('${dir.path}/$name')..writeAsBytesSync(bytes), name)),
  ];
}

void main() {
  late FakePc pc;
  late RemoteApi api;
  late Directory temp;

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    pc = FakePc();
    api = await pc.start();
    temp = await Directory.systemTemp.createTemp('sc-sync');
  });
  tearDown(() async {
    await pc.stop();
    try {
      await temp.delete(recursive: true);
    } on FileSystemException {
      // Windows 上文件刚关可能还被占着
    }
  });

  test('没打开就什么都不传', () async {
    final photos = FakePhotos(temp)..photos.add((DateTime.now(), 'IMG_1.HEIC', data(10)));
    expect(await PhotoSync(source: photos).run(api), (0, null));
    expect(pc.inbox, isEmpty);
  });

  test('打开以后只传新拍的；传过的不再传；中途断了下次接着传', () async {
    final photos = FakePhotos(temp);
    final sync = PhotoSync(source: photos);
    photos.photos.add((DateTime.now().subtract(const Duration(days: 1)), 'IMG_OLD.HEIC', data(5)));
    expect(await sync.enable(), isNull);
    expect(await sync.enabled, isTrue);
    final start = await SettingsStore.loadPhotoSyncSince();

    photos.photos
      ..add((start!.add(const Duration(seconds: 5)), 'IMG_2.HEIC', data(2000)))
      ..add((start.add(const Duration(seconds: 9)), 'IMG_3.MOV', data(3000)));
    expect(await sync.run(api), (2, null));
    expect(pc.inbox.keys, ['IMG_2.HEIC', 'IMG_3.MOV']);
    expect(pc.inbox['IMG_3.MOV'], data(3000));

    // 再打开一次：没有新的
    expect(await sync.run(api), (0, null));

    // 又拍了一张，但电脑连不上：没传，下次再传
    photos.photos.add((start.add(const Duration(seconds: 20)), 'IMG_4.HEIC', data(100)));
    await pc.stop();
    final (count, problem) = await sync.run(api);
    expect(count, 0);
    expect(problem, isNotNull);
    api = await pc.start();
    expect(await sync.run(api), (1, null));
    expect(pc.inbox.keys, ['IMG_2.HEIC', 'IMG_3.MOV', 'IMG_4.HEIC']);
  });

  test('不给读相册的权限就打不开', () async {
    final photos = FakePhotos(temp)..access = 'denied';
    final sync = PhotoSync(source: photos);
    expect(await sync.enable(), contains('完全访问'));
    expect(await sync.enabled, isFalse);
    await sync.disable();
  });
}
