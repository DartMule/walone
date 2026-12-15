import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/partial_audio.dart';
import 'package:walone/features/music/data/playlist_offer.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/pairing/data/pair_invite.dart';
import 'package:walone/features/pairing/data/playlist_audio.dart';
import 'package:walone/features/pairing/data/playlist_channel.dart'
    show PlaylistChannel;
import 'package:walone/features/pairing/data/playlist_transfer.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusicCubit sender, friend;
  late MusicTrack first, second, secret;
  late File file;
  late String list;
  const copy = (action: PlaylistAction.copy, target: null);
  Future<MusicCubit> client(String name) async {
    final music = MusicCubit(
      MusicRepository(
        Directory('${root.path}/$name'),
        audioFactory: FakeAudio.new,
      ),
    );
    addTearDown(() async {
      if (!music.isClosed) await music.close();
    });
    await music.initialize();
    return music;
  }

  Future<MusicTrack> track(MusicCubit client, String name, String value) async {
    final source = await File('${root.path}/$name.mp3').writeAsString(value);
    return client.repository.prepareFile(
      source.path,
      title: name,
      artist: 'Artist',
      sourceID: 'private-token',
    );
  }

  Future<PlaylistOffer> offer({bool audio = true}) =>
      PlaylistOffer.prepare(sender.repository, list, audio: audio);
  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = false;
    });
    root = await Directory.systemTemp.createTemp('walone-friends-');
    addTearDown(() => root.delete(recursive: true));
    sender = await client('sender');
    friend = await client('friend');
    first = await track(sender, 'First', 'one' * 30000);
    second = await track(sender, 'Second', 'two');
    secret = await track(sender, 'Hidden', 'private-audio');
    await sender.accept([second, first], newPlaylistName: 'Public');
    list = sender.state.library.playlists.single.id;
    await sender.accept([secret], newPlaylistName: 'Private');
    file = File('${root.path}/Playlist.walone');
  });

  test(
    'В файле только выбранный список без личных данных и аудио по умолчанию',
    () async {
      await PlaylistTransfer(sender).save(file, await offer(audio: false));
      final data = latin1.decode(await file.readAsBytes());
      for (final value in [
        'private-token',
        'Private',
        'Hidden',
        secret.id,
        'private-audio',
        'onetwo',
        'oneone',
        list,
        'position',
        'volume',
        'statistics',
        'sourceID',
      ]) {
        expect(data, isNot(contains(value)));
      }
      await PlaylistTransfer(friend).open(file, (data) async {
        expect(data.bytes, 0);
        expect(data.tracks.map((t) => t.title), ['Second', 'First']);
        expect(friend.state.library.tracks, isEmpty);
        return copy;
      });
      final local = friend.state.library;
      expect(local.playlists.single.id, isNot(list));
      expect(local.playlists.single.trackIDs, [second.id, first.id]);
      expect(await File(friend.repository.pathFor(first)).exists(), isFalse);
      await expectLater(
        PlaylistOffer.prepare(sender.repository, allMusicID, audio: true),
        throwsStateError,
      );
    },
  );

  test('Полная копия, объединение и замена сохраняют чужие списки и местные названия', () async {
    final existing = await track(friend, 'Own', 'two');
    final local = await track(friend, 'Local', 'local');
    await friend.accept([existing, local], newPlaylistName: 'Mine');
    await friend.accept([local], newPlaylistName: 'Other');
    await PlaylistTransfer(sender).save(file, await offer());
    expect(
      latin1.decode(await file.readAsBytes()),
      isNot(contains('private-audio')),
    );
    for (final action in [
      PlaylistAction.merge,
      PlaylistAction.replace,
      PlaylistAction.copy,
    ]) {
      await PlaylistTransfer(friend).open(file, (data) async {
        expect(data.bytes, 90003);
        return (action: action, target: friend.state.library.playlists.first);
      });
      final library = friend.state.library;
      expect(library.tracks, hasLength(3));
      expect(library.track(second.id)!.title, 'Own');
      expect(library.playlists.first.trackIDs, [
        second.id,
        if (action == PlaylistAction.merge) local.id,
        first.id,
      ]);
      expect(library.playlists[1].trackIDs, [local.id]);
      expect(
        await friend.repository.matches(
          File(friend.repository.pathFor(first)),
          first.id,
        ),
        isTrue,
      );
    }
    expect(friend.state.library.playlists, hasLength(3));
    expect(sender.state.library.playlists, hasLength(2));
  });

  test('Отказ, повреждение и лишние байты не меняют медиатеку', () async {
    await PlaylistTransfer(sender).save(file, await offer());
    await expectLater(
      PlaylistTransfer(friend).open(file, (_) async => null),
      throwsA(isA<PlaylistCancelled>()),
    );
    final bytes = await file.readAsBytes();
    bytes.last ^= 1;
    await file.writeAsBytes(bytes);
    await expectLater(
      PlaylistTransfer(friend).open(file, (_) async => copy),
      throwsFormatException,
    );
    await file.writeAsBytes([1], mode: FileMode.append);
    await expectLater(
      PlaylistTransfer(friend).open(file, (_) async => fail('preview')),
      throwsFormatException,
    );
    expect(friend.state.library.tracks, isEmpty);
    expect(await File(friend.repository.pathFor(second)).exists(), isFalse);
  });

  test(
    'Отправитель отвергает смещение за пределами предложенного трека',
    () async {
      final ip = (await lanAddresses()).firstOrNull;
      if (ip == null) return markTestSkipped('No LAN');
      final code = Completer<String>();
      final sent = PlaylistTransfer(
        sender,
        progress: (_) => fail('Unexpected audio'),
      ).host(ip, await offer(), code.complete);
      final client = PlaylistChannel('walone:playlist:2:');
      await Future.wait([
        expectLater(sent, throwsFormatException),
        client.join(await code.future, (socket, input, _) async {
          final manifest = await PlaylistOffer.read(input);
          expect(manifest.sizes.first, 3);
          socket.add([1, 0, 0, 0, 4]);
          await socket.flush();
          await expectLater(input.take(1), throwsA(isA<SocketException>()));
        }),
      ]);
    },
  );

  Future<AudioProgress> transfer(
    InternetAddress ip, {
    bool interrupt = false,
    bool decline = false,
  }) async {
    final code = Completer<String>();
    AudioProgress? sent, received;
    final server = PlaylistTransfer(sender, progress: (value) => sent = value);
    late final PlaylistTransfer client;
    client = PlaylistTransfer(
      friend,
      progress: (value) {
        received = value;
        if (interrupt && value.transferred >= 65536) client.close();
      },
    );
    final host = server.host(ip, await offer(), code.complete);
    final qr = await code.future;
    expect(qr, startsWith('walone:playlist:2:'));
    expect(
      () => PlaylistTransfer.parse(qr.replaceFirst(':2:', ':1:')),
      throwsFormatException,
    );
    final join = client.join(qr, (_) async => decline ? null : copy);
    if (interrupt || decline) {
      await Future.wait([
        expectLater(host, throwsA(anything)),
        expectLater(join, throwsA(isA<PlaylistCancelled>())),
      ]);
      expect(friend.state.library.tracks, isEmpty);
      expect(await File(friend.repository.pathFor(second)).exists(), isFalse);
      if (decline) expect(received, isNull);
    } else {
      await Future.wait([host, join]);
      expect(sent, received);
      expect(received!.transferred + received!.resumed, received!.total);
      expect(
        await friend.repository.matches(
          File(friend.repository.pathFor(first)),
          first.id,
        ),
        isTrue,
      );
    }
    return received ?? (total: 0, transferred: 0, resumed: 0);
  }

  test('Новый QR после обрыва требует согласия и пропускает готовый трек и проверенный префикс', () async {
    final ip = (await lanAddresses()).firstOrNull;
    if (ip == null) return markTestSkipped('No LAN');
    final personal = await PartialAudio(friend.repository.directory)
        .file(first.id);
    await File(sender.repository.pathFor(first)).copy(personal.path);
    final partial = await transfer(ip, interrupt: true);
    expect(partial.resumed, 0);
    expect(partial.transferred, 65536 + 3);
    await friend.close();
    friend = await client('friend');
    await transfer(ip, decline: true);
    final done = await transfer(ip);
    expect(done.resumed, partial.transferred);
    expect(done.transferred, 90000 - 65536);
    expect(await personal.length(), 90000);
    final cache = PartialAudio.playlists(friend.repository.directory);
    expect(await cache.directory.list().toList(), isEmpty);
    expect((await transfer(ip)).resumed, 0);
  });

  test(
    'Повреждённый префикс перезаписывается, просроченный файл удаляется',
    () async {
      final ip = (await lanAddresses()).firstOrNull;
      if (ip == null) return markTestSkipped('No LAN');
      await transfer(ip, interrupt: true);
      final cache = PartialAudio.playlists(friend.repository.directory);
      await for (final entity in cache.directory.list()) {
        final draft = entity as File;
        if (await draft.length() == 3) {
          await draft.setLastModified(
            DateTime.now().subtract(const Duration(days: 8)),
          );
        } else {
          await draft.writeAsBytes(List.filled(65536, 0));
        }
      }
      expect((await transfer(ip)).resumed, 0);
    },
  );

  test(
    'Одноразовый QR изолирован от сопряжения и передаёт один список',
    () async {
      final ip = (await lanAddresses()).firstOrNull;
      if (ip == null) {
        markTestSkipped('No private IPv4');
        return;
      }
      final code = Completer<String>();
      final server = PlaylistTransfer(sender);
      final result = server.host(ip, await offer(), code.complete);
      final text = await code.future;
      expect(() => PairInvite.parse(text), throwsFormatException);
      expect(
        () => PlaylistTransfer.parse(text.replaceFirst('playlist', 'pair')),
        throwsFormatException,
      );
      await Future.wait([
        result,
        PlaylistTransfer(friend).join(text, (_) async => copy),
      ]);
      expect(friend.state.library.playlists.single.trackIDs, [
        second.id,
        first.id,
      ]);
      expect(friend.state.library.track(secret.id), isNull);
      expect(
        await friend.repository.matches(
          File(friend.repository.pathFor(first)),
          first.id,
        ),
        isTrue,
      );
      await expectLater(
        PlaylistTransfer(friend).join(text, (_) async => copy),
        throwsA(isA<SocketException>()),
      );
    },
  );
  test(
    'Неверный секрет QR не открывает даже предварительный просмотр',
    () async {
      final ip = (await lanAddresses()).firstOrNull;
      if (ip == null) {
        markTestSkipped('No private IPv4');
        return;
      }
      final code = Completer<String>();
      final server = PlaylistTransfer(sender);
      final result = server.host(ip, await offer(), code.complete);
      final text = await code.future;
      final wrong = text.substring(0, text.lastIndexOf(':') + 1) + 'A' * 43;
      var seen = false;
      await Future.wait([
        expectLater(result, throwsFormatException),
        expectLater(
          PlaylistTransfer(friend).join(wrong, (_) async {
            seen = true;
            return copy;
          }),
          throwsA(anything),
        ),
      ]);
      expect(seen, isFalse);
      expect(friend.state.library.tracks, isEmpty);
    },
  );
}
