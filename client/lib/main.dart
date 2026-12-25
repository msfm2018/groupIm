import 'package:layerx/layerx.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

import 'core/app_theme_controller.dart';
import 'screens/chat_page.dart';
import 'widgets/desktop_window_shell.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb) {
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
    ]);
  }
  MediaKit.ensureInitialized();
  await AppThemeController.initialize();

  final isDesktop = !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.linux);
  if (isDesktop) {
    final window = WindowManager.instance.getCurrent();
    if (window != null) {
      window.title = 'GroupIM';
      window.backgroundColor = Colors.transparent.toNative();
      window.titleBarStyle = TitleBarStyle.hidden;
      window.isWindowControlButtonsVisible = false;
      window.isResizable = true;
      window.isMovable = true;
      window.minimumSize = const Size(900, 680).toNative();
      window.center();
    }
  }

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  ThemeData _buildTheme(Brightness brightness, bool isIOS) {
    const green = Color(0xFF07C160);
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(
      seedColor: green,
      brightness: brightness,
      primary: green,
      surface: dark ? const Color(0xFF1F1F1F) : const Color(0xFFFAFBFC),
    );
    final border = dark ? const Color(0xFF414141) : const Color(0xFFE4E8EE);

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor:
          dark ? const Color(0xFF111111) : const Color(0xFFF4F6F8),
      dialogBackgroundColor:
          dark ? const Color(0xFF242424) : const Color(0xFFFFFFFF),
      appBarTheme: AppBarTheme(
        backgroundColor:
            dark ? const Color(0xFF202020) : const Color(0xFFFAFBFC),
        foregroundColor:
            dark ? const Color(0xFFF2F2F2) : const Color(0xFF202632),
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
      ),
      dividerColor: dark ? const Color(0xFF303030) : const Color(0xFFE7EAF0),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: dark ? const Color(0xFF2A2A2A) : Colors.white,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: green, width: 1.4),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: green,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      cardTheme: CardThemeData(
        color: dark ? const Color(0xFF242424) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(isIOS ? 16 : 12),
        ),
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: dark ? const Color(0xFF202020) : Colors.white,
        selectedItemColor: green,
        unselectedItemColor:
            dark ? const Color(0xFF999999) : const Color(0xFF777777),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppThemeController.mode,
      builder: (context, themeMode, _) => MaterialApp(
        builder: LayerX.init(),
        debugShowCheckedModeBanner: false,
        title: '局域网即时通讯',
        theme: _buildTheme(Brightness.light, isIOS),
        darkTheme: _buildTheme(Brightness.dark, isIOS),
        themeMode: themeMode,
        home: const DesktopWindowShell(child: ChatPage()),
      ),
    );
  }
}
