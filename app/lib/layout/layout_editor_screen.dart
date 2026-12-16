import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../screens/home_tab.dart' show actionIcon;
import '../ui/neu.dart';
import '../ui/reach_icons.dart';
import '../ui/sfx.dart';
import '../ui/toast.dart';
import 'home_layout.dart';

/// "编辑主页"：所有分组和按钮排成一列，按住右边的 ≡ 上下拖动排序
/// （按钮拖过分组标题，就换到那个分组里）。
/// 点按钮改名字、换图标；眼睛 = 隐藏/显示；右上角保存。
/// "打开程序"分组标题上的"加到列表"图标 = 管理程序：从电脑装的程序里挑、自己填路径，也能删掉默认的记事本、计算器。
class LayoutEditorScreen extends StatefulWidget {
  const LayoutEditorScreen({
    super.key,
    required this.initial,
    required this.apps,
    required this.onSave,
    this.onLiveSettings,
    this.api,
  });

  /// 连着的电脑：有的话"打开程序"分组里可以加程序、删程序（马上存到电脑的 config.json）
  final RemoteApi? api;

  final HomeLayout initial;

  /// 电脑上配置的程序（"添加按钮"里能选）
  final List<String> apps;

  /// 保存到电脑。layout 为 null = 恢复默认。出错时抛异常，留在编辑页
  final Future<void> Function(HomeLayout? layout) onSave;

  /// 打开实时画面的设置（不用先连上画面；改了马上保存，和主页布局一样存在电脑上）
  final VoidCallback? onLiveSettings;

  @override
  State<LayoutEditorScreen> createState() => LayoutEditorScreenState();
}

/// 编辑时的一行：分组标题或按钮
sealed class _Row {
  _Row() : key = UniqueKey();
  final Key key;
}

class _Header extends _Row {
  _Header(this.title, {this.apps = false});
  String title;
  final bool apps;
}

class _Button extends _Row {
  _Button(this.item);
  LayoutItem item;
}

