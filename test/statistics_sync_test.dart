import 'dart:io';

import 'package:drift/native.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter/services.dart';
import 'package:walone/features/pairing/data/auto_sync.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/pairing/data/paired_devices.dart';
import 'package:walone/features/pairing/data/statistics_connection.dart';
import 'package:walone/features/profile/data/profile_store.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/data/statistics_sync.dart';
import 'package:walone/features/statistics/domain/activity.dart';
import 'package:walone/features/statistics/presentation/statistics_cubit.dart';

typedef Device = ({
  PairedDevices devices,
  StatisticsCubit stats,
  String origin,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // У каждого устройства отдельный NativeDatabase.memory().
  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });
  tearDownAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
  });
  final loop = InternetAddress.loopbackIPv4;
  Future<Device> device(String name, {List<int>? recovery}) async {
    final dir = await Directory.systemTemp.createTemp('walone-sync-');
    addTearDown(() => dir.delete(recursive: true));
    final store = ProfileStore(dir);
    final devices = PairedDevices(
      store,
      await store.create(name, recovery: recovery),
    );
    final stats = StatisticsCubit(
      StatisticsDatabase(NativeDatabase.memory()),
      syncKeys: null,
    );
    addTearDown(stats.close);
    await stats.initialize();
    final origin = (await stats.database.history()).origins.single.origin;
    return (devices: devices, stats: stats, origin: origin);
  }

  Future<void> allow(Device a, Device b) async {
    await a.devices.remember(b.devices.owner);
    await a.devices.configure(b.devices.owner.deviceId, origin: a.origin);
  }

  Future<void> record(
    Device d,
    int start,
    int end,
    int keys, {
    bool rain = false,
  }) async {
    final data = ActivityAccumulator()
      ..record(
        DateTime(2025, 1, 1, 12, start),
        DateTime(2025, 1, 1, 12, end),
        rain
            ? const PlaybackActivity(atmosphereId: 'rain')
            : const PlaybackActivity(playlistId: 'p'),
        keys,
      );
    final db = d.stats.database;
    await db.record(
      data.days,
      await db.preferences(),
      rain ? {('atmosphere', 'rain'): 'Rain'} : {('music', 'p'): 'Playlist'},
    );
  }

  Future<bool> sync(
    Device a,
    Device b, {
    String? expected,
    void Function()? progress,
    void Function(StatisticsConnection)? inspect,
    bool interrupt = false,
    bool auto = false,
  }) async {
    final server = await ServerSocket.bind(loop, 0);
    final host = StatisticsConnection(b.devices, b.stats, (_, _, _) {});
    late final StatisticsConnection guest;
    guest = StatisticsConnection(a.devices, a.stats, (_, _, _) {
      progress?.call();
      if (interrupt) guest.cancel();
    });
    try {
      final accept = server.first.then(host.accept);
      final join = guest.connect(
        expected ?? b.devices.owner.deviceId,
        loop,
        server.port,
        auto: auto,
      );
      await Future.wait([
        accept,
        join,
      ], eagerError: true).timeout(const Duration(seconds: 8));
      expect(host.recordsSent, guest.recordsReceived);
      expect(host.recordsReceived, guest.recordsSent);
      inspect?.call(guest);
      return guest.unchanged;
    } finally {
      host.cancel();
      guest.cancel();
      await server.close();
    }
  }

  late Device a, b;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    a = await device('Mac');
    b = await device('Phone');
    await allow(a, b);
    await allow(b, a);
    await a.stats.configure(goalMinutes: 45);
    await record(a, 0, 60, 8);
    await record(b, 30, 90, 2, rain: true);
  });
  test('Автообмен требует согласия обоих, ручной работает отдельно', () async {
    expect((await a.devices.links()).single.auto.statistics, isFalse);
    await expectLater(sync(a, b, auto: true), throwsA(isA<SyncDenied>()));
    await a.devices.configure(
      b.devices.owner.deviceId,
      origin: a.origin,
      auto: const AutoSync(statistics: true),
    );
    await expectLater(sync(a, b, auto: true), throwsA(anything));
    expect((await a.stats.database.days()).single.keyPresses, 8);
    await sync(a, b);
    expect((await a.stats.database.days()).single.keyPresses, 10);
    await a.devices.configure(b.devices.owner.deviceId, origin: null);
    expect((await a.devices.links()).single.auto.statistics, isFalse);
  });

  test(
    'Обе стороны проверяют свой Wi-Fi без запроса доступа при обмене',
    () async {
      const channel = MethodChannel('dev.soyjanks.walone/wifi');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? ssid;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments, isFalse);
        return ssid;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await a.devices.configure(
        b.devices.owner.deviceId,
        origin: a.origin,
        auto: const AutoSync(statistics: true),
      );
      await b.devices.configure(
        a.devices.owner.deviceId,
        origin: b.origin,
        auto: const AutoSync(statistics: true, networks: ['Home', 'Work']),
      );
      await expectLater(sync(a, b, auto: true), throwsA(anything));
      ssid = 'Guest';
      await expectLater(sync(b, a, auto: true), throwsA(isA<SyncDenied>()));
      await expectLater(sync(a, b, auto: true), throwsA(anything));
      ssid = 'Work';
      expect(await sync(a, b, auto: true), isFalse);
      final settings = (await b.devices.links()).single.auto;
      expect(settings.networks, ['Home', 'Work']);
      expect(settings.music, isFalse);
      expect(await sync(b, a, auto: true), isTrue);
    },
  );

  test('Отзыв распространяется через посредника без привязки к потерянному устройству', () async {
    final key = await a.devices.store.recoveryKey(a.devices.owner);
    final relay = await device('relay', recovery: key);
    final last = await device('last', recovery: key);
    final lost = b.devices.owner.deviceId;
    await allow(a, relay);
    await allow(relay, a);
    await allow(relay, last);
    await allow(last, relay);
    await allow(last, b);
    await allow(b, last);
    await a.devices.revoke(lost);
    expect(await relay.devices.revocations(), isEmpty);
    await sync(relay, a);
    expect((await relay.devices.revocations()).keys, [lost]);
    await sync(relay, last);
    expect(
      (await last.devices.list()).single.deviceId,
      relay.devices.owner.deviceId,
    );
    await expectLater(sync(b, last), throwsA(anything));
    await expectLater(
      last.devices.remember(b.devices.owner),
      throwsA(isA<DeviceRevoked>()),
    );
    await sync(last, relay);
    expect((await last.devices.revocations()).keys, [lost]);
    expect((await last.devices.links()).single.statisticsOrigin, last.origin);
  });

  test(
    'Другой профиль не получает список отзывов и не может его подписать',
    () async {
      final target = await device('other');
      await allow(a, target);
      await allow(b, target);
      final id = target.devices.owner.deviceId;
      await a.devices.revoke(id);
      await sync(a, b);
      expect(await b.devices.revocations(), isEmpty);
      expect((await b.devices.list()).map((p) => p.deviceId), contains(id));
      final key = await b.devices.store.recoveryKey(b.devices.owner);
      final relay = await device('relay', recovery: key);
      await allow(b, relay);
      final source = relay.devices.owner.deviceId;
      final valid = await relay.devices.store.signRevocation(
        relay.devices.owner,
        id,
      );
      final fake = await a.devices.store.signRevocation(
        a.devices.owner,
        a.devices.owner.deviceId,
      );
      await expectLater(
        b.devices.mergeRevocations(source, {
          id: valid,
          a.devices.owner.deviceId: fake,
        }),
        throwsFormatException,
      );
      await expectLater(
        b.devices.mergeRevocations(source, {a.devices.owner.deviceId: valid}),
        throwsFormatException,
      );
      await expectLater(
        b.devices.mergeRevocations(a.devices.owner.deviceId, {id: valid}),
        throwsStateError,
      );
      expect(await b.devices.revocations(), isEmpty);
      expect(await b.devices.list(), hasLength(3));
    },
  );

  test(
    'Взаимный TLS, пересечения, повторный обмен, новые интервалы и рейтинг',
    () async {
      expect(await sync(a, b), isFalse);
      for (final d in [a, b]) {
        final db = d.stats.database;
        final day = (await db.days()).single;
        expect(day.listeningMs, 90 * 60000);
        expect(day.keyPresses, 10);
        expect(day.goalMinutes, d == a ? 45 : 30);
        expect(
          (await db.rankings(null, '2025-01-01')).map((e) => e.name),
          unorderedEquals(['Rain', 'Playlist']),
        );
        expect(await db.currentOrigin(), d.origin);
        expect((await d.devices.links()).single.lastSyncMs, isNotNull);
        await d.stats.tick();
        expect(d.stats.state.days.single.listeningMs, 90 * 60000);
      }
      expect(await sync(b, a), isTrue);
      await record(b, 90, 100, 1, rain: true);
      expect(await sync(a, b), isFalse);
      expect((await a.stats.database.days()).single.listeningMs, 100 * 60000);
      expect((await a.stats.database.days()).single.keyPresses, 11);
    },
  );
  test('После обрыва повторно передаются только отличающиеся записи', () async {
    await sync(a, b);
    await record(a, 110, 120, 1);
    await expectLater(sync(a, b, interrupt: true), throwsA(anything));
    expect((await b.stats.database.days()).single.keyPresses, 10);
    await sync(
      a,
      b,
      inspect: (session) {
        expect(session.recordsSent, 2);
        expect(session.recordsReceived, 1);
      },
    );
    expect((await b.stats.database.days()).single.keyPresses, 11);
    expect(
      await sync(
        b,
        a,
        inspect: (session) {
          expect(session.recordsSent, 0);
          expect(session.recordsReceived, 0);
        },
      ),
      isTrue,
    );
  });

  test('Забытое устройство не получает снимок', () async {
    await b.devices.forget(a.devices.owner.deviceId);
    var data = false;
    await expectLater(
      sync(a, b, progress: () => data = true),
      throwsA(anything),
    );
    expect(data, isFalse);
    expect((await a.stats.database.days()).single.keyPresses, 8);
    expect((await b.stats.database.days()).single.keyPresses, 2);
  });
  test('Знакомый IP с другим ключом не получает историю', () async {
    final c = await device('Stranger');
    await allow(a, c);
    var sent = false;
    await expectLater(
      sync(
        a,
        b,
        expected: c.devices.owner.deviceId,
        progress: () => sent = true,
      ),
      throwsA(isA<SyncDenied>()),
    );
    expect(sent, isFalse);
  });
  test('Одной привязки без разрешения на статистику недостаточно', () async {
    await b.devices.configure(a.devices.owner.deviceId, origin: null);
    var sent = false;
    await expectLater(
      sync(a, b, progress: () => sent = true),
      throwsA(anything),
    );
    expect(sent, isFalse);
  });
  test('Откат транзакции при отмене после записи таблиц', () async {
    final remote = await b.stats.database.snapshot(b.origin);
    final db = a.stats.database;
    final before = await db.days();
    var checks = 0;
    await expectLater(
      db.applySnapshot(
        remote,
        a.origin,
        check: () {
          if (++checks == 3) throw const SyncDenied();
        },
      ),
      throwsA(isA<SyncDenied>()),
    );
    expect(await db.days(), before);
    expect((await db.history()).origins, hasLength(1));
    expect((await db.rankings(null, '2025-01-01')).single.name, 'Playlist');
    await sync(a, b);
    expect((await db.days()).single.keyPresses, 10);
  });
  test('Синхронизация учитывает локальные записи за время передачи', () async {
    final db = a.stats.database;
    final remote = await b.stats.database.snapshot(b.origin);
    await record(a, 90, 120, 4);
    await db.applySnapshot(remote, a.origin, check: () {});
    expect((await db.days()).single.listeningMs, 120 * 60000);
    expect((await db.days()).single.keyPresses, 14);
    await sync(a, b);
    expect((await b.stats.database.days()).single.keyPresses, 14);
  });
  test('Очистка блокирует обратный импорт', () async {
    await b.stats.clearHistory();
    await expectLater(sync(a, b), throwsA(anything));
    expect(await b.stats.database.days(), isEmpty);
  });
  test('Передача через третье устройство не дублирует данные', () async {
    await sync(a, b);
    final c = await device('Tablet');
    await allow(b, c);
    await allow(c, b);
    await sync(b, c);
    await allow(c, a);
    await allow(a, c);
    await sync(c, a);
    expect(await sync(a, c), isTrue);
    expect((await c.stats.database.days()).single.keyPresses, 10);
  });
}
