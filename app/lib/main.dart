import 'package:material_ui/material_ui.dart';

import 'screens/home_screen.dart';
import 'ui/neu.dart';

void main() {
  runApp(const StableConnectApp());
}

class StableConnectApp extends StatelessWidget {
  const StableConnectApp({super.key, this.platform});

  /// 假装自己跑在哪种系统上（电脑上的模拟器 / 界面编辑器用）。null = 真实的系统
  final TargetPlatform? platform;

  /// 只有一套深色：碳黑雾面，只用黑白灰
  ThemeData _theme() {
    const surface = Color(0xFF1F2024);
    final scheme = const ColorScheme.dark(
      primary: Color(0xFFF2F2F4),
      onPrimary: Color(0xFF141518),
      primaryContainer: Color(0xFF2A2B30),
      onPrimaryContainer: Neu.text,
      secondary: Color(0xFFBDBDC4),
      onSecondary: Color(0xFF141518),
      secondaryContainer: Color(0xFF2E2F35),
      onSecondaryContainer: Neu.text,
      tertiary: Color(0xFFBDBDC4),
      surface: Neu.bg,
      onSurface: Neu.text,
      onSurfaceVariant: Neu.sub,
      surfaceContainerLowest: Color(0xFF141518),
      surfaceContainerLow: Color(0xFF1D1E22),
      surfaceContainer: surface,
      surfaceContainerHigh: Color(0xFF25262B),
      surfaceContainerHighest: Color(0xFF2B2C31),
      outline: Color(0xFF5C5D64),
      outlineVariant: Color(0xFF34353B),
      error: Neu.red,
      onError: Color(0xFF1A1B1F),
      errorContainer: Color(0xFF4A2420),
      onErrorContainer: Color(0xFFFFDAD4),
    );
    return ThemeData(
      colorScheme: scheme,
      brightness: Brightness.dark,
      useMaterial3: true,
      platform: platform,
      scaffoldBackgroundColor: Neu.bg,
      canvasColor: Neu.bg,
      splashFactory: NoSplash.splashFactory,
      appBarTheme: const AppBarTheme(backgroundColor: Neu.bg, surfaceTintColor: Colors.transparent),
      cardTheme: CardThemeData(
        elevation: 0,
        color: surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        margin: EdgeInsets.zero,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: const Color(0xFF222328),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Color(0xFF1E1F23),
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      dividerTheme: const DividerThemeData(color: Color(0x14FFFFFF)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Reach',
      debugShowCheckedModeBanner: false,
      theme: _theme(),
      themeMode: ThemeMode.dark,
      home: const HomeScreen(),
    );
  }
}
