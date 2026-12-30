import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'music_process.dart';
import 'site_window.dart';
import 'vk_route.dart';

class LoginRequired implements Exception {
  const LoginRequired(this.service);
  final String service;
  @override
  String toString() => 'Вход в $service завершился. Войдите снова.';
}

/// Сервис отказал в одном списке: остальные читаются дальше.
class ListUnavailable extends StateError {
  ListUnavailable(super.message);
}

/// Сайт сервиса во встроенном окне: вход выполняет сам пользователь,
/// а медиатеку читает страница. Walone ничего не меняет в аккаунте.
abstract class WebLibrary {
  WebLibrary(this.directory);

  final Directory directory;
  static const _loadTimeout = Duration(seconds: 40);
  static final _open = <WebLibrary>{};
  Webview? _view;
  VkRoute? _route;

  Future<Webview> _openView(Future<Webview> Function() create, int turn) async {
    if (this is! VkLibrary) return create();
    if (turn != _turn) throw VkRouteError();
    final route = _route = VkRoute.library();
    route.onFailure = () {
      if (turn == _turn) stop();
    };
    route.waitWhile(() => turn == _turn && _loggingIn);
    try {
      await route.check();
      final window = await route.create(() async => VkWindow(await create()));
      if (turn != _turn) {
        window.close();
        throw VkRouteError();
      }
      return (window as VkWindow).view;
    } catch (_) {
      if (turn == _turn) stop();
      rethrow;
    }
  }

  /// Меняется при каждом закрытии: устаревшее открытие узнаёт, что оно лишнее.
  int _turn = 0;

  /// Имя сервиса в интерфейсе.
  String get service;

  /// Главный список: лайки или «Моя музыка».
  String get likedURI;
  String get likedName;

  /// Скрипт страницы и объект window с его методами state() и library().
  String get script;
  String get api;
  String get loginURL;
  String get homeURL;
  String get windowsData;
  bool get safariAgent => false;

  /// Отдельные cookies на Android: выход не затрагивает другие сервисы.
  String? get profile => null;

  /// Где на Android работает [script].
  List<String> get origins => const [];

  bool get isOpen => _view != null;

  /// По заголовку macOS находит окно, поэтому он не повторяется.
  String get title => 'Вход в $service — Walone';
  static const _desktop = MethodChannel('dev.soyjanks.walone/desktop');
  String get _windowsData => p.join(directory.path, windowsData);

  Future<void> _show(Webview view, bool visible) => Platform.isMacOS
      ? _desktop.invokeMethod<void>('setLoginWindow', {
          'title': title,
          'visible': visible,
        })
      : view.setWebviewWindowVisibility(visible);

  /// Открывает плеер. С [login] окно видно, пока пользователь не войдёт.
  Future<void> start({bool login = false}) async {
    stop();
    final turn = _turn;
    _open.add(this);
    _loggingIn = login;
    try {
      await _start(login, turn);
    } catch (_) {
      // Вместо этого окна могли уже открыть новое.
      if (turn == _turn) stop();
      rethrow;
    } finally {
      if (turn == _turn) _loggingIn = false;
    }
  }

  bool _loggingIn = false;

  /// Страница сейчас нужна: другой сервис подождёт.
  bool get busy => _loggingIn;

  /// Прокси VK на Android действует на все страницы приложения, поэтому
  /// VK и другой сервис не открываются одновременно.
  Future<void> _separateVk() async {
    if (!Platform.isAndroid) return;
    if (this is VkLibrary) {
      if (_open.any((library) => library is! VkLibrary)) {
        throw ImportTemporaryFailure(
          'Сейчас обновляется Spotify. Попробуйте ещё раз.',
        );
      }
      return;
    }
    releaseVk(_open.whereType<VkLibrary>().toList());
    await VkRoute.cleared;
  }

  /// Занятая страница остаётся открытой и при ручном входе в другой сервис:
  /// иначе прокси оборвёт загрузку трека.
  @visibleForTesting
  static void releaseVk(List<VkLibrary> pages) {
    if (pages.any((vk) => vk.busy)) {
      throw ImportTemporaryFailure('Сейчас открыт VK. Попробуйте позже.');
    }
    for (final vk in pages) {
      vk.stop();
    }
  }