class LayoutEditorScreenState extends State<LayoutEditorScreen> {
  late List<_Row> _rows;
  late List<String> _apps = widget.apps;
  bool _dirty = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _rows = _flatten(widget.initial.withNewApps(widget.apps));
  }

  static List<_Row> _flatten(HomeLayout layout) => [
    for (final s in layout.sections) ...[_Header(s.title, apps: s.apps), for (final i in s.items) _Button(i)],
  ];

  /// 现在编辑出来的布局
  HomeLayout get layout {
    final sections = <LayoutSection>[];
    _Header? header;
    var items = <LayoutItem>[];
    void flush() {
      if (header != null) sections.add(LayoutSection(title: header.title, items: items, apps: header.apps));
    }

    for (final r in _rows) {
      switch (r) {
        case _Header():
          flush();
          header = r;
          items = [];
        case _Button():
          items.add(r.item);
      }
    }
    flush();
    return HomeLayout(sections);
  }

  void _change(VoidCallback f) => setState(() {
    f();
    _dirty = true;
  });

  // ── 拖动排序 ────────────────────────────────────────────────────────────

  /// to 已经是"把 from 拿掉之后"的位置。（测试里直接调用）
  void reorder(int from, int to) {
    if (to == from) return;
    _change(() {
      final row = _rows.removeAt(from);
      _rows.insert(to, row);
      // 第一行必须是分组标题：按钮被拖到了最上面，就把它后面的第一个标题挪上来
      if (_rows.first is! _Header) {
        final h = _rows.indexWhere((r) => r is _Header);
        if (h > 0) _rows.insert(0, _rows.removeAt(h));
      }
    });
  }

  // ── 按钮 ────────────────────────────────────────────────────────────────

  Future<void> _editButton(_Button row) async {
    final def = findAction(row.item.action, _apps);
    final result = await showModalBottomSheet<_ButtonEdit>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ButtonSheet(item: row.item, def: def),
    );
    if (result == null || !mounted) return;
    _change(() {
      if (result.delete) {
        _rows.remove(row);
      } else {
        row.item = result.item!;
      }
    });
  }

  Future<void> _addButton() async {
    final headers = [
      for (final r in _rows)
        if (r is _Header) r,
    ];
    if (headers.isEmpty) {
      _change(() => _rows.add(_Header('新分组')));
      headers.add(_rows.last as _Header);
    }
    final picked = await showModalBottomSheet<(String, _Header)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AddSheet(
        apps: _apps,
        used: layout.referenced,
        sections: [for (final h in headers) h.title],
        onPick: (action, sectionIndex) => (action, headers[sectionIndex]),
      ),
    );
    if (picked == null || !mounted) return;
    final (action, header) = picked;
    _change(() {
      // 放到那个分组的最后
      var at = _rows.indexOf(header) + 1;
      while (at < _rows.length && _rows[at] is _Button) {
        at++;
      }
      _rows.insert(at, _Button(LayoutItem(action: action)));
    });
  }

  // ── 分组 ────────────────────────────────────────────────────────────────

  Future<String?> _askName(String title, String initial) async {
    final controller = TextEditingController(text: initial);
    final name = await showDialog<String>(
      context: context,
      useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 20,
          decoration: const InputDecoration(hintText: '分组名称'),
          onSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, controller.text), child: const Text('好')),
        ],
      ),
    );
    final trimmed = name?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _renameSection(_Header h) async {
    final name = await _askName('分组改名', h.title);
    if (name != null) _change(() => h.title = name);
  }

  Future<void> _addSection() async {
    final name = await _askName('新分组', '');
    if (name != null) _change(() => _rows.add(_Header(name)));
  }

  Future<void> _deleteSection(_Header h) async {
    final start = _rows.indexOf(h);
    var end = start + 1;
    while (end < _rows.length && _rows[end] is _Button) {
      end++;
    }
    final count = end - start - 1;
    if (count > 0) {
      final ok = await showDialog<bool>(
        context: context,
        useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
        builder: (ctx) => AlertDialog(
          title: Text('删除分组「${h.title}」？'),
          content: Text('里面的 $count 个按钮也会一起删掉。只想先不显示的话，可以点眼睛把按钮隐藏。'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
          ],
        ),
      );
      if (ok != true) return;
    }
    _change(() => _rows.removeRange(start, end));
  }

  // ── 保存 / 恢复默认 / 不保存就离开 ───────────────────────────────────────

  Future<void> _save({bool reset = false}) async {
    setState(() => _saving = true);
    try {
      await widget.onSave(reset ? null : layout);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        ReachToast.show(context, '保存失败', subtitle: '$e', kind: ToastKind.error);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resetToDefault() async {
    final ok = await showDialog<bool>(
      context: context,
      useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
      builder: (ctx) => AlertDialog(
        title: const Text('恢复默认布局？'),
        content: const Text('改过的顺序、名字、图标、分组都会还原成最开始的样子。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('恢复默认')),
        ],
      ),
    );
    if (ok == true) await _save(reset: true);
  }

  Future<bool> _confirmDiscard() async {
    final ok = await showDialog<bool>(
      context: context,
      useRootNavigator: false, // 弹在 App 自己里面（模拟器里不跑到手机框外面）
      builder: (ctx) => AlertDialog(
        title: const Text('不保存就离开？'),
        content: const Text('刚才的修改会丢掉。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('继续编辑')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('不保存')),
        ],
      ),
    );
    return ok == true;
  }

  // ── 程序（电脑上 config.json 的 Apps）────────────────────────────────────

  Future<void> _manageApps() async {
    final api = widget.api;
    if (api == null) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AppsSheet(
        api: api,
        apps: _apps,
        onAdded: (name) => _change(() {
          if (!_apps.contains(name)) _apps = [..._apps, name];
          final action = appAction(name);
          if (_rows.any((r) => r is _Button && r.item.action == action)) return;
          // 放进"打开程序"分组（没有就放最后一个分组）的最后
          final header =
              _rows.whereType<_Header>().where((h) => h.apps).firstOrNull ?? _rows.whereType<_Header>().lastOrNull;
          if (header == null) {
            _rows.add(_Header('打开程序', apps: true));
            _rows.add(_Button(LayoutItem(action: action)));
            return;
          }
          var at = _rows.indexOf(header) + 1;
          while (at < _rows.length && _rows[at] is _Button) {
            at++;
          }
          _rows.insert(at, _Button(LayoutItem(action: action)));
        }),
        onRemoved: (name) => _change(() {
          _apps = [..._apps]..remove(name);
          _rows.removeWhere((r) => r is _Button && r.item.action == appAction(name));
        }),
      ),
    );
  }

  // ── 界面 ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final canSave = !_saving && _dirty;
    return PopScope(
      canPop: !_dirty || _saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmDiscard() && context.mounted) {
          setState(() => _dirty = false);
          Navigator.of(context).pop(false);
        }
      },
      child: Scaffold(
        backgroundColor: Neu.bg,
        body: NeuPage(
          child: SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 6),
                  child: Row(
                    children: [
                      NeuButton(
                        key: const ValueKey('editor-back'),
                        onTap: () => Navigator.of(context).maybePop(),
                        width: 44,
                        height: 44,
                        radius: 22,
                        child: Center(child: Icon(Icons.chevron_left_rounded, size: 26, color: Neu.strong)),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Text(
                          '编辑主页',
                          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Neu.text),
                        ),
                      ),
                      PopupMenuButton<String>(
                        tooltip: '更多',
                        icon: Icon(Icons.more_horiz_rounded, color: Neu.sub),
                        color: Neu.p.dialog,
                        onSelected: (v) {
                          if (v == 'reset') _resetToDefault();
                        },
                        itemBuilder: (_) => const [PopupMenuItem(value: 'reset', child: Text('恢复默认布局'))],
                      ),
                      const SizedBox(width: 6),
                      Opacity(
                        opacity: canSave || _saving ? 1 : 0.45,
                        child: NeuButton(
                          key: const ValueKey('editor-save'),
                          onTap: canSave ? _save : null,
                          height: 44,
                          radius: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Center(
                            child: _saving
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2, color: Neu.strong),
                                  )
                                : Text(
                                    '保存',
                                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Neu.strong),
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                    header: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.onLiveSettings != null) ...[
                          NeuButton(
                            onTap: widget.onLiveSettings,
                            radius: 20,
                            padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
                            child: Row(
                              children: [
                                _IconWell(child: ReachIcon('live', size: 20, color: Neu.strong)),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('实时画面设置', style: TextStyle(fontSize: 15, color: Neu.text)),
                                      const SizedBox(height: 2),
                                      Text(
                                        '看哪块屏幕、分辨率、操作方式、指针和滚动速度…（改了马上保存）',
                                        style: TextStyle(fontSize: 11.5, color: Neu.p.rowSub),
                                      ),
                                    ],
                                  ),
                                ),
                                ReachIcon('chev', size: 18, color: Neu.sub),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                        ],
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                const TextSpan(text: '按住右边的 '),
                                WidgetSpan(
                                  alignment: PlaceholderAlignment.middle,
                                  child: Icon(Icons.drag_indicator_rounded, size: 15, color: Neu.faint),
                                ),
                                const TextSpan(text: ' 上下拖动排序，按钮拖过分组标题就换到那个分组。点按钮改名字和图标。'),
                              ],
                            ),
                            style: TextStyle(color: Neu.faint, fontSize: 12, height: 1.5),
                          ),
                        ),
                      ],
                    ),
                    proxyDecorator: (child, _, anim) => AnimatedBuilder(
                      animation: anim,
                      builder: (_, c) => Transform.scale(scale: 1 + 0.03 * anim.value, child: c),
                      child: Material(type: MaterialType.transparency, child: child),
                    ),
                    itemCount: _rows.length,
                    onReorderStart: (_) => Sfx.press(),
                    onReorderItem: reorder,
                    itemBuilder: (context, i) => _buildRow(context, i),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
                  child: Row(
                    children: [
                      Expanded(
                        child: NeuButton(
                          key: const ValueKey('add-section'),
                          onTap: _addSection,
                          height: 52,
                          radius: 20,
                          child: _ButtonLabel(Icons.create_new_folder_outlined, '添加分组'),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: NeuButton(
                          key: const ValueKey('add-button'),
                          onTap: _addButton,
                          height: 52,
                          radius: 20,
                          child: _ButtonLabel(Icons.add_rounded, '添加按钮'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRow(BuildContext context, int i) {
    final row = _rows[i];
    final handle = ReorderableDragStartListener(
      index: i,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Icon(Icons.drag_indicator_rounded, size: 20, color: Neu.faint),
      ),
    );
    switch (row) {
      case _Header():
        var count = 0;
        for (var j = i + 1; j < _rows.length && _rows[j] is _Button; j++) {
          count++;
        }
        return KeyedSubtree(
          key: row.key,
          child: Padding(
            key: ValueKey('section-${row.title}'),
            padding: EdgeInsets.fromLTRB(4, i == 0 ? 14 : 22, 6, 10),
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: GestureDetector(
                          onTap: () => _renameSection(row),
                          child: Text(
                            row.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Neu.text),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          '$count 个',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: Neu.faint),
                        ),
                      ),
                    ],
                  ),
                ),
                if (row.apps && widget.api != null)
                  _SmallIcon(tooltip: '管理程序', icon: Icons.playlist_add_rounded, onTap: _manageApps),
                _SmallIcon(tooltip: '改名', icon: Icons.edit_outlined, onTap: () => _renameSection(row)),
                _SmallIcon(tooltip: '删除分组', icon: Icons.delete_outline_rounded, onTap: () => _deleteSection(row)),
                handle,
              ],
            ),
          ),
        );
      case _Button():
        final item = row.item;
        final def = findAction(item.action, _apps);
        final missing = def == null;
        final label = item.label ?? def?.label ?? item.action.replaceFirst(appPrefix, '');
        final notes = [
          if (missing) '电脑上已经没有这个程序，不会显示',
          if (item.label != null && def != null) '原来叫「${def.label}」',
          if (item.hidden) '已隐藏',
        ];
        final faded = item.hidden || missing;
        final iconColor = faded ? Neu.faint : Neu.strong;
        final icon = def == null
            ? Icon(iconFor(item.icon), size: 20, color: iconColor)
            : actionIcon(ShownButton(def, label, iconFor(item.icon ?? def.icon)), size: 20, color: iconColor);
        return KeyedSubtree(
          key: row.key,
          child: Padding(
            key: ValueKey('button-$label'),
            padding: const EdgeInsets.only(bottom: 12),
            child: NeuButton(
              onTap: () => _editButton(row),
              radius: 18,
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Row(
                children: [
                  _IconWell(child: icon),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(label, style: TextStyle(fontSize: 15, color: faded ? Neu.faint : Neu.text)),
                        if (notes.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(notes.join(' · '), style: TextStyle(fontSize: 11.5, color: Neu.p.rowSub)),
                        ],
                      ],
                    ),
                  ),
                  _SmallIcon(
                    tooltip: item.hidden ? '显示' : '隐藏',
                    icon: item.hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    onTap: () => _change(() => row.item = item.copyWith(hidden: !item.hidden)),
                  ),
                  handle,
                ],
              ),
            ),
          ),
        );
    }
  }
}

