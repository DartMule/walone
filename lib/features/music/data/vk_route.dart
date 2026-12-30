import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import 'vk_network_watch.dart';

abstract interface class VkRouteView {
  FutureOr<void> probe(String url);
  void close();
}

class VkWindow implements VkRouteView {
  VkWindow(this.view);
  final Webview view;

  @override
  void probe(String url) => view.launch(url, triggerOnUrlRequestEvent: false);

  @override
  void close() => view.close();
}

class VkRouteError extends StateError {
  VkRouteError()
    : super(
        'Не удалось установить прямое подключение для VK. '
        'Проверьте сеть и настройки VPN. Импорт остановлен.',
      );

  @override
  String toString() => message;
}

// Весь трафик VK проходит через один локальный CONNECT-прокси.
// TLS до сайта завершают WebView и FFmpeg, не Walone.
class VkRoute {
  static const mobileChannel = MethodChannel('dev.soyjanks.walone/vk_route');
  static const _desktop = MethodChannel('dev.soyjanks.walone/desktop');
  bool _diagnostic = Platform.isAndroid || Platform.isIOS;
  MethodChannel get _channel =>
      _diagnostic || Platform.isAndroid ? mobileChannel : _desktop;
  late final VkNetworkWatch _watch;
  int? _testPort;

  // Переключение одностороннее, до первой проверки маршрута.
  void restrictToProbes() {
    if (_generation != 0 || _server != null || _closed) throw VkRouteError();
    _diagnostic = true;
  }

  void useLocalTestServer(int port) {
    if (!kDebugMode || !_diagnostic || port < 1 || port > 65535) {
      throw VkRouteError();
    }
    _testPort = port;
  }

  static const _timeout = Duration(seconds: 10);
  static const _resolver = '1.1.1.1';
  final _sockets = <Socket>{};
  final _dns = <String, Future<String>>{};
  ServerSocket? _server;
  int? _index;
  bool _closed = false;
  bool _active = false;
  int _generation = 0;
  final _clients = <HttpClient>{};
  String? _probeHost;
  Completer<void>? _observed;
  void Function()? onFailure;

  /// Пока [waiting] истинно, уход из Walone не закрывает маршрут.
  void waitWhile(bool Function() waiting) => _watch
    ..waiting = waiting
    // Отказ закроет маршрут сам и сообщит через [onFailure].
    ..returned = () => checkAccess().ignore();

  // Только рабочее окно Android проверяет собственный CONNECT.
  // Диагностический адаптер всегда остаётся в режиме проб.
  VkRoute.library() : _lookup = null {
    if (Platform.isIOS) throw VkRouteError();
    _diagnostic = false;
    _watch = VkNetworkWatch(invalidate);
  }

  static VkRoute? _desktopOwner;
  static bool _configuringWindows = false;
  Future<void>? _windowClosed;
  static Future<void> _clearing = Future.value();

  /// Прокси прежнего окна Android снят.
  static Future<void> get cleared => _clearing;
  int? _androidOwner;

  VkRoute() : _lookup = null {
    _watch = VkNetworkWatch(invalidate);
  }

  @visibleForTesting
  VkRoute.withLookup(
    Future<String> Function(String, int) lookup, {
    Future<String> Function()? networkSnapshot,
    bool library = false,
  }) : _lookup = lookup {
    if (library && Platform.isAndroid) _diagnostic = false;
    _watch = VkNetworkWatch(invalidate, snapshot: networkSnapshot);
  }
  final Future<String> Function(String, int)? _lookup;

  int get port {
    if (_closed || _server == null) throw VkRouteError();
    return _server!.port;
  }

  void _reset() {
    _generation++;
    _active = false;
    _index = null;
    _dns.clear();
    _probeHost = null;
    final observed = _observed;
    _observed = null;
    if (observed != null && !observed.isCompleted) observed.complete();
    // destroy() может синхронно завершить _accept и изменить набор.
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    _sockets.clear();
    for (final client in _clients.toList()) {
      client.close(force: true);
    }
    _clients.clear();
  }

