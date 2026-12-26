import 'package:material_ui/material_ui.dart';
import 'package:rxflare/rxflare.dart';

import '../controllers/chat_controller.dart';
import '../screens/chat_page.dart';
import '../screens/mobile_contact_profile_page.dart';
import '../screens/mobile_profile_page.dart';
import '../widgets/desktop_window_shell.dart';

class AppRoutes {
  static const home = '/';
  static const mobileProfile = '/mobile-profile';
  static const mobileContactProfile = '/mobile-contact-profile';

  static final routes = <String, RxRoute>{
    home: RxRoute(
      builder: () => const DesktopWindowShell(child: ChatPage()),
    ),
    mobileProfile: RxRoute(
      builder: () {
        final chat = rxr.args<ChatController>();
        return chat == null
            ? const _MissingRouteArguments()
            : MobileProfilePage(chat: chat);
      },
    ),
    mobileContactProfile: RxRoute(
      builder: () {
        final args = rxr.args<MobileContactProfileArgs>();
        return args == null
            ? const _MissingRouteArguments()
            : MobileContactProfilePage(args: args);
      },
    ),
  };
}

class _MissingRouteArguments extends StatelessWidget {
  const _MissingRouteArguments();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(),
      body: const Center(child: Text('页面参数已失效，请从聊天页面重新打开')),
    );
  }
}
