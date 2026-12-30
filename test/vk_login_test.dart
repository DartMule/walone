import 'dart:async';
import 'dart:io';

import 'package:desktop_webview_window/desktop_webview_window.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/vk_session.dart';
import 'package:walone/features/music/data/vk_route.dart';
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/domain/import.dart';

class TestRoute extends VkRoute {
  bool blocked = false;
  bool disposed = false;
  int repeatProbes = 0;

  @override
  Future<void> check() async {
    if (blocked) throw VkRouteError();
  }

  @override
  Future<VkRouteView> create(Future<VkRouteView> Function() createView) =>
      createView();

  @override
  Future<void> verify(VkRouteView view) async {
    repeatProbes++;
  }

  @override
  void close() => disposed = true;
}

class LoginView implements Webview, VkRouteView {
  @override
  void probe(String url) => launch(url, triggerOnUrlRequestEvent: false);
  final launches = <String>[];
  final closed = Completer<void>();
  final hidden = Completer<void>();
  final visibility = <bool>[];
  bool signedIn = false;
  @override
  Future<void> get onClose => closed.future;
  @override
  void setOnUrlRequestCallback(OnUrlRequestCallback? callback) {}
  @override
  void launch(String url, {bool triggerOnUrlRequestEvent = true}) =>
      launches.add(url);
  @override
  Future<String?> evaluateJavaScript(String script) async =>
      signedIn ? '{"ok":true}' : '{"ok":false}';
  @override
  Future<void> setWebviewWindowVisibility(bool visible) async {
    visibility.add(visible);
    if (!visible && !hidden.isCompleted) hidden.complete();
  }

