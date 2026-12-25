import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rxflare/rxflare.dart';

/// App-wide appearance preference shared by mobile and desktop entry points.
class AppThemeController {
  AppThemeController._();

  static final RxState<String> preference = RxState<String>('system');

  static ThemeMode get mode => switch (preference.value) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };
  static const _storageKey = 'groupim.theme_mode';
  static bool _initialized = false;

  static Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final preferences = await SharedPreferences.getInstance();
      final value = preferences.getString(_storageKey);
      preference.value = value == 'light' || value == 'dark' ? value! : 'system';
    } catch (error) {
      debugPrint('读取主题设置失败：$error');
    }
  }

  static Future<void> setMode(ThemeMode value) async {
    final stored = switch (value) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    preference.value = stored;
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_storageKey, stored);
    } catch (error) {
      debugPrint('保存主题设置失败：$error');
    }
  }

  static String label(ThemeMode value) => switch (value) {
        ThemeMode.light => '浅色模式',
        ThemeMode.dark => '深色模式',
        ThemeMode.system => '跟随系统',
      };
}
