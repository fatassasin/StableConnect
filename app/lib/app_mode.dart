/// 这个 App 跑在哪：手机 / 平板上，还是被遥控的那台电脑自己（电脑上的界面编辑器）。
class AppMode {
  AppMode._();

  /// 在被遥控的电脑上运行（界面编辑器）：不能看自己的实时画面——
  /// 自己看自己会无限套娃，窗口还会被挪进虚拟屏幕、找不回来
  static bool onServerPc = false;

  /// 打开后直接进"编辑主页"（从托盘图标打开界面编辑器时）
  static bool openEditorOnStart = false;

  /// 只用一次（App 重新加载设置时不再自动打开）
  static bool takeOpenEditor() {
    final v = openEditorOnStart;
    openEditorOnStart = false;
    return v;
  }
}
