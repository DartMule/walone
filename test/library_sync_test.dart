import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nsd/nsd.dart' as nsd;
import 'package:walone/features/pairing/data/auto_sync.dart';
import 'package:walone/features/pairing/data/lan_discovery.dart';
import 'package:walone/features/pairing/data/library_space.dart';
import 'package:walone/features/music/data/partial_audio.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/pairing/data/paired_devices.dart';
import 'package:walone/features/pairing/data/remote_player.dart';
import 'package:walone/features/pairing/data/remote_catalog.dart';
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
    bool auto = false,
    int missing = 0,
    int? hostMissing,
    AvailableBytes measure = availableBytes,
    AvailableBytes hostMeasure = availableBytes,
    void Function(StatisticsConnection guest, StatisticsConnection host)?
    inspect,
  }) async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final host = StatisticsConnection(
      b.devices,
      b.app.statistics,
      (_, _, _) {},
      music: b.app.music,
      measureSpace: hostMeasure,
    );
    int sent = 0;
    late StatisticsConnection guest;
    guest = StatisticsConnection(
      a.devices,
      a.app.statistics,
      (s, r, t) {
        sent = s + r;
        if (cancel && sent > 0) guest.cancel();
      },
      music: a.app.music,
      measureSpace: measure,
    );
    try {
      await Future.wait([
        socket.first.then(host.accept),
        guest.connect(
          b.devices.owner.deviceId,
          InternetAddress.loopbackIPv4,
          socket.port,
          library: true,
          auto: auto,
        ),
      ]).timeout(const Duration(seconds: 15));
      expect(guest.missing, missing);
      expect(host.missing, hostMissing ?? missing);
      inspect?.call(guest, host);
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

  Future<DeviceLink> link(Device d, Device peer) async =>
      (await d.devices.links()).singleWhere(
        (l) => l.peer.deviceId == peer.devices.owner.deviceId,
      );

  RemotePlayer player(Device d) =>
      RemotePlayer(d.app.music, d.app.atmosphere, d.app.timer, d.app.sleep);

  test('Пульт отклоняет неизвестные действия и значения вне границ', () async {
    final host = player(b);
    for (final command in [
      ['volume', 101],
      ['backgroundVolume', -1],
      ['layer', 'keyboard', true],
      ['sleep', 0],
      ['sleep', 181],
      ['reset', 'stopwatch'],
      ['play', 'extra'],
      ['delete'],
    ]) {
      await expectLater(host.execute(command), throwsFormatException);
    }
    expect(b.app.sleep.state, isNull);
    expect(b.app.music.state.playing, isFalse);
  });

  test('Разрешение на музыку не открывает пульт, обычный сеанс не принимается на порту пульта', () async {
    await a.devices.configure(
      b.devices.owner.deviceId,
      origin: null,
      remote: true,
    );
    for (final remote in [true, false]) {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(socket.close);
      final server = StatisticsConnection(
        b.devices,
        b.app.statistics,
        (_, _, _) {},
        music: b.app.music,
        remote: (channel, check) => channel.serve(player(b), check),
      );
      final client = StatisticsConnection(
        a.devices,
        a.app.statistics,
        (_, _, _) {},
        music: a.app.music,
        remote: remote
            ? (channel, check) async {
                fail('Unexpected remote access');
              }
            : null,
      );
      await Future.wait([
        expectLater(
          socket.first.then(server.accept),
          throwsA(isA<SyncDenied>()),
        ),
        expectLater(
          client.connect(
            b.devices.owner.deviceId,
            InternetAddress.loopbackIPv4,
            socket.port,
            library: !remote,
          ),
          throwsA(anything),
        ),
      ]);
    }
  });

  test('Пульт ищет по исполнителю, проверяет список и показывает настоящий порядок очереди', () async {
    final host = player(b);
    final first = await add(b, 'first', playlist: 'Mix');
    final second = await add(b, 'second');
    final third = await add(b, 'third');
    await host.music.editTracks({third.id}, artist: 'Исполнитель');
    final list = host.music.state.library.playlists.single.id;
    final catalog = RemoteCatalog(host.music, host.atmosphere);
    expect(
      (catalog.page('tracks', allMusicID, 'ИСПОЛ', 0)['items'] as List)
          .single
          .first,
      third.id,
    );
    expect(
      (catalog.page('tracks', list, '', 0)['items'] as List).single.first,
      first.id,
    );
    expect(await catalog.pick(list, second.id), isFalse);
    expect(await catalog.pick(list, first.id), isTrue);
    expect(host.music.state.library.playingID, list);
    expect(await catalog.pick(allMusicID, first.id), isTrue);
    await host.music.configure(shuffle: true);
    final ids = host.music.playbackQueue;
    expect(ids, unorderedEquals([first.id, second.id, third.id]));
    expect(host.music.playbackQueue, ids);
    expect(await catalog.pick('queue', ids[1]), isTrue);
    expect(host.music.state.library.trackID, ids[1]);
    expect(host.music.playbackQueue, ids.skip(1));
    await host.music.next();
    expect(host.music.state.library.trackID, ids[2]);
    await host.music.configure(repeatMode: MusicRepeat.track);
    expect(host.music.playbackQueue, [ids[2]]);
  });

  test('Пульт разбивает каталог на страницы и изменяет пресеты только с разрешением', () async {
    final host = player(b);
    final catalog = RemoteCatalog(host.music, host.atmosphere);
    await host.execute(['savePreset', 'Blocked']);
    expect(host.atmosphere.state.presets, isEmpty);
    await host.atmosphere.setLayer('rain', enabled: true);
    for (var i = 0; i < 18; i++) {
      await host.execute(['savePreset', 'Mix $i'], catalog: true);
    }
    final page = catalog.page('presets', '', '', 0);
    expect(page['more'], isTrue);
    expect(page['items'], hasLength(16));
    expect(catalog.page('presets', '', '', 16)['items'], hasLength(2));
    final id = host.atmosphere.state.presets.first.id;
    Future<void> change(String action, [String name = '']) async {
      await host.execute(['preset', action, id, name], catalog: true);
    }

    await change('rename', 'Rain');
    expect(host.atmosphere.state.presets.first.name, 'Rain');
    await host.atmosphere.setLayer('rain', enabled: false);
    await change('apply');
    expect(host.atmosphere.state.mix.layers['rain']!.enabled, isTrue);
    await host.atmosphere.setLayer('rain', enabled: false);
    await change('update');
    expect(
      host.atmosphere.state.presets.first.mix.layers['rain']!.enabled,
      isFalse,
    );
    await change('delete');
    expect(host.atmosphere.state.presets, hasLength(17));
  });

  test('Пульт по TLS без доступа к статистике и файлам, отзыв на открытом соединении', () async {
    final hostPlayer = player(b);
    await add(b, 'only');
    for (final (local, other) in [(a, b), (b, a)]) {
      await local.devices.configureMusic(
        other.devices.owner.deviceId,
        enabled: false,
      );
      expect((await link(local, other)).remote, isFalse);
      await local.devices.configure(
        other.devices.owner.deviceId,
        origin: null,
        remote: true,
      );
    }
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(socket.close);
    final server = StatisticsConnection(
      b.devices,
      b.app.statistics,
      (_, _, _) {},
      remote: (channel, check) => channel.serve(hostPlayer, check),
    );
    final client = StatisticsConnection(
      a.devices,
      a.app.statistics,
      (_, _, _) {},
      remote: (channel, check) async {
        await check();
        const browse = ['browse', 'tracks', allMusicID, '', 0];
        expect(await channel.request(browse), isNot(contains('page')));
        await b.devices.configure(
          a.devices.owner.deviceId,
          origin: null,
          catalog: true,
        );
        final result = await channel.request(browse);
        final item = (result['page']['items'] as List<RemoteItem>).single;
        expect(item.title, 'only');
        expect(
          (await channel.request(['pick', allMusicID, item.id]))['playing'],
          isTrue,
        );
        await b.devices.configure(
          a.devices.owner.deviceId,
          origin: null,
          catalog: false,
        );
        expect(await channel.request(browse), isNot(contains('page')));
        expect((await channel.request(['play']))['playing'], isTrue);
        expect((await channel.request(['pause']))['playing'], isFalse);
        expect((await channel.request(['volume', 42]))['volume'], 42);
        expect(
          (await channel.request(['layer', 'rain', true]))['layers'],
          contains('rain'),
        );
        expect(
          (await channel.request(['backgroundVolume', 31]))['backgroundVolume'],
          31,
        );
        expect(
          (await channel.request(['timer', 'pomodoro', true]))['running'],
          isTrue,
        );
        expect(
          (await channel.request(['skip', 'pomodoro']))['resting'],
          isTrue,
        );
        expect(
          (await channel.request(['reset', 'pomodoro']))['running'],
          isFalse,
        );
        expect(
          (await channel.request(['mode', 'stopwatch']))['mode'],
          'stopwatch',
        );
        expect(
          (await channel.request(['sleep', 15]))['sleep'],
          greaterThan(890),
        );
        expect((await channel.request(['cancelSleep']))['sleep'], isNull);
        await b.devices.configure(
          a.devices.owner.deviceId,
          origin: null,
          remote: false,
        );
        await expectLater(channel.request(['volume', 80]), throwsA(anything));
      },
    );
    final accepted = expectLater(
      socket.first.then(server.accept),
      throwsA(isA<SyncDenied>()),
    );
    await client.connect(
      b.devices.owner.deviceId,
      InternetAddress.loopbackIPv4,
      socket.port,
    );
    await accepted;
    expect(b.app.music.state.library.volume, 0.42);
    expect(a.app.music.state.library.tracks, isEmpty);
    expect((await link(a, b)).lastMusicMs, isNull);
    expect((await link(a, b)).lastSyncMs, isNull);
  });

  test('Автообмен музыкой требует отдельного разрешения и сбрасывается при отключении', () async {
    final track = await add(a, 'auto');
    await a.devices.configure(
      b.devices.owner.deviceId,
      origin: null,
      auto: const AutoSync(music: true),
    );
    await expectLater(sync(a, b, auto: true), throwsA(anything));
    expect(b.app.music.state.library.tracks, isEmpty);
    await b.devices.configure(
      a.devices.owner.deviceId,
      origin: null,
      auto: const AutoSync(music: true),
    );
    expect(await sync(a, b, auto: true), greaterThan(0));
    expect(b.app.music.state.library.tracks.single.id, track.id);
    expect((await link(a, b)).auto.music, isTrue);
    expect((await link(a, b)).auto.statistics, isFalse);
    await a.devices.configureMusic(b.devices.owner.deviceId, enabled: false);
    await a.devices.configureMusic(b.devices.owner.deviceId, enabled: true);
    expect((await link(a, b)).auto.music, isFalse);
  });

  test('Позиции передаются в обе стороны без остановки плеера и запускаются по выбору', () async {
    final other = await device(
      'same',
      recovery: await a.devices.store.recoveryKey(a.devices.owner),
    );
    await allow(a, other);
    await allow(other, a);
    final first = await add(a, 'first', playlist: 'One');
    final second = await add(other, 'second', playlist: 'Two');
    final left = a.app.music;
    final right = other.app.music;
    await left.play(
      trackID: first.id,
      playlistID: left.state.library.selectedID,
    );
    await left.seek(4.125);
    await right.play(
      trackID: second.id,
      playlistID: right.state.library.selectedID,
    );
    await right.seek(2);
    expect(left.state.playing, isTrue);
    expect(right.state.playing, isTrue);
    await sync(a, other);
    expect(left.state.playing, isTrue);
    expect(right.state.playing, isTrue);
    expect(left.state.library.trackID, first.id);
    expect(right.state.library.trackID, second.id);
    expect(left.state.position, 4.125);
    expect(right.state.position, 2);
    final saved = await link(other, a);
    expect(saved.remotePosition, (trackId: first.id, milliseconds: 4125));
    expect((await link(a, other)).remotePosition, (
      trackId: second.id,
      milliseconds: 2000,
    ));
    await left.seek(1.25);
    await left.pause();
    expect(await sync(other, a), 0);
    expect(left.state.playing, isFalse);
    await other.app.sync.refresh();
    await expectLater(other.app.sync.continuePlayback(saved), throwsStateError);
    final fresh = await link(other, a);
    expect(fresh.remotePosition, (trackId: first.id, milliseconds: 1250));
    await other.app.sync.continuePlayback(fresh);
    expect(right.state.playing, isTrue);
    expect(right.state.library.trackID, first.id);
    expect(right.state.library.playingID, allMusicID);
    expect(right.state.position, 1.25);
    expect(right.state.library.position, 1.25);
    await left.seek(0);
    await sync(a, other);
    expect((await link(other, a)).remotePosition, isNull);
  });

  test('Разные профили отправляют позицию только с разрешения, отзыв очищает предложение', () async {
    final track = await add(a, 'one');
    await a.app.music.play(trackID: track.id, playlistID: allMusicID);
    await a.app.music.seek(3);
    await a.app.music.pause();
    await sync(a, b);
    expect((await link(b, a)).remotePosition, isNull);
    await a.devices.configureMusic(
      b.devices.owner.deviceId,
      enabled: true,
      sharePosition: true,
    );
    await sync(a, b);
    final saved = await link(b, a);
    expect(saved.remotePosition, (trackId: track.id, milliseconds: 3000));
    await b.devices.configure(a.devices.owner.deviceId, origin: null);
    expect((await link(b, a)).remotePosition, saved.remotePosition);
    await b.devices.configureMusic(a.devices.owner.deviceId, enabled: false);
    expect((await link(b, a)).remotePosition, isNull);
    await b.app.sync.refresh();
    await expectLater(b.app.sync.continuePlayback(saved), throwsStateError);
    expect(b.app.music.state.playing, isFalse);
  });

  test('Отключение отправки переживает смену разрешений и очищает позицию при обмене', () async {
    final other = await device(
      'same',
      recovery: await a.devices.store.recoveryKey(a.devices.owner),
    );
    await allow(a, other);
    await allow(other, a);
    final track = await add(a, 'one');
    await a.app.music.play(trackID: track.id, playlistID: allMusicID);
    await a.app.music.seek(3);
    await sync(a, other);
    expect((await link(other, a)).remotePosition, isNotNull);
    final id = other.devices.owner.deviceId;
    await a.devices.configureMusic(id, enabled: true, sharePosition: false);
    await a.devices.configureMusic(id, enabled: false);
    await a.devices.configureMusic(id, enabled: true);
    expect((await link(a, other)).sharePosition, isFalse);
    await sync(a, other);
    expect((await link(other, a)).remotePosition, isNull);
  });

  test('Удаление трека на другой стороне отменяет предложение', () async {
    final track = await add(a, 'gone');
    await a.devices.configureMusic(
      b.devices.owner.deviceId,
      enabled: true,
      sharePosition: true,
    );
    await a.app.music.play(trackID: track.id, playlistID: allMusicID);
    await a.app.music.seek(3);
    await sync(a, b);
    expect((await link(b, a)).remotePosition, isNotNull);
    await b.app.music.removeTracks({track.id});
    await sync(a, b);
    expect((await link(b, a)).remotePosition, isNull);
  });

  test(
    'Обмен музыкой объединяет встречные отзывы даже при пустой медиатеке',
    () async {
      final key = await a.devices.store.recoveryKey(a.devices.owner);
      final other = await device('other', recovery: key);
      final lost = await device('lost', recovery: key);
      await allow(a, other);
      await allow(other, a);
      await allow(other, b);
      await allow(a, lost);
      await allow(other, lost);
      await a.devices.revoke(b.devices.owner.deviceId);
      await other.devices.revoke(lost.devices.owner.deviceId);
      await sync(a, other);
      for (final d in [a, other]) {
        expect(
          (await d.devices.revocations()).keys,
          unorderedEquals([
            lost.devices.owner.deviceId,
            b.devices.owner.deviceId,
          ]),
        );
        expect((await d.devices.links()).single.music, isTrue);
      }
      await sync(other, a);
      expect(await other.devices.revocations(), await a.devices.revocations());
    },
  );

  test('Отмена загрузки аудио не откатывает уже доставленный отзыв', () async {
    final other = await device(
      'other',
      recovery: await a.devices.store.recoveryKey(a.devices.owner),
    );
    await allow(a, other);
    await allow(other, a);
    await allow(other, b);
    await a.devices.revoke(b.devices.owner.deviceId);
    final track = await add(a, 'download');
    await expectLater(sync(other, a, cancel: true), throwsA(anything));
    expect((await other.devices.revocations()).keys, [
      b.devices.owner.deviceId,
    ]);
    expect(
      (await other.devices.links()).single.peer.deviceId,
      a.devices.owner.deviceId,
    );
    expect(other.app.music.state.library.track(track.id), isNull);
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
    final friend = SharedStore(b.devices.store, b.devices.owner);
    final peer = (await friend.key(group.id)).id;
    await store.save(
      await group.setRole(
        await store.key(group.id),
        peer,
        'B',
        MemberRole.editor,
      ),
    );
    await sync(
      a,
      other,
      inspect: (guest, host) {
        expect(guest.recordsSent, 1);
        expect(host.recordsReceived, 1);
      },
    );
    expect((await copy.find(group.id))!.members[peer]!.role, MemberRole.editor);
    await sync(a, b);
    expect(await friend.read(), isEmpty);
  });

  test(
    'Изменение названия передаёт одну ячейку, затем только проверяет файлы',
    () async {
      final x = await add(a, 'one', playlist: 'Mix');
      await add(a, 'two');
      await sync(a, b);
      await a.app.music.editTracks({x.id}, title: 'Renamed');
      expect(
        await sync(
          a,
          b,
          inspect: (guest, host) {
            expect(guest.recordsSent, 1);
            expect(host.recordsReceived, 1);
          },
        ),
        0,
      );
      expect(b.app.music.state.library.track(x.id)!.title, 'Renamed');
      final file = File(b.app.music.repository.pathFor(x));
      await file.delete();
      expect(
        await sync(
          b,
          a,
          inspect: (guest, host) {
            expect(guest.recordsSent, 0);
            expect(host.recordsSent, 0);
          },
        ),
        300000,
      );
      expect(await file.exists(), isTrue);
    },
  );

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

  test(
    'Второй ключ источника передаётся без повторной отправки аудио',
    () async {
      final music = a.app.music;
      final track = await add(a, 'one');
      final saved = track.withSources(['soundcloud:123']);
      await music.accept([saved], playlistID: allMusicID);
      await sync(a, b);
      final updated = saved.withSources(['spotify:abc']);
      await music.accept([updated], playlistID: allMusicID);
      expect(await sync(a, b), 0);
      expect(b.app.music.state.library.tracks.single.sourceIDs, [
        'soundcloud:123',
        'spotify:abc',
      ]);
    },
  );

  test('Объединённые дубли уходят и со второго устройства', () async {
    MusicTrack online(String key, String title) => MusicTrack.online(
      key: key,
      title: title,
      artists: ['Автор'],
      duration: 200,
    );
    final spotify = online('spotify:a', 'Песня');
    final other = online('spotify:b', 'Другая');
    final vk = online('vk:1_1', 'Песня [NR]');
    await a.app.music.accept([spotify, other], newPlaylistName: 'Список');
    await a.app.music.accept([vk], playlistID: allMusicID);
    await sync(a, b);
    List<String> all(Device d) =>
        d.app.music.state.library.tracks.map((t) => t.id).toList();
    List<String> list(Device d) => d.app.music.state.library.playlists
        .singleWhere((p) => p.name == 'Список')
        .trackIDs;
    expect(all(b), hasLength(3));

    await a.app.music.mergeDuplicates(await a.app.music.findDuplicates());
    // Обмен начинает телефон, на котором копия ещё есть.
    await sync(b, a);
    for (final device in [a, b]) {
      expect(all(device), unorderedEquals([vk.id, other.id]));
      expect(list(device), [vk.id, other.id]);
      expect(device.app.music.state.library.track(vk.id)!.title, 'Песня');
    }
    await sync(a, b);
    expect(all(a), hasLength(2));
  });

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
    final remote = await LanDiscovery.announcement(a.devices, [
      ip,
    ], servicePort: LanDiscovery.remotePort);
    expect(
      await LanDiscovery.identify([
        nsd.Service(
          name: remote.name,
          type: remote.type,
          txt: remote.txt,
          port: remote.port,
          addresses: [InternetAddress(ip)],
        ),
      ], trusted),
      {a.devices.owner.deviceId: ip},
    );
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
        resolve(ip, port: LanDiscovery.remotePort),
      ], trusted),
      isEmpty,
    );
    expect(await LanDiscovery.identify([resolve(ip)], []), isEmpty);
  });

  test('При нехватке места короткий файл и метаданные приходят, встречная передача продолжается', () async {
    final outgoing = await add(a, 'send');
    final big = await add(b, 'large', playlist: 'Mix');
    final small = await add(b, 'x');
    final repo = a.app.music.repository;
    final bytes = await sync(
      a,
      b,
      missing: 1,
      hostMissing: 0,
      measure: (dir) async {
        expect(dir.path, repo.directory.path);
        return LibrarySpace.reserve + 150000;
      },
      inspect: (guest, host) {
        expect(guest.space!.requiredBytes, 600000);
        expect(guest.space!.initialShortage, 450000);
        expect(guest.space!.deferred, [big.id]);
        expect(guest.space!.shortage, 450000);
        expect(host.peerDeferred, 1);
      },
    );
    expect(bytes, 500000);
    expect(repo.library.playlists.single.trackIDs, [big.id]);
    expect(repo.library.tracks, hasLength(3));
    expect(await File(repo.pathFor(big)).exists(), isFalse);
    expect(await repo.matches(File(repo.pathFor(small)), small.id), isTrue);
    final other = b.app.music.repository;
    expect(
      await other.matches(File(other.pathFor(outgoing)), outgoing.id),
      isTrue,
    );
    expect(await sync(a, b), 500000);
    expect(await repo.matches(File(repo.pathFor(big)), big.id), isTrue);
    expect(await sync(a, b), 0);
  });

  test(
    'Место заканчивается после оценки. Сохранённое начало остаётся для докачки',
    () async {
      final track = await add(a, 'z');
      final repo = b.app.music.repository;
      final draft = await PartialAudio(repo.directory).file(track.id);
      await draft.writeAsString('z' * 65536);
      var calls = 0;
      expect(
        await sync(
          a,
          b,
          hostMissing: 1,
          hostMeasure: (_) async =>
              LibrarySpace.reserve + (calls++ == 0 ? 100000 : 0),
          inspect: (guest, host) {
            expect(host.space!.initialShortage, 0);
            expect(host.space!.requiredBytes, 34464);
            expect(host.space!.shortage, 34464);
            expect(host.resumed, 0);
            expect(guest.peerDeferred, 1);
          },
        ),
        0,
      );
      expect(await draft.length(), 65536);
      expect(repo.library.track(track.id), isNotNull);
      expect(
        await sync(b, a, measure: (_) async => LibrarySpace.reserve + 34464),
        34464,
      );
      expect(await repo.matches(File(repo.pathFor(track)), track.id), isTrue);
    },
  );

  test('Без места на обеих сторонах обмениваются только метаданными', () async {
    final x = await add(a, 'x');
    final y = await add(b, 'y');
    expect(
      await sync(
        a,
        b,
        missing: 1,
        measure: (_) async => 0,
        hostMeasure: (_) async => 0,
      ),
      0,
    );
    expect(a.app.music.state.library.track(y.id), isNotNull);
    expect(b.app.music.state.library.track(x.id), isNotNull);
    expect(await sync(b, a), 200000);
  });

  test(
    'При невозможности создать временный каталог сохраняются метаданные',
    () async {
      final track = await add(a, 'one');
      final repo = b.app.music.repository;
      final blocker = File(PartialAudio(repo.directory).directory.path);
      await blocker.writeAsString('occupied');
      expect(
        await sync(
          a,
          b,
          hostMissing: 1,
          inspect: (guest, host) {
            expect(host.missingBytes, 300000);
            expect(host.space!.deferred, isEmpty);
          },
        ),
        0,
      );
      expect(repo.library.track(track.id), isNotNull);
      expect(await blocker.readAsString(), 'occupied');
    },
  );

  test(
    'Готовый черновик применяется даже без места для новой загрузки',
    () async {
      final track = await add(a, 'z');
      final repo = b.app.music.repository;
      final draft = await PartialAudio(repo.directory).file(track.id);
      await draft.writeAsString('z' * 100000);
      expect(
        await sync(
          a,
          b,
          hostMeasure: (_) async => 0,
          inspect: (guest, host) {
            expect(host.space!.requiredBytes, 0);
            expect(host.resumed, 100000);
            expect(host.space!.deferred, isEmpty);
          },
        ),
        0,
      );
      expect(await repo.matches(File(repo.pathFor(track)), track.id), isTrue);
    },
  );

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
