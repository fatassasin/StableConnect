import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../ui/neu.dart';
import '../ui/sfx.dart';

/// "画面"页里的窗口叠放顺序：读电脑上现在开着的程序，拖动排好（越上面越在最前），存在电脑上
/// （data\prefs-winorder.json）。以后每次进入实时画面，电脑按这个顺序把这些程序的窗口叠好；
/// 列表里没有的程序不动。
/// 浏览器（Chrome、Edge…）每个窗口单独一条，用窗口里的标签页来认：换了网页、切了标签页，
/// 只要还有一个标签页对得上就认得出来。
class WindowOrderSection extends StatefulWidget {
  const WindowOrderSection({super.key, required this.api});

  final RemoteApi? api;

  @override
  State<WindowOrderSection> createState() => _WindowOrderSectionState();
}

class _Entry {
  _Entry(this.app, this.name, {this.title = '', this.open = false, this.tabs = const [], this.free = false});

  final String app;
  String name, title;

  /// 浏览器窗口里的标签页（用来认是哪个窗口）
  List<String> tabs;

  bool get isBrowserWindow => app.contains('#');
  String get program => app.split('#').first.toLowerCase();

  /// 现在电脑上开着
  bool open;

  /// "不改变"：勾了的几个，彼此谁在前谁在后不动（按上次用的来），没勾的照列表排
  bool free;
}

class _WindowOrderSectionState extends State<WindowOrderSection> {
  static const _prefsName = 'winorder';

  List<_Entry> _entries = [];

  /// 展开看标签页的浏览器窗口
  final _expanded = <String>{};
  bool _loaded = false, _reading = false;

