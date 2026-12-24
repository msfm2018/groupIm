import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

/// Shared desktop chrome color used by the title bar and navigation rail.
class DesktopWindowTheme {
  static final ValueNotifier<Color> backgroundColor =
      ValueNotifier<Color>(const Color(0xFFE7E7E7));

  /// Selection color stays visually distinct from every title-bar palette choice.
  static Color get selectedItemColor =>
      backgroundColor.value.computeLuminance() > 0.45
          ? const Color(0xFFD9F2E4)
          : const Color(0xFF526D82);

  static const List<Color> palette = [
    Color(0xFFE7E7E7), Color(0xFFF1F1F1), Color(0xFFDCE6F1),
    Color(0xFFDCEDE5), Color(0xFFF4E4D7), Color(0xFFE9DFF2),
    Color(0xFF263238), Color(0xFF34495E),
  ];
}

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

    return ValueListenableBuilder<Color>(
      valueListenable: DesktopWindowTheme.backgroundColor,
      builder: (context, frameColor, _) => ClipRRect(
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: ColoredBox(
          color: frameColor,
          child: DragToResizeArea(
            resizeEdgeSize: 7,
            child: Column(
              children: [
                _buildTitleBar(),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: widget.child,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTitleBar() {
    final window = _window!;
    return ValueListenableBuilder<Color>(
      valueListenable: DesktopWindowTheme.backgroundColor,
      builder: (context, backgroundColor, _) => Container(
        height: 42,
        color: backgroundColor,
        child: Row(
          children: [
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
            PopupMenuButton<Color>(
              tooltip: '标题栏颜色',
              icon: const Icon(Icons.palette_outlined, size: 18),
              onSelected: (color) => DesktopWindowTheme.backgroundColor.value = color,
              itemBuilder: (context) => [
                for (final color in DesktopWindowTheme.palette)
                  PopupMenuItem<Color>(
                    value: color,
                    child: Row(
                      children: [
                        CircleAvatar(radius: 10, backgroundColor: color),
                        const SizedBox(width: 10),
                        Text(_colorLabel(color)),
                        if (DesktopWindowTheme.backgroundColor.value == color) ...[
                          const Spacer(),
                          const Icon(Icons.check, size: 16),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
            _WindowControlButton(tooltip: '最小化', icon: Icons.minimize_rounded, onPressed: window.minimize),
            _WindowControlButton(
              tooltip: _isMaximized ? '还原' : '最大化',
              icon: _isMaximized ? Icons.filter_none_rounded : Icons.crop_square_rounded,
              onPressed: _toggleMaximize,
            ),
            _WindowControlButton(tooltip: '关闭', icon: Icons.close_rounded, isClose: true, onPressed: window.close),
          ],
        ),
      ),
    );
  }

  String _colorLabel(Color color) =>
      '#${color.value.toRadixString(16).substring(2).toUpperCase()}';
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
            borderRadius: BorderRadius.zero,
            onTap: onPressed,
            hoverColor: isClose
                ? const Color(0xFFE81123)
                : const Color(0x1A000000),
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
