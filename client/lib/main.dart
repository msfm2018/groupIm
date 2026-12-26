import 'package:layerx/layerx.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:rxflare/rxflare.dart';

import 'core/app_theme_controller.dart';
import 'routes/app_routes.dart';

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
      dialogTheme: DialogThemeData(
        backgroundColor: dark ? const Color(0xFF242424) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
        titleTextStyle: TextStyle(
          color: dark ? const Color(0xFFF2F2F2) : const Color(0xFF202632),
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
        contentTextStyle: TextStyle(
          color: dark ? const Color(0xFFE0E0E0) : const Color(0xFF333333),
          fontSize: 14,
          height: 1.45,
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: dark ? const Color(0xFF242424) : Colors.white,
        modalBackgroundColor: dark ? const Color(0xFF242424) : Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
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

    return Rx(() => RxWidgetsApp(
          title: '局域网即时通讯',
          color: const Color(0xFF07C160),
          initialRoute: AppRoutes.home,
          routes: AppRoutes.routes,
          locale: const Locale('zh', 'CN'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('en', 'US'),
          ],
          builder: (context, child) {
            final brightness = AppThemeController.mode == ThemeMode.system
                ? MediaQuery.platformBrightnessOf(context)
                : AppThemeController.mode == ThemeMode.dark
                    ? Brightness.dark
                    : Brightness.light;

            final themedChild = Theme(
              data: _buildTheme(brightness, isIOS),
              child: child ?? const SizedBox.shrink(),
            );

            return LayerX.init()(context, themedChild);
          },
        ));
  }
}
