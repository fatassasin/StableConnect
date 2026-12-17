import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// 键盘弹出来时，整个画面往上顶多少（逻辑像素，≥ 0），让电脑上正在打字的那个输入框正好露在键盘栏上面：
/// - 输入框本来就在键盘栏上面：不顶；
/// - 被盖住一点：顶一点；盖住很多：顶很多。输入框下沿总是停在键盘栏上沿往上 [gap] 的地方。
///
/// [field] 电脑上的输入框，占画面的比例（0~1）；不知道在哪 = null（不顶）。
/// [video] 画面在页面里的位置（没放大时），[zoom] / [pan] 是双指放大、拖动后的样子（以页面左上角为原点）。
/// [coverTop] 键盘栏上沿在页面里的 y（再往下都被键盘栏、键盘挡住），[pageHeight] 页面高度。
double keyboardLift({
  required Rect? field,
  required Rect video,
  required double coverTop,
  required double pageHeight,
  double zoom = 1,
  Offset pan = Offset.zero,
  double gap = 6,
}) {
  if (field == null || video.isEmpty) return 0;
  final bottom = (video.top + field.bottom * video.height) * zoom + pan.dy;
  final need = bottom + gap - coverTop;
  if (need <= 0) return 0;
  // 输入框在画面外面很远（放大后拖走了）：最多顶起键盘那么高
  return min(need, max(0.0, pageHeight - coverTop) + gap);
}

/// 量出孩子的大小（每次变了告诉 [onSize]，在这一帧画完之后）
class MeasureSize extends SingleChildRenderObjectWidget {
  const MeasureSize({super.key, required this.onSize, super.child});

  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderMeasureSize(onSize);

  @override
  void updateRenderObject(BuildContext context, RenderMeasureSize renderObject) => renderObject.onSize = onSize;
}

class RenderMeasureSize extends RenderProxyBox {
  RenderMeasureSize(this.onSize);

  ValueChanged<Size> onSize;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (size == _last) return;
    _last = size;
    final s = size;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(s));
  }
}
