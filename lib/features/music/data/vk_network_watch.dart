import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

// Общая страховка для смены адресов и появления туннельных интерфейсов.
// На телефоне дополнительно слушаем изменения системного маршрута.
class VkNetworkWatch with WidgetsBindingObserver {
  VkNetworkWatch(this._changed, {Future<String> Function()? snapshot})
    : _snapshot = snapshot ?? _interfaces;

  final Future<String> Function() _snapshot;

  final VoidCallback _changed;
  Timer? _timer;
  bool _checking = false;
  String? _last;

  static Future<String> _interfaces() async {
    final interfaces = await NetworkInterface.list(includeLinkLocal: true);
    final entries = [
      for (final item in interfaces)
        for (final ip in item.addresses)
          '${item.index}/${item.name}/${ip.address}',
    ]..sort();
    return entries.join(',');
  }

  Future<void> start() async {
    if (_timer != null) return;
    WidgetsBinding.instance.addObserver(this);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _check());
    _last = await _snapshot();
  }

  Future<void> _check() async {
    if (_checking || _last == null) return;
    _checking = true;
    try {
      final current = await _snapshot();
      if (_timer != null && current != _last) _changed();
    } catch (_) {
      if (_timer != null) _changed();
    } finally {
      _checking = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        state == AppLifecycleState.paused) {
      _changed();
    }
  }

  void stop() {
    if (_timer == null) return;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _timer = null;
  }
}
