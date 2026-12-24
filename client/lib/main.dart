import 'package:layerx/layerx.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';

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

  @override
  Widget build(BuildContext context) {
    final isIOS = defaultTargetPlatform == TargetPlatform.iOS;

    return MaterialApp(
      builder: LayerX.init(),
      debugShowCheckedModeBanner: false,
      title: '局域网即时通讯',
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF07C160),
          primary: const Color(0xFF07C160),
          surface: const Color(0xFFFAFBFC),
          brightness: Brightness.light,
        ),
        scaffoldBackgroundColor: const Color(0xFFF4F6F8),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFFFAFBFC),
          foregroundColor: Color(0xFF202632),
          elevation: 0,
          centerTitle: false,
        ),
        dividerColor: const Color(0xFFE7EAF0),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFFFFFFFF),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFE4E8EE)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFE4E8EE)),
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
