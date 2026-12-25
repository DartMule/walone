import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

class SpotifyLoginRequired implements Exception {
  const SpotifyLoginRequired();
  @override
  String toString() => 'Вход в Spotify завершился. Войдите снова.';
}

/// Веб-плеер Spotify во встроенном окне: вход выполняет сам пользователь,
/// а медиатеку читает страница. Walone ничего не меняет в аккаунте.
class SpotifySession {
  SpotifySession(
    this.directory, {
    Future<Webview> Function(CreateConfiguration)? createView,
    this.loadTimeout = const Duration(seconds: 40),
  }) : _createView =
           createView ??
           ((configuration) =>
               WebviewWindow.create(configuration: configuration));

  final Directory directory;
  final Duration loadTimeout;
  final Future<Webview> Function(CreateConfiguration) _createView;
  Webview? _view;

  static const likedURI = 'spotify:collection:tracks';
  static const _title = 'Вход в Spotify — Walone';
  static const _desktop = MethodChannel('dev.soyjanks.walone/desktop');
  String get _windowsData => p.join(directory.path, 'Spotify-WebView2');

  Future<void> _show(Webview view, bool visible) => Platform.isMacOS
      ? _desktop.invokeMethod<void>('setLoginWindow', {
          'title': _title,
          'visible': visible,
        })
      : view.setWebviewWindowVisibility(visible);

  /// Открывает плеер. С [login] окно видно, пока пользователь не войдёт.
  Future<void> start({bool login = false}) async {
    stop();
    if (!await WebviewWindow.isWebviewAvailable()) {
      throw StateError(
        'Установите Microsoft Edge WebView2 Runtime для входа в Spotify',
      );
    }
    final script = await rootBundle.loadString(
      'assets/import/spotifyScript.js',
    );
    // На macOS плагин всегда показывает новое окно. Для фонового обновления
    // оно создаётся крошечным, а рабочий размер получает уже скрытым.
    final tiny = Platform.isMacOS && !login;
    final view = await _createView(
      CreateConfiguration(
        title: _title,
        windowWidth: tiny ? 1 : 1000,
        windowHeight: tiny ? 1 : 760,
        titleBarHeight: 0,
        userDataFolderWindows: _windowsData,
        openHidden: !login,
        denyCameraAndMicrophone: true,
      ),
    );
    _view = view;
    unawaited(
      view.onClose.then((_) {
        if (identical(_view, view)) _view = null;
      }),
    );
    try {
      await _show(view, login);
      if (Platform.isMacOS) {
        // Без подписи Safari сайт отдаёт страницу без плеера.
        await view.setApplicationNameForUserAgent(
          ' Version/26.0 Safari/605.1.15',
        );
      }
      view.addScriptToExecuteOnDocumentCreated(script);
      view.launch(
        login
            ? 'https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F'
            : 'https://open.spotify.com/',
      );
      final deadline = DateTime.now().add(loadTimeout);
      var signedOut = 0;
      while (login || DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        if (!identical(_view, view)) {
          throw StateError('Окно Spotify закрыто до завершения входа');
        }
        Object? state;
        try {
          state = _decode(
            await view.evaluateJavaScript(
              'JSON.stringify(window.__waloneSpotify ? window.__waloneSpotify.state() : null)',
            ),
          );
        } catch (_) {
          // Перенаправление может заменить документ во время проверки.
        }
        if (state == 'ready') {
          if (login) await _show(view, false);
          return;
        }
        // Кнопка входа может мелькнуть, пока страница восстанавливает сессию.
        signedOut = state == 'login' ? signedOut + 1 : 0;
        if (!login && signedOut >= 6) throw const SpotifyLoginRequired();
      }
      throw StateError('Spotify не ответил. Проверьте соединение.');
    } catch (_) {
      stop();
      rethrow;
    }
  }

  static Object? _decode(String? raw) {
    final value = jsonDecode(raw ?? 'null');
    // WebView2 возвращает строку, ещё раз упакованную в JSON.
    return value is String && value.startsWith(RegExp(r'[\[{"]'))
        ? jsonDecode(value)
        : value;
  }

  Future<List<Map<String, dynamic>>> _read(String call) async {
    final view = _view;
    if (view == null) throw StateError('Окно Spotify закрыто');
    await view.evaluateJavaScript(
      'window.__waloneResult = null; window.__waloneSpotify.$call.then('
      'value => window.__waloneResult = {value}, '
      'error => window.__waloneResult = {error: String(error?.message)}); null;',
    );
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (!identical(_view, view)) throw StateError('Окно Spotify закрыто');
      final result = _decode(
        await view.evaluateJavaScript('JSON.stringify(window.__waloneResult)'),
      );
      if (result is! Map<String, dynamic>) continue;
      if (result['value'] case final List<dynamic> rows) {
        return rows.whereType<Map<String, dynamic>>().toList();
      }
      throw switch (result['error']) {
        'login' => const SpotifyLoginRequired(),
        'limit' => StateError(
          'Spotify просит подождать. Попробуйте обновить позже.',
        ),
        'changed' => StateError(
          'Spotify изменил сайт. Синхронизация заработает после обновления Walone.',
        ),
        _ => StateError('Не удалось прочитать Spotify. Попробуйте ещё раз.'),
      };
    }
    throw StateError('Spotify не ответил. Попробуйте ещё раз.');
  }

  Future<List<Map<String, dynamic>>> library() => _read('library()');

  Future<List<Map<String, dynamic>>> tracks(String uri) =>
      _read('tracks(${jsonEncode(uri)})');

  Future<void> forget() async {
    stop();
    if (Platform.isMacOS) {
      await _desktop.invokeMethod<void>('clearLogins', {'spotify': true});
    } else {
      await WebviewWindow.clearAll(userDataFolderWindows: _windowsData);
    }
  }

  void stop() {
    final view = _view;
    _view = null;
    view?.close();
  }
}