/// 凹进去的小圆底，里面放图标（和主页卡片上的图标一样的感觉）
class _IconWell extends StatelessWidget {
  const _IconWell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => NeuBox(
    style: NeuStyle.inset,
    radius: 14,
    width: 42,
    height: 42,
    child: Center(child: child),
  );
}

/// 小图标按钮（改名、删除、隐藏……）。
/// 点得到的范围 44×44（苹果建议的最小触控尺寸），整块都算；不用 IconButton：
/// 它在 iPad 上点的范围偏小，还带长按提示，手指稍微偏一点就点到了外面那一行（打开改名窗口）
class _SmallIcon extends StatelessWidget {
  const _SmallIcon({required this.tooltip, required this.icon, required this.onTap});

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    triggerMode: TooltipTriggerMode.manual, // 只当名字用，不抢手势
    child: Semantics(
      button: true,
      label: tooltip,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          Sfx.press();
          onTap();
        },
        child: SizedBox.square(
          dimension: 44,
          child: Center(child: Icon(icon, size: 21, color: Neu.sub)),
        ),
      ),
    ),
  );
}

/// 按钮里的"图标 + 字"
class _ButtonLabel extends StatelessWidget {
  const _ButtonLabel(this.icon, this.text);

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Icon(icon, size: 20, color: Neu.strong),
      const SizedBox(width: 8),
      Text(
        text,
        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600, color: Neu.strong),
      ),
    ],
  );
}

