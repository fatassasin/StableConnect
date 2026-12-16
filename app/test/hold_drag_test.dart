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

  testWidgets('触控：没按够时间就滑动还是触摸（滚动），按住不动抬起还是触摸长按', (t) async {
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
    expect(sent.map(state).toList(), ['down', 'up']);
  });

  testWidgets('触控：关掉"按住再拖"就一直是触摸', (t) async {
    final sent = await touch(t, hold: false);
    final g = await t.startGesture(const Offset(200, 200));
    await t.pump(const Duration(milliseconds: 800));
    await g.moveBy(const Offset(60, 0));
    await g.up();
    expect(sent.every((m) => m['t'] == 'touch'), isTrue);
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

  Future<List<Map<String, Object?>>> keyboard(WidgetTester t, {bool input = true}) async {
    final sent = <Map<String, Object?>>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: KeyboardPanel(send: sent.add, onClose: () {}, showInput: input),
          ),
        ),
      ),
    );
    await t.pump();
    return sent;
  }

  final inputBox = find.byKey(const ValueKey('keyboard-input'));
  final editKey = find.byKey(const ValueKey('shortcut-edit'));
  String echo(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('keyboard-echo'))).data!;

  testWidgets('键盘栏输入框：打字时快捷键换成输入框，字照样马上发；停一会儿换回快捷键，键盘不收', (t) async {
    final sent = await keyboard(t);
    expect(inputBox, findsNothing);
    expect(editKey, findsOneWidget);
    final field = t.state(find.byType(EditableText));

    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200B你好', selection: TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expect(sent.last, {'t': 'text', 's': '你好'});
    expect(inputBox, findsOneWidget);
    expect(editKey, findsNothing);
    expect(echo(t), '你好');
    // 占掉快捷键那一排，在小三角左边
    final tri = t.getRect(find.byKey(const ValueKey('shortcut-collapse')));
    expect(t.getRect(inputBox).right, lessThanOrEqualTo(tri.left));
    expect(t.getSize(inputBox).width, greaterThan(400));
    // 换样子不能把手机键盘收起来
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
    expect(t.testTextInput.isVisible, isTrue);

    await t.pump(const Duration(milliseconds: 2600));
    expect(inputBox, findsNothing);
    expect(editKey, findsOneWidget);
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);
  });

  testWidgets('读取电脑输入框：打字后问电脑，输入框里显示电脑那边光标前的字；读不到就显示这次打的字', (t) async {
    final sent = <Map<String, Object?>>[];
    final pcField = ValueNotifier<String?>(null);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: KeyboardPanel(send: sent.add, onClose: () {}, readField: true, pcField: pcField),
          ),
        ),
      ),
    );
    await t.pump();
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200Bab', selection: TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expect(echo(t), 'ab');
    expect(sent.where((m) => m['t'] == 'field'), isEmpty);
    await t.pump(const Duration(milliseconds: 300));
    expect(sent.last, {'t': 'field'});
    pcField.value = '以前写的\nab';
    await t.pump();
    expect(echo(t), '以前写的 ab');
    // 电脑还没回时又打的字接在后面；退格先删它
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200Bc', selection: TextSelection.collapsed(offset: 2)),
    );
    await t.pump();
    expect(echo(t), '以前写的 abc');
    // 读不到（密码框、不给读的程序）：只显示这次打的字
    pcField.value = null;
    await t.pump();
    expect(echo(t), 'abc');
    await t.pump(const Duration(milliseconds: 2600));
    expect(inputBox, findsNothing);
  });

  testWidgets('键盘栏收起时打字也出输入框（浮在小三角左边，半透明黑），停一会儿又只剩小三角', (t) async {
    final sent = await keyboard(t);
    await t.tap(find.byKey(const ValueKey('shortcut-collapse')));
    await t.pump();
    expect(editKey, findsNothing);
    final field = t.state(find.byType(EditableText));

    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200Bhi', selection: TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expect(sent.last, {'t': 'text', 's': 'hi'});
    expect(inputBox, findsOneWidget);
    expect(editKey, findsNothing);
    final tri = t.getRect(find.byKey(const ValueKey('shortcut-expand')));
    expect(t.getRect(inputBox).right, lessThanOrEqualTo(tri.left));
    final box = t.widget<Container>(inputBox).decoration! as BoxDecoration;
    expect(box.color, Colors.black54);
    expect(identical(t.state(find.byType(EditableText)), field), isTrue);

    await t.pump(const Duration(milliseconds: 2600));
    expect(inputBox, findsNothing);
    expect(find.byKey(const ValueKey('shortcut-expand')), findsOneWidget);
    // 展开回去（收起状态是记住的，别影响后面的测试）
    await t.tap(find.byKey(const ValueKey('shortcut-expand')));
    await t.pump();
  });

  testWidgets('键盘栏输入框：拼音拼到一半就出现、先不发，拼完之前不换回去；回车马上换回快捷键', (t) async {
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
    expect(inputBox, findsOneWidget);
    await t.pump(const Duration(milliseconds: 5000));
    expect(inputBox, findsOneWidget);

    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200B你', selection: TextSelection.collapsed(offset: 2)),
    );
    await t.pump();
    expect(sent.last, {'t': 'text', 's': '你'});
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pump();
    expect(sent.last, {
      't': 'key',
      'k': ['enter'],
    });
    expect(inputBox, findsNothing);
    expect(editKey, findsOneWidget);
  });

  testWidgets('键盘栏输入框：打的字全删光了（拼音拼到一半删光也一样）马上换回快捷键', (t) async {
    final sent = await keyboard(t);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200Bab', selection: TextSelection.collapsed(offset: 3)),
    );
    await t.pump();
    expect(inputBox, findsOneWidget);
    Future<void> backspace() async {
      t.testTextInput.updateEditingValue(
        const TextEditingValue(text: '', selection: TextSelection.collapsed(offset: 0)),
      );
      await t.pump();
    }

    await backspace();
    expect(echo(t), 'a');
    expect(inputBox, findsOneWidget);
    await backspace();
    expect(sent.last, {
      't': 'key',
      'k': ['backspace'],
    });
    expect(inputBox, findsNothing);
    expect(editKey, findsOneWidget);

    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '\u200Bn',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 1, end: 2),
      ),
    );
    await t.pump();
    expect(inputBox, findsOneWidget);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200B', selection: TextSelection.collapsed(offset: 1)),
    );
    await t.pump();
    expect(inputBox, findsNothing);
  });

  testWidgets('键盘栏输入框：关掉"打字时显示输入框"就一直是快捷键', (t) async {
    final sent = await keyboard(t, input: false);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(text: '\u200Babc', selection: TextSelection.collapsed(offset: 4)),
    );
    await t.pump();
    expect(sent.last, {'t': 'text', 's': 'abc'});
    expect(inputBox, findsNothing);
    expect(editKey, findsOneWidget);
  });

  testWidgets('编辑键盘栏页里能开关"打字时显示输入框"，实时画面跟着变', (t) async {
    t.view.physicalSize = const Size(800, 1600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var show = false;
    final got = <bool>[];
    await t.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: KeyboardPanel(
                send: (_) {},
                onClose: () {},
                showInput: show,
                onInputChanged: (v) {
                  got.add(v);
                  setState(() => show = v);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump();
    await t.ensureVisible(editKey);
    await t.pump();
    await t.tap(editKey);
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 60));
    }
    final toggle = find.byKey(const ValueKey('editor-kb-input'));
    expect(toggle, findsOneWidget);
    await t.tap(toggle);
    await t.pump(const Duration(milliseconds: 300));
    expect(got, [true]);
    expect(show, isTrue);
    await t.tap(toggle);
    await t.pump(const Duration(milliseconds: 300));
    expect(got, [true, false]);
  });

  test('按住时间最短 0.1 秒', () {
    expect(LivePrefs.holdMsMin, 100);
    expect(LivePrefs.fromJson({'hms': 100}).holdMs, 100);
    expect(LivePrefs.fromJson({'hms': 20}).holdMs, 100);
  });

  test('按住再拖、输入框的设置能存能读', () {
    final p = LivePrefs.fromJson(
      LivePrefs(holdDrag: false, holdMs: 800, kbInput: false, kbRead: false, bgAudio: false).toJson(),
    );
    expect(p.holdDrag, isFalse);
    expect(p.holdMs, 800);
    expect(p.kbInput, isFalse);
    expect(p.kbRead, isFalse);
    expect(p.bgAudio, isFalse);
    final d = LivePrefs.fromJson({});
    expect(d.holdDrag, isTrue);
    expect(d.holdMs, 500);
    expect(d.kbInput, isTrue);
    expect(d.kbRead, isTrue);
    expect(d.bgAudio, isTrue);
  });
}
