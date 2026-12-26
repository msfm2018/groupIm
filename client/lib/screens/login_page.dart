import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rxflare/rxflare.dart';
import 'package:window_manager/window_manager.dart';

import '../controllers/chat_controller.dart';
import '../routes/app_route_paths.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final chat = ChatController.instance;
  final usernameController = TextEditingController();
  final passwordController = TextEditingController();
  final nicknameController = TextEditingController();
  final registerMode = false.rx;
  bool _submitting = false;
  Window? _window;
  bool _maximized = false;

  bool get _isDesktop => !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.windows ||
       defaultTargetPlatform == TargetPlatform.macOS ||
       defaultTargetPlatform == TargetPlatform.linux);

  @override
  void initState() {
    super.initState();
    if (_isDesktop) {
      _window = WindowManager.instance.getCurrent();
      _maximized = _window?.isMaximized ?? false;
    }
  }

  @override
  void dispose() {
    usernameController.dispose();
    passwordController.dispose();
    nicknameController.dispose();
    registerMode.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final name = usernameController.text.trim();
    final password = passwordController.text;
    if (!RegExp(r'^[A-Za-z0-9_]{3,20}$').hasMatch(name)) {
      chat.status.value = '用户名必须为 3-20 位字母、数字或下划线';
      return;
    }
    if (password.length < 6 || password.length > 64) {
      chat.status.value = '密码长度必须为 6-64 位';
      return;
    }
    if (registerMode.value && nicknameController.text.trim().length > 32) {
      chat.status.value = '昵称不能超过 32 个字符';
      return;
    }

    setState(() => _submitting = true);
    try {
      if (registerMode.value) {
        final nickname = nicknameController.text.trim();
        await chat.register(name, password, nickname.isEmpty ? name : nickname);
      } else {
        await chat.login(name, password);
      }
      if (chat.loggedIn.value && mounted) {
        await rxr.to<void>(AppRoutePaths.home);
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _loginForm({required bool desktop}) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints.tightFor(
            width: desktop ? 360 : MediaQuery.sizeOf(context).width - 48,
          ),
          child: Card(
            elevation: desktop ? 3 : 0,
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.forum_rounded, size: 58,
                      color: Theme.of(context).colorScheme.primary),
                  const SizedBox(height: 14),
                  const Text('GroupIM',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 25, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 8),
                  Text(registerMode.value ? '创建账号，开始使用' : '登录局域网即时通讯',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
                  const SizedBox(height: 28),
                  TextField(
                    controller: usernameController,
                    enabled: !_submitting,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: '用户名',
                      prefixIcon: Icon(Icons.person_outline),
                    ),
                  ),
                  if (registerMode.value) ...[
                    const SizedBox(height: 14),
                    TextField(
                      controller: nicknameController,
                      enabled: !_submitting,
                      textInputAction: TextInputAction.next,
                      decoration: const InputDecoration(
                        labelText: '昵称（选填）',
                        prefixIcon: Icon(Icons.badge_outlined),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  TextField(
                    controller: passwordController,
                    enabled: !_submitting,
                    obscureText: true,
                    onSubmitted: (_) => _submit(),
                    decoration: const InputDecoration(
                      labelText: '密码（6-64 位）',
                      prefixIcon: Icon(Icons.lock_outline),
                    ),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    height: 46,
                    child: FilledButton(
                      onPressed: _submitting ? null : _submit,
                      child: _submitting
                          ? const SizedBox(width: 20, height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : Text(registerMode.value ? '注册并登录' : '登录'),
                    ),
                  ),
                  TextButton(
                    onPressed: _submitting
                        ? null
                        : () => registerMode.value = !registerMode.value,
                    child: Text(registerMode.value ? '已有账号？返回登录' : '没有账号？立即注册'),
                  ),
                  Obx(() => Text(
                    chat.status.value,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: chat.loggedIn.value
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                      fontSize: 12,
                    ),
                  )),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopTitleBar() {
    final window = _window;
    if (window == null) return const SizedBox(height: 12);
    return Container(
      height: 42,
      color: Theme.of(context).colorScheme.surface,
      child: Row(children: [
        Expanded(
          child: Listener(
            onPointerDown: (event) {
              if (event.kind == PointerDeviceKind.mouse &&
                  event.buttons == kPrimaryMouseButton) {
                window.startDragging();
              }
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTap: window.performTitleBarDoubleClick,
              child: const SizedBox.expand(),
            ),
          ),
        ),
        IconButton(
          tooltip: '最小化',
          onPressed: window.minimize,
          icon: const Icon(Icons.minimize_rounded, size: 18),
        ),
        IconButton(
          tooltip: _maximized ? '还原' : '最大化',
          onPressed: () {
            if (_maximized) {
              window.unmaximize();
            } else {
              window.maximize();
            }
            setState(() => _maximized = window.isMaximized);
          },
          icon: Icon(_maximized ? Icons.filter_none_rounded : Icons.crop_square_rounded, size: 18),
        ),
        IconButton(
          tooltip: '关闭',
          onPressed: window.close,
          icon: const Icon(Icons.close_rounded, size: 18),
        ),
        const SizedBox(width: 6),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_isDesktop) {
      return Scaffold(
        body: SafeArea(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.10),
                  Theme.of(context).scaffoldBackgroundColor,
                ],
              ),
            ),
            child: Rx(() => _loginForm(desktop: false)),
          ),
        ),
      );
    }
    return Scaffold(
      body: Column(
        children: [
          _desktopTitleBar(),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520, maxHeight: 620),
                child: Rx(() => _loginForm(desktop: true)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
