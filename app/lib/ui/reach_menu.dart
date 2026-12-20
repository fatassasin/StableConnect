import 'package:material_ui/material_ui.dart';

import 'sfx.dart';

/// 下拉菜单里的一项。divider = 一条分隔线（其他字段不用）
class ReachMenuEntry<T> {
  const ReachMenuEntry(this.value, this.title, {this.detail, this.selected = false, this.icon, this.key, this.trailing})
    : divider = false;
  const ReachMenuEntry.divider()
    : value = null,
      title = '',
      detail = null,
      selected = false,
      icon = null,
      key = null,
      trailing = null,
      divider = true;

  final T? value;
  final String title;

  /// 右边的灰色小字（比如"12 Mbps"）
  final String? detail;

  /// 现在选的这一项：前面打勾、字加粗
  final bool selected;

  /// 前面的图标（快捷键菜单用）
  final IconData? icon;
  final Key? key;
  final bool divider;

  /// 最右边放的小控件（比如关机那一行的倒计时秒数框）
  final Widget? trailing;
}

/// 实时画面顶部工具栏用的下拉菜单：深色圆角卡片，在按钮下面弹出，选中的打勾，右边灰色小字。
/// 画面总是深色的，所以菜单也一直是深色（不跟着 App 的浅色 / 深色外观变）
class ReachMenuButton<T> extends StatelessWidget {
  const ReachMenuButton({
    super.key,
    required this.tooltip,
    required this.entries,
    required this.onSelected,
    required this.child,
  });

  final String tooltip;
  final List<ReachMenuEntry<T>> entries;
  final ValueChanged<T> onSelected;
  final Widget child;

  static const bg = Color(0xF21E1F23);

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      tooltip: tooltip,
      position: PopupMenuPosition.under,
      offset: const Offset(0, 6),
      color: bg,
      elevation: 14,
      shadowColor: Colors.black,
      constraints: const BoxConstraints(minWidth: 190),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0x1FFFFFFF)),
      ),
      onOpened: Sfx.press,
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final e in entries)
          if (e.divider)
            const PopupMenuItem(
              enabled: false,
              height: 9,
              child: Divider(height: 1, thickness: 1, color: Color(0x1FFFFFFF)),
            )
          else
            PopupMenuItem<T>(
              key: e.key,
              value: e.value,
              height: 44,
              child: Row(
                children: [
                  SizedBox(
                    width: e.icon != null ? 34 : 24,
                    child: e.selected
                        ? const Icon(Icons.check_rounded, size: 18, color: Colors.white)
                        : e.icon != null
                        ? Align(
                            alignment: Alignment.centerLeft,
                            child: Icon(e.icon, size: 20, color: Colors.white),
                          )
                        : null,
                  ),
                  Expanded(
                    child: Text(
                      e.title,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: e.selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  ),
                  if (e.detail != null) ...[
                    const SizedBox(width: 16),
                    Text(e.detail!, style: const TextStyle(color: Colors.white54, fontSize: 13)),
                  ],
                  if (e.trailing != null) ...[const SizedBox(width: 12), e.trailing!],
                ],
              ),
            ),
      ],
      child: child,
    );
  }
}

/// 在某个按钮下面弹出一张深色圆角小卡片（和下拉菜单同样的样子），点卡片外面收起。
/// [anchor] 是按钮的 context；给了 [below] 就贴着它的下边弹出（比如整条顶部工具栏），不然贴着按钮。
/// 位置按弹出层自己的坐标算：iPad、电脑上整个 App 是放大显示的，用屏幕坐标会偏到下面去
Future<void> showReachPopover(BuildContext anchor, {required Widget child, GlobalKey? below, double width = 260}) {
  final nav = Navigator.of(anchor);
  final overlay = nav.overlay!.context.findRenderObject()! as RenderBox;
  Rect rectOf(BuildContext c) {
    final box = c.findRenderObject()! as RenderBox;
    return MatrixUtils.transformRect(box.getTransformTo(overlay), Offset.zero & box.size);
  }

  final button = rectOf(anchor);
  final belowCtx = below?.currentContext;
  final top = belowCtx != null ? rectOf(belowCtx).bottom : button.bottom + 6;
  return nav.push(_PopoverRoute(anchor: button, top: top, width: width, child: child));
}

class _PopoverRoute extends PopupRoute<void> {
  _PopoverRoute({required this.anchor, required this.top, required this.width, required this.child});

  final Rect anchor;
  final double top;
  final double width;
  final Widget child;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '收起';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 140);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) {
    final size = MediaQuery.sizeOf(context);
    final w = width.clamp(0.0, size.width - 16);
    final left = (anchor.center.dx - w / 2).clamp(8.0, size.width - w - 8);
    return Stack(
      children: [
        Positioned(
          left: left,
          top: top,
          width: w,
          child: FadeTransition(
            opacity: animation,
            child: Material(
              color: ReachMenuButton.bg,
              elevation: 14,
              shadowColor: Colors.black,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: const BorderSide(color: Color(0x1FFFFFFF)),
              ),
              child: child,
            ),
          ),
        ),
      ],
    );
  }
}
