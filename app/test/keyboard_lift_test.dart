import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/live/input_layers.dart';
import 'package:stableconnect/live/keyboard_lift.dart';
import 'package:stableconnect/screens/live_screen.dart';

void main() {
  // 竖屏手机：画面 393×221 放在页面中间偏上，键盘 + 键盘栏从 y = 500 往下全挡住
  const video = Rect.fromLTWH(0, 300, 393, 221);
  double lift(Rect? field, {double zoom = 1, Offset pan = Offset.zero}) =>
      keyboardLift(field: field, video: video, coverTop: 500, pageHeight: 852, zoom: zoom, pan: pan);

  test('输入框在键盘栏上面：不顶', () {
    // 下沿在 300 + 0.5×221 = 410.5，离 500 还远
    expect(lift(const Rect.fromLTWH(0.1, 0.4, 0.8, 0.1)), 0);
  });

  test('被盖住一点：只顶一点，输入框下沿停在键盘栏上面 6', () {
    // 下沿在 300 + 0.92×221 = 503.3 → 顶 503.3 + 6 − 500
    expect(lift(const Rect.fromLTWH(0.1, 0.86, 0.8, 0.06)), closeTo(503.32 + 6 - 500, 0.01));
  });

  test('不知道输入框在哪：不顶', () => expect(lift(null), 0));

  test('放大、拖动后按看到的位置算；拖到很远也最多顶起键盘那么高', () {
    const f = Rect.fromLTWH(0.1, 0.4, 0.8, 0.1); // 不放大时在上面
    // 放大 2 倍：下沿 (300 + 110.5) × 2 = 821
    expect(lift(f, zoom: 2), closeTo(821 + 6 - 500, 0.01));
    expect(lift(f, zoom: 2, pan: const Offset(0, -400)), 0); // 拖上去后下沿在 421，没被挡
    expect(lift(f, pan: const Offset(0, 5000)), 852 - 500 + 6);
  });

  testWidgets('界面编辑器：键盘弹出来时画面往上顶到假输入框露在键盘栏上面；拖到上面就不顶；iPad 小键盘不顶', (t) async {
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    Future<void> open({required Size size, required double inset}) async {
      t.view.physicalSize = size * 2;
      t.view.devicePixelRatio = 2;
      t.view.viewInsets = FakeViewPadding(bottom: inset * 2);
      await t.runAsync(() async {
        await t.pumpWidget(MaterialApp(home: LiveScreen(api: api, preview: true)));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await t.pump();
      await t.tap(find.byKey(const ValueKey('bar-keyboard')));
      for (var i = 0; i < 5; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    addTearDown(t.view.reset);
    // 手机横着：画面占满高度，假输入框在画面最下面，一定被键盘挡住
    await open(size: const Size(852, 393), inset: 200);
    final field = find.byKey(const ValueKey('preview-field'));
    expect(field, findsOneWidget);
    final bar = t.getRect(find.byType(KeyboardPanel));
    expect(t.getRect(field).bottom, closeTo(bar.top - 6, 1.0));

    // 往上拖到很上面：不用顶，回到原位（画面上沿回到 0）
    await t.drag(field, const Offset(0, -250));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.getRect(find.byKey(const ValueKey('live-preview'))).top, closeTo(0, 0.5));
    expect(t.getRect(field).bottom, lessThan(bar.top));

    // 往下拖回去：又顶起来，正好在键盘栏上面
    await t.drag(field, const Offset(0, 400));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.getRect(field).bottom, closeTo(bar.top - 6, 1.0));
    await t.pumpWidget(const SizedBox());

    // iPad 小键盘（浮动键盘，App 看到的键盘高度是 0）：不顶
    await open(size: const Size(1194, 834), inset: 0);
    expect(t.getRect(find.byKey(const ValueKey('live-preview'))).top, greaterThanOrEqualTo(0));
    final top = t.getRect(find.byKey(const ValueKey('live-preview'))).top;
    final area = t.getRect(find.byType(LiveScreen));
    expect(top, closeTo((area.height - t.getRect(find.byKey(const ValueKey('live-preview'))).height) / 2, 1.0));
    await t.pumpWidget(const SizedBox());
  });
}