// ── 改一个按钮：名字、图标、删除 ─────────────────────────────────────────────

class _ButtonEdit {
  const _ButtonEdit.save(LayoutItem this.item) : delete = false;
  const _ButtonEdit.delete() : item = null, delete = true;

  final LayoutItem? item;
  final bool delete;
}

/// 底部弹出卡片里的小标题
Widget _sheetLabel(String text) => Padding(
  padding: const EdgeInsets.only(left: 4, bottom: 10),
  child: Text(text, style: TextStyle(fontSize: 13, color: Neu.sub)),
);

/// 凹进去的输入框
Widget _insetField(TextEditingController c, {String? hint, int? maxLength, ValueChanged<String>? onChanged}) => NeuBox(
  style: NeuStyle.inset,
  radius: 16,
  padding: const EdgeInsets.symmetric(horizontal: 16),
  child: TextField(
    controller: c,
    maxLength: maxLength,
    onChanged: onChanged,
    style: TextStyle(fontSize: 15, color: Neu.text),
    cursorColor: Neu.strong,
    decoration: InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: Neu.faint),
      border: InputBorder.none,
      counterText: '',
      contentPadding: const EdgeInsets.symmetric(vertical: 15),
    ),
  ),
);

/// 弹出卡片底部的文字按钮（鼓起来的胶囊）
Widget _pill(String text, VoidCallback? onTap, {Key? key, Color? color, bool strong = false}) => NeuButton(
  key: key,
  onTap: onTap,
  height: 46,
  radius: 23,
  padding: const EdgeInsets.symmetric(horizontal: 20),
  child: Center(
    child: Text(
      text,
      style: TextStyle(
        fontSize: 14.5,
        fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
        color: color ?? (strong ? Neu.strong : Neu.text),
      ),
    ),
  ),
);

