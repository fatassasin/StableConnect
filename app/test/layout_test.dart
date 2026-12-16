import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/layout/home_layout.dart';
import 'package:stableconnect/layout/layout_editor_screen.dart';

void main() {
  test('默认布局存成 JSON 再读回来不变', () {
    final json = jsonEncode(HomeLayout.defaults.toJson());
    final back = HomeLayout.fromJson(jsonDecode(json))!;
    expect(jsonEncode(back.toJson()), json);
    expect(back.sections.map((s) => s.title), ['电源', '声音和播放', '剪贴板和屏幕', '照片和视频', '打开程序']);
  });

  test('读布局：坏的条目、不认识的图标、更新的版本', () {
    final l = HomeLayout.fromJson({
      'version': 1,
      'features': HomeLayout.features,
      'sections': [
        {
          'title': 'A',
          'items': [
            {'action': 'lock', 'icon': '不存在的图标', 'label': '  '},
            {'label': '没有 action'},
            'not a map',
          ],
        },
        42,
      ],
    })!;
    expect(l.sections.length, 1);
    expect(l.sections.first.items.single.action, 'lock');
    expect(l.sections.first.items.single.icon, isNull);
    expect(l.sections.first.items.single.label, isNull);
    expect(HomeLayout.fromJson({'version': 99, 'sections': []}), isNull);
    expect(HomeLayout.fromJson('乱码'), isNull);
  });

  test('老布局升级：去掉"实时画面"按钮，加上"照片和视频"分组', () {
    final l = HomeLayout.fromJson({
      'version': 1,
      'sections': [
        {
          'title': '电源',
          'items': [
            {'action': 'live'},
            {'action': 'lock'},
          ],
        },
        {'title': '打开程序', 'apps': true, 'items': []},
      ],
    })!;
    expect(l.sections.map((s) => s.title), ['电源', '照片和视频', '打开程序']);
    expect(l.sections.first.items.map((i) => i.action), ['lock']);
    expect(l.sections[1].items.map((i) => i.action), ['photo-up', 'photo-down']);
    // 升级后再存再读不会重复加
    final again = HomeLayout.fromJson(l.toJson())!;
    expect(again.sections.length, 3);
    expect(again.toJson()['features'], HomeLayout.features);
  });

  test('主页显示：隐藏的、电脑上没有的程序不显示；新程序自动进"打开程序"；空分组不显示', () {
    final layout = HomeLayout([
      LayoutSection(
        title: '常用',
        items: [
          const LayoutItem(action: 'lock', label: '锁上'),
          const LayoutItem(action: 'mute', hidden: true),
          LayoutItem(action: appAction('已删掉的程序')),
        ],
      ),
      const LayoutSection(
        title: '空的',
        items: [LayoutItem(action: 'next', hidden: true)],
      ),
      LayoutSection(
        title: '程序',
        apps: true,
        items: [LayoutItem(action: appAction('记事本'))],
      ),
    ]);
    final shown = resolveLayout(layout, ['记事本', '计算器']);
    expect(shown.map((s) => s.$1), ['常用', '程序']);
    expect(shown[0].$2.map((b) => b.label), ['锁上']);
    expect(shown[1].$2.map((b) => b.label), ['记事本', '计算器']);
  });

  Future<LayoutEditorScreenState> openEditor(WidgetTester tester, List<HomeLayout?> saved) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => LayoutEditorScreen(
                      initial: HomeLayout.defaults,
                      apps: const ['记事本'],
                      onSave: (l) async => saved.add(l),
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return tester.state<LayoutEditorScreenState>(find.byType(LayoutEditorScreen));
  }

  testWidgets('编辑主页：隐藏按钮、拖到别的分组、保存', (tester) async {
    final saved = <HomeLayout?>[];
    final editor = await openEditor(tester, saved);

    // 电脑上的程序自动出现在"打开程序"分组里
    expect(editor.layout.sections.last.items.single.action, appAction('记事本'));

    // 隐藏"锁屏"
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('button-锁屏')), matching: find.byTooltip('隐藏')));
    await tester.pump();
    expect(find.text('已隐藏'), findsOneWidget);

    // 行的顺序：0 电源, 1-5 电源的按钮, 6 声音和播放, 7 音量− ……
    // 把"音量 −"拖到"声音和播放"标题上面 → 它就到了"电源"分组的最后
    editor.reorder(7, 6);
    await tester.pump();
    expect(editor.layout.sections[0].items.last.action, 'vol-down');
    expect(editor.layout.sections[1].items.first.action, 'vol-up');

    // 按钮拖到最上面：第一行还得是分组标题
    editor.reorder(1, 0);
    await tester.pump();
    expect(editor.layout.sections.first.title, '电源');

    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved.length, 1);
    final s = saved.single!;
    expect(s.sections[0].items.firstWhere((i) => i.action == 'lock').hidden, isTrue);
    expect(find.byType(LayoutEditorScreen), findsNothing); // 保存后回到主页
  });

  testWidgets('编辑主页：改名换图标、删除分组、不保存离开要确认', (tester) async {
    final saved = <HomeLayout?>[];
    final editor = await openEditor(tester, saved);

    await tester.ensureVisible(find.text('静音'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('静音'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '安静');
    await tester.tap(find.byIcon(Icons.star_outline_rounded));
    await tester.tap(find.text('好'));
    await tester.pumpAndSettle();
    final mute = editor.layout.sections[1].items.firstWhere((i) => i.action == 'mute');
    expect(mute.label, '安静');
    expect(mute.icon, 'star');
    expect(find.text('原来叫「静音」'), findsOneWidget);

    await tester.drag(find.byType(ReorderableListView), const Offset(0, 3000)); // 回到最上面
    await tester.pumpAndSettle();
    // 删除"电源"分组（里面有按钮，要确认）
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('section-电源')), matching: find.byTooltip('删除分组')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(editor.layout.sections.map((s) => s.title), ['声音和播放', '剪贴板和屏幕', '照片和视频', '打开程序']);

    // 有改动时按返回：先问
    await tester.tap(find.byKey(const ValueKey('editor-back')));
    await tester.pumpAndSettle();
    expect(find.text('不保存就离开？'), findsOneWidget);
    await tester.tap(find.text('不保存'));
    await tester.pumpAndSettle();
    expect(find.byType(LayoutEditorScreen), findsNothing);
    expect(saved, isEmpty);
  });

  testWidgets('编辑主页：鼠标 / 手指慢慢点眼睛（按下后画面重画过）只切换显示，不弹改名改图标；点眼睛方框的边角也一样', (t) async {
    final editor = await openEditor(t, []);
    final eye = find.descendant(of: find.byKey(const ValueKey('button-锁屏')), matching: find.byTooltip('隐藏'));
    final box = t.getRect(eye);
    for (final (at, hidden) in [(box.center, true), (box.topLeft + const Offset(2, 2), false)]) {
      final g = await t.startGesture(at, kind: PointerDeviceKind.mouse);
      await t.pump(const Duration(milliseconds: 80)); // 按下去：外面那行变成凹下的样子
      await g.up();
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      final lock = editor.layout.sections[0].items.firstWhere((i) => i.action == 'lock');
      expect(lock.hidden, hidden);
    }
  });
}
