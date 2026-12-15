import 'package:material_ui/material_ui.dart';

/// 大屏幕（iPad、电脑窗口）上把整个界面等比放大：
/// 手机的排版是按 390 宽左右设计的，直接摊到 iPad 上字、按钮都显得很小，卡片又被拉得很扁。
/// 这里让 App 以为屏幕小一点（宽高除以 k），画好后再放大 k 倍——比例和手机上一样，只是更大。
/// 物理像素不变（devicePixelRatio 乘回去），实时画面算分辨率时不受影响。
class AdaptiveScale extends StatelessWidget {
  const AdaptiveScale({super.key, required this.child});

  final Widget child;

  /// 屏幕短边：手机（< 500）不放大；iPad 11" 约 1.4 倍，iPad 13" / 电脑窗口 1.5 倍封顶
  static double factorFor(Size size) => (size.shortestSide / 600).clamp(1.0, 1.5);

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final k = factorFor(mq.size);
    if (k == 1.0) return child;
    return FittedBox(
      fit: BoxFit.fill,
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: mq.size.width / k,
        height: mq.size.height / k,
        child: MediaQuery(
          data: mq.copyWith(
            size: mq.size / k,
            devicePixelRatio: mq.devicePixelRatio * k,
            padding: mq.padding / k,
            viewPadding: mq.viewPadding / k,
            viewInsets: mq.viewInsets / k,
            systemGestureInsets: mq.systemGestureInsets / k,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// 内容最宽多少（iPad 横着、电脑窗口很宽时，主页和设置不再摊满整行）
class MaxWidth extends StatelessWidget {
  const MaxWidth({super.key, required this.child, this.width = 720});

  final Widget child;
  final double width;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: child,
    ),
  );
}