  /// 退出实时画面后，把窗口的前后顺序（和前台窗口）放回进画面前的样子（只管还开着的窗口）
  bool _restore = true;
  bool _monitorBack = true; // 显示器断电 / 拔掉时退出了画面：它接回来后把窗口放回原处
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
      final free = {...(m?['free'] as List? ?? const [])};
      final tabs = (m?['tabs'] as Map?)?.cast<String, dynamic>() ?? const {};
      final order = [for (final a in (m?['order'] as List? ?? const [])) ?(a is String ? a : null)];
      if (!mounted) return;
      setState(() {
        _restore = m?['restore'] as bool? ?? true;
        _monitorBack = m?['monitorBack'] as bool? ?? true;
        _entries = [
          for (final a in order)
            _Entry(
              a,
              names[a] as String? ?? a,
              title: a.contains('#') ? a.substring(a.indexOf('#') + 1) : '',
              tabs: [for (final t in (tabs[a] as List? ?? const [])) ?(t is String ? t : null)],
              free: free.contains(a),
            ),
        ];
        _loaded = true;
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// 两个网页标题算不算同一个（和电脑上 WindowOrder.SameTitle 一样）
  static bool _same(String a, String b) {
    a = a.trim().toLowerCase();
    b = b.trim().toLowerCase();
    if (a.isEmpty || b.isEmpty) return false;
    if (a == b) return true;
    return (a.length < b.length ? a.length : b.length) >= 6 && (a.startsWith(b) || b.startsWith(a));
  }

  /// 保存的浏览器窗口和现在的窗口有几个标签页对得上
  static int _score(_Entry e, PcWindow w) {
    final want = e.tabs.isEmpty ? [e.title] : e.tabs;
    final have = [...w.tabs, w.title];
    return want.where((t) => have.any((h) => _same(t, h))).length;
  }

  /// 读电脑上现在开着的窗口：已经排好的保持顺序（标上开没开着），新的加在最后。
  /// 浏览器窗口按标签页认；以前整个浏览器算一条的，换成它现在的每个窗口（放在原来的位置）
  Future<void> _read() async {
    final api = widget.api;
    if (api == null || _reading) return;
    setState(() => _reading = true);
    try {
      final now = await api.windows();
      if (!mounted) return;
      final used = <PcWindow>{};

      // 1. 浏览器窗口：标签页对上最多的配成一对
      final pairs = <(_Entry, PcWindow, int)>[];
      for (final e in _entries.where((e) => e.isBrowserWindow)) {
        for (final w in now.where((w) => w.isBrowserWindow && w.program.toLowerCase() == e.program)) {
          final s = _score(e, w);
          if (s > 0) pairs.add((e, w, s));
        }
      }
      pairs.sort((a, b) => b.$3.compareTo(a.$3));
      final matched = <_Entry, PcWindow>{};
      for (final (e, w, _) in pairs) {
        if (matched.containsKey(e) || used.contains(w)) continue;
        matched[e] = w;
        used.add(w);
      }

      // 2. 普通程序按程序名
      final byApp = {for (final w in now.where((w) => !w.isBrowserWindow)) w.app.toLowerCase(): w};
      final next = <_Entry>[];
      for (final e in _entries) {
        if (e.isBrowserWindow) {
          final w = matched[e];
          e.open = w != null;
          if (w != null) {
            e.name = w.name;
            e.title = w.title;
            e.tabs = w.tabs;
          }
          next.add(e);
          continue;
        }
        // 以前整个浏览器算一条：换成它现在开着的每个窗口
        final split = now.where(
          (w) => w.isBrowserWindow && w.program.toLowerCase() == e.app.toLowerCase() && !used.contains(w),
        );
        if (split.isNotEmpty) {
          for (final w in split.toList()) {
            used.add(w);
            next.add(_Entry(_uniqueKey(w.app, next), w.name, title: w.title, tabs: w.tabs, open: true, free: e.free));
          }
          continue;
        }
        final w = byApp[e.app.toLowerCase()];
        e.open = w != null;
        if (w != null) {
          e.name = w.name;
          e.title = w.title;
          used.add(w);
        }
        next.add(e);
      }

      // 3. 新开的加在最后
      for (final w in now) {
        if (used.contains(w)) continue;
        if (!w.isBrowserWindow && next.any((e) => e.app.toLowerCase() == w.app.toLowerCase())) continue;
        next.add(_Entry(_uniqueKey(w.app, next), w.name, title: w.title, tabs: w.tabs, open: true));
      }
      _entries = next;
      _error = null;
      _save();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  /// 保存用的名字不能重复（两个窗口开着同一个网页时加个"(2)"）
  static String _uniqueKey(String key, List<_Entry> list) {
    var k = key;
    for (var i = 2; list.any((e) => e.app == k); i++) {
      k = '$key ($i)';
    }
    return k;
  }

  void _save() {
    setState(() {});
    final api = widget.api;
    if (api == null) return;
    unawaited(
      api
          .savePrefs(_prefsName, {
            'restore': _restore,
            'monitorBack': _monitorBack,
            'order': [for (final e in _entries) e.app],
            'free': [
              for (final e in _entries)
                if (e.free) e.app,
            ],
            'names': {for (final e in _entries) e.app: e.name},
            'tabs': {
              for (final e in _entries)
                if (e.isBrowserWindow) e.app: e.tabs.isEmpty ? [e.title] : e.tabs,
            },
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
          '按住右边拖动换顺序。\n勾了"不改变"的几个，彼此谁在前面按上次用的来；没勾的照列表排。',
          style: TextStyle(fontSize: 11.5, color: Neu.p.rowSub, height: 1.5),
        ),
        const SizedBox(height: 12),
        NeuGroup(
          children: [
            NeuRow(
              title: '退出后窗口放回原样',
              trailing: NeuToggle(
                key: const ValueKey('restore-windows'),
                value: _restore,
                onChanged: widget.api == null
                    ? null
                    : (v) {
                        Sfx.press();
                        _restore = v;
                        _save();
                      },
              ),
            ),
            NeuRow(
              title: '显示器重新通电后窗口放回原处',
              trailing: NeuToggle(
                key: const ValueKey('monitor-back'),
                value: _monitorBack,
                onChanged: widget.api == null
                    ? null
                    : (v) {
                        Sfx.press();
                        _monitorBack = v;
                        _save();
                      },
              ),
            ),
          ],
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

  /// 第二行小字：浏览器窗口 = "Google Chrome · 共 3 个标签页"；普通程序 = 最前面那个窗口的标题
  String _subtitle(_Entry e) {
    if (e.isBrowserWindow) {
      final n = e.tabs.length;
      final tabs = n > 1 ? ' · $n 个标签页（点开看）' : '';
      return e.open ? '${e.name} 窗口$tabs' : '${e.name} · 现在没开着';
    }
    return e.open ? (e.title.isEmpty ? e.app : e.title) : '现在没开着';
  }

  Widget _row(int i) {
    final e = _entries[i];
    final color = e.open ? Neu.text : Neu.faint;
    final expanded = _expanded.contains(e.app) && e.tabs.length > 1;
    final row = SizedBox(
      height: 56,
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
                  e.isBrowserWindow ? (e.title.isEmpty ? e.name : e.title) : e.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, color: color),
                ),
                Text(
                  _subtitle(e),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: Neu.faint),
                ),
              ],
            ),
          ),
          Semantics(
            checked: e.free,
            label: '不改变',
            excludeSemantics: true,
            child: GestureDetector(
              key: ValueKey('free-${e.app}'),
              behavior: HitTestBehavior.opaque,
              onTap: () {
                Sfx.press();
                e.free = !e.free;
                _save();
              },
              child: SizedBox(
                width: 46,
                height: 56,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      e.free ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                      size: 20,
                      color: e.free ? Neu.strong : Neu.sub,
                    ),
                    const SizedBox(height: 2),
                    Text('不改变', style: TextStyle(fontSize: 10, color: e.free ? Neu.strong : Neu.sub)),
                  ],
                ),
              ),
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
    return Container(
      key: ValueKey(e.app),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 浏览器窗口：点一下展开 / 收起它里面的标签页
          if (e.tabs.length > 1)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => expanded ? _expanded.remove(e.app) : _expanded.add(e.app)),
              child: row,
            )
          else
            row,
          if (expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 0, 48, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final t in e.tabs)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text(
                        '· $t',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: Neu.sub),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
