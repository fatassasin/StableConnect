import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/live/input_layers.dart';

import '../tool/fake_keyboard.dart';

void main() {
  Future<TextEditingController> pump(WidgetTester t, {ValueChanged<String>? onSubmitted, int? maxLines = 1}) async {
    t.view.physicalSize = const Size(393, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = TextEditingController();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(key: UniqueKey(), controller: c, autofocus: true, maxLines: maxLines, onSubmitted: onSubmitted),
              const Spacer(),
              SizedBox(height: 336, child: FakeKeyboard(onHide: () {}, wide: false)),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    return c;
  }

  Future<void> tapKey(WidgetTester t, String k) async {
    await t.tap(find.byKey(ValueKey('fake-key-$k')));
    await t.pump();
  }

  testWidgets('模拟键盘：点字母、Shift、123、空格、删除真的打进输入框，点键盘输入框不丢焦点', (t) async {
    final c = await pump(t);
    final focus = FocusManager.instance.primaryFocus;
    await tapKey(t, 'shift');
    await tapKey(t, 'h');
    await tapKey(t, 'i');
    await tapKey(t, 'space');
    await tapKey(t, 'mode');
    await tapKey(t, '2');
    expect(c.text, 'Hi 2');
    await tapKey(t, 'backspace');
    expect(c.text, 'Hi ');
    expect(FocusManager.instance.primaryFocus, same(focus));
  });

  testWidgets('模拟键盘：换行键在单行输入框里是"发送"，多行里换行', (t) async {
    final submitted = <String>[];
    var c = await pump(t, onSubmitted: submitted.add);
    await tapKey(t, 'a');
    await tapKey(t, 'return');
    expect(submitted, ['a']);

    c = await pump(t, maxLines: null);
    await tapKey(t, 'a');
    await tapKey(t, 'return');
    await tapKey(t, 'b');
    expect(c.text, 'a\nb');
  });

  testWidgets('模拟键盘打字：实时画面键盘栏照样把字发到电脑，出现输入框', (t) async {
    t.view.physicalSize = const Size(393, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const Spacer(),
              KeyboardPanel(send: sent.add, onClose: () {}),
              SizedBox(height: 336, child: FakeKeyboard(onHide: () {}, wide: false)),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    await tapKey(t, 'o');
    await tapKey(t, 'k');
    expect(sent, [
      {'t': 'text', 's': 'o'},
      {'t': 'text', 's': 'k'},
    ]);
    expect(find.byKey(const ValueKey('keyboard-input')), findsOneWidget);
    await tapKey(t, 'backspace');
    expect(sent.last, {
      't': 'key',
      'k': ['backspace'],
    });
    await tapKey(t, 'return');
    expect(sent.last, {
      't': 'key',
      'k': ['enter'],
    });
    await t.pump(const Duration(seconds: 3));
  });
}
