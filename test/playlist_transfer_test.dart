import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/playlist_offer.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/pairing/data/pair_invite.dart';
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
    addTearDown(music.close);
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
