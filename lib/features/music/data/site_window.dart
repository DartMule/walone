import 'dart:async';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/services.dart';

/// Встроенная страница на Android: у пакета окон её нет. Реализовано только
/// то, что нужно `WebLibrary`.
class SiteWindow implements Webview {
  SiteWindow._(this._id);

  final int _id;
  final _closed = Completer<void>();

  /// Сайт не работает в стране, из которой его открыли.
  bool blocked = false;
  static final _open = <int, SiteWindow>{};
  static const _channel = MethodChannel('dev.soyjanks.walone/site');

  /// [script] запускается на [origins] раньше самой страницы. [desktop] просит
  /// у сайта версию для компьютера, [profile] даёт странице свои cookies.
  static Future<SiteWindow> open(
    String script, {
    required List<String> origins,
    required bool visible,
    bool desktop = false,
    String? profile,
  }) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'closed') _open.remove(call.arguments)?._finish();
      if (call.method == 'blocked') _open[call.arguments]?.blocked = true;
    });
    try {
      final id = await _channel.invokeMethod<int>('open', {
        'script': script,
        'origins': origins,
        'visible': visible,
        'desktop': desktop,
        'profile': profile,
      });
      return _open[id!] = SiteWindow._(id);
    } on PlatformException {
      throw _outdated();
    }
  }

  static StateError _outdated() => StateError(
    'Не удалось открыть страницу. Обновите «Android System WebView» в Google Play.',
  );

  /// Закрывает страницы профиля и удаляет их вход.
  static Future<void> clear(String? profile) async {
    try {
      await _channel.invokeMethod<void>('clear', {'profile': profile});
    } on PlatformException {
      throw _outdated();
    }
  }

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
