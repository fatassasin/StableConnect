import 'package:material_ui/material_ui.dart';

import 'home_layout.dart';

/// "编辑主页"：所有分组和按钮排成一列，按住右边的 ≡ 上下拖动排序
/// （按钮拖过分组标题，就换到那个分组里）。
/// 点按钮改名字、换图标；眼睛 = 隐藏/显示；右上角保存。
class LayoutEditorScreen extends StatefulWidget {
  const LayoutEditorScreen({
    super.key,
    required this.initial,
    required this.apps,
    required this.onSave,
    this.onLiveSettings,
  });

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
    final def = findAction(row.item.action, widget.apps);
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
        apps: widget.apps,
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
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resetToDefault() async {
    final ok = await showDialog<bool>(
      context: context,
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

  // ── 界面 ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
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
        appBar: AppBar(
          title: const Text('编辑主页'),
          actions: [
            PopupMenuButton<String>(
              tooltip: '更多',
              onSelected: (v) {
                if (v == 'reset') _resetToDefault();
              },
              itemBuilder: (_) => const [PopupMenuItem(value: 'reset', child: Text('恢复默认布局'))],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilledButton(
                onPressed: _saving || !_dirty ? null : _save,
                child: _saving
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('保存'),
              ),
            ),
          ],
        ),
        body: Column(
          children: [
            if (widget.onLiveSettings != null)
              Card(
                margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: ListTile(
                  leading: const Icon(Icons.cast),
                  title: const Text('实时画面设置'),
                  subtitle: const Text('看哪块屏幕、分辨率、操作方式、指针和滚动速度…（改了马上保存）'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: widget.onLiveSettings,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                '按住 ≡ 上下拖动排序，按钮拖过分组标题就换到那个分组。点按钮改名字和图标。',
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant, fontSize: 13),
              ),
            ),
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                padding: const EdgeInsets.only(bottom: 24),
                itemCount: _rows.length,
                onReorderItem: reorder,
                itemBuilder: (context, i) => _buildRow(context, i),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _addSection,
                        icon: const Icon(Icons.create_new_folder_outlined),
                        label: const Text('添加分组'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.tonalIcon(
                        onPressed: _addButton,
                        icon: const Icon(Icons.add),
                        label: const Text('添加按钮'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(BuildContext context, int i) {
    final scheme = Theme.of(context).colorScheme;
    final row = _rows[i];
    final handle = ReorderableDragStartListener(
      index: i,
      child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle)),
    );
    switch (row) {
      case _Header():
        var count = 0;
        for (var j = i + 1; j < _rows.length && _rows[j] is _Button; j++) {
          count++;
        }
        return Material(
          key: row.key,
          color: scheme.surfaceContainerHigh,
          child: ListTile(
            contentPadding: const EdgeInsets.only(left: 16, right: 4),
            title: Text(row.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(row.apps ? '分组 · $count 个按钮 · 电脑上新加的程序会自动放进来' : '分组 · $count 个按钮'),
            onTap: () => _renameSection(row),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(tooltip: '改名', icon: const Icon(Icons.edit_outlined), onPressed: () => _renameSection(row)),
                IconButton(
                  tooltip: '删除分组',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteSection(row),
                ),
                handle,
              ],
            ),
          ),
        );
      case _Button():
        final item = row.item;
        final def = findAction(item.action, widget.apps);
        final missing = def == null;
        final label = item.label ?? def?.label ?? item.action.replaceFirst(appPrefix, '');
        final notes = [
          if (missing) '电脑上已经没有这个程序，不会显示',
          if (item.label != null && def != null) '原来叫「${def.label}」',
          if (item.hidden) '已隐藏',
        ];
        final faded = item.hidden || missing;
        return Material(
          key: row.key,
          color: scheme.surface,
          child: ListTile(
            contentPadding: const EdgeInsets.only(left: 32, right: 4),
            leading: Icon(iconFor(item.icon ?? def?.icon), color: faded ? scheme.outline : scheme.primary),
            title: Text(label, style: TextStyle(color: faded ? scheme.outline : null)),
            subtitle: notes.isEmpty ? null : Text(notes.join(' · ')),
            onTap: () => _editButton(row),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: item.hidden ? '显示' : '隐藏',
                  icon: Icon(item.hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                  onPressed: () => _change(() => row.item = item.copyWith(hidden: !item.hidden)),
                ),
                handle,
              ],
            ),
          ),
        );
    }
  }
}

// ── 改一个按钮：名字、图标、删除 ─────────────────────────────────────────────

class _ButtonEdit {
  const _ButtonEdit.save(LayoutItem this.item) : delete = false;
  const _ButtonEdit.delete() : item = null, delete = true;

  final LayoutItem? item;
  final bool delete;
}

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
    final scheme = Theme.of(context).colorScheme;
    final selected = _icon ?? _defaultIcon;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.def == null ? '这个按钮' : '功能：${widget.def!.category} · ${widget.def!.label}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _name,
                maxLength: 12,
                decoration: InputDecoration(
                  labelText: '按钮上的名字',
                  hintText: widget.def?.label,
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 4),
              Text('图标', style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in iconChoices.entries)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => setState(() => _icon = e.key),
                      child: Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: e.key == selected ? scheme.primaryContainer : null,
                          border: Border.all(color: e.key == selected ? scheme.primary : scheme.outlineVariant),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          e.value,
                          color: e.key == selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(foregroundColor: scheme.error),
                    onPressed: () => Navigator.pop(context, const _ButtonEdit.delete()),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('删除按钮'),
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => setState(() {
                      _name.text = widget.def?.label ?? _name.text;
                      _icon = null;
                    }),
                    child: const Text('还原'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, _ButtonEdit.save(_result)),
                    child: const Text('好'),
                  ),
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
    final scheme = Theme.of(context).colorScheme;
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
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text('放到哪个分组', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < widget.sections.length; i++)
                ChoiceChip(
                  label: Text(widget.sections[i]),
                  selected: i == _section,
                  onSelected: (_) => setState(() => _section = i),
                ),
            ],
          ),
          const SizedBox(height: 16),
          for (final c in categories) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 4),
              child: Text(c, style: Theme.of(context).textTheme.titleSmall),
            ),
            for (final a in all.where((a) => a.category == c))
              ListTile(
                dense: true,
                leading: Icon(iconFor(a.icon), color: scheme.primary),
                title: Text(a.label),
                subtitle: widget.used.contains(a.id) ? const Text('主页上已经有了（可以再放一个）') : null,
                onTap: () => Navigator.pop(context, widget.onPick(a.id, _section)),
              ),
          ],
        ],
      ),
    );
  }
}
