import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

/// Unified frameless window shell for Windows, macOS and Linux.
class DesktopWindowShell extends StatefulWidget {
  const DesktopWindowShell({super.key, required this.child});

  final Widget child;

  @override
  State<DesktopWindowShell> createState() => _DesktopWindowShellState();
}

class _DesktopWindowShellState extends State<DesktopWindowShell> {
  Window? _window;
  ListenerId? _windowListener;
  bool _isMaximized = false;

  bool get _isDesktop {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux;
  }

  @override
  void initState() {
    super.initState();
    if (!_isDesktop) return;

    _window = WindowManager.instance.getCurrent();
    final window = _window;
    if (window == null) return;

    _isMaximized = window.isMaximized;
    _windowListener = window.addListener(_handleWindowEvent);
  }

  void _handleWindowEvent(WindowEvent event) {
    if (event is WindowMaximizedEvent || event is WindowRestoredEvent) {
      if (!mounted || _window == null) return;
      final maximized = _window!.isMaximized;
      if (maximized != _isMaximized) {
        setState(() => _isMaximized = maximized);
      }
    }
  }

  @override
  void dispose() {
    final window = _window;
    final listener = _windowListener;
    if (window != null && listener != null) {
      window.removeListener(listener);
    }
    super.dispose();
  }

  void _toggleMaximize() {
    final window = _window;
    if (window == null) return;
    if (window.isMaximized) {
      window.unmaximize();
    } else {
      window.maximize();
    }
    setState(() => _isMaximized = window.isMaximized);
  }

  @override
  Widget build(BuildContext context) {
    if (!_isDesktop || _window == null) return widget.child;

    return DragToResizeArea(
      resizeEdgeSize: 7,
      child: Column(
        children: [
          _buildTitleBar(),
          Expanded(child: widget.child),
        ],
      ),
    );
  }

  Widget _buildTitleBar() {
    final window = _window!;
    return Container(
      height: 42,
      decoration: const BoxDecoration(
        color: Color(0xFFFAFBFC),
        border: Border(
          bottom: BorderSide(color: Color(0xFFE7EAF0), width: 0.7),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Listener(
              onPointerDown: (event) {
                if (event.kind == PointerDeviceKind.mouse &&
                    event.buttons == kPrimaryMouseButton) {
                  // Use the native drag operation directly. This also covers
                  // Linux, where DragToMoveArea is not wired by nativeapi_flutter.
                  window.startDragging();
                }
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: window.performTitleBarDoubleClick,
                child: const SizedBox.expand(
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      children: [
                        Icon(
                          Icons.forum_rounded,
                          size: 19,
                          color: Color(0xFF07C160),
                        ),
                        SizedBox(width: 9),
                        Text(
                          'GroupIM',
                          style: TextStyle(
                            color: Color(0xFF202632),
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          _WindowControlButton(
            tooltip: '最小化',
            icon: Icons.minimize_rounded,
            onPressed: window.minimize,
          ),
          _WindowControlButton(
            tooltip: _isMaximized ? '还原' : '最大化',
            icon: _isMaximized
                ? Icons.filter_none_rounded
                : Icons.crop_square_rounded,
            onPressed: _toggleMaximize,
          ),
          _WindowControlButton(
            tooltip: '关闭',
            icon: Icons.close_rounded,
            isClose: true,
            onPressed: window.close,
          ),
        ],
      ),
    );
  }
}

class _WindowControlButton extends StatelessWidget {
  const _WindowControlButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.isClose = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool isClose;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 46,
      height: 42,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onPressed,
            hoverColor: isClose
                ? const Color(0xFFE81123)
                : const Color(0xFFE9EDF2),
            child: Center(
              child: Icon(
                icon,
                size: 17,
                color: isClose
                    ? const Color(0xFF596273)
                    : const Color(0xFF596273),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
