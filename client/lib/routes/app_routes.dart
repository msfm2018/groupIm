import 'package:rxflare/rxflare.dart';

import 'app_route_paths.dart';

import '../screens/login_page.dart';
import '../screens/mobile_contact_profile_page.dart';
import '../screens/mobile_profile_page.dart';
import '../widgets/desktop_window_shell.dart';

class AppRoutes {
  static const home = AppRoutePaths.home;
  static const login = AppRoutePaths.login;
  static const mobileProfile = AppRoutePaths.mobileProfile;
  static const mobileContactProfile = AppRoutePaths.mobileContactProfile;

  static final routes = <String, RxRoute>{
    login: RxRoute(builder: () => const LoginPage()),
    home: RxRoute(builder: () => const DesktopWindowShell()),
    mobileProfile: RxRoute(builder: () => const MobileProfilePage()),
    mobileContactProfile: RxRoute(
      builder: () => const MobileContactProfilePage(),
    ),
  };
}
