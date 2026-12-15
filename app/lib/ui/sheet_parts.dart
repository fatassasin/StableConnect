import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'line_icons.dart';
import 'neu.dart';
import 'sfx.dart';

// 编辑页（键盘栏、顶部工具栏）共用的小零件：颜色、扁平按钮、顶上的小横条、按住 ≡ 拖动排序的列表

// ── 颜色（跟着日间 / 夜间） ──────────────────────────────────────────────────

Color get sheetCardFill => Neu.light ? const Color(0x66FFFFFF) : const Color(0x0EFFFFFF);
Color get sheetCardBorder => Neu.light ? const Color(0x80FFFFFF) : const Color(0x12FFFFFF);
Color get sheetLine => Neu.light ? const Color(0x14000000) : const Color(0x10FFFFFF);

/// 一个扁平的圆角按钮（编辑页、录入窗口用）：primary = 实心
class FlatButton extends StatelessWidget {
  const FlatButton({super.key, required this.onTap, required this.child, this.primary = false, this.height = 46});

  final VoidCallback onTap;
  final Widget child;
  final bool primary;
  final double height;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () {
      Sfx.press();
      onTap();
    },
    child: Container(
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: primary ? Neu.text : sheetCardFill,
        borderRadius: BorderRadius.circular(height / 2),
        border: primary ? null : Border.all(color: sheetCardBorder),
      ),
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: primary ? Neu.bg : Neu.text,
          fontSize: 15,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.3,
        ),
        child: IconTheme.merge(
          data: IconThemeData(color: primary ? Neu.bg : Neu.text),
          child: child,
        ),
      ),
    ),
  );
}

/// 编辑页顶部：小横条 + 标题 + "完成"，下面一行灰色说明
class SheetHeader extends StatelessWidget {
  const SheetHeader({super.key, required this.title, required this.hint, required this.onDone, this.doneKey});

  final String title;
  final String hint;
  final VoidCallback onDone;
  final Key? doneKey;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      Center(
        child: Container(
          margin: const EdgeInsets.only(top: 8),
          width: 36,
          height: 5,
          decoration: BoxDecoration(color: Neu.faint.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(3)),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(22, 14, 16, 2),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: Neu.text, letterSpacing: 0.5),
              ),
            ),
            FlatButton(key: doneKey, height: 36, onTap: onDone, child: const Text('完成')),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(22, 2, 22, 12),
        child: Text(hint, style: TextStyle(color: Neu.sub, fontSize: 12.5, height: 1.4)),
      ),
    ],
  );
}

/// 一张圆角卡片，里面是可以按住 ≡ 上下拖动排序的一列。
///
/// 不用 Flutter 自带的 ReorderableListView：它按整块屏幕的坐标算位置，界面编辑器里手机是缩小显示的，
/// 拖起来的那一行会比鼠标跑得快、对不上。这里按列表自己的坐标算，缩小了也跟得住。
/// [itemBuilder] 拿到的 grip 是那一行的 ≡ 把手，放在行的最右边。
class DragReorderList extends StatefulWidget {
  const DragReorderList({
    super.key,
    required this.count,
    required this.itemKey,
    required this.itemBuilder,
    required this.onReorder,
    this.rowHeight = 56,
  });

  final int count;

  /// 每一行的身份（换位置时靠它认出是哪一行，好让它滑过去）
  final Object Function(int index) itemKey;
  final Widget Function(BuildContext context, int index, Widget grip) itemBuilder;
  final void Function(int from, int to) onReorder;
  final double rowHeight;

  @override
  State<DragReorderList> createState() => _DragReorderListState();
}

class _DragReorderListState extends State<DragReorderList> {
  final _scroll = ScrollController();
  final _viewportKey = GlobalKey();
  int? _dragFrom; // 正在拖的那一行（拖之前的位置）
  double _dragDy = 0; // 往下拖了多少（列表里的长度）
  double _dragStartY = 0;
  Offset _pointer = Offset.zero;
  Timer? _autoScroll;

  double get _rowH => widget.rowHeight;

  @override
  void dispose() {
    _autoScroll?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  /// 手指在列表内容里的高度（算上已经滚过去的部分）
  double _listY(Offset global) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return 0;
    return box.globalToLocal(global).dy + (_scroll.hasClients ? _scroll.offset : 0);
  }

