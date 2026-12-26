import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AndroidTimerControls extends StatefulWidget {
  const AndroidTimerControls({super.key, required this.russian});
  final bool russian;

  @override
  State<AndroidTimerControls> createState() => _AndroidTimerControlsState();
}

class _AndroidTimerControlsState extends State<AndroidTimerControls> {
  static const _channel = MethodChannel('dev.soyjanks.walone/timer');
  late final AppLifecycleListener _lifecycle;
  String? _state;
  bool _busy = false;

  String t(String ru, String en) => widget.russian ? ru : en;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => _invoke('state'));
    _invoke('state');
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  /// Диалог, а не полоска внизу: её закрыл бы лист с этими настройками.
  void _show(String message) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );

  Future<void> _invoke(String method, [bool? enabled]) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await _channel.invokeMethod<String>(method, enabled);
      if (!mounted) return;
      if (method == 'addTile') {
        final message = result == 'added'
            ? t('Плитка «Таймер Walone» добавлена', 'Walone timer tile added')
            : t(
                'Откройте редактирование быстрых настроек Android и добавьте «Таймер Walone».',
                'Edit Android Quick Settings and add Walone timer.',
              );
        _show(message);
      } else if (method != 'settings') {
        _state = result;
      }
    } on MissingPluginException {
      _state = null;
    } on PlatformException {
      if (mounted) {
        _show(
          t('Системное управление недоступно', 'System controls unavailable'),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_state == null) return const SizedBox.shrink();
    final blocked = _state == 'blocked';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(t('Таймер в уведомлениях', 'Timer notification')),
          subtitle: Text(
            blocked
                ? t(
                    'Android блокирует уведомления таймера.',
                    'Android is blocking timer notifications.',
                  )
                : t(
                    'Отсчёт и управление в шторке Android.',
                    'Time and controls in the notification shade.',
                  ),
          ),
          value: _state == 'on' || blocked,
          onChanged: _busy ? null : (value) => _invoke('notify', value),
        ),
        if (blocked)
          TextButton(
            onPressed: _busy ? null : () => _invoke('settings'),
            child: Text(t('Настройки уведомлений', 'Notification settings')),
          ),
        OutlinedButton.icon(
          icon: const Icon(Icons.dashboard_customize_outlined),
          label: Text(t('Добавить плитку таймера', 'Add timer tile')),
          onPressed: _busy ? null : () => _invoke('addTile'),
        ),
      ],
    );
  }
}