  Future<void> _start(bool login, int turn) async {
    await _separateVk();
    if (!Platform.isAndroid && !await WebviewWindow.isWebviewAvailable()) {
      throw StateError(
        'Установите Microsoft Edge WebView2 Runtime для входа в $service',
      );
    }
    if (Platform.isAndroid && login && profile != null) {
      // Сайт помнит страну и отказ прошлого входа даже после смены VPN.
      await SiteWindow.clear(profile);
      if (turn != _turn) throw StateError('Окно $service закрыто');
    }
    final source = await rootBundle.loadString('assets/import/$script');
    // На macOS плагин всегда показывает новое окно. Для фонового обновления
    // оно создаётся крошечным, а рабочий размер получает уже скрытым.
    final tiny = Platform.isMacOS && !login;
    final view = await _openView(
      () async => Platform.isAndroid
          ? await SiteWindow.open(
              source,
              origins: origins,
              visible: login,
              desktop: safariAgent,
              profile: profile,
            )
          : await WebviewWindow.create(
              configuration: CreateConfiguration(
                title: title,
                windowWidth: tiny ? 1 : 1000,
                windowHeight: tiny ? 1 : 760,
                titleBarHeight: 0,
                userDataFolderWindows: _windowsData,
                openHidden: !login,
                denyCameraAndMicrophone: true,
              ),
            ),
      turn,
    );
    if (turn != _turn) {
      view.close();
      throw StateError('Окно $service закрыто');
    }
    _view = view;
    unawaited(
      view.onClose.then((_) {
        if (identical(_view, view)) stop();
      }),
    );
    await _show(view, login);
    if (safariAgent && Platform.isMacOS) {
      // Без подписи Safari сайт отдаёт страницу без плеера.
      await view.setApplicationNameForUserAgent(
        ' Version/26.0 Safari/605.1.15',
      );
    }
    if (!Platform.isAndroid) {
      view.addScriptToExecuteOnDocumentCreated(source);
    }
    if (turn != _turn || !identical(_view, view)) throw VkRouteError();
    view.launch(login ? loginURL : homeURL);
    final deadline = DateTime.now().add(_loadTimeout);
    var signedOut = 0;
    while (login || DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (!identical(_view, view)) {
        if (view is SiteWindow && view.blocked) {
          throw ImportTemporaryFailure(
            '$service решил, что телефон в стране, где он не работает. '
            'Проверьте, что VPN пропускает через себя Walone, или смените сервер.',
          );
        }
        throw StateError('Окно $service закрыто до завершения входа');
      }
      Object? state;
      try {
        state = _decode(
          await view.evaluateJavaScript(
            'JSON.stringify(window.$api ? window.$api.state() : null)',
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
      if (!login && signedOut >= 6) throw LoginRequired(service);
    }
    throw ImportTemporaryFailure('$service не ответил. Проверьте соединение.');
  }

  static Object? _decode(String? raw) {
    final value = jsonDecode(raw ?? 'null');
    // WebView2 и Android возвращают строку, ещё раз упакованную в JSON.
    return value is String && value.startsWith(RegExp(r'[\[{"]'))
        ? jsonDecode(value)
        : value;
  }

  static List<Map<String, dynamic>> rows(Object? value) =>
      (value as List<dynamic>).whereType<Map<String, dynamic>>().toList();

  /// Ответ пишется в объект своего запроса: запоздалый ответ прежнего уже
  /// никто не прочитает.
  static String request(String expression) =>
      '(() => { const slot = window.__waloneResult = {}; ($expression).then('
      'value => { slot.done = {value}; }, '
      'error => { slot.done = {error: String(error?.message)}; }); })(); null;';
  static const poll = 'JSON.stringify(window.__waloneResult?.done ?? null)';

  /// Выполняет асинхронное выражение на странице и ждёт его результата.
  /// [check] прерывает ожидание, если ответ уже не нужен.
  Future<Object?> read(String expression, {void Function()? check}) async {
    final view = _view;
    // Закрытое окно ничего не говорит о самой записи.
    if (view == null) throw ImportTemporaryFailure('Окно $service закрыто');
    await view.evaluateJavaScript(request(expression));
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      check?.call();
      if (!identical(_view, view)) {
        throw ImportTemporaryFailure('Окно $service закрыто');
      }
      final result = _decode(await view.evaluateJavaScript(poll));
      if (result is! Map<String, dynamic>) continue;
      if (result['value'] case final value?) return value;
      throw switch (result['error']) {
        'login' => LoginRequired(service),
        'limit' => ImportTemporaryFailure(
          '$service просит подождать. Попробуйте обновить позже.',
        ),
        'changed' => ImportTemporaryFailure(
          '$service изменил сайт. Синхронизация заработает после обновления Walone.',
        ),
        _ => ImportTemporaryFailure(
          'Не удалось прочитать $service. Попробуйте ещё раз.',
        ),
      };
    }
    throw ImportTemporaryFailure('$service не ответил. Попробуйте ещё раз.');
  }

  /// Плейлисты сервиса без главного списка: `uri` и `name`.
  Future<List<Map<String, dynamic>>> library() async =>
      rows(await read('window.$api.library()'));

  /// Треки списка: `id`, `name`, `artists` или `artist`, `duration`.
  Future<List<Map<String, dynamic>>> tracks(String uri);

  /// Постоянная часть адреса списка: по ней он узнаётся в следующий раз.
  String identity(String uri) => uri;

  /// ID списка, из которого получается ID плейлиста Walone.
  String playlistKey(String uri) => uri.split(':').last;

  /// Список входит в синхронизацию: сервис перечисляет и другое содержимое.
  bool isPlaylist(String uri);

  Future<void> forget() async {
    stop();
    if (Platform.isMacOS) {
      await _desktop.invokeMethod<void>('clearLogins', {
        'spotify': service == 'Spotify',
      });
    } else if (Platform.isAndroid) {
      await SiteWindow.clear(profile);
    } else {
      stopAll();
      await WebviewWindow.clearAll(userDataFolderWindows: _windowsData);
    }
  }

  /// На Windows очистка входа закрывает встроенные окна всех сервисов.
  static void stopAll() {
    for (final library in _open.toList()) {
      library.stop();
    }
  }

  void stop() {
    _turn++;
    final view = _view;
    _view = null;
    _open.remove(this);
    view?.close();
    _route?.close();
    _route = null;
  }
}

class SpotifySession extends WebLibrary {
  SpotifySession(super.directory);
  @override
  String get service => 'Spotify';
  @override
  String get likedURI => 'spotify:collection:tracks';
  @override
  String get likedName => 'Любимые треки';
  @override
  String get script => 'spotifyScript.js';
  @override
  String get api => '__waloneSpotify';
  @override
  String get loginURL =>
      'https://accounts.spotify.com/login?continue=https%3A%2F%2Fopen.spotify.com%2F';
  @override
  String get homeURL => 'https://open.spotify.com/';
  @override
  String get windowsData => 'Spotify-WebView2';
  @override
  bool get safariAgent => true;
  @override
  String get profile => 'spotify';
  @override
  List<String> get origins => const ['https://open.spotify.com'];
  @override
  bool isPlaylist(String uri) => uri.startsWith('spotify:playlist:');
  @override
  Future<List<Map<String, dynamic>>> tracks(String uri) async =>
      WebLibrary.rows(await read('window.$api.tracks(${jsonEncode(uri)})'));
}

/// «Моя музыка» VK. Окно отдельное от импорта по ссылке, вход у них общий.
class VkLibrary extends WebLibrary {
  VkLibrary(super.directory, {this.player = false});

  /// Окно плеера только ищет адреса аудио и не мешает синхронизации.
  final bool player;
  int get proxyPort => _route?.port ?? (throw VkRouteError());
  Future<void> _last = Future.value();
  DateTime _opened = DateTime(0);
  Timer? _idle;
  int _shut = 0;

  @override
  String get title => player ? 'Плеер VK — Walone' : super.title;
  @override
  String get service => 'VK';
  @override
  String get likedURI => 'vk:playlist:_all';
  @override
  String get likedName => 'Моя музыка VK';
  @override
  String get script => 'vkScript.js';
  @override
  String get api => '__waloneVK';
  @override
  String get loginURL => 'https://vk.ru/';
  @override
  String get homeURL => 'https://m.vk.ru/audio?block=my_playlists';
  @override
  String get windowsData => 'VK-WebView2';
  @override
  List<String> get origins => const [
    'https://vk.ru',
    'https://*.vk.ru',
    'https://vk.com',
    'https://*.vk.com',
  ];
  @override
  bool isPlaylist(String uri) => uri.startsWith('vk:playlist:');

  /// Третья часть — ключ доступа, VK может его сменить.
  @override
  String identity(String uri) => uri.split('_').take(2).join('_');

  /// Чья это «Моя музыка»: в её адресе владельца нет, его сообщает страница.
  String owner = '';

  @override
  Future<List<Map<String, dynamic>>> library() async {
    final id = await read(
      "(async () => String(window.vk?.id || "
      r"(document.cookie.match(/(?:^|;\s*)remixmid=(\d+)/) || [])[1] || ''))()",
    );
    owner = RegExp(r'^\d+$').hasMatch('$id') ? '$id' : '';
    return super.library();
  }

  /// Тот же ID, что у импорта по ссылке.
  @override
  String playlistKey(String uri) {
    final key = super.playlistKey(identity(uri));
    return key.startsWith('_') ? '$owner$key' : key;
  }

  @override
  Future<List<Map<String, dynamic>>> tracks(String uri) async {
    final [owner, id, ...key] = uri.substring('vk:playlist:'.length).split('_');
    final catalog = await rootBundle.loadString(
      'assets/import/catalogScript.js',
    );
    // Полные записи нужны только странице: в них мегабайты служебных данных.
    final result = await read('''
(async () => {
  const targetOwnerID = ${jsonEncode(owner)}, targetID = ${jsonEncode(id)},
    accessKey = ${jsonEncode(key.firstOrNull ?? '')}, isPlaylist = true, trackLimit = 0;
  const found = await (async () => { $catalog
  })();
  const rows = window.__waloneVKRows ??= {};
  for (const track of found.tracks || []) rows[track.ownerID + '_' + track.id] = track.raw;
  return {reason: found.reason, ownerID: found.ownerID, tracks: (found.tracks || []).map(track => ({
    id: track.ownerID + '_' + track.id, name: track.title,
    artist: track.artist, duration: track.duration}))};
})()''');
    // При успехе страница не присылает reason вовсе.
    if (result case {'tracks': final List<dynamic> tracks}
        when result['reason'] == null) {
      if (uri == likedURI &&
          RegExp(r'^-?\d+$').hasMatch('${result['ownerID']}')) {
        this.owner = '${result['ownerID']}';
      }
      return [
        for (final track in WebLibrary.rows(tracks))
          if (RegExp(r'^-?\d+_\d+$').hasMatch('${track['id']}') &&
              '${track['name']}'.isNotEmpty &&
              (track['duration'] as num) > 0)
            track,
      ];
    }
    throw ListUnavailable('VK не отдал этот список');
  }

  @override
  void stop() {
    _idle?.cancel();
    super.stop();
  }

  /// Адрес аудио записи [id] или null, если VK её не отдаёт. Запись ищется
  /// в [lists]: без данных из списка VK адрес не сообщает.
  /// [check] прерывает запрос, если трек уже переключили.
  Future<Uri?> audio(
    String id,
    Iterable<String> lists, {
    void Function()? check,
  }) => _queue(() => _audio(id, lists), check);

  /// Записи VK по запросу: `title`, `artist`, `duration` и `url`.
  Future<List<Map<String, dynamic>>> search(
    String query, {
    void Function()? check,
  }) async {
    final found = await _queue(
      () => read('window.$api.search(${jsonEncode(query)})', check: check),
      check,
    );
    return [
      for (final row in WebLibrary.rows(found ?? const []))
        if (_address(row['url']) != null) row,
    ];
  }

  // Текущий и следующий треки ищутся в одном окне: по очереди.
  Future<T?> _queue<T>(Future<T?> Function() action, void Function()? check) {
    final shut = _shut;
    final result = _last.then((_) async {
      check?.call();
      if (_shut != shut) return null;
      _asking = true;
      // Данные записей на странице со временем устаревают.
      if (!isOpen ||
          DateTime.now().difference(_opened) > const Duration(minutes: 30)) {
        await start();
        if (_shut != shut) return null;
        _opened = DateTime.now();
      }
      _idle?.cancel();
      _idle = Timer(const Duration(minutes: 5), stop);
      try {
        return await action();
      } on LoginRequired {
        // Открытое окно держало бы устаревший вход и после нового.
        stop();
        rethrow;
      }
    });
    _last = result.then((_) {}, onError: (_) {}).whenComplete(() {
      _asking = false;
    });
    return result;
  }

  bool _asking = false;
  int _loads = 0;

  /// Аудио идёт через прокси этой страницы и после ответа с адресом:
  /// до конца [action] другой сервис её не закроет.
  Future<T> hold<T>(Future<T> Function() action) async {
    _loads++;
    try {
      return await action();
    } finally {
      _loads--;
    }
  }

  @override
  bool get busy => super.busy || _asking || _loads > 0;

  static Uri? _address(Object? url) {
    final uri = url is String ? Uri.tryParse(url) : null;
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty
        ? uri
        : null;
  }

  /// Закрывает окно плеера и отменяет запросы, которые ещё ждут очереди.
  void shut() {
    _shut++;
    stop();
  }

  Future<Uri?> _audio(String id, Iterable<String> lists) async {
    final key = jsonEncode(id);
    Future<bool> known() async =>
        await read('(async () => Boolean(window.__waloneVKRows?.[$key]))()') ==
        true;
    for (final list in lists) {
      if (await known()) break;
      try {
        await tracks(list);
      } on ListUnavailable {
        // Запись может найтись в другом списке.
      }
    }
    if (!await known()) return null;
    final [owner, track] = id.split('_');
    final resolve = await rootBundle.loadString(
      'assets/import/resolveScript.js',
    );
    final result = await read('''
(async () => {
  const targetOwnerID = ${jsonEncode(owner)}, targetTrackID = ${jsonEncode(track)},
    rawTrack = window.__waloneVKRows[$key];
  $resolve
})()''');
    return result is Map<String, dynamic> ? _address(result['url']) : null;
  }
}
