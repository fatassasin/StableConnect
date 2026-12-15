import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/live/shortcuts.dart';
import 'package:stableconnect/ui/line_icons.dart';

void main() {
  testWidgets('键盘栏编辑：缩小显示时拖 ≡ 也正好跟着手指，松手后换了顺序', (t) async {
    t.view.physicalSize = const Size(800, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<List<Shortcut>?>? result;
    // 和界面编辑器一样：手机画面缩小一半显示
    await t.pumpWidget(
      Center(
        child: Transform.scale(
          scale: 0.5,
          child: SizedBox(
            width: 393,
            height: 852,
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (c) => TextButton(
                    onPressed: () => result = showShortcutEditor(c, null, ShortcutStore.defaults()),
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();

    final grip = find.byWidgetPredicate((w) => w is LIcon && w.icon == LineIcon.grip).first; // Esc 那一行
    final esc = find.text('Esc');
    final before = t.getCenter(esc);
    final g = await t.startGesture(t.getCenter(grip));
    await g.moveBy(const Offset(0, 20));
    await t.pump();
    await g.moveBy(const Offset(0, 64)); // 屏幕上一共 84 = 列表里 168 = 3 行
    await t.pump();
    expect(t.getCenter(esc).dy - before.dy, moreOrLessEquals(84, epsilon: 1));
    await g.up();
    await t.pumpAndSettle();

    await t.tap(find.byKey(const ValueKey('shortcut-done')));
    await t.pumpAndSettle();
    final list = await result!;
    expect([for (final s in list!.take(4)) s.name], ['Tab', 'Ctrl', 'Alt', 'Esc']);
  });

  test('按键：没起名用组合键当名字、单个修饰键是按住键、没改名的方向键画箭头', () {
    expect(ShortcutStore.basics().map((s) => s.name), contains('Esc'));
    expect(
      Shortcut.fromJson({
        'n': '',
        'k': ['ctrl', 't'],
      })!.name,
      'Ctrl + T',
    );
    expect(Shortcut('Ctrl', ['ctrl']).isModifier, isTrue);
    expect(Shortcut('←', ['left']).icon, LineIcon.arrowLeft);
    expect(Shortcut('往左', ['left']).icon, isNull);
  });
}
