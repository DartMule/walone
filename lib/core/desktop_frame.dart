import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'design_system.dart';

class DesktopFrame extends StatefulWidget {
  const DesktopFrame({super.key, required this.child});

  final Widget child;
  @override
  State<DesktopFrame> createState() => _DesktopFrameState();
}

class _DesktopFrameState extends State<DesktopFrame>
    with WidgetsBindingObserver {
  bool maximized = false;
  bool windows = false;
  static const _channel = MethodChannel('dev.soyjanks.walone/desktop');

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = Theme.of(context).platform == TargetPlatform.windows;
    if (windows == enabled) return;
    windows = enabled;
    if (windows) {
      WidgetsBinding.instance.addObserver(this);
      _refreshMaximized();
    } else {
      WidgetsBinding.instance.removeObserver(this);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() => _refreshMaximized();

  Future<void> _refreshMaximized() async {
    final value = await _channel.invokeMethod<bool>('isMaximized');
    if (mounted && value != null && value != maximized) {
      setState(() => maximized = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mac = theme.platform == TargetPlatform.macOS;
    if (!mac && theme.platform != TargetPlatform.windows) return widget.child;
    final content = Theme(
      data: theme.copyWith(
        appBarTheme: theme.appBarTheme.copyWith(toolbarHeight: 48),
      ),
      child: widget.child,
    );
    if (mac) {
      // Фон доходит до края окна, элементы AppBar — до системных кнопок.
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          padding: media.padding.copyWith(top: 28),
          viewPadding: media.viewPadding.copyWith(top: 28),
        ),
        child: content,
      );
    }
    return Overlay.wrap(
      child: Column(
        children: [
          Material(
            color: theme.scaffoldBackgroundColor,
            child: SizedBox(
              height: WaloneDesign.controlHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) =>
                          _channel.invokeMethod<void>('dragWindow'),
                      onDoubleTap: () =>
                          _channel.invokeMethod<void>('toggleMaximize'),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 14),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Walone',
                            style: theme.textTheme.labelMedium,
                          ),
                        ),
                      ),
                    ),
                  ),
                  for (final (label, icon, method) in [
                    ('Свернуть', Icons.horizontal_rule, 'minimizeWindow'),
                    (
                      maximized ? 'Восстановить' : 'Развернуть',
                      maximized ? Icons.filter_none : Icons.crop_square,
                      'toggleMaximize',
                    ),
                    ('Скрыть в трей', Icons.close, 'hide'),
                  ])
                    SizedBox(
                      width: 46,
                      child: IconButton(
                        tooltip: label,
                        iconSize: 16,
                        padding: EdgeInsets.zero,
                        style: IconButton.styleFrom(
                          shape: const RoundedRectangleBorder(),
                          hoverColor: method == 'hide'
                              ? theme.colorScheme.errorContainer
                              : null,
                        ),
                        onPressed: () => _channel.invokeMethod<void>(method),
                        icon: Icon(icon),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }
}
