import 'dart:async';

import 'package:flutter/foundation.dart';

import 'vk_route.dart';

// Экспериментальный адаптер. Мобильное окно принимает только пробы .invalid.
class MobileVkRoute implements VkRouteView {
  MobileVkRoute(this._route) {
    _route.restrictToProbes();
  }

  static MobileVkRoute? _active;
  final VkRoute _route;
  int? _owner;
  Future<void>? _opening;
  Future<void>? _closing;
  bool _ready = false;
  Uint8List? _testAnchor;

  @visibleForTesting
  void useLocalTestServer(int port, Uint8List anchor) {
    _route.useLocalTestServer(port);
    _testAnchor = anchor;
  }

  int get port => _ready ? _route.port : throw VkRouteError();

  Future<void> open() =>
      _opening ??= _open().whenComplete(() => _opening = null);

  Future<void> _open() async {
    if (_closing != null) throw VkRouteError();
    _ready = false;
    _route.onFailure = close;
    try {
      await _route.check();
      if (_owner == null) {
        await _route.create(() async {
          _owner = _route.port;
          _active = this;
          VkRoute.mobileChannel.setMethodCallHandler((call) async {
            if (call.method == 'vkNetworkChanged' && call.arguments == _owner) {
              _route.invalidate();
            }
          });
          return this;
        });
      } else {
        await _route.verify(this);
      }
      if (_closing != null) throw VkRouteError();
      _ready = true;
    } catch (_) {
      _route.close();
      await _release();
      throw VkRouteError();
    }
  }

  @override
  Future<void> probe(String url) =>
      VkRoute.mobileChannel.invokeMethod<void>('vkProbe', {
        'url': url,
        'port': _owner,
        if (kDebugMode && _testAnchor != null) 'anchor': _testAnchor,
      });

  @override
  void close() => unawaited(dispose());

  Future<void> dispose() => _closing ??= _dispose();

  Future<void> _dispose() async {
    _ready = false;
    _route.close();
    // Пока устанавливается глобальный прокси Android, владелец ещё
    // неизвестен. create() дождётся установки и снимет её при отмене.
    try {
      await _opening;
    } on VkRouteError {
      // Отменённое открытие сообщает об отказе своему вызывающему коду.
    }
    await _release();
  }

  Future<void> _release() async {
    final owner = _owner;
    if (owner == null) return;
    _owner = null;
    if (identical(_active, this)) {
      _active = null;
      VkRoute.mobileChannel.setMethodCallHandler(null);
    }
    await VkRoute.mobileChannel.invokeMethod<void>('vkClose', owner);
  }
}
