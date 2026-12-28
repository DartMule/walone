import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:uuid/uuid.dart';
import 'package:walone/features/music/data/mobile_vk_route.dart';
import 'package:walone/features/music/data/vk_route.dart';
import 'package:walone/features/music/data/site_window.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Проверка WebView, повторное подключение и освобождение прокси', (
    tester,
  ) async {
    for (var i = 0; i < 2; i++) {
      var offline = false;
      final route = MobileVkRoute(
        VkRoute.withLookup((host, index) async {
          expect(host, 'one.one.one.one');
          expect(index, greaterThan(0));
          if (offline) throw const SocketException('offline');
          return '192.0.2.1';
        }),
      );
      try {
        expect(() => route.port, throwsA(isA<VkRouteError>()));
        await Future.wait([route.open(), route.open()]);
        final port = route.port;
        await route.open();
        expect(route.port, port);
        offline = true;
        await expectLater(route.open(), throwsA(isA<VkRouteError>()));
        expect(() => route.port, throwsA(isA<VkRouteError>()));
        await expectLater(
          Socket.connect(InternetAddress.loopbackIPv4, port),
          throwsA(isA<SocketException>()),
        );
      } finally {
        await route.dispose();
      }
    }
  });

  testWidgets('Второй адаптер не меняет прокси действующей сессии', (
    tester,
  ) async {
    MobileVkRoute makeRoute() =>
        MobileVkRoute(VkRoute.withLookup((_, _) async => '192.0.2.1'));
    final first = makeRoute();
    final second = makeRoute();
    try {
      await first.open();
      final port = first.port;
      await expectLater(second.open(), throwsA(isA<VkRouteError>()));
      await first.open();
      expect(first.port, port);
    } finally {
      await second.dispose();
      await first.dispose();
    }
  });

  testWidgets('Неизвестный интерфейс не открывает туннель', (tester) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    try {
      final peer = await VkRoute.mobileChannel.invokeMethod<int>('vkRelay', {
        'port': server.port,
        'address': '127.0.0.1',
        'index': 2147483647,
        'confirm': true,
      });
      if (peer != 0) {
        final socket = await server.first.timeout(const Duration(seconds: 10));
        expect(socket.remotePort, peer);
        expect(await socket.first, [0]);
        socket.destroy();
      }
    } finally {
      await server.close();
    }
  });

  testWidgets('Смена маршрута закрывает сессию и освобождает прокси', (
    tester,
  ) async {
    final route = MobileVkRoute(
      VkRoute.withLookup((_, _) async => '192.0.2.1'),
    );
    try {
      await route.open();
      final port = route.port;
      await VkRoute.mobileChannel.invokeMethod<void>('vkTestChange');
      await tester.pump(const Duration(milliseconds: 100));
      expect(() => route.port, throwsA(isA<VkRouteError>()));
      await expectLater(
        Socket.connect(InternetAddress.loopbackIPv4, port),
        throwsA(isA<SocketException>()),
      );
    } finally {
      await route.dispose();
    }
  });

  if (Platform.isAndroid) {
    testWidgets(
      'Рабочее окно Android проверяет CONNECT и закрывается при смене сети',
      (tester) async {
        final route = VkRoute.withLookup((host, index) async {
          expect(host, 'one.one.one.one');
          return '192.0.2.1';
        }, library: true);
        try {
          await route.check();
          final window = await route.create(
            () async => VkWindow(
              await SiteWindow.open(
                '',
                origins: const ['https://test.invalid'],
                visible: false,
              ),
            ),
          ) as VkWindow;
          await VkRoute.mobileChannel.invokeMethod<void>('vkTestChange');
          await window.view.onClose.timeout(const Duration(seconds: 5));
          expect(() => route.port, throwsA(isA<VkRouteError>()));
        } finally {
          route.close();
        }
      },
    );

    testWidgets('Отсоединение плагина освобождает глобальный прокси', (
      tester,
    ) async {
      MobileVkRoute make() =>
          MobileVkRoute(VkRoute.withLookup((_, _) async => '192.0.2.1'));
      final old = make();
      final next = make();
      try {
        await old.open();
        await VkRoute.mobileChannel.invokeMethod<void>('vkTestDetach');
        // Без dispose старой сессии проверяем освобождение нативных ресурсов.
        await next.open();
        expect(next.port, greaterThan(0));
        await old.dispose();
        await VkRoute.mobileChannel.invokeMethod<void>('vkTestChange');
        await tester.pump(const Duration(milliseconds: 100));
        expect(() => next.port, throwsA(isA<VkRouteError>()));
      } finally {
        await next.dispose();
        await old.dispose();
      }
    });
  }

  if (const String.fromEnvironment('WALONE_TEST_CA').isNotEmpty) {
    testWidgets('WebView получает уникальный ответ локального HTTPS-сервера', (
      tester,
    ) async {
      final anchor = base64Decode(
        const String.fromEnvironment('WALONE_TEST_CA'),
      );
      final context = SecurityContext(withTrustedRoots: false)
        ..useCertificateChainBytes(
          base64Decode(const String.fromEnvironment('WALONE_TEST_CERT')),
        )
        ..usePrivateKeyBytes(
          base64Decode(const String.fromEnvironment('WALONE_TEST_KEY')),
        );
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      final nonce = const Uuid().v4();
      final hits = <String>[];
      server.listen((request) async {
        hits.add(request.requestedUri.host);
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<html><head><title>$nonce</title></head><body>ok</body></html>',
        );
        await request.response.close();
      });
      final route = MobileVkRoute(
        VkRoute.withLookup((host, _) async {
          expect(host, 'one.one.one.one');
          return '192.0.2.1';
        }),
      )..useLocalTestServer(server.port, anchor);
      try {
        await route.open();
        String? title;
        for (var i = 0; i < 80 && title != nonce; ++i) {
          await tester.pump(const Duration(milliseconds: 100));
          title = await VkRoute.mobileChannel.invokeMethod<String>(
            'vkTestTitle',
          );
        }
        expect(hits, isNotEmpty);
        expect(hits, everyElement(endsWith('.route-test.invalid')));
        expect(title, nonce);
      } finally {
        await route.dispose();
        await server.close(force: true);
      }
    });
  }

  // Только для стенда с рабочим VPN и заблокированным прямым выходом.
  if (const bool.fromEnvironment('WALONE_TEST_BLOCKED_DOH')) {
    testWidgets('Системный маршрут работает, прямой заблокирован', (
      tester,
    ) async {
      const address = '1.1.1.1';
      final control = await Socket.connect(
        address,
        443,
        timeout: const Duration(seconds: 10),
      );
      control.destroy();
      final indices = await VkRoute.mobileChannel.invokeListMethod<int>(
        'vkInterfaces',
      );
      expect(indices, isNotEmpty);
      for (final index in indices!) {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        try {
          final peer = await VkRoute.mobileChannel.invokeMethod<int>(
            'vkRelay',
            {
              'port': server.port,
              'address': address,
              'index': index,
              'confirm': true,
            },
          );
          expect(peer, greaterThan(0));
          final socket = await server.first.timeout(
            const Duration(seconds: 10),
          );
          try {
            expect(socket.remotePort, peer);
            // 2 означает успешную привязку и отказ TCP до отправки TLS.
            expect(await socket.first, [2]);
          } finally {
            socket.destroy();
          }
        } finally {
          await server.close();
        }
      }
      final route = MobileVkRoute(VkRoute());
      try {
        await expectLater(route.open(), throwsA(isA<VkRouteError>()));
        expect(() => route.port, throwsA(isA<VkRouteError>()));
      } finally {
        await route.dispose();
      }
    });
  }

  // Отдельный сетевой прогон. Единственное внешнее имя — one.one.one.one.
  if (const bool.fromEnvironment('WALONE_TEST_DOH')) {
    testWidgets('Прямой HTTPS и DNS до Cloudflare', (tester) async {
      final route = MobileVkRoute(VkRoute());
      try {
        await route.open();
        expect(route.port, greaterThan(0));
      } finally {
        await route.dispose();
      }
    });
  }
}
