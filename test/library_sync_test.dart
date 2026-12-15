import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:walone/features/pairing/data/lan_discovery.dart';
import 'package:walone/features/music/data/partial_audio.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/pairing/data/paired_devices.dart';
import 'package:walone/features/pairing/data/statistics_connection.dart';
import 'package:walone/features/profile/data/profile_store.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/playback_session.dart';

import 'package:walone/features/shared_playlists/shared_store.dart';
import 'package:walone/features/shared_playlists/shared_playlist.dart';

import 'media_fakes.dart';

typedef Device = ({PlaybackSession app, PairedDevices devices});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Device a, b;
  late Directory root;
  Future<Device> device(String name, {List<int>? recovery}) async {
    final dir = await Directory('${root.path}/$name').create();
    final store = ProfileStore(dir);
    final profile = await store.create(name, recovery: recovery);
    final app = PlaybackSession(dir, audio: FakeAudio.new);
    addTearDown(app.close);
    await app.initialize();
    return (app: app, devices: PairedDevices(store, profile));
  }

  Future<void> allow(Device a, Device b) async {
    await a.devices.remember(b.devices.owner);
    await a.devices.configureMusic(b.devices.owner.deviceId, enabled: true);
  }

  Future<MusicTrack> add(Device d, String value, {String? playlist}) async {
    final file = await File('${root.path}/$value.mp3')
        .writeAsString(value * 100000);
    final music = d.app.music;
    final track = await music.repository.prepareFile(file.path, title: value);
    await music.accept(
      [track],
      newPlaylistName: playlist,
      playlistID: playlist == null ? allMusicID : null,
    );
    return track;
  }

  Future<int> sync(
    Device a,
    Device b, {
    bool cancel = false,
    int missing = 0,
  }) async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final host = StatisticsConnection(
      b.devices,
      b.app.statistics,
      (_, _, _) {},
      music: b.app.music,
    );
    int sent = 0;
    late StatisticsConnection guest;
    guest = StatisticsConnection(a.devices, a.app.statistics, (s, r, t) {
      sent = s + r;
      if (cancel && sent > 0) guest.cancel();
    }, music: a.app.music);
    try {
      await Future.wait([
        socket.first.then(host.accept),
        guest.connect(
          b.devices.owner.deviceId,
          InternetAddress.loopbackIPv4,
          socket.port,
          library: true,
        ),
      ]).timeout(const Duration(seconds: 15));
      expect(guest.missing, missing);
      expect(host.missing, missing);
      return sent;
    } finally {
      host.cancel();
      guest.cancel();
      await socket.close();
    }
  }

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
    });
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('walone-sync-');
    addTearDown(() => root.delete(recursive: true));
    a = await device('a');
    b = await device('b');
    await allow(a, b);
    await allow(b, a);
  });

  test(
    'Два устройства владельца согласуют права через личную синхронизацию',
    () async {
      final store = SharedStore(a.devices.store, a.devices.owner);
      final group = await store.create('Rights', []);
      final key = await store.key(group.id);
      final peer = (await SharedStore(
        b.devices.store,
        b.devices.owner,
      ).key(group.id)).id;
      final initial = await store.save(
        await group.setRole(key, peer, 'B', MemberRole.editor),
      );
      final other = await device(
        'same',
        recovery: await a.devices.store.recoveryKey(a.devices.owner),
      );
      await allow(a, other);
      await allow(other, a);
      await sync(a, other);
      final copy = SharedStore(other.devices.store, other.devices.owner);
      final secondKey = await copy.key(group.id);
      await store.save(await initial.setRole(key, peer, 'B', null));
      await copy.save(
        await (await copy.find(group.id))!
            .setRole(secondKey, peer, 'B', MemberRole.listener),
      );
      await sync(other, a);
      final merged = (await copy.find(group.id))!;
      expect(merged.members[peer], isNull);
      expect(merged.conflicts[peer], hasLength(2));
      expect((await store.find(group.id))!.version, merged.version);
      await copy.save(
        await merged.setRole(secondKey, peer, 'B', MemberRole.listener),
      );
      await sync(a, other);
      final resolved = (await store.find(group.id))!;
      expect(resolved.conflicts, isEmpty);
      expect(resolved.members[peer]!.role, MemberRole.listener);
      expect(resolved.toJson(), (await copy.find(group.id))!.toJson());
    },
  );

  test('Только свои устройства профиля получают подписанное участие', () async {
    final track = await add(a, 'one');
    final store = SharedStore(a.devices.store, a.devices.owner);
    final group = await store.create('Shared', [track]);
    await store.materialize(a.app.music, group);
    final other = await device(
      'same',
      recovery: await a.devices.store.recoveryKey(a.devices.owner),
    );
    await allow(a, other);
    await allow(other, a);
    await sync(a, other);
    final copy = SharedStore(other.devices.store, other.devices.owner);
    expect((await copy.find(group.id))!.owner, (await copy.key(group.id)).id);
    expect(other.app.music.state.library.playlist(group.localId)!.trackIDs, [
      track.id,
    ]);
    await sync(a, b);
    expect(await SharedStore(b.devices.store, b.devices.owner).read(), isEmpty);
  });

  test(
    'Встречная передача, повтор без байтов, независимые правки и ремонт',
    () async {
      final x = await add(a, 'one', playlist: 'Mix');
      await add(b, 'two');
      expect(await sync(a, b), 600000);
      expect(await sync(b, a), 0);
      await a.app.music.editTracks({x.id}, title: 'New');
      await b.app.music.editTracks({x.id}, artist: 'Artist');
      expect(await sync(a, b), 0);
      for (final d in [a, b]) {
        final lib = d.app.music.state.library;
        expect(lib.tracks, hasLength(2));
        expect(lib.track(x.id)!.title, 'New');
        expect(lib.track(x.id)!.artist, 'Artist');
        expect(lib.playlists.single.trackIDs, [x.id]);
      }
      final damaged = File(b.app.music.repository.pathFor(x));
      await damaged.writeAsString('bad');
      expect(await sync(a, b), 300000);
      expect(await damaged.readAsString(), 'one' * 100000);
      await damaged.delete();
      expect(await sync(a, b), 300000);
    },
  );

  test('Состав и порядок списков, удаление и повторное добавление', () async {
    final x = await add(a, 'x', playlist: 'Mix');
    final y = await add(a, 'y');
    final z = await add(b, 'z');
    final list = a.app.music.state.library.playlists.single.id;
    await sync(a, b);
    await a.app.music.addToPlaylist({y.id}, list);
    await b.app.music.addToPlaylist({z.id}, list);
    await sync(a, b);
    final expected = a.app.music.state.library.playlist(list)!.trackIDs;
    expect(expected, unorderedEquals([x.id, y.id, z.id]));
    expect(b.app.music.state.library.playlist(list)!.trackIDs, expected);
    await a.app.music.removeTrack(x.id, list);
    await b.app.music.reorder(list, 0, 2);
    await sync(b, a);
    expect(
      b.app.music.state.library.playlist(list)!.trackIDs,
      isNot(contains(x.id)),
    );
    expect(b.app.music.state.library.track(x.id), isNotNull);
    await b.app.music.addToPlaylist({x.id}, list);
    await sync(a, b);
    expect(a.app.music.state.library.playlist(list)!.trackIDs, contains(x.id));
    await a.app.music.deletePlaylist(list);
    await sync(a, b);
    expect(b.app.music.state.library.playlists, isEmpty);
    expect(b.app.music.state.library.tracks, hasLength(3));
  });

  test(
    'Удаление переживает старую копию, восстановление возвращает связи',
    () async {
      final x = await add(a, 'x', playlist: 'Mix');
      await sync(a, b);
      final c = await device('c');
      await allow(a, c);
      await allow(c, a);
      await sync(a, c);
      await a.app.music.removeTracks({x.id});
      await b.app.music.editTracks({x.id}, title: 'Later');
      await sync(a, b);
      await sync(c, a);
      for (final d in [a, b, c]) {
        expect(d.app.music.state.library.tracks, isEmpty);
        expect(await d.app.music.repository.trashed(x).exists(), isTrue);
      }
      await a.app.music.restoreDeleted(x.id);
      expect(await sync(a, b), 0);
      expect(b.app.music.state.library.playlists.single.trackIDs, [x.id]);
      await c.app.music.emptyTrash();
      expect(await sync(c, a), 100000);
    },
  );
  test('Повреждённые копии не учитываются как доступные', () async {
    final x = await add(a, 'x');
    await sync(a, b);
    for (final d in [a, b]) {
      await File(d.app.music.repository.pathFor(x)).writeAsString('bad');
    }
    expect(await sync(a, b, missing: 1), 0);
  });

  test('Очистка старого файла сохраняет отметку удаления', () async {
    final x = await add(a, 'x');
    await sync(a, b);
    final repo = a.app.music.repository;
    await a.app.music.removeTracks({x.id});
    final file = repo.trashed(x);
    await repo.cleanTrash();
    expect(await file.exists(), isTrue);
    await file.setLastModified(
      DateTime.now().subtract(const Duration(days: 31)),
    );
    await repo.cleanTrash();
    expect(await file.exists(), isFalse);
    await a.app.close();
    final restarted = PlaybackSession(
      Directory('${root.path}/a'),
      audio: FakeAudio.new,
    );
    addTearDown(restarted.close);
    await restarted.initialize();
    a = (app: restarted, devices: a.devices);
    expect(a.app.music.repository.versions.deleted, contains(x.id));
    expect(await sync(a, b), 0);
    expect(b.app.music.state.library.tracks, isEmpty);
  });

  test('Статистика не даёт разрешения на передачу музыки', () async {
    await add(a, 'secret');
    await b.devices.configureMusic(a.devices.owner.deviceId, enabled: false);
    final origin =
        (await b.app.statistics.database.history()).origins.single.origin;
    await b.devices.configure(a.devices.owner.deviceId, origin: origin);
    await expectLater(sync(a, b), throwsA(anything));
    expect(b.app.music.state.library.tracks, isEmpty);
  });
  test('Автопоиск проверяет ключ, адрес и порт объявления', () async {
    const ip = '192.168.3.8';
    final ad = await LanDiscovery.announcement(a.devices, [ip]);
    final next = await LanDiscovery.announcement(a.devices, [ip]);
    expect(ad.name, isNot(next.name));
    nsd.Service resolve(String address, {int? port}) => nsd.Service(
      name: ad.name,
      type: ad.type,
      port: port ?? ad.port,
      txt: ad.txt,
      addresses: [InternetAddress(address)],
    );
    final trusted = [a.devices.owner];
    expect(await LanDiscovery.identify([resolve(ip)], trusted), {
      a.devices.owner.deviceId: ip,
    });
    expect(
      await LanDiscovery.identify([resolve(ip)], [b.devices.owner]),
      isEmpty,
    );
    expect(
      await LanDiscovery.identify([
        resolve('192.168.3.9'),
        resolve(ip, port: 1234),
      ], trusted),
      isEmpty,
    );
    expect(await LanDiscovery.identify([resolve(ip)], []), isEmpty);
  });

  test('Очистка черновиков удаляет устаревшие части', () async {
    final cache = PartialAudio(b.app.music.repository.directory);
    final old = await cache.file('a' * 64);
    final recent = await cache.file('b' * 64);
    await old.writeAsString('expired');
    await old.setLastModified(DateTime.now().subtract(const Duration(days: 8)));
    await recent.writeAsString('new');
    await cache.prune();
    expect(await old.exists(), isFalse);
    expect(await recent.exists(), isTrue);
  });

  test('Докачка после перезапуска передаёт только остаток', () async {
    final x = await add(b, 'long-track');
    await expectLater(sync(a, b, cancel: true), throwsA(anything));
    final repo = a.app.music.repository;
    expect(repo.library.tracks, isEmpty);
    expect(await File(repo.pathFor(x)).exists(), isFalse);
    final part = await PartialAudio(repo.directory).file(x.id);
    expect(await part.length(), 65536);
    await a.app.close();
    final restarted = PlaybackSession(
      Directory('${root.path}/a'),
      audio: FakeAudio.new,
    );
    addTearDown(restarted.close);
    await restarted.initialize();
    a = (app: restarted, devices: a.devices);
    expect(await sync(a, b), 1000000 - 65536);
    expect(await part.exists(), isFalse);
    expect(a.app.music.state.library.tracks.single.id, x.id);
  });

  test(
    'Повреждённое начало отклоняется, готовый файл не пересылается',
    () async {
      final x = await add(a, 'x');
      final y = await add(a, 'y');
      final cache = PartialAudio(b.app.music.repository.directory);
      await (await cache.file(x.id)).writeAsString('oops');
      await (await cache.file(y.id)).writeAsString('y' * 100000);
      expect(await sync(a, b), 100000);
      expect(await sync(b, a), 0);
    },
  );
}
