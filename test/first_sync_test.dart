import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/design_system.dart';
import 'package:walone/features/pairing/data/paired_devices.dart';
import 'package:walone/features/pairing/data/statistics_service.dart';
import 'package:walone/features/pairing/presentation/devices_page.dart';
import 'package:walone/features/pairing/presentation/first_sync.dart';
import 'package:walone/features/profile/data/profile_store.dart';

const peer = LocalProfile('Mac', 'profile', '0123456789abcdef', 'cert');

class _Sync extends ChangeNotifier implements StatisticsService {
  final calls = <String>[];
  SyncOutcome musicResult = SyncOutcome.complete;
  bool musicEnabled = false, statsEnabled = false;

  @override
  bool busy = false;

  void setBusy(bool value) {
    busy = value;
    notifyListeners();
  }

  @override
  bool get unavailable => false;
  @override
  ExchangeState get state => ExchangeState.idle;
  @override
  List<String> get interfaces => [];
  @override
  Null get music => null;
  @override
  Null get player => null;
  @override
  bool automatic(DeviceLink link) => false;
  @override
  String? endpoint(DeviceLink link) => address;
  String? address;
  void discover() {
    address = '192.168.1.10';
    notifyListeners();
  }

  @override
  Future<void> refresh() async {}
  @override
  List<DeviceLink> get links => [DeviceLink(peer, music: musicEnabled)];
  @override
  bool allowed(DeviceLink link) => statsEnabled;
  @override
  Future<void> permitMusic(
    String id,
    bool enabled, {
    String? address,
    bool? sharePosition,
  }) async {
    calls.add('allow music');
    musicEnabled = enabled;
  }

  @override
  Future<void> permit(String id, bool enabled, {String? address}) async {
    calls.add('allow stats');
    statsEnabled = enabled;
  }

  @override
  Future<SyncOutcome> synchronize(
    DeviceLink link, {
    bool library = false,
    bool auto = false,
  }) async {
    calls.add(library ? 'music' : 'stats');
    expect(link.peer.deviceId, peer.deviceId);
    expect(library ? link.music : allowed(link), isTrue);
    return library ? musicResult : SyncOutcome.complete;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Sync sync;
  Future<void> show(WidgetTester tester) async {
    sync = _Sync();
    addTearDown(sync.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: FirstSync(sync: sync, peer: peer, russian: true),
      ),
    );
  }

  Future<void> tap(WidgetTester tester, String label) async {
    if (find.text(label).hitTestable().evaluate().isEmpty) {
      await tester.scrollUntilVisible(find.text(label), 140);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('Повторная синхронизация без QR после обнаружения устройства', (
    tester,
  ) async {
    sync = _Sync()..statsEnabled = true;
    addTearDown(sync.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: DevicesPage(
          devices: PairedDevices(ProfileStore(Directory.systemTemp), peer),
          sync: sync,
          russian: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Показать QR-код'), findsNothing);
    expect(find.text('Ищем устройство в сети Wi-Fi…'), findsOneWidget);
    const label = 'Синхронизировать статистику';
    await tap(tester, label);
    expect(sync.calls, isEmpty);
    sync.discover();
    await tester.pumpAndSettle();
    await tap(tester, label);
    expect(sync.calls, ['stats']);
    sync.setBusy(true);
    await tester.pumpAndSettle();
    await tap(tester, 'Добавить устройство');
    expect(find.text(label), findsOneWidget);
    sync.setBusy(false);
    await tester.pumpAndSettle();
    await tap(tester, 'Добавить устройство');
    expect(find.text('Показать QR-код'), findsOneWidget);
    await tap(tester, 'К моим устройствам');
    expect(find.text(label), findsOneWidget);
  });

  testWidgets('Знакомое устройство можно выбрать без QR и отложить обмен', (
    tester,
  ) async {
    sync = _Sync();
    addTearDown(sync.dispose);
    const owner = LocalProfile('Phone', 'local', 'abcdef0123456789', 'cert');
    final devices = PairedDevices(ProfileStore(Directory.systemTemp), owner);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => DevicesPage(
                  devices: devices,
                  sync: sync,
                  russian: true,
                  setup: true,
                ),
              ),
            ),
            child: const Text('Начать'),
          ),
        ),
      ),
    );
    await tap(tester, 'Начать');
    expect(find.text('1 из 3 · QR-код'), findsOneWidget);
    expect(find.text('Показать QR-код'), findsOneWidget);
    await tap(tester, 'Mac');
    expect(find.text('3 из 3 · Синхронизация'), findsOneWidget);
    await tap(tester, 'Позже');
    expect(find.text('Начать'), findsOneWidget);
    expect(sync.calls, isEmpty);
  });

  for (final (size, scale, brightness) in [
    (const Size(320, 568), 1.6, Brightness.dark),
    (const Size(720, 340), 1.0, Brightness.light),
    (const Size(1024, 800), 1.0, Brightness.dark),
  ]) {
    testWidgets('Мастер подключения при размере $size и масштабе $scale', (
      tester,
    ) async {
      sync = _Sync();
      addTearDown(sync.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final devices = PairedDevices(ProfileStore(Directory.systemTemp), peer);
      await tester.pumpWidget(
        MaterialApp(
          theme: WaloneDesign.theme(brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: DevicesPage(
            devices: devices,
            sync: sync,
            russian: true,
            setup: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tap(tester, 'Mac');
      expect(find.byType(FirstSync), findsOneWidget);
      await tap(tester, 'Разрешить и синхронизировать');
      expect(find.text('Всё готово'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Обмен только статистикой по явному согласию', (tester) async {
    await show(tester);
    await tap(tester, 'Музыка и плейлисты');
    expect(sync.calls, isEmpty);
    await tap(tester, 'Разрешить и синхронизировать');
    expect(sync.calls, ['allow stats', 'stats']);
    expect(find.text('Готово'), findsOneWidget);
  });

  testWidgets('Докачка музыки не повторяет успешный обмен статистикой', (
    tester,
  ) async {
    await show(tester);
    sync.musicResult = SyncOutcome.partial;
    await tap(tester, 'Разрешить и синхронизировать');
    expect(sync.calls, ['allow music', 'music', 'allow stats', 'stats']);
    expect(find.textContaining('Часть файлов'), findsOneWidget);
    sync.musicResult = SyncOutcome.complete;
    await tap(tester, 'Повторить');
    expect(sync.calls, [
      'allow music',
      'music',
      'allow stats',
      'stats',
      'music',
    ]);
    expect(find.text('Синхронизировано'), findsNWidgets(2));
  });

  testWidgets('Отмена останавливает очередь', (tester) async {
    await show(tester);
    sync.musicResult = SyncOutcome.cancelled;
    await tap(tester, 'Разрешить и синхронизировать');
    expect(sync.calls, ['allow music', 'music']);
    expect(find.text('Обмен отменён'), findsOneWidget);
  });
}
