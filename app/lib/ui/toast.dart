import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'mascot.dart';
import 'neu.dart';

/// 提示条的样子
enum ToastKind {
  /// 普通消息
  info,

  /// 做成了（照片存好了之类）：开着吉祥物时是欢呼的吉祥物，关着时是一个对勾
  success,

  /// 出错了
  error,
}

/// 底部按钮上方弹出的提示条（代替系统的 SnackBar，和新拟物界面一个样子）。
/// 同一时间只有一条，新的顶掉旧的
class ReachToast {
  ReachToast._();

  static OverlayEntry? _entry;
  static Timer? _timer;

  /// 离屏幕底边多高（有底部四个按钮时要让开）
  static double bottomGap = 110;

  static void show(
    BuildContext context,
    String title, {
    String? subtitle,
    ToastKind kind = ToastKind.info,
    Duration? duration,
  }) {
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    hide();
    final entry = OverlayEntry(
      builder: (_) => _ToastView(title: title, subtitle: subtitle, kind: kind),
    );
    _entry = entry;
    overlay.insert(entry);
    _timer = Timer(duration ?? Duration(milliseconds: kind == ToastKind.error ? 4000 : 2600), hide);
  }

  static void hide() {
    _timer?.cancel();
    _timer = null;
    final e = _entry;
    _entry = null;
    if (e != null && e.mounted) e.remove();
  }
}

class _ToastView extends StatefulWidget {
  const _ToastView({required this.title, this.subtitle, required this.kind});

  final String title;
  final String? subtitle;
  final ToastKind kind;

  @override
  State<_ToastView> createState() => _ToastViewState();
}

class _ToastViewState extends State<_ToastView> with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220))..forward();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final error = widget.kind == ToastKind.error;
    final Widget lead = switch (widget.kind) {
      ToastKind.success => ValueListenableBuilder(
        valueListenable: Mascot.enabled,
        builder: (_, on, _) => on
            ? SizedBox(width: 54, height: 50, child: Mascot(MascotPose.cheer, line: Neu.raisedColor))
            : NeuBox(
                style: NeuStyle.inset,
                radius: 18,
                width: 36,
                height: 36,
                child: Icon(Icons.check_rounded, size: 20, color: Neu.strong),
              ),
      ),
      ToastKind.error => NeuBox(
        style: NeuStyle.inset,
        radius: 18,
        width: 36,
        height: 36,
        child: Icon(Icons.priority_high_rounded, size: 20, color: Neu.red),
      ),
      ToastKind.info => const SizedBox.shrink(),
    };
    return Positioned(
      left: 20,
      right: 20,
      bottom: ReachToast.bottomGap + mq.padding.bottom,
      child: FadeTransition(
        opacity: _anim,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.4),
            end: Offset.zero,
          ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic)),
          child: GestureDetector(
            onTap: ReachToast.hide,
            child: Material(
              type: MaterialType.transparency,
              child: NeuBox(
                radius: 22,
                padding: const EdgeInsets.fromLTRB(16, 12, 18, 12),
                child: Row(
                  children: [
                    if (widget.kind != ToastKind.info) ...[lead, const SizedBox(width: 14)],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: error
                                  ? (Neu.light ? const Color(0xFFC8402E) : const Color(0xFFFFB4AA))
                                  : Neu.strong,
                              height: 1.3,
                            ),
                          ),
                          if (widget.subtitle != null) ...[
                            const SizedBox(height: 2),
                            Text(widget.subtitle!, style: TextStyle(fontSize: 12, color: Neu.sub)),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