class _ButtonSheet extends StatefulWidget {
  const _ButtonSheet({required this.item, required this.def});

  final LayoutItem item;
  final ActionDef? def;

  @override
  State<_ButtonSheet> createState() => _ButtonSheetState();
}

class _ButtonSheetState extends State<_ButtonSheet> {
  late final _name = TextEditingController(text: widget.item.label ?? widget.def?.label ?? '');
  late String? _icon = widget.item.icon;

  String get _defaultIcon => widget.def?.icon ?? 'apps';

  LayoutItem get _result {
    final text = _name.text.trim();
    final label = text.isEmpty || text == widget.def?.label ? null : text;
    final icon = _icon == null || _icon == _defaultIcon ? null : _icon;
    return LayoutItem(action: widget.item.action, label: label, icon: icon, hidden: widget.item.hidden);
  }

  @override
  Widget build(BuildContext context) {
    final selected = _icon ?? _defaultIcon;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.def == null ? '这个按钮' : '${widget.def!.category} · ${widget.def!.label}',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Neu.text),
              ),
              const SizedBox(height: 18),
              _sheetLabel('按钮上的名字'),
              _insetField(_name, hint: widget.def?.label, maxLength: 12),
              const SizedBox(height: 20),
              _sheetLabel('图标'),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final e in iconChoices.entries)
                    NeuButton(
                      onTap: () => setState(() => _icon = e.key),
                      selected: e.key == selected,
                      width: 48,
                      height: 48,
                      radius: 15,
                      child: Center(child: Icon(e.value, size: 22, color: e.key == selected ? Neu.strong : Neu.sub)),
                    ),
                ],
              ),
              const SizedBox(height: 24),
              Row(
                children: [
                  _pill('删除按钮', () => Navigator.pop(context, const _ButtonEdit.delete()), color: Neu.red),
                  const Spacer(),
                  _pill(
                    '还原',
                    () => setState(() {
                      _name.text = widget.def?.label ?? _name.text;
                      _icon = null;
                    }),
                  ),
                  const SizedBox(width: 12),
                  _pill('好', () => Navigator.pop(context, _ButtonEdit.save(_result)), strong: true),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── 添加按钮：先选放到哪个分组，再选功能 ─────────────────────────────────────

class _AddSheet<T> extends StatefulWidget {
  const _AddSheet({required this.apps, required this.used, required this.sections, required this.onPick});

  final List<String> apps;
  final Set<String> used;
  final List<String> sections;
  final T Function(String action, int sectionIndex) onPick;

  @override
  State<_AddSheet<T>> createState() => _AddSheetState<T>();
}

class _AddSheetState<T> extends State<_AddSheet<T>> {
  late int _section = widget.sections.length - 1;

  @override
  Widget build(BuildContext context) {
    final all = [...builtInActions, for (final a in widget.apps) ActionDef(appAction(a), a, 'apps', '打开程序')];
    final categories = <String>[];
    for (final a in all) {
      if (!categories.contains(a.category)) categories.add(a.category);
    }
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, controller) => ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
        children: [
          Text(
            '添加按钮',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Neu.text),
          ),
          const SizedBox(height: 16),
          _sheetLabel('放到哪个分组'),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (var i = 0; i < widget.sections.length; i++)
                NeuButton(
                  onTap: () => setState(() => _section = i),
                  selected: i == _section,
                  height: 38,
                  radius: 19,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Center(
                    widthFactor: 1,
                    child: Text(
                      widget.sections[i],
                      style: TextStyle(fontSize: 13.5, color: i == _section ? Neu.strong : Neu.sub),
                    ),
                  ),
                ),
            ],
          ),
          for (final c in categories) ...[
            const SizedBox(height: 22),
            _sheetLabel(c),
            NeuGroup(
              children: [
                for (final a in all.where((a) => a.category == c))
                  NeuRow(
                    title: a.label,
                    subtitle: widget.used.contains(a.id) ? '主页上已经有了（可以再放一个）' : null,
                    trailing: Icon(iconFor(a.icon), size: 20, color: Neu.sub),
                    onTap: () => Navigator.pop(context, widget.onPick(a.id, _section)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

// ── 管理程序：从电脑装的程序里挑 / 自己填路径；删掉不要的（包括默认的记事本、计算器）──────

/// 打开"管理程序"（主页编辑和快捷键编辑共用；程序列表存在电脑上，主页和快捷键用同一份）
Future<void> showManageApps(
  BuildContext context, {
  required RemoteApi api,
  required List<String> apps,
  required ValueChanged<String> onAdded,
  required ValueChanged<String> onRemoved,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _AppsSheet(api: api, apps: apps, onAdded: onAdded, onRemoved: onRemoved),
);

class _AppsSheet extends StatefulWidget {
  const _AppsSheet({required this.api, required this.apps, required this.onAdded, required this.onRemoved});

  final RemoteApi api;
  final List<String> apps;
  final ValueChanged<String> onAdded, onRemoved;

  @override
  State<_AppsSheet> createState() => _AppsSheetState();
}

class _AppsSheetState extends State<_AppsSheet> {
  late final List<String> _apps = [...widget.apps];
  List<InstalledApp>? _installed;
  String? _error, _busy;
  final _search = TextEditingController();
  final _name = TextEditingController();
  final _path = TextEditingController();
  bool _custom = false;

  @override
  void initState() {
    super.initState();
    widget.api.installedApps().then(
      (v) => mounted ? setState(() => _installed = v) : null,
      onError: (Object e) => mounted ? setState(() => _error = '$e') : null,
    );
  }

  Future<void> _add(String name, String command) async {
    name = name.trim();
    if (name.isEmpty || _busy != null) return;
    setState(() => _busy = name);
    try {
      await widget.api.saveApp(name, command);
      if (!mounted) return;
      setState(() {
        if (!_apps.contains(name)) _apps.add(name);
        _error = null;
        _name.clear();
        _path.clear();
        _custom = false;
      });
      widget.onAdded(name);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _remove(String name) async {
    if (_busy != null) return;
    setState(() => _busy = name);
    try {
      await widget.api.deleteApp(name);
      if (!mounted) return;
      setState(() => _apps.remove(name));
      widget.onRemoved(name);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _search.text.trim().toLowerCase();
    final candidates = [
      for (final a in _installed ?? const <InstalledApp>[])
        if (!_apps.contains(a.name) && (q.isEmpty || a.name.toLowerCase().contains(q))) a,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
          children: [
            Text(
              '打开程序',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: Neu.text),
            ),
            const SizedBox(height: 6),
            Text(
              '这里的程序主页"打开程序"和快捷键共用，点一下就在电脑上打开。加和删马上存到电脑上。',
              style: TextStyle(fontSize: 12, color: Neu.faint, height: 1.5),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(fontSize: 12.5, color: Neu.red)),
            ],
            const SizedBox(height: 18),
            _sheetLabel('现在有的'),
            if (_apps.isEmpty)
              Text('  一个都没有', style: TextStyle(fontSize: 13, color: Neu.faint))
            else
              NeuGroup(
                children: [
                  for (final a in _apps)
                    NeuRow(
                      key: ValueKey('app-$a'),
                      title: a,
                      trailing: _busy == a
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Neu.sub),
                            )
                          : _SmallIcon(
                              tooltip: '删掉「$a」',
                              icon: Icons.remove_circle_outline_rounded,
                              onTap: () => _remove(a),
                            ),
                    ),
                ],
              ),
            const SizedBox(height: 24),
            Row(
              children: [
                Expanded(child: _sheetLabel(_custom ? '自己填' : '从电脑上装的程序里挑')),
                TextButton(
                  onPressed: () => setState(() => _custom = !_custom),
                  child: Text(_custom ? '从列表里挑' : '自己填路径', style: TextStyle(color: Neu.sub, fontSize: 13)),
                ),
              ],
            ),
            if (_custom) ...[
              _insetField(_name, hint: '按钮上的名字（比如：微信）', maxLength: 20),
              const SizedBox(height: 12),
              _insetField(_path, hint: r'程序路径（比如 C:\Program Files\xxx\xxx.exe）'),
              const SizedBox(height: 14),
              Align(
                alignment: Alignment.centerRight,
                child: _pill(
                  _busy == null ? '添加' : '正在加…',
                  () => _add(_name.text, _path.text),
                  key: const ValueKey('add-custom-app'),
                  strong: true,
                ),
              ),
            ] else ...[
              _insetField(_search, hint: '搜索程序', onChanged: (_) => setState(() {})),
              const SizedBox(height: 14),
              if (_installed == null && _error == null)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Text('正在读电脑上的程序…', style: TextStyle(color: Neu.faint)),
                  ),
                )
              else if (candidates.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Text('没找到', style: TextStyle(color: Neu.faint)),
                  ),
                )
              else
                NeuGroup(
                  children: [
                    for (final a in candidates.take(80))
                      NeuRow(
                        title: a.name,
                        trailing: _busy == a.name
                            ? SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Neu.sub),
                              )
                            : Icon(Icons.add_circle_outline_rounded, size: 20, color: Neu.sub),
                        onTap: () => _add(a.name, a.path),
                      ),
                  ],
                ),
            ],
          ],
        ),
      ),
    );
  }
}
