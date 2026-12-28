import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/mobile_vk_route.dart';
import 'package:walone/features/music/data/vk_route.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = VkRoute.mobileChannel;
  late MobileVkRoute mobile;
  late List<String> domains;
  late List<String> calls;
  late List<int> released;
  late List<int> requested;
  late Future<void> Function() setup;
  late Future<void> Function() cleanup;

  Future<void> connect(int port, String host) async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    try {
      socket.write('CONNECT $host:443 HTTP/1.1\r\n\r\n');
      await socket.flush();
      expect(await socket.expand((chunk) => chunk).toList(), isEmpty);
    } finally {
      socket.destroy();
    }
  }

  MobileVkRoute makeRoute() => MobileVkRoute(
    VkRoute.withLookup((host, index) async {
      domains.add(host);
      return '192.0.2.1';
    }),
  );

  setUp(() {
    setup = () async {};
    cleanup = () async {};
    domains = [];
    calls = [];
    released = [];
    requested = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'vkInterfaces':
          return [5];
        case 'vkProxy':
          requested.add(call.arguments as int);
          await setup();
          return true;
        case 'vkClose':
          await cleanup();
          released.add(call.arguments as int);
          return null;
        case 'vkProbe':
          final args = call.arguments as Map<Object?, Object?>;
          await connect(
            args['port'] as int,
            Uri.parse(args['url'] as String).host,
          );
          return null;
        default:
          fail('Неожиданный вызов ${call.method}');
      }
    });
    mobile = makeRoute();
    addTearDown(mobile.dispose);
  });

  test('После пробы локальный клиент не может запустить DNS и relay', () async {
    await mobile.open();
    // Строки разбираются только локальным прокси, DNS и нативный канал заменены.
    for (final host in ['vk.ru', 'test.userapi.com', 'other.invalid']) {
      await connect(mobile.port, host);
    }
    expect(domains, ['one.one.one.one']);
    expect(calls, ['vkInterfaces', 'vkProxy', 'vkProbe']);
  });

  test('Отмена ждёт и установки, и удаления глобального прокси', () async {
    final starting = Completer<void>();
    final installed = Completer<void>();
    final removing = Completer<void>();
    final removed = Completer<void>();
    setup = () {
      starting.complete();
      return installed.future;
    };
    cleanup = () {
      removing.complete();
      return removed.future;
    };
    final opening = expectLater(mobile.open(), throwsA(isA<VkRouteError>()));
    await starting.future;
    var finished = false;
    final disposal = mobile.dispose().then((_) => finished = true);
    await Future<void>.delayed(Duration.zero);
    expect(finished, isFalse);
    installed.complete();
    await removing.future;
    expect(finished, isFalse);
    removed.complete();
    await disposal;
    await opening;
    expect(released, requested);
    expect(calls, isNot(contains('vkProbe')));
    setup = () async {};
    cleanup = () async {};
    final next = makeRoute();
    addTearDown(next.dispose);
    await next.open();
    expect(next.port, greaterThan(0));
  });

  test(
    'Уход в фон закрывает туннели, возврат требует новой проверки',
    () async {
      await mobile.open();
      final port = mobile.port;
      try {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(() => mobile.port, throwsA(isA<VkRouteError>()));
        await mobile.dispose();
        expect(released, [port]);
      } finally {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      }
      await expectLater(mobile.open(), throwsA(isA<VkRouteError>()));
      expect(calls.where((method) => method == 'vkProbe'), hasLength(1));
    },
  );
}
