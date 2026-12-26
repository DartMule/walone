import 'dart:async';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/services.dart';

/// Встроенная страница на Android: у пакета окон её нет. Реализовано только
/// то, что нужно `WebLibrary`.
class SiteWindow implements Webview {
  SiteWindow._(this._id);

  final int _id;
  final _closed = Completer<void>();
  static final _open = <int, SiteWindow>{};
  static const _channel = MethodChannel('dev.soyjanks.walone/site');

  /// [script] запускается на [origins] раньше самой страницы.
  static Future<SiteWindow> open(
    String script, {
    required List<String> origins,
    required bool visible,
  }) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'closed') _open.remove(call.arguments)?._finish();
    });
    try {
      final id = await _channel.invokeMethod<int>('open', {
        'script': script,
        'origins': origins,
        'visible': visible,
      });
      return _open[id!] = SiteWindow._(id);
    } on PlatformException {
      throw StateError(
        'Не удалось открыть страницу. Обновите «Android System WebView» в Google Play.',
      );
    }
  }

  static Future<void> clearAll() => _channel.invokeMethod<void>('clear');

  void _finish() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Future<void> get onClose => _closed.future;

  @override
  void launch(String url, {bool triggerOnUrlRequestEvent = true}) =>
      unawaited(_channel.invokeMethod<void>('load', {'id': _id, 'url': url}));

  @override
  Future<String?> evaluateJavaScript(String javaScript) => Future.any([
    _channel.invokeMethod<String>('run', {'id': _id, 'code': javaScript}),
    // Закрытая страница может не ответить никогда.
    onClose.then((_) => null),
  ]);

  /// Видимым окно бывает только сразу после открытия.
  @override
  Future<void> setWebviewWindowVisibility(bool visible) async {
    if (!visible) await _channel.invokeMethod<void>('hide', {'id': _id});
  }

  @override
  void close() {
    _open.remove(_id);
    _finish();
    unawaited(_channel.invokeMethod<void>('close', {'id': _id}));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