  void _requireCurrent(int generation) {
    if (_closed || generation != _generation) throw VkRouteError();
  }

  Future<void> check() async {
    _reset();
    final generation = _generation;
    try {
      _requireCurrent(generation);
      await _watch.start();
      _requireCurrent(generation);
      final candidates = await _channel.invokeListMethod<int>('vkInterfaces');
      for (final index in candidates ?? const <int>[]) {
        _requireCurrent(generation);
        if (index <= 0) continue;
        _index = index;
        try {
          // Проверяем только нейтральное имя до выбора интерфейса.
          await _control();
          _requireCurrent(generation);
          return;
        } catch (_) {
          _requireCurrent(generation);
          // Например, Ethernet доступен только в локальной сети.
        }
      }
      throw VkRouteError();
    } catch (_) {
      if (_generation == generation) close();
      throw VkRouteError();
    }
  }

  Future<String> _control() => _resolve('one.one.one.one').timeout(_timeout);

  // Уже открытое соединение могло оборваться без нового CONNECT.
  Future<void> checkAccess() async {
    final generation = _generation;
    try {
      _requireCurrent(generation);
      await _control();
      _requireCurrent(generation);
    } catch (_) {
      if (_generation == generation) _fail();
      throw VkRouteError();
    }
  }

  Future<void> verify(VkRouteView view) async {
    final generation = _generation;
    final observed = _observed = Completer<void>();
    final suffix = _testPort == null ? 'invalid' : 'route-test.invalid';
    _probeHost = '${const Uuid().v4()}.$suffix';
    // Политика WebView2 или старый процесс профиля могут игнорировать
    // аргументы. Для каждой проверки нужен новый CONNECT.
    try {
      await view.probe('https://$_probeHost/');
      await observed.future.timeout(_timeout);
      _requireCurrent(generation);
      _active = !_diagnostic;
    } catch (_) {
      throw VkRouteError();
    }
  }

  Future<VkRouteView> create(Future<VkRouteView> Function() createView) async {
    VkRouteView? view;
    var configuring = false;
    try {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      if (_closed) {
        await server.close();
        throw VkRouteError();
      }
      _server = server;
      server.listen(_accept, onError: (Object _) => _fail());
      if (Platform.isAndroid && !_diagnostic) await _clearing;
      if (Platform.isWindows && !_diagnostic) {
        if (_configuringWindows) throw VkRouteError();
        configuring = _configuringWindows = true;
      }
      if (!_diagnostic && (Platform.isMacOS || Platform.isWindows)) {
        // Один профиль WebView2 и одно хранилище WKWebView на приложение.
        // Старую сессию закрываем до смены прокси, включая её сокеты.
        _desktopOwner?.invalidate();
        _desktopOwner = this;
      }
      final proxyPort = port;
      if (Platform.isAndroid && !_diagnostic) {
        // До установки прокси: отмена должна снять и тот, что ещё ставится.
        _androidOwner = proxyPort;
        mobileChannel.setMethodCallHandler((call) async {
          if (call.method == 'vkNetworkChanged' &&
              call.arguments == _androidOwner) {
            invalidate();
          }
        });
      }
      if (await _channel.invokeMethod<bool>('vkProxy', proxyPort) != true) {
        throw VkRouteError();
      }
      // Отмена могла прийти во время асинхронной установки ProxyController.
      if (_closed && !_diagnostic && !Platform.isAndroid) {
        if (configuring) {
          await _desktop.invokeMethod<void>('restoreVkProxy');
        }
        if (Platform.isMacOS) {
          await _desktop.invokeMethod<void>('vkClose', proxyPort);
        }
        throw VkRouteError();
      }
      if (_closed && (_diagnostic || Platform.isAndroid)) {
        await mobileChannel.invokeMethod<void>('vkClose', proxyPort);
        throw VkRouteError();
      }
      try {
        view = await createView();
        if (Platform.isMacOS && view is VkWindow) {
          _windowClosed = view.view.onClose;
        }
        if (_closed) throw VkRouteError();
      } finally {
        if (configuring) {
          await _channel.invokeMethod<void>('restoreVkProxy');
        }
      }
      await verify(view);
      return view;
    } catch (_) {
      view?.close();
      close();
      throw VkRouteError();
    } finally {
      if (configuring) _configuringWindows = false;
    }
  }

