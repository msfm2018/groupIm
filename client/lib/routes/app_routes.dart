import 'package:rxflare/rxflare.dart';

import '../screens/mobile_contact_profile_page.dart';
import '../screens/mobile_profile_page.dart';
import '../widgets/desktop_window_shell.dart';

class AppRoutes {
  static const home = '/';
  static const mobileProfile = '/mobileProfile';
  static const mobileContactProfile = '/mobile-contact-profile';

  static final routes = <String, RxRoute>{
    home: RxRoute(builder: () => const DesktopWindowShell()),
    mobileProfile: RxRoute(builder: () => const MobileProfilePage()),
    mobileContactProfile: RxRoute(
      builder: () => const MobileContactProfilePage(),
    ),
  };
}