  @override
  Future<void> bringToForeground({bool maximized = false}) async {}
  @override
  void close() {
    if (!closed.isCompleted) closed.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class ProbeView extends LoginView {
  final probeUrl = Completer<Uri>();

  @override
  void launch(String url, {bool triggerOnUrlRequestEvent = true}) {
    probeUrl.complete(Uri.parse(url));
  }
}

class CatalogView extends LoginView {
  @override
  final ValueNotifier<bool> isNavigating = ValueNotifier(false);
  Timer? ready;
  bool catalogStarted = false;
  bool trackScriptReady = false;

  @override
  void addScriptToExecuteOnDocumentCreated(String javaScript) {
    trackScriptReady = javaScript.contains('audio.getById');
  }

  @override
  void launch(String url, {bool triggerOnUrlRequestEvent = true}) {
    if (!url.contains('/audio')) return;
    expect(trackScriptReady, isTrue);
    expect(url, 'https://vk.ru/audio123_1');
    // Документ загружен, но VK ещё восстанавливает сессию в новой странице.
    signedIn = false;
    ready = Timer(const Duration(milliseconds: 900), () => signedIn = true);
  }

  @override
  Future<String?> evaluateJavaScript(String script) async {
    if (script.contains('const targetOwnerID')) catalogStarted = true;
    if (script.startsWith('JSON.stringify(window[') && catalogStarted) {
      return '{"tracks":[{"id":"1"}]}';
    }
    return super.evaluateJavaScript(script);
  }

  @override
  void close() {
    ready?.cancel();
    isNavigating.dispose();
    super.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const desktop = MethodChannel('dev.soyjanks.walone/desktop');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('Локальные туннели VK', () {
    late VkRoute route;
    late ProbeView view;
    late Completer<Socket> relay;
    late List<int> attempts;
    late Future<String> Function(String, int) lookup;
    var connections = 0;
    setUp(() {
      relay = Completer<Socket>();
      attempts = [];
      connections = 0;
      lookup = (host, index) async => '192.0.2.1';
      route = VkRoute.withLookup((host, index) {
        if (host == 'one.one.one.one') attempts.add(index);
        return lookup(host, index);
      });
      addTearDown(route.close);
      view = ProbeView();
      messenger.setMockMethodCallHandler(desktop, (call) async {
        switch (call.method) {
          case 'vkInterfaces':
            return [4, 8];
          case 'vkProxy':
            return true;
          case 'restoreVkProxy':
            return null;
          case 'vkRelay':
            final args = call.arguments as Map<Object?, Object?>;
            expect(args['confirm'], true);
            expect(args['address'], '192.0.2.1');
            connections++;
            final peer = await Socket.connect(
              InternetAddress.loopbackIPv4,
              args['port'] as int,
            );
            addTearDown(peer.destroy);
            relay.complete(peer);
            return peer.port;
          default:
            fail(call.method);
        }
      });
    });

    Future<Socket> connect(String host) async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        route.port,
      );
      addTearDown(socket.destroy);
      socket.write('CONNECT $host:443 HTTP/1.1\r\n\r\n');
      await socket.flush();
      return socket;
    }

    Future<void> start() async {
      await route.check();
      final opening = route.create(() async => view);
      final probe = await view.probeUrl.future;
      await (await connect(probe.host)).drain<void>();
      await opening;
    }

    test('Локальный Ethernet пропускается, проверяется Wi-Fi', () async {
      lookup = (host, index) async {
        if (index == 4) throw const SocketException('LAN');
        return '192.0.2.1';
      };
      await start();
      expect(attempts, [4, 8]);
    });

    test('Если все интерфейсы недоступны, прокси не запускается', () async {
      lookup = (_, _) async => throw const SocketException('offline');
      await expectLater(route.check(), throwsA(isA<VkRouteError>()));
      expect(attempts, [4, 8]);
      expect(() => route.port, throwsA(isA<VkRouteError>()));
    });

    test('Отказ привязки закрывает сессию без HTTP 200', () async {
      await start();
      final failed = Completer<void>();
      route.onFailure = failed.complete;
      final client = await connect('test.userapi.com');
      final data = client.expand((chunk) => chunk).toList();
      final peer = await relay.future;
      peer.add([0]);
      await peer.flush();
      await failed.future;
      expect(await data, isEmpty);
      expect(() => route.port, throwsA(isA<VkRouteError>()));
    });

    for (final offline in [false, true]) {
      test('Отказ TCP при доступности маршрута ${!offline}', () async {
        await start();
        final client = await connect('test.userapi.com');
        final data = client.expand((chunk) => chunk).toList();
        final peer = await relay.future;
        if (offline) {
          lookup = (_, _) async => throw const SocketException('offline');
        }
        peer.add([2]);
        await peer.flush();
        expect(await data, isEmpty);
        expect(attempts, [4, 4]);
        if (offline) {
          expect(() => route.port, throwsA(isA<VkRouteError>()));
        } else {
          expect(route.port, greaterThan(0));
        }
      });
    }

    test(
      'Проверка закрывает туннель, отменяет старый DNS и меняет имя пробы',
      () async {
        await start();
        final client = await connect('test.userapi.com');
        final response = StreamIterator(client);
        (await relay.future).add([1]);
        expect(await response.moveNext(), true);
        expect(
          String.fromCharCodes(response.current),
          contains('200 Connection Established'),
        );
        final pending = Completer<String>();
        final started = Completer<void>();
        lookup = (host, index) async {
          if (host == 'late.userapi.com') {
            started.complete();
            return pending.future;
          }
          return '192.0.2.1';
        };
        final delayed = await connect('late.userapi.com');
        final closed = delayed.drain<void>();
        await started.future;
        final old = await view.probeUrl.future;
        await route.check();
        expect(await response.moveNext(), false);
        await closed;
        final next = ProbeView();
        final verifying = route.verify(next);
        final fresh = await next.probeUrl.future;
        expect(fresh.host, isNot(old.host));
        await (await connect(old.host)).drain<void>();
        await (await connect('test.userapi.com')).drain<void>();
        await (await connect(fresh.host)).drain<void>();
        await verifying;
        pending.complete('192.0.2.1');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(connections, 1);
        expect(route.port, greaterThan(0));
      },
    );

    test('Смена адреса закрывает уже открытый туннель', () async {
      var network = 'wifi';
      route = VkRoute.withLookup(lookup, networkSnapshot: () async => network);
      addTearDown(route.close);
      final failed = Completer<void>();
      route.onFailure = failed.complete;
      await start();
      final client = await connect('test.userapi.com');
      final response = StreamIterator(client);
      final peer = await relay.future;
      peer.add([1]);
      expect(await response.moveNext(), isTrue);
      peer.add([42]);
      expect(await response.moveNext(), isTrue);
      expect(response.current, [42]);
      network = 'mobile';
      await failed.future.timeout(const Duration(seconds: 4));
      expect(await response.moveNext(), isFalse);
      expect(() => route.port, throwsA(isA<VkRouteError>()));
    });

    test('Подтверждение входа в приложении VK не закрывает окно', () async {
      var online = true, waiting = true, checks = 0;
      route = VkRoute.withLookup((host, index) {
        checks++;
        return online ? lookup(host, index) : throw VkRouteError();
      }, networkSnapshot: () async => 'wifi');
      addTearDown(route.close);
      var failures = 0;
      route.onFailure = () => failures++;
      route.waitWhile(() => waiting);
      await start();
      final binding = TestWidgetsFlutterBinding.instance;
      addTearDown(
        () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
      );
      Future<void> leave() async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      Future<void> back() async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      final before = checks;
      await leave();
      expect(failures, 0);
      await back();
      expect(checks, greaterThan(before), reason: 'Маршрут проверен заново');
      expect(route.port, greaterThan(0));
      // Пока подтверждали вход, прямой путь пропал.
      online = false;
      await leave();
      await back();
      expect(failures, 1);
      online = true;
      waiting = false;
      view = ProbeView();
      route = VkRoute.withLookup(lookup, networkSnapshot: () async => 'wifi')
        ..onFailure = (() => failures++)
        ..waitWhile(() => waiting);
      await start();
      await leave();
      expect(failures, 2, reason: 'Без входа маршрут закрывается, как прежде');
    });

    test('Односторонняя загрузка не прерывается по таймеру клиента', () async {
      // Ускоряем только прежний тайм-аут чтения от клиента.
      await runZoned(
        start,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) =>
              parent.createTimer(
                zone,
                duration == const Duration(seconds: 90)
                    ? const Duration(milliseconds: 100)
                    : duration,
                callback,
              ),
        ),
      );
      final client = await connect('test.userapi.com');
      final response = StreamIterator(client);
      final peer = await relay.future;
      peer.add([1]);
      expect(await response.moveNext(), true);
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
        peer.add([i]);
        await peer.flush();
        expect(await response.moveNext(), true);
        expect(response.current, [i]);
      }
      await response.cancel();
    });
  });

  test('Без физического интерфейса нет ни DNS, ни окна VK', () async {
    final methods = <String>[];
    messenger.setMockMethodCallHandler(desktop, (call) async {
      methods.add(call.method);
      return <int>[];
    });
    final session = VkSession(Directory.systemTemp);
    addTearDown(session.dispose);
    await expectLater(session.open(), throwsA(isA<VkRouteError>()));
    expect(methods, ['vkInterfaces']);
    expect(() => session.proxyPort, throwsA(isA<VkRouteError>()));
  });

  test('Без подтверждения настройки прокси окно не создаётся', () async {
    messenger.setMockMethodCallHandler(desktop, (_) async => false);
    final route = VkRoute();
    addTearDown(route.close);
    var created = false;
    await expectLater(
      route.create(() async {
        created = true;
        return LoginView();
      }),
      throwsA(isA<VkRouteError>()),
    );
    expect(created, isFalse);
  });

  test('Окно готово только после CONNECT с одноразовым именем', () async {
    final route = VkRoute();
    addTearDown(route.close);
    final view = ProbeView();
    messenger.setMockMethodCallHandler(desktop, (call) async {
      if (call.method != 'vkProxy') return null;
      expect(call.arguments, route.port);
      return true;
    });
    var ready = false;
    final opening = route.create(() async => view).then((_) => ready = true);
    final probe = await view.probeUrl.future;
    expect(probe.host, endsWith('.invalid'));
    Future<void> connect(String host) async {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        route.port,
      );
      socket.write('CONNECT $host:443 HTTP/1.1\r\n\r\n');
      await socket.flush();
      await socket.drain<void>();
      socket.destroy();
    }

    await connect('other.invalid');
    expect(ready, isFalse);
    await connect(probe.host);
    await opening;
    expect(ready, isTrue);
  });

  test('Без прямого маршрута ни вход, ни импорт не создают WebView', () async {
    final route = TestRoute()..blocked = true;
    var created = 0;
    final session = VkSession(
      Directory.systemTemp,
      createRoute: () => route,
      createView: (_) async {
        created++;
        return LoginView();
      },
    );
    addTearDown(session.dispose);
    await expectLater(session.open(), throwsA(isA<VkRouteError>()));
    await expectLater(
      session.catalog(MusicLink.detect('https://vk.ru/music'), MusicProcess()),
      throwsA(isA<VkRouteError>()),
    );
    expect(created, 0);
    expect(route.disposed, isTrue);
  });

  test('При потере маршрута открытая сессия закрывается до перехода', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('webview_window'),
          (_) async => true,
        );
    final route = TestRoute();
    final view = LoginView();
    final session = VkSession(
      Directory.systemTemp,
      createRoute: () => route,
      createView: (_) async => view,
    );
    addTearDown(session.dispose);
    await session.open();
    route.blocked = true;
    await expectLater(
      session.catalog(MusicLink.detect('https://vk.ru/music'), MusicProcess()),
      throwsA(isA<VkRouteError>()),
    );
    expect(view.launches, ['https://vk.ru/']);
    expect(view.closed.isCompleted, isTrue);
    expect(route.disposed, isTrue);
  });

  test('Ошибка прокси закрывает окно и останавливает текущую сессию', () async {
    messenger.setMockMethodCallHandler(
      const MethodChannel('webview_window'),
      (_) async => true,
    );
    final route = TestRoute();
    final view = LoginView();
    final session = VkSession(
      Directory.systemTemp,
      createRoute: () => route,
      createView: (_) async => view,
    );
    addTearDown(session.dispose);
    await session.open();
    route.onFailure!();
    expect(view.closed.isCompleted, isTrue);
    expect(route.disposed, isTrue);
    expect(session.ensureRoute, throwsA(isA<VkRouteError>()));
    expect(() => session.proxyPort, throwsA(isA<VkRouteError>()));
  });

  test('Прокси принимает только домены VK и публичные IPv4', () {
    expect(VkRoute.allowsHost('m.vk.ru'), isTrue);
    expect(VkRoute.allowsHost('a.vkuseraudio.net'), isTrue);
    for (final host in ['evilvk.com', 'vk.ru.example.org', 'localhost']) {
      expect(VkRoute.allowsHost(host), isFalse);
    }
    for (final address in [
      '127.0.0.1',
      '10.1.1.1',
      '192.168.1.1',
      '169.254.1.1',
      '::1',
    ]) {
      expect(VkRoute.isPublicIPv4(InternetAddress(address)), isFalse);
    }
  });

  test('Импорт ждёт восстановления VK-сессии после перехода', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('webview_window'),
          (_) async => true,
        );
    final directory = await Directory.systemTemp.createTemp(
      'walone-vk-catalog-',
    );
    final view = CatalogView()..signedIn = true;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.soyjanks.walone/desktop'),
          (call) async {
            await view.setWebviewWindowVisibility(call.arguments as bool);
            return null;
          },
        );
    final route = TestRoute();
    final session = VkSession(
      directory,
      createView: (_) async => view,
      createRoute: () => route,
    );
    try {
      await session.open();
      await view.hidden.future.timeout(const Duration(seconds: 2));
      final result = await session.catalog(
        MusicLink.detect('https://vk.ru/audio123_1'),
        MusicProcess(),
        limit: 1,
      );
      expect(result['tracks'], hasLength(1));
      expect(route.repeatProbes, 1);
      expect(
        view.visibility,
        isNot(contains(true)),
        reason:
            'Подтверждённый вход не должен снова требоваться во время загрузки',
      );
    } finally {
      session.dispose();
      await directory.delete(recursive: true);
    }
  });

  test(
    'Вход без URL callback скрывает сайт и не открывает его повторно',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('webview_window'),
            (_) async => true,
          );
      final directory = await Directory.systemTemp.createTemp(
        'walone-vk-login-',
      );
      var view = LoginView();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.soyjanks.walone/desktop'),
            (call) async {
              expect(call.method, 'setVkLoginVisible');
              await view.setWebviewWindowVisibility(call.arguments as bool);
              return null;
            },
          );
      final session = VkSession(
        directory,
        createView: (_) async => view,
        createRoute: TestRoute.new,
      );
      try {
        await session.open();
        session.release();
        expect(view.closed.isCompleted, isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 550));
        expect(view.visibility, isEmpty);
        // Перенаправление VK завершает вход без уведомления обработчика URL.
        view.signedIn = true;
        await view.hidden.future.timeout(const Duration(seconds: 2));
        await session.open();
        expect(view.visibility, [false]);
        session.release();
        expect(view.closed.isCompleted, isTrue);
        // Новое окно использует тот же профиль, не очищая сохранённый вход.
        view = LoginView();
        await session.open();
        expect(view.closed.isCompleted, isFalse);
        view.signedIn = true;
        await view.hidden.future.timeout(const Duration(seconds: 2));
        session.release();
        expect(view.closed.isCompleted, isTrue);
      } finally {
        session.dispose();
        await directory.delete(recursive: true);
      }
    },
  );
}
