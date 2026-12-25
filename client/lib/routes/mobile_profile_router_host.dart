import 'package:flutter/widgets.dart';
import 'package:rxflare/rxflare.dart';

import '../controllers/chat_controller.dart';
import '../screens/mobile_profile_page.dart';

/// Hosts the RxFlare router above the existing app without replacing MaterialApp.
class MobileProfileRouterHost extends StatefulWidget {
  const MobileProfileRouterHost({super.key, required this.child});

  final Widget child;

  @override
  State<MobileProfileRouterHost> createState() => _MobileProfileRouterHostState();
}

class _MobileProfileRouterHostState extends State<MobileProfileRouterHost> {
  late final RxRouterDelegate _delegate;

  @override
  void initState() {
    super.initState();

    rxr.initialRoute = '/__groupim_router_host';
    rxr.register({
      '/__groupim_router_host': RxRoute(
        builder: () => const IgnorePointer(child: SizedBox.expand()),
      ),
      '/mobile-profile': RxRoute(
        builder: () {
          final chat = rxr.args<ChatController>();
          return chat == null
              ? const SizedBox.shrink()
              : MobileProfilePage(chat: chat);
        },
      ),
    });
    _delegate = RxRouterDelegate();
  }

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        Rx(() => IgnorePointer(
              ignoring: rxr.current?.name != '/mobile-profile',
              child: Router<Object>(routerDelegate: _delegate),
            )),
      ],
    );
  }
}
