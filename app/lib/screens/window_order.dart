import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui/neu.dart';
import '../ui/sfx.dart';

/// "画面"页里的窗口叠放顺序：读电脑上现在开着的程序，拖动排好（越上面越在最前），存在电脑上
/// （data\prefs-winorder.json）。以后每次进入实时画面，电脑按这个顺序把这些程序的窗口叠好；
/// 列表里没有的程序不动。
class WindowOrderSection extends StatefulWidget {
  const WindowOrderSection({super.key, required this.api});

  final RemoteApi? api;

  @override
  State<WindowOrderSection> createState() => _WindowOrderSectionState();
}

class _Entry {
  _Entry(this.app, this.name, {this.title = '', this.open = false});

  final String app;
  String name, title;

  /// 现在电脑上开着
  bool open;
}

class _WindowOrderSectionState extends State<WindowOrderSection> {
  static const _prefsName = 'winorder';

  List<_Entry> _entries = [];
  bool _loaded = false, _reading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  Future<void> _loadSaved() async {
    final api = widget.api;
    if (api == null) return;
    try {
      final m = await api.prefs(_prefsName);
      final names = (m?['names'] as Map?)?.cast<String, dynamic>() ?? const {};
      final order = [for (final a in (m?['order'] as List? ?? const [])) ?(a is String ? a : null)];
      if (!mounted) return;
      setState(() {
        _entries = [for (final a in order) _Entry(a, names[a] as String? ?? a)];
        _loaded = true;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// 读电脑上现在开着的窗口：已经排好的保持顺序（标上开没开着），新的加在最后
  Future<void> _read() async {
    final api = widget.api;
    if (api == null || _reading) return;
    setState(() => _reading = true);
    try {
      final now = await api.windows();
      if (!mounted) return;
      final byApp = {for (final w in now) w.app.toLowerCase(): w};
      final known = <String>{};
      for (final e in _entries) {
        final w = byApp[e.app.toLowerCase()];
        e.open = w != null;
        if (w != null) {
          e.name = w.name;
          e.title = w.title;
        }
        known.add(e.app.toLowerCase());
      }
      for (final w in now) {
        if (known.add(w.app.toLowerCase())) _entries.add(_Entry(w.app, w.name, title: w.title, open: true));
      }
      _error = null;
      _save();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  void _save() {
    setState(() {});
    final api = widget.api;
    if (api == null) return;
    unawaited(
      api
          .savePrefs(_prefsName, {
            'order': [for (final e in _entries) e.app],
            'names': {for (final e in _entries) e.app: e.name},
          })
          .then((_) {}, onError: (_) {}),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('窗口叠放顺序', style: Neu.label)),
            NeuButton(
              key: const ValueKey('read-windows'),
              onTap: widget.api == null ? null : _read,
              height: 34,
              radius: 17,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Center(
                child: Text(_reading ? '正在读…' : '读取现在的窗口', style: TextStyle(fontSize: 12.5, color: Neu.strong)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          '越上面越在最前。进入实时画面时，电脑按这个顺序把这些程序的窗口叠好（不挪位置）；没在列表里的程序不动。'
          '按住右边拖动换顺序。',
          style: TextStyle(fontSize: 11.5, color: Neu.p.rowSub, height: 1.5),
        ),
        const SizedBox(height: 12),
        if (_error != null)
          Text(_error!, style: TextStyle(fontSize: 12, color: Neu.red))
        else if (_entries.isEmpty)
          NeuBox(
            style: NeuStyle.inset,
            radius: 20,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
            child: Text(
              _loaded ? '还没有排过。点"读取现在的窗口"，把电脑上开着的程序列出来' : '正在读取…',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Neu.sub),
            ),
          )
        else
          NeuGroup(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            children: [
              ReorderableListView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                itemCount: _entries.length,
                proxyDecorator: (child, _, _) => Material(type: MaterialType.transparency, child: child),
                onReorderStart: (_) => Sfx.press(),
                onReorderItem: (from, to) {
                  final e = _entries.removeAt(from);
                  _entries.insert(to, e);
                  _save();
                },
                itemBuilder: (context, i) => _row(i),
              ),
            ],
          ),
      ],
    );
  }

  Widget _row(int i) {
    final e = _entries[i];
    final color = e.open ? Neu.text : Neu.faint;
    return Container(
      key: ValueKey(e.app),
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          SizedBox(
            width: 26,
            child: Text(
              '${i + 1}',
              style: TextStyle(fontSize: 13, color: Neu.sub, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, color: color),
                ),
                Text(
                  e.open ? (e.title.isEmpty ? e.app : e.title) : '现在没开着',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: Neu.faint),
                ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('remove-${e.app}'),
            tooltip: '不排这个',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, size: 18, color: Neu.sub),
            onPressed: () {
              Sfx.press();
              _entries.removeAt(i);
              _save();
            },
          ),
          ReorderableDragStartListener(
            index: i,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(Icons.drag_indicator_rounded, size: 20, color: Neu.sub),
            ),
          ),
        ],
      ),
    );
  }
}
