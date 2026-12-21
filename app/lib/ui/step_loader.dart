/// 一步一步地做几件事，中途可以停：每一步开始前看 [paused]，停了就先不做，下次 [run] 从没做的那一步接着做。
/// 界面音效用它加载声音（实时画面开着时不能加载，见 sfx.dart）
class StepLoader {
  StepLoader(this._steps, {required this.paused});

  final List<Future<void> Function()> _steps;
  final bool Function() paused;

  int _next = 0;
  Future<void>? _running;

  bool get done => _next >= _steps.length;

  /// 正在做的那一步做完、停下来（或者全部做完）；没在做就是马上
  Future<void> get idle => _running ?? Future.value();

  Future<void> run() => _running ??= _run().whenComplete(() => _running = null);

  Future<void> _run() async {
    while (!done && !paused()) {
      await _steps[_next++]();
    }
  }
}
