import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/pairing/data/pair_invite.dart';
import 'package:walone/features/pairing/data/paired_devices.dart';
import 'package:walone/features/pairing/data/pairing_session.dart';
import 'package:walone/features/profile/data/profile_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PairedDevices a, b;
  late PairingSession host, guest;
  final loop = InternetAddress.loopbackIPv4;
  Future<bool> yes(LocalProfile p, String code) async => true;
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    Future<PairedDevices> device(String name) async {
      final dir = await Directory.systemTemp.createTemp('walone-peer-');
      addTearDown(() => dir.delete(recursive: true));
      final store = ProfileStore(dir);
      return PairedDevices(store, await store.create(name));
    }

    a = await device('Mac');
    b = await device('Phone');
    host = PairingSession(a);
    guest = PairingSession(b);
    addTearDown(host.close);
    addTearDown(guest.close);
  });

  test('QR принимает только локальный адрес, режим, версию и свежий срок', () {
    final pin = encodeKey(randomBytes(32));
    final qr = PairInvite(InternetAddress('192.168.1.2'), 35500, pin);
    expect(PairInvite.parse(qr.text).text, qr.text);
    for (final invalid in [
      qr.text.replaceFirst('pair', 'share'),
      qr.text.replaceFirst(':1:', ':2:'),
      qr.text.replaceFirst('192.168.1.2', '8.8.8.8'),
      qr.text.replaceFirst('192.168.1.2', 'localhost'),
      qr.text.replaceFirst('${qr.expires}', '1'),
      '${qr.text}x',
    ]) {
      expect(() => PairInvite.parse(invalid), throwsFormatException);
    }
  });

  test(
    'Два TLS-клиента сверяют код, сохраняют устройства и удаляют привязку',
    () async {
      final invitation = Completer<PairInvite>();
      final codes = <String>[];
      Future<bool> approve(LocalProfile peer, String code) async {
        codes.add(code);
        return true;
      }

      final serving = host.host(loop, invitation.complete, approve);
      final invite = await invitation.future.timeout(
        const Duration(seconds: 5),
      );
      expect(
        invite.text,
        isNot(contains(encodeKey(await a.store.recoveryKey(a.owner)))),
      );
      final peers = await Future.wait([serving, guest.join(invite, approve)]);
      expect(peers.first.deviceId, b.owner.deviceId);
      expect(peers.last.deviceId, a.owner.deviceId);
      expect(codes, hasLength(2));
      expect(codes.toSet(), hasLength(1));
      expect(codes.first, matches(RegExp(r'^\d{6}$')));
      expect(
        (await PairedDevices(a.store, a.owner).list()).single.id,
        b.owner.id,
      );
      expect((await b.list()).single.id, a.owner.id);
      await a.forget(b.owner.deviceId);
      expect(await a.list(), isEmpty);
      await expectLater(guest.join(invite, yes), throwsStateError);
      await expectLater(
        PairingSession(b).join(invite, yes),
        throwsA(isA<SocketException>()),
      );
    },
  );

  test('Локальное удаление обратимо, отзыв блокирует даже новый QR', () async {
    await a.remember(b.owner);
    await a.forget(b.owner.deviceId);
    expect(await a.revocations(), isEmpty);
    await a.remember(b.owner);
    await a.revoke(b.owner.deviceId);
    final reopened = PairedDevices(a.store, a.owner);
    expect(await reopened.list(), isEmpty);
    await expectLater(
      reopened.remember(b.owner),
      throwsA(isA<DeviceRevoked>()),
    );
    final invitation = Completer<PairInvite>();
    final serving = host.host(
      loop,
      invitation.complete,
      (_, _) => fail('Revoked'),
    );
    final invite = await invitation.future;
    await Future.wait([
      expectLater(serving, throwsA(isA<DeviceRevoked>())),
      expectLater(guest.join(invite, yes), throwsA(anything)),
    ]);
    expect(await b.list(), isEmpty);
  });

  test(
    'Старый подписанный список сохраняет права при добавлении отзыва',
    () async {
      final peer = DeviceLink(b.owner, music: true, statisticsOrigin: 'stats');
      final peers = [peer.json];
      final file = File('${a.store.directory.path}/paired-devices.json');
      await file.writeAsString(
        jsonEncode({
          'version': 1,
          'owner': a.owner.deviceId,
          'peers': peers,
          'signature': await a.store.signPairing(a.owner, [
            'devices',
            a.owner.deviceId,
            peers,
          ]),
        }),
      );
      expect((await a.links()).single.music, isTrue);
      await a.configureMusic(b.owner.deviceId, enabled: true);
      expect((await a.links()).single.statisticsOrigin, 'stats');
      await a.revoke(b.owner.deviceId);
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      data['revoked'] = <String, String>{};
      await file.writeAsString(jsonEncode(data));
      await expectLater(a.links(), throwsFormatException);
    },
  );

  test('Подмена сохранённого списка не даёт доверия', () async {
    await a.remember(b.owner);
    final file = File('${a.store.directory.path}/paired-devices.json');
    final json = await file.readAsString();
    await file.writeAsString(json.replaceFirst('Phone', 'Other'));
    await expectLater(a.list(), throwsFormatException);
  });

  test('Отмена закрывает слушающий порт до подключения', () async {
    final ready = Completer<PairInvite>();
    final serving = expectLater(
      host.host(loop, ready.complete, yes),
      throwsA(isA<PairingDeclined>()),
    );
    final invite = await ready.future.timeout(const Duration(seconds: 5));
    host.close();
    await serving.timeout(const Duration(seconds: 3));
    await expectLater(guest.join(invite, yes), throwsA(isA<SocketException>()));
    expect(await a.list(), isEmpty);
  });

  test(
    'Отказ хоста прерывает ожидание подтверждения на втором устройстве',
    () async {
      final ready = Completer<PairInvite>();
      final shown = Completer<void>();
      final serving = expectLater(
        host.host(loop, ready.complete, (p, c) async {
          await shown.future;
          return false;
        }),
        throwsA(isA<PairingDeclined>()),
      );
      final invite = await ready.future.timeout(const Duration(seconds: 5));
      await expectLater(
        guest
            .join(invite, (p, c) {
              shown.complete();
              return Completer<bool>().future;
            })
            .timeout(const Duration(seconds: 5)),
        throwsA(isA<PairingDeclined>()),
      );
      await serving;
      expect(await a.list(), isEmpty);
      expect(await b.list(), isEmpty);
    },
  );

  for (final failure in ['pin', 'secret', 'decline', 'self']) {
    test('Отказ без записи доверия — $failure', () async {
      final ready = Completer<PairInvite>();
      final serving = expectLater(
        host.host(loop, ready.complete, yes),
        throwsA(anything),
      );
      final invite = await ready.future.timeout(const Duration(seconds: 5));
      final other = PairInvite(
        loop,
        invite.port,
        failure == 'pin' ? encodeKey(randomBytes(32)) : invite.pin,
      );
      if (failure == 'self') guest = PairingSession(a);
      var shown = false;
      await expectLater(
        guest.join(failure == 'pin' || failure == 'secret' ? other : invite, (
          p,
          c,
        ) async {
          shown = true;
          return false;
        }),
        throwsA(anything),
      );
      await serving;
      expect(shown, failure == 'decline');
      expect(await a.list(), isEmpty);
      expect(await b.list(), isEmpty);
    });
  }
}