  // У Dart нет API привязки TCP к интерфейсу до connect. Нативный
  // код подключается к одноразовому слушателю с известного исходного порта.
  Future<Socket> _connect(
    String address, {
    bool confirm = false,
    int? testPort,
  }) async {
    final generation = _generation;
    final index = _index;
    if (_closed || index == null) throw VkRouteError();
    final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      _requireCurrent(generation);
      final peer = await _channel.invokeMethod<int>('vkRelay', {
        'port': listener.port,
        'index': index,
        'confirm': confirm,
        'address': address,
        'testPort': ?testPort,
      });
      if (peer == null || peer <= 0) throw VkRouteError();
      final socket = await listener.first.timeout(_timeout);
      if (_closed || generation != _generation || socket.remotePort != peer) {
        socket.destroy();
        throw VkRouteError();
      }
      return socket;
    } finally {
      await listener.close();
    }
  }

  Future<String> _resolve(String host) async {
    final lookup = _lookup;
    if (lookup != null) return lookup(host, _index!);
    final generation = _generation;
    final client = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = _timeout
      ..connectionFactory = (uri, _, _) async {
        _requireCurrent(generation);
        final socket = await _connect(_resolver);
        return ConnectionTask.fromSocket<Socket>(
          SecureSocket.secure(socket, host: _resolver),
          socket.destroy,
        );
      };
    _clients.add(client);
    try {
      final request = await client.getUrl(
        Uri.https(_resolver, '/dns-query', {'name': host, 'type': 'A'}),
      );
      request.followRedirects = false;
      request.headers.set('Accept', 'application/dns-json');
      final response = await request.close().timeout(_timeout);
      if (response.statusCode != 200) throw VkRouteError();
      final data = jsonDecode(
        await utf8.decoder.bind(response).join().timeout(_timeout),
      ) as Map<String, dynamic>;
      if (data['Status'] == 3) throw const _NoAddress();
      if (data['Status'] != 0) throw VkRouteError();
      for (final row in data['Answer'] as List<dynamic>? ?? const []) {
        if (row['type'] != 1) continue;
        final address = InternetAddress.tryParse(row['data'] as String);
        if (address != null && isPublicIPv4(address)) return address.address;
      }
      throw const _NoAddress();
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }

  static bool isPublicIPv4(InternetAddress ip) {
    if (ip.type != InternetAddressType.IPv4 ||
        ip.isLoopback ||
        ip.isLinkLocal) {
      return false;
    }
    final a = ip.rawAddress;
    return a[0] != 0 &&
        a[0] != 10 &&
        a[0] < 224 &&
        !(a[0] == 100 && a[1] >= 64 && a[1] <= 127) &&
        !(a[0] == 172 && a[1] >= 16 && a[1] <= 31) &&
        !(a[0] == 192 && (a[1] == 168 || a[1] == 0)) &&
        !(a[0] == 198 && (a[1] == 18 || a[1] == 19));
  }

  static bool allowsHost(String host) => const [
    'vk.ru',
    'vk.com',
    'vk.me',
    'userapi.com',
    'vk-cdn.net',
    'vkuseraudio.net',
    'vkuseraudio.ru',
    'vkuseraudio.com',
    'vkuser.net',
    'vkuserphoto.ru',
    'mycdn.me',
  ].any((domain) => host == domain || host.endsWith('.$domain'));

  Future<void> _accept(Socket client) async {
    if (_closed || _sockets.length >= 96) {
      client.destroy();
      return;
    }
    final generation = _generation;
    _sockets.add(client);
    Socket? remote;
    // После CONNECT простой в обоих направлениях отслеживает native relay.
    final input = StreamIterator(client);
    try {
      final bytes = <int>[];
      while (await input.moveNext().timeout(_timeout)) {
        bytes.addAll(input.current);
        if (bytes.length > 16384) return;
        final header = latin1.decode(bytes);
        if (!header.contains('\r\n\r\n')) continue;
        final host = RegExp(
          r'^CONNECT ([a-z0-9.-]+):443 HTTP/1\.[01]\r\n',
          caseSensitive: false,
        ).firstMatch(header)?[1]?.toLowerCase();
        _requireCurrent(generation);
        final observed = _observed;
        if (host == null) return;
        // WKWebView повторяет CONNECT после проверки тестового сертификата.
        // Повторы разрешены только к тому же локальному HTTPS-серверу.
        final probe =
            host == _probeHost &&
            observed != null &&
            (!observed.isCompleted || (kDebugMode && _testPort != null));
        final testPort = kDebugMode && probe && _diagnostic ? _testPort : null;
        if (probe && testPort == null) {
          observed.complete();
          return;
        }
        // Диагностический порт не обслуживает рабочие домены даже после
        // успешного CONNECT. Тестовый туннель всегда ведёт на loopback.
        if (testPort == null &&
            (_diagnostic || !_active || !allowsHost(host))) {
          return;
        }
        late StreamIterator<List<int>> response;
        try {
          final address = testPort != null
              ? '127.0.0.1'
              : await (_dns[host] ??= _resolve(host)).timeout(_timeout);
          _requireCurrent(generation);
          final upstream = await _connect(
            address,
            confirm: true,
            testPort: testPort,
          );
          remote = upstream;
          _requireCurrent(generation);
          _sockets.add(upstream);
          response = StreamIterator(upstream);
          if (!await response.moveNext().timeout(_timeout)) {
            throw VkRouteError();
          }
          _requireCurrent(generation);
          // До ClientHello сервер TLS ещё не передаёт данные.
          final status = response.current.single;
          if (status == 2 && testPort == null) {
            // Отказ отдельного CDN не должен прерывать весь плейлист.
            _dns.remove(host);
            await checkAccess();
            return;
          }
          if (status != 1) throw VkRouteError();
        } on _NoAddress {
          if (generation == _generation) _dns.remove(host);
          return;
        } catch (_) {
          if (generation == _generation) _fail();
          return;
        }
        final upstream = remote;
        client.write('HTTP/1.1 200 Connection Established\r\n\r\n');
        await client.flush();
        if (probe && !observed.isCompleted) observed.complete();
        Future<void> forward(
          StreamIterator<List<int>> source,
          Socket target,
        ) async {
          while (await source.moveNext()) {
            _requireCurrent(generation);
            target.add(source.current);
            await target.flush();
          }
        }

        await Future.any([forward(input, upstream), forward(response, client)]);
        return;
      }
    } catch (_) {
      // Закрываем туннель. Повторять запрос с системным маршрутом нельзя.
    } finally {
      _sockets.remove(client);
      _sockets.remove(remote);
      unawaited(input.cancel());
      remote?.destroy();
      client.destroy();
    }
  }

  void invalidate() => _fail();

  void _fail() {
    if (_closed) return;
    close();
    onFailure?.call();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    if (identical(_desktopOwner, this)) {
      _desktopOwner = null;
      if (Platform.isMacOS && _server != null) {
        final owner = _server!.port;
        // Не возвращаем общий WebKit на системный маршрут до закрытия окна VK.
        unawaited(
          (_windowClosed ?? Future<void>.value())
              .then((_) async {
                await _desktop.invokeMethod<void>('vkClose', owner);
              })
              .catchError((Object _) {}),
        );
      }
    }
    final owner = _androidOwner;
    if (owner != null) {
      _androidOwner = null;
      mobileChannel.setMethodCallHandler(null);
      _clearing = mobileChannel
          .invokeMethod<void>('vkClose', owner)
          .catchError((Object _) {});
    }
    _watch.stop();
    _reset();
    _server?.close();
  }
}

class _NoAddress implements Exception {
  const _NoAddress();
}