  int get _dragTo => (_dragFrom! + (_dragDy / _rowH).round()).clamp(0, widget.count - 1);

  void _dragStart(int i, Offset global) {
    Sfx.press();
    _pointer = global;
    setState(() {
      _dragFrom = i;
      _dragDy = 0;
      _dragStartY = _listY(global);
    });
    _autoScroll?.cancel();
    _autoScroll = Timer.periodic(const Duration(milliseconds: 16), (_) => _edgeScroll());
  }

  void _dragUpdate(Offset global) {
    _pointer = global;
    final before = _dragFrom == null ? null : _dragTo;
    setState(() => _dragDy = _listY(global) - _dragStartY);
    if (before != null && before != _dragTo) Sfx.tick(0.5); // 换到新位置时轻轻一响
  }

  /// 拖到列表上下边缘：列表跟着慢慢滚
  void _edgeScroll() {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (_dragFrom == null || box == null || !_scroll.hasClients) return;
    final y = box.globalToLocal(_pointer).dy;
    const edge = 48.0, fastest = 9.0;
    final h = box.size.height;
    final v = y < edge
        ? -fastest * ((edge - y) / edge).clamp(0.0, 1.0)
        : y > h - edge
        ? fastest * ((y - (h - edge)) / edge).clamp(0.0, 1.0)
        : 0.0;
    if (v == 0) return;
    final pos = _scroll.position;
    final next = (pos.pixels + v).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (next == pos.pixels) return;
    _scroll.jumpTo(next);
    setState(() => _dragDy = _listY(_pointer) - _dragStartY);
  }

  void _dragEnd() {
    _autoScroll?.cancel();
    final from = _dragFrom;
    if (from == null) return;
    final to = _dragTo;
    setState(() {
      _dragFrom = null;
      _dragDy = 0;
    });
    if (to != from) widget.onReorder(from, to);
  }

  /// 拖动时其它行让位后在第几格
  double _slot(int i) {
    final from = _dragFrom;
    if (from == null || i == from) return i.toDouble();
    final to = _dragTo;
    if (from < to && i > from && i <= to) return i - 1.0;
    if (to < from && i >= to && i < from) return i + 1.0;
    return i.toDouble();
  }

  Widget _grip(int i) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragStart: (d) => _dragStart(i, d.globalPosition),
    onVerticalDragUpdate: (d) => _dragUpdate(d.globalPosition),
    onVerticalDragEnd: (_) => _dragEnd(),
    onVerticalDragCancel: _dragEnd,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 16, 16, 16),
      child: LIcon(LineIcon.grip, size: 22, color: Neu.faint),
    ),
  );

  Widget _row(int i) {
    final lifted = _dragFrom == i;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      height: _rowH,
      // 拿起来的那一行：浮起来、带影子；其它行上面一条细线（最上面那格没有）
      decoration: lifted
          ? BoxDecoration(
              color: Neu.p.dialog,
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 6))],
            )
          : BoxDecoration(
              border: _slot(i) == 0 ? null : Border(top: BorderSide(color: sheetLine, width: 0.8)),
            ),
      child: widget.itemBuilder(context, i, _grip(i)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.count;
    final from = _dragFrom != null && _dragFrom! < n ? _dragFrom : null;
    return Container(
      decoration: BoxDecoration(
        color: sheetCardFill,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: sheetCardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        key: _viewportKey,
        controller: _scroll,
        physics: from == null ? null : const NeverScrollableScrollPhysics(),
        child: SizedBox(
          height: n * _rowH,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 拿起来的那一行放最后画，盖在别的行上面
              for (final i in [
                for (var j = 0; j < n; j++)
                  if (j != from) j,
                ?from,
              ])
                AnimatedPositioned(
                  key: ObjectKey(widget.itemKey(i)),
                  // 拖着的那一行紧跟手指；其它行让位、松手归位时滑一下
                  duration: i == from ? Duration.zero : const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  left: 0,
                  right: 0,
                  top: i == from ? (i * _rowH + _dragDy).clamp(-_rowH * 0.3, (n - 0.7) * _rowH) : _slot(i) * _rowH,
                  height: _rowH,
                  child: _row(i),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
