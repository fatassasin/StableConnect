import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stableconnect/live/pc_shortcuts.dart';
import 'package:stableconnect/live/shortcuts.dart';

void main() {
  final all = [for (final (_, keys) in pcKeyGroups) ...keys];

  test('每个能选的键：电脑端都认得，不重复，都有显示的字', () {
    expect(all.toSet().length, all.length);
    final cs = File('../src/StableConnect.Remote/InputInjector.cs').readAsStringSync();
    final known = {for (final m in RegExp(r'\["(\w+)"\] = ').allMatches(cs)) m[1]!};
    for (final k in all) {
      final ok = k.length == 1 || known.contains(k) || RegExp(r'^f([1-9]|1\d|2[0-4])$').hasMatch(k);
      expect(ok, isTrue, reason: '电脑端不认得 $k');
      if (k.length > 1 && !k.startsWith(RegExp(r'f\d'))) {
        expect(keyLabel(k), isNot(k.toUpperCase()), reason: '$k 没有显示的字');
      }
    }
  });

  test('接了实体键盘录快捷键：小键盘、F13 以后、多媒体键都认得', () {
    expect(hardwareKeyName(LogicalKeyboardKey.numpadAdd), 'numadd');
    expect(hardwareKeyName(LogicalKeyboardKey.numpad7), 'num7');
    expect(hardwareKeyName(LogicalKeyboardKey.numpadEnter), 'numenter');
    expect(hardwareKeyName(LogicalKeyboardKey.f24), 'f24');
    expect(hardwareKeyName(LogicalKeyboardKey.mediaPlayPause), 'mediaplay');
    expect(hardwareKeyName(LogicalKeyboardKey.minus), '-');
  });

  testWidgets('编辑快捷键：每一组都点得开、每个键都在，最窄的手机也排得下；保存后存对', (t) async {
    t.view.physicalSize = const Size(750, 1334);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    Object? result;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showDialog<Object>(
              context: context,
              builder: (_) => PcShortcutDialog(initial: PcShortcut('缩小', ['ctrl', '-'], 'star')),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('pcs-key--')), findsOneWidget); // 打开就在"-"那一组
    for (final (i, (_, keys)) in pcKeyGroups.indexed) {
      await t.ensureVisible(find.byKey(ValueKey('pcs-group-$i')));
      await t.tap(find.byKey(ValueKey('pcs-group-$i')));
      await t.pumpAndSettle();
      for (final k in keys) {
        expect(find.byKey(ValueKey('pcs-key-$k')), findsOneWidget, reason: k);
      }
    }
    await t.ensureVisible(find.byKey(const ValueKey('pcs-group-6')));
    await t.tap(find.byKey(const ValueKey('pcs-group-6')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const ValueKey('pcs-key-numadd')));
    await t.tap(find.byKey(const ValueKey('pcs-key-numadd')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const ValueKey('pcs-save')));
    await t.tap(find.byKey(const ValueKey('pcs-save')));
    await t.pumpAndSettle();
    expect(((result as dynamic).shortcut as PcShortcut).keys, ['ctrl', 'numadd']);
  });
}
