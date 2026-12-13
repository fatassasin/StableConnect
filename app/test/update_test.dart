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

  test('AltStore 链接把下载地址完整带上', () {
    final uri = UpdateInfo.fromJson(json).altStoreUri;
    expect(uri.toString(), startsWith('altstore://install?url='));
    expect(uri.queryParameters['url'], json['url']);
  });

  testWidgets('提示条：更新 / 以后再说', (t) async {
    var updated = 0, later = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: UpdateBanner(
          info: UpdateInfo.fromJson(json),
          onUpdate: () => updated++,
          onLater: () => later++,
        ),
      ),
    ));
    expect(find.textContaining('第 9 版'), findsOneWidget);
    expect(find.textContaining('30.0 MB'), findsOneWidget);
    expect(find.text('加了模拟指针'), findsOneWidget);
    await t.tap(find.text('更新'));
    await t.tap(find.text('以后再说'));
    expect((updated, later), (1, 1));
  });
}
