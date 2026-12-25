import 'package:layerx/layerx.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'core/app_theme_controller.dart';
import 'screens/chat_page.dart';
import 'widgets/desktop_window_shell.dart';

void main() async{
  WidgetsFlutterBinding.ensureInitialized();
  // 移动端强制竖屏，禁止横屏
  if (!kIsWeb) {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp, // 只允许正向竖屏
      // DeviceOrientation.portraitDown, // 如果需要倒立竖屏再打开
    ]);
  }
  MediaKit.ensureInitialized();
  await AppThemeController.initialize();

  // Remove native title bars before the first Flutter frame on desktop.
  final isDesktop = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);
  if (isDesktop) {
    final window = WindowManager.instance.getCurrent();
    if (window != null) {
      window.title = 'GroupIM';
      // Let the rounded Flutter window shell reveal transparent native corners.
      window.backgroundColor = Colors.transparent.toNative();
      window.titleBarStyle = TitleBarStyle.hidden;
      window.isWindowControlButtonsVisible = false;
      window.isResizable = true;
      window.isMovable = true;
      window.minimumSize = const Size(900, 680).toNative();
      // Re-center after the native title bar has been removed.
      window.center();
    }
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  ThemeData _buildTheme(Brightness brightness, bool isIOS) {
    final isDark = brightness == Brightness.dark;
    const green = Color(0xFF07C160);
    final scheme = ColorScheme.fromSeed(
      seedColor: green,
      brightness: brightness,
      primary: green,
      surface: isDark ? const Color(0xFF1F1F1F) : const Color(0xFFFAFBFC),
    );
    return ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        brightness: brightness,
        scaffoldBackgroundColor: isDark ? const Color(0xFF111111) : const Color(0xFFF4F6F8),
        dialogBackgroundColor: isDark ? const Color(0xFF242424) : const Color(0xFFFFFFFF),
        appBarTheme: AppBarTheme(
          backgroundColor: isDark ? const Color(0xFF202020) : const Color(0xFFFAFBFC),
          foregroundColor: isDark ? const Color(0xFFF2F2F2) : const Color(0xFF202632),
          elevation: 0,
          centerTitle: false,
        ),
        dividerColor: isDark ? const Color(0xFF303030) : const Color(0xFFE7EAF0),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: isDark ? const Color(0xFF2A2A2A) : const Color(0xFFFFFFFF),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: isDark ? const Color(0xFF414141) : const Color(0xFFE4E8EE)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: isDark ? const Color(0xFF414141) : const Color(0xFFE4E8EE)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFF07C160), width: 1.4),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF07C160),
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
        // iOS 更圆润一点
        cardTheme: CardThemeData(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(isIOS ? 16 : 12),
          ),
        ),
      ),
      home: const DesktopWindowShell(child: ChatPage()),
    );
  }
}
