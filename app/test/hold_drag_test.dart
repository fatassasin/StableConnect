import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/live/input_layers.dart';
import 'package:stableconnect/live/live_prefs.dart';

void main() {
  const rect = Rect.fromLTWH(0, 100, 400, 225);

  Future<List<Map<String, Object?>>> touch(WidgetTester t, {bool hold = true}) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 425,
          child: TouchInputLayer(videoRect: rect, send: sent.add, holdDrag: hold, holdMs: 500),
        ),
      ),
    );
    return sent;
  }

  Future<List<Map<String, Object?>>> mouse(WidgetTester t) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 400,
          height: 425,
          child: MouseInputLayer(
            videoRect: rect,
            screenWidth: 1920,
            zoom: 1,
            holdDrag: true,
            holdMs: 500,
            send: sent.add,
            onPinch: (_, _, _) {},
          ),
        ),
      ),
    );
    return sent;
  }

  String state(Map<String, Object?> m) => ((m['p'] as List).single as Map)['s'] as String;

  testWidgets('触控：按住不动够时间再移动，取消触摸、改成鼠标从按住的地方拖过去', (t) async {
    final sent = await touch(t);
    final g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(60, 0));
    await g.moveBy(const Offset(20, 0));
    await g.up();
    final kinds = sent.map((m) => m['t'] == 'touch' ? 'touch:${state(m)}' : '${m['t']}${m['d'] ?? ''}').toList();
    expect(kinds, ['touch:down', 'touch:cancel', 'moveTo', 'btntrue', 'moveTo', 'moveTo', 'moveTo', 'btnfalse']);
    // 从按下的地方开始按左键
    final first = sent.firstWhere((m) => m['t'] == 'moveTo');
    expect(first['x'], 0.5);
    expect(first['y'], closeTo(100 / 225, 0.001));
    // 松手时在挪过去的地方
    final last = sent.lastWhere((m) => m['t'] == 'moveTo');
    expect(last['x'], closeTo(280 / 400, 0.001));
  });

  testWidgets('触控：按下、移动、抬起都带上手指当时的时间（电脑按它恢复原来的快慢）', (t) async {
    final sent = await touch(t);
    final g = await t.createGesture();
    await g.down(const Offset(200, 200), timeStamp: const Duration(milliseconds: 1000));
    await g.moveBy(const Offset(0, 40), timeStamp: const Duration(milliseconds: 1016));
    await g.moveBy(const Offset(0, 40), timeStamp: const Duration(milliseconds: 1033));
    await g.up(timeStamp: const Duration(milliseconds: 1041));
    expect(sent.map((m) => (state(m), m['ms'])).toList(), [
      ('down', 1000),
      ('move', 1016),
      ('move', 1033),
      ('up', 1041),
    ]);
  });

  testWidgets('触控：没按够时间就滑动还是触摸（滚动），按住不动抬起是在原地长按', (t) async {
    final sent = await touch(t);
    var g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 100));
    await g.moveBy(const Offset(60, 0));
    await t.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(60, 0));
    await g.up();
    expect(sent.every((m) => m['t'] == 'touch'), isTrue);
    expect(sent.map(state).toList(), ['down', 'move', 'move', 'up']);

    sent.clear();
    g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 1200));
    await g.up();
    expect(
      sent.map((m) => m['t'] == 'touch' ? state(m) : '${m['t']} ${m['b'] ?? ''} ${m['d'] ?? ''}'.trim()).toList(),
      ['down', 'cancel', 'press'],
    );
    expect(sent[2]['x'], 0.5);

    // 抬起时手指滚了一点点，还是长按，不会变成拖
    sent.clear();
    g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 1200));
    await g.moveBy(const Offset(9, 9));
    await g.up();
    expect(sent.where((m) => m['t'] == 'btn'), isEmpty);
    expect(sent.last['t'], 'press');
    expect(sent.last['x'], 0.5);

    // 点一下还是触摸
    sent.clear();
    g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 200));
    await g.up();
    await t.pump(const Duration(seconds: 2));
    expect(sent.map(state).toList(), ['down', 'up']);
  });

  testWidgets('触控：长按着又放下第二根手指，两根手指都是触摸（缩放），抬起不算长按', (t) async {
    final sent = await touch(t);
    final a = await t.startGesture(const Offset(100, 200), pointer: 1);
    await t.pump(const Duration(milliseconds: 470));
    final b = await t.startGesture(const Offset(300, 200), pointer: 2);
    await b.moveBy(const Offset(40, 0));
    await a.up();
    await b.up();
    await t.pump(const Duration(seconds: 1));
    expect(sent.every((m) => m['t'] == 'touch'), isTrue);
    final down = sent.lastWhere((m) => (m['p'] as List).length == 2);
    expect((down['p'] as List).length, 2);
  });

  testWidgets('触控：关掉"按住再拖"就一直是触摸', (t) async {
    final sent = await touch(t, hold: false);
    final g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 800));
    await g.moveBy(const Offset(60, 0));
    await g.up();
    expect(sent.every((m) => m['t'] == 'touch'), isTrue);
    expect(sent.map(state).toList(), ['down', 'cancel', 'down', 'move', 'up']);
  });

  testWidgets('鼠标模式：按住不动够时间再移动，按着左键拖；没够时间就是移动光标', (t) async {
    final sent = await mouse(t);
    var g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    final btns = sent.where((m) => m['t'] == 'btn').map((m) => m['d']).toList();
    expect(btns, [true, false]);
    expect(sent.where((m) => m['t'] == 'move'), isNotEmpty);

    sent.clear();
    await t.pump(const Duration(seconds: 1));
    g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 100));
    await g.moveBy(const Offset(40, 0));
    await t.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(40, 0));
    await g.up();
    expect(sent.where((m) => m['t'] == 'btn'), isEmpty);
  });

  Future<List<Map<String, Object?>>> keyboard(WidgetTester t) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: KeyboardPanel(send: sent.add, onClose: () {}),
          ),
        ),
      ),
    );
    await t.pump();
    return sent;
  }

  final editKey = find.byKey(const ValueKey('shortcut-edit'));

  testWidgets('键盘栏：打的字马上发到电脑，键盘栏里不再出输入框，快捷键一直在', (t) async {
    final sent = await keyboard(t);
    final field = t.state(find.byType(EditableText));
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200B你好', selection: TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expect(sent.last, {'t': 'text', 's': '你好'});
    expect(find.byKey(const ValueKey('keyboard-input')), findsNothing);
    expect(editKey, findsOneWidget);
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
    expect(t.testTextInput.isVisible, isTrue);
  });

  testWidgets('键盘栏：拼音拼到一半先不发，选好字再发；退格、回车照发', (t) async {
    final sent = await keyboard(t);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '\u200Bni',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3),
      ),
    );
    await t.pump();
    expect(sent, isEmpty);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200B你', selection: TextSelection.collapsed(offset: 2)),
    );
    await t.pump();
    expect(sent.last, {'t': 'text', 's': '你'});
    t.testTextInput.updateEditingValue(const TextEditingValue(text: '', selection: TextSelection.collapsed(offset: 0)));
    await t.pump();
    expect(sent.last, {
      't': 'key',
      'k': ['backspace'],
    });
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pump();
    expect(sent.last, {
      't': 'key',
      'k': ['enter'],
    });
  });

  testWidgets('键盘栏收起再展开，收字的输入框不重建（手机键盘不收）', (t) async {
    await keyboard(t);
    final field = t.state(find.byType(EditableText));
    await t.tap(find.byKey(const ValueKey('shortcut-collapse')));
    await t.pump();
    expect(editKey, findsNothing);
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
    await t.tap(find.byKey(const ValueKey('shortcut-expand')));
    await t.pump();
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
  });

  test('按住时间最短 0.1 秒', () {
    expect(LivePrefs.holdMsMin, 100);
    expect(LivePrefs.fromJson({'hms': 100}).holdMs, 100);
    expect(LivePrefs.fromJson({'hms': 20}).holdMs, 100);
  });

  test('按住再拖的设置能存能读', () {
    final p = LivePrefs.fromJson(LivePrefs(holdDrag: false, holdMs: 800, bgAudio: false, bgSilent: false).toJson());
    expect(p.holdDrag, isFalse);
    expect(p.holdMs, 800);
    expect(p.bgAudio, isFalse);
    expect(p.bgSilent, isFalse);
    final d = LivePrefs.fromJson({});
    expect(d.holdDrag, isTrue);
    expect(d.holdMs, 500);
    expect(d.bgAudio, isTrue);
    expect(d.bgSilent, isTrue);
  });
}
