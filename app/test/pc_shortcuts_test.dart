import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stableconnect/api.dart';
import 'package:stableconnect/live/live_prefs.dart';
import 'package:stableconnect/live/pc_shortcuts.dart';
import 'package:stableconnect/live/pc_volume.dart';
import 'package:stableconnect/screens/live_screen.dart';
import 'package:stableconnect/ui/adaptive.dart';
import 'package:stableconnect/ui/neu.dart';

void main() {
  test('快捷键、电脑音量默认不在顶栏：以前存的设置里没有它们时也不会自己冒出来', () {
    final old = LivePrefs.fromJson({
      'barOrder': ['input', 'keyboard', 'speaker', 'mic', 'settings', 'quality', 'fps', 'reconnect'],
      'barOff': ['reconnect'],
    });
    expect(old.onBar('shortcuts'), isFalse);
    expect(old.onBar('pcvol'), isFalse);
    expect(old.barOrder.indexOf('shortcuts'), old.barOrder.indexOf('keyboard') + 1);
    expect(old.barOrder.indexOf('pcvol'), old.barOrder.indexOf('mic') + 1);
    // 打开后存起来，下次读还是开着
    old.setOnBar('shortcuts', true);
    old.setOnBar('pcvol', true);
    final again = LivePrefs.fromJson(old.toJson());
    expect(again.onBar('shortcuts'), isTrue);
    expect(again.onBar('pcvol'), isTrue);
    expect(LivePrefs().onBar('shortcuts'), isFalse);
  });

  test('自带的快捷键：前 4 个开着、后 3 个关着；存了再读一样', () {
    final d = PcShortcutStore.defaults();
    expect(d.where((s) => s.on).map((s) => s.name), ['显示桌面', '切换窗口', '任务管理器', '截图']);
    expect(d.where((s) => !s.on).map((s) => s.name), ['打开文件夹', '关闭窗口', '切换输入法']);
    expect(d[2].combo, 'Ctrl+Shift+Esc');
    final back = PcShortcut.fromJson(d[6].toJson())!;
    expect((back.name, back.icon, back.on), ('切换输入法', 'language', false));
    expect(back.keys, ['win', 'space']);
    final mine = PcShortcut.fromJson({
      'n': '',
      'k': ['ctrl', 'shift', 't'],
      'i': '不认识',
    })!;
    expect((mine.name, mine.icon, mine.on), ('Ctrl + Shift + T', 'star', true));
    final icons = pcShortcutIconGroups.expand((g) => g.$2).toList();
    expect(pcShortcutIconIds.length, icons.length); // 图标名不重复
    expect({for (final (_, icon) in icons) icon}.length, icons.length); // 图标也不重复
    for (final (group, icons) in pcShortcutIconGroups) {
      expect(icons.length % 4, 0, reason: group); // 一行 4 个，行行排满
    }
    // 电脑操作的默认图标都在能选的图标里
    for (final o in pcOps) {
      expect(pcShortcutIconIds, contains(o.icon), reason: o.id);
    }
  });

  test('电脑操作的快捷键：存了再读一样；不认识的操作丢掉；菜单右边写分类', () {
    final lock = PcShortcut.op('lock');
    expect((lock.name, lock.icon, lock.combo, lock.keys), ('锁屏', 'lock', '电源', const <String>[]));
    final back = PcShortcut.fromJson(lock.toJson())!;
    expect((back.op, back.name, back.icon, back.on), ('lock', '锁屏', 'lock', true));
    final app = PcShortcut.fromJson(PcShortcut.op(pcAppOp('记事本'), name: '写字').toJson())!;
    expect((app.op, app.name, app.icon, app.combo), ('app:记事本', '写字', 'apps', '打开程序'));
    expect(PcShortcut.fromJson({'n': 'x', 'k': [], 'o': 'format-c'}), isNull);
    // 老的组合键快捷键（没有 o）照旧
    expect(PcShortcut.fromJson(PcShortcutStore.defaults().first.toJson())!.op, isNull);
  });

  Future<void> openDialog(WidgetTester t, void Function(Object?) onResult) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async =>
                onResult(await showDialog<Object>(context: context, builder: (_) => const PcShortcutDialog())),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  testWidgets('添加快捷键：选 Alt + F4，不填名字就用按键当名字；图标点进去整页选', (t) async {
    Object? result;
    await openDialog(t, (r) => result = r);
    // 没选"再按的键"就保存：不关，提示变红
    await t.tap(find.byKey(const ValueKey('pcs-save')));
    await t.pumpAndSettle();
    expect(find.byType(PcShortcutDialog), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('pcs-mod-alt')));
    await t.tap(find.byKey(const ValueKey('pcs-group-3'))); // F 键
    await t.pump();
    await t.tap(find.byKey(const ValueKey('pcs-key-f4')));
    await t.pump();
    final preview = find.byKey(const ValueKey('pcs-preview'));
    expect(find.descendant(of: preview, matching: find.text('Alt')), findsOneWidget);
    expect(find.descendant(of: preview, matching: find.text('F4')), findsOneWidget);

    // 图标：整页
    await t.ensureVisible(find.byKey(const ValueKey('pcs-icon-row')));
    await t.tap(find.byKey(const ValueKey('pcs-icon-row')));
    await t.pumpAndSettle();
    expect(find.byType(PcIconPickerPage), findsOneWidget);
    expect(find.text('选择图标'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('pcs-icon-close')));
    await t.pumpAndSettle();
    expect(find.byType(PcIconPickerPage), findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('pcs-icon-row')),
        matching: find.byIcon(Icons.cancel_presentation_outlined),
      ),
      findsOneWidget,
    );

    await t.ensureVisible(find.byKey(const ValueKey('pcs-save')));
    await t.tap(find.byKey(const ValueKey('pcs-save')));
    await t.pumpAndSettle();
    expect(result, isNotNull);
    final s = (result as dynamic).shortcut as PcShortcut;
    expect((s.name, s.icon), ('Alt + F4', 'close'));
    expect(s.keys, ['alt', 'f4']);
  });

  testWidgets('添加快捷键：换成"电脑操作"，点"锁屏"自动填名字和图标', (t) async {
    Object? result;
    await openDialog(t, (r) => result = r);
    await t.tap(find.byKey(const ValueKey('pcs-kind-op')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pcs-mod-alt')), findsNothing); // 组合键的选项收起来了
    // 没选操作就保存：不关
    await t.ensureVisible(find.byKey(const ValueKey('pcs-save')));
    await t.tap(find.byKey(const ValueKey('pcs-save')));
    await t.pumpAndSettle();
    expect(find.text('还没选操作'), findsOneWidget);
    await t.ensureVisible(find.byKey(const ValueKey('pcs-op-restart')));
    await t.tap(find.byKey(const ValueKey('pcs-op-restart')));
    await t.pump();
    expect(find.widgetWithText(TextField, '重启'), findsOneWidget);
    // 改了名字后再换操作：名字不被覆盖，图标跟着换
    await t.enterText(find.byKey(const ValueKey('pcs-name')), '重开');
    await t.tap(find.byKey(const ValueKey('pcs-op-lock')));
    await t.pump();
    expect(find.widgetWithText(TextField, '重开'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('pcs-opgroup-3'))); // 声音和播放
    await t.pump();
    expect(find.byKey(const ValueKey('pcs-op-mute')), findsOneWidget);
    expect(find.byKey(const ValueKey('pcs-op-lock')), findsNothing);
    await t.ensureVisible(find.byKey(const ValueKey('pcs-save')));
    await t.tap(find.byKey(const ValueKey('pcs-save')));
    await t.pumpAndSettle();
    final s = (result as dynamic).shortcut as PcShortcut;
    expect((s.op, s.name, s.icon), ('lock', '重开', 'lock'));
  });

  testWidgets('电脑操作 → 打开程序：最后有"添加程序…"，点开是和主页一样的管理程序页', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<Object>(
              context: context,
              builder: (_) => PcShortcutDialog(api: api),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('pcs-kind-op')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('pcs-opgroup-1'))); // 打开程序
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300))); // 读程序列表（连不上 = 空）
    await t.pump();
    final add = find.byKey(const ValueKey('pcs-add-app'));
    await t.ensureVisible(add);
    await t.tap(add);
    await t.pumpAndSettle();
    expect(find.text('自己填路径'), findsOneWidget);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('编辑快捷键：开关一列对齐，打开"打开文件夹"后返回改好的列表', (t) async {
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    List<PcShortcut>? result;
    final list = [
      ...PcShortcutStore.defaults(),
      PcShortcut('重新打开刚关掉的那个网页标签页', ['ctrl', 'shift', 't'], 'refresh'),
    ];
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showPcShortcutEditor(context, null, list),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    final rights = [for (var i = 0; i < 8; i++) t.getRect(find.byKey(ValueKey('pcs-toggle-$i'))).right];
    expect(rights.toSet().length, 1); // 名字长短不一，开关都在同一列
    expect(find.text('重新打开刚关掉的那个网页标签页'), findsOneWidget);
    expect(t.takeException(), isNull); // 没有字挤出去
    await t.tap(find.byKey(const ValueKey('pcs-toggle-4')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('pcs-done')));
    await t.pumpAndSettle();
    expect(result, isNotNull);
    expect(result![4].on, isTrue);
    expect(list[4].on, isFalse); // 原来的没被改
  });

  testWidgets('顶栏：快捷键菜单列出开着的几个 + 编辑；电脑音量点开是一根滑动条', (t) async {
    t.view.physicalSize = const Size(2732, 2048);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    Neu.light = false;
    final api = RemoteApi(host: '127.0.0.1', port: 1, token: 'x');
    await t.runAsync(() async {
      // 和 App 一样整个界面按 iPad 放大：卡片位置要按放大后的算
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) => AdaptiveScale(child: child!),
          home: LiveScreen(api: api, preview: true),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await t.pump();
    final state = t.state(find.byType(LiveScreen)) as dynamic;
    expect(find.byKey(const ValueKey('bar-shortcuts')), findsNothing); // 默认不在顶栏
    (state.prefsForTest as LivePrefs)
      ..setOnBar('shortcuts', true)
      ..setOnBar('pcvol', true);
    state.setState(() {});
    await t.pump();

    await t.tap(find.byKey(const ValueKey('bar-shortcuts')));
    await t.pumpAndSettle();
    expect(find.text('显示桌面'), findsOneWidget);
    expect(find.text('Win+D'), findsOneWidget);
    expect(find.text('打开文件夹'), findsNothing); // 关着的不显示
    expect(find.text('编辑快捷键…'), findsOneWidget);
    await t.tapAt(const Offset(20, 900));
    await t.pumpAndSettle();

    await t.tap(find.byKey(const ValueKey('bar-pcvol')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byType(PcVolumeSlider), findsOneWidget);
    // 紧贴在顶部工具栏下面（不会偏到下面去）
    final barBottom = t.getRect(find.byIcon(Icons.close)).bottom;
    final card = t.getRect(find.ancestor(of: find.byType(PcVolumeSlider), matching: find.byType(Material)).first);
    expect(card.top, greaterThan(barBottom - 1));
    expect(card.top, lessThan(barBottom + 60));
    // 贴着那一排按钮的下边，不管下面有没有网络信息那一行
    expect(card.top, lessThanOrEqualTo(t.getRect(find.byKey(const ValueKey('net-badge'))).top + 1));
    expect(find.byIcon(Icons.volume_off), findsNothing); // 没有静音按钮
    expect(t.takeException(), isNull);
    await t.tapAt(const Offset(20, 900));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 4));
    await t.pumpWidget(const SizedBox());
  });
}
