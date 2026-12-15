import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'screens/home_screen.dart';
import 'ui/adaptive.dart';
import 'ui/appearance.dart';
import 'ui/neu.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Appearance.load(); // 先读外观，免得一打开先闪一下深色再变浅色
  await MistBackground.load();
  runApp(const StableConnectApp());
}

class StableConnectApp extends StatefulWidget {
  const StableConnectApp({super.key, this.platform});

  /// 假装自己跑在哪种系统上（电脑上的模拟器 / 界面编辑器用）。null = 真实的系统
  final TargetPlatform? platform;

  @override
  State<StableConnectApp> createState() => _StableConnectAppState();
}

class _StableConnectAppState extends State<StableConnectApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Appearance.mode.addListener(_changed);
  }

  @override
  void dispose() {
    Appearance.mode.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (Appearance.mode.value == 'system') _changed();
  }

  /// 换了外观：整个界面都要重画（很多零件是 const 的，光换主题它们不会自己重画）
  void _changed() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      void mark(Element e) {
        e.markNeedsBuild();
        e.visitChildren(mark);
      }

      context.visitChildElements(mark);
    });
  }

  /// 两套：深色碳黑雾面 / 浅色白灰雾面，都只用黑白灰
  ThemeData _theme(bool light) {
    final p = light ? NeuPalette.light : NeuPalette.dark;
    final scheme = light
        ? ColorScheme.light(
            primary: const Color(0xFF2B2C31),
            onPrimary: const Color(0xFFF4F4F6),
            primaryContainer: const Color(0xFFD5D6DB),
            onPrimaryContainer: p.text,
            secondary: const Color(0xFF55575E),
            onSecondary: const Color(0xFFF4F4F6),
            secondaryContainer: const Color(0xFFD3D4D9),
            onSecondaryContainer: p.text,
            tertiary: const Color(0xFF55575E),
            surface: p.bg,
            onSurface: p.text,
            onSurfaceVariant: p.sub,
            surfaceContainerLowest: const Color(0xFFF4F4F6),
            surfaceContainerLow: const Color(0xFFEBECEF),
            surfaceContainer: p.card,
            surfaceContainerHigh: const Color(0xFFDFE0E4),
            surfaceContainerHighest: const Color(0xFFD8D9DE),
            outline: const Color(0xFF9EA0A8),
            outlineVariant: const Color(0xFFC9CAD0),
            error: p.red,
            onError: Colors.white,
            errorContainer: const Color(0xFFF6D9D4),
            onErrorContainer: const Color(0xFF5A1A12),
          )
        : ColorScheme.dark(
            primary: const Color(0xFFF2F2F4),
            onPrimary: const Color(0xFF141518),
            primaryContainer: const Color(0xFF2A2B30),
            onPrimaryContainer: p.text,
            secondary: const Color(0xFFBDBDC4),
            onSecondary: const Color(0xFF141518),
            secondaryContainer: const Color(0xFF2E2F35),
            onSecondaryContainer: p.text,
            tertiary: const Color(0xFFBDBDC4),
            surface: p.bg,
            onSurface: p.text,
            onSurfaceVariant: p.sub,
            surfaceContainerLowest: const Color(0xFF141518),
            surfaceContainerLow: const Color(0xFF1D1E22),
            surfaceContainer: p.card,
            surfaceContainerHigh: const Color(0xFF25262B),
            surfaceContainerHighest: const Color(0xFF2B2C31),
            outline: const Color(0xFF5C5D64),
            outlineVariant: const Color(0xFF34353B),
            error: p.red,
            onError: const Color(0xFF1A1B1F),
            errorContainer: const Color(0xFF4A2420),
            onErrorContainer: const Color(0xFFFFDAD4),
          );
    return ThemeData(
      colorScheme: scheme,
      brightness: light ? Brightness.light : Brightness.dark,
      useMaterial3: true,
      platform: widget.platform,
      scaffoldBackgroundColor: p.bg,
      canvasColor: p.bg,
      splashFactory: NoSplash.splashFactory,
      appBarTheme: AppBarTheme(backgroundColor: p.bg, surfaceTintColor: Colors.transparent),
      cardTheme: CardThemeData(
        elevation: 0,
        color: p.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        margin: EdgeInsets.zero,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.dialog,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: p.sheet, surfaceTintColor: Colors.transparent),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      dividerTheme: DividerThemeData(color: p.divider.withValues(alpha: light ? 0.1 : 0.08)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final light = Appearance.isLight(WidgetsBinding.instance.platformDispatcher.platformBrightness);
    Neu.light = light;
    return MaterialApp(
      title: 'Reach',
      debugShowCheckedModeBanner: false,
      theme: _theme(light),
      themeMode: light ? ThemeMode.light : ThemeMode.dark,
      // 状态栏的字：浅色用黑字，深色用白字；iPad / 电脑窗口上整体放大
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
        child: AdaptiveScale(child: child!),
      ),
      home: const HomeScreen(),
    );
  }
}
