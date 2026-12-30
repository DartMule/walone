import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:g1455/g1455.dart';
import 'package:path/path.dart' as p;
import 'package:walone/core/storage.dart';
import 'package:walone/core/widgets.dart';
import 'package:walone/features/atmosphere/data/atmosphere_audio.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_cubit.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_page.dart';
import 'package:walone/features/keyboard/presentation/keyboard_cubit.dart';
import 'package:walone/features/keyboard/presentation/keyboard_page.dart';
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/import_tools.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/vk_session.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';
import 'package:walone/features/music/presentation/music_dialogs.dart';
import 'package:walone/workspace.dart';
import 'package:walone/features/timer/presentation/timer_cubit.dart';
import 'package:walone/features/settings/presentation/settings_cubit.dart';
import 'package:walone/features/settings/presentation/settings_page.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusicRepository repository;
  late MusicCubit music;
  late FakeAudio output;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-test-');
    repository = MusicRepository(
      Directory(p.join(root.path, 'Music')),
      audioFactory: FakeAudio.new,
    );
    music = MusicCubit(repository);
    await music.initialize();
    output = FakeAudio();
  });
  tearDown(() async {
    if (!music.isClosed) await music.close();
    await output.dispose();
    await root.delete(recursive: true);
  });

  Future<MusicTrack> add(
    String name,
    String contents, {
    String? playlistID,
  }) async {
    final source = await File(p.join(root.path, '$name.wav'))
        .writeAsString(contents);
    final track = await repository.prepareFile(source.path);
    await music.accept([track], playlistID: playlistID, newPlaylistName: name);
    return track;
  }

  test(
    'Копии и SHA-256: удаление плейлиста сохраняет трек в медиатеке',
    () async {
      final track = await add('first', '10');
      final first = repository.library.selectedID!;
      final same = await repository.prepareFile(
        (await File(p.join(root.path, 'same.mp3')).writeAsString('10')).path,
      );
      expect(same.id, track.id);
      await music.accept([same], newPlaylistName: 'Второй');
      final second = repository.library.selectedID!;
      expect(repository.library.tracks, hasLength(1));
      await music.removeTrack(track.id, first);
      expect(await File(repository.pathFor(track)).exists(), isTrue);
      await music.deletePlaylist(second);
      expect(await File(repository.pathFor(track)).exists(), isTrue);
      await music.removeTracks({track.id});
      expect(await File(repository.pathFor(track)).exists(), isFalse);
      expect(await File(p.join(root.path, 'first.wav')).readAsString(), '10');
    },
  );

  test(
    'Повреждённый манифест и небезопасный путь не перезаписываются',
    () async {
      final corrupted = Directory(p.join(root.path, 'corrupted'));
      await corrupted.create();
      final manifest = await File(p.join(corrupted.path, 'library.json'))
          .writeAsString('{broken');
      final protected = MusicRepository(corrupted, audioFactory: FakeAudio.new);
      addTearDown(protected.close);
      await expectLater(protected.initialize(), throwsStateError);
      await expectLater(protected.commit(MusicLibrary()), throwsStateError);
      expect(await manifest.readAsString(), '{broken');
      expect(
        () => MusicTrack.fromJson({
          'id': 'a' * 64,
          'title': 'Bad',
          'filename': '../outside.wav',
          'duration': 1,
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'Открытие другого списка не меняет очередь; пауза сохраняет позицию',
    () async {
      final track = await add('first', '10');
      final first = repository.library.selectedID!;
      await music.play(trackID: track.id, playlistID: first);
      await music.seek(4);
      await music.savePlaylist('Другой');
      expect(repository.library.playingID, first);
      expect(repository.library.selectedID, isNot(first));
      expect(music.state.playing, isTrue);
      await music.environment(0.2, false);
      expect(music.state.playing, isFalse);
      await music.environment(0.2, true);
      expect(music.state.playing, isTrue);
      await music.environment(0.2, false, clearIntent: true);
      await music.environment(0.2, true);
      expect(music.state.playing, isFalse);
      final restored = MusicRepository(
        repository.directory,
        audioFactory: FakeAudio.new,
      );
      addTearDown(restored.close);
      await restored.initialize();
      expect(restored.library.position, 4);
    },
  );

  test(
    'Shuffle обходит очередь; ручной Next работает при повторе трека',
    () async {
      final first = await add('first', '10');
      final playlist = repository.library.selectedID!;
      await add('second', '11', playlistID: playlist);
      await add('third', '12', playlistID: playlist);
      await music.configure(shuffle: true, repeatMode: MusicRepeat.track);
      await music.play(trackID: first.id, playlistID: playlist);
      final seen = {repository.library.trackID};
      await music.next();
      seen.add(repository.library.trackID);
      await music.next();
      seen.add(repository.library.trackID);
      expect(seen, hasLength(3));
      expect(repository.library.tracksIn(playlist).length, 3);
      await music.reorder(playlist, 0, 3);
      expect(repository.library.playlist(playlist)!.trackIDs.last, first.id);
    },
  );

  test('Нарезка атомарна; ошибка и отмена оставляют исходник', () async {
    final original = await add('original', '10');
    final playlist = repository.library.selectedID!;
    final worker = FakeProcess()..failAt = 2;
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
      workerFactory: () => worker,
    );
    await importer.split(original, playlist, '0:00 Первый\n4:00 За границей');
    expect(repository.library.playlist(playlist)!.trackIDs, [original.id]);
    await importer.split(original, playlist, '0:00 Первый\n0:04 Второй');
    expect(importer.state.error, contains('Ошибка нарезки'));
    expect(repository.library.playlist(playlist)!.trackIDs, [original.id]);
    expect(
      (await repository.directory
          .list()
          .where((f) => f.path.endsWith('.m4a'))
          .toList()),
      isEmpty,
    );
    worker.failAt = null;
    worker.cancelAt = worker.renders + 1;
    await importer.split(original, playlist, '0:00 Первый\n0:04 Второй');
    expect(repository.library.playlist(playlist)!.trackIDs, [original.id]);
    expect(await File(repository.pathFor(original)).exists(), isTrue);
    await importer.close();
  });

  test('Успешная нарезка заменяет трек только в выбранном списке', () async {
    final original = await add('original', '10');
    final first = repository.library.selectedID!;
    await music.accept([original], newPlaylistName: 'Копия списка');
    final second = repository.library.selectedID!;
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
      workerFactory: FakeProcess.new,
    );
    await importer.split(original, first, '0:00 Первый\n0:04 Второй');
    expect(importer.state.error, isNull);
    expect(repository.library.playlist(first)!.trackIDs, hasLength(2));
    expect(repository.library.playlist(second)!.trackIDs, [original.id]);
    expect(await File(repository.pathFor(original)).exists(), isTrue);
    await importer.close();
  });

  test('Импорт ссылки SoundCloud распознаёт только превью', () async {
    final worker = FakeProcess(
      soundcloudMetadata: {
        'id': '2164301742',
        'title': 'Loser',
        'duration': 30,
        'formats': [
          {'format_id': 'hls_mp3_1_0_preview'},
          {'format_id': 'http_mp3_1_0_preview'},
        ],
      },
    );
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
      workerFactory: () => worker,
    );
    addTearDown(importer.close);
    await importer.remote(
      ImportProvider.soundcloud,
      'https://soundcloud.com/tame-impala/loser?utm_source=clipboard',
    );
    expect(importer.state.error, contains('превью'));
    expect(worker.calls, hasLength(1));
    expect(repository.library.tracks, isEmpty);
  });

  test('Повторный импорт VK не дублирует трек и файл', () async {
    final worker = FakeProcess();
    final vk = FakeVkSession(root);
    final importer = ImportCubit(
      music,
      vk,
      toolFinder: (name) async => name,
      workerFactory: () => worker,
    );
    addTearDown(importer.close);
    await music.savePlaylist('Первый');
    const links = ['https://vk.ru/audio1_2_key', 'https://vk.com/audio1_2'];
    for (final url in links) {
      await importer.remote(ImportProvider.vk, url);
      expect(importer.state.error, isNull);
    }
    expect(importer.state.status, contains('уже'));
    await music.savePlaylist('Второй');
    await importer.remote(ImportProvider.vk, 'https://m.vk.ru/audio1_2');
    expect(importer.state.error, isNull);
    expect(worker.renders, 1);
    final track = repository.library.tracks.single;
    expect(track.sourceID, 'vk:1_2');
    expect(
      worker.calls.single,
      containsAllInOrder([
        '-protocol_whitelist',
        'https,tls,tcp,crypto,httpproxy',
        '-http_proxy',
        'http://127.0.0.1:32123',
        '-tls_verify',
        '1',
      ]),
    );
    expect(repository.library.playlists, hasLength(2));
    for (final playlist in repository.library.playlists) {
      expect(playlist.trackIDs, [track.id]);
    }
    final files = repository.directory.list();
    expect(await files.where((e) => e.path.endsWith('.m4a')).length, 1);
  });

  test(
    'VK обновляет тот же список после переименования и смены ссылки',
    () async {
      final worker = FakeProcess();
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async => name,
        workerFactory: () => worker,
      );
      addTearDown(importer.close);
      await importer.remote(
        ImportProvider.vk,
        'https://vk.ru/music/playlist/-7_2_key',
      );
      final id = repository.library.playlists.single.id;
      await music.savePlaylist('Мой список', id: id);
      await importer.remote(
        ImportProvider.vk,
        'https://vk.com/music/playlist/-8_2',
      );
      final other = repository.library.selectedID;
      expect(other, isNot(id));
      await importer.remote(
        ImportProvider.vk,
        'https://vk.com/music/playlist/-7_2',
      );
      expect(importer.state.error, isNull);
      final saved = (await repository.database.load())!;
      expect(saved.playlists, hasLength(2));
      expect(saved.selectedID, id);
      expect(saved.playlist(id)!.name, 'Мой список');
      for (final playlist in saved.playlists) {
        expect(playlist.trackIDs, [saved.tracks.single.id]);
      }
      expect(worker.renders, 1);
    },
  );

  test('Потеря маршрута при скачивании останавливает плейлист VK', () async {
    final worker = FakeProcess()..failAt = 1;
    final vk = FakeVkSession(root)
      ..offline = true
      ..extraTracks.add({'ownerID': '1', 'id': '3', 'duration': 11});
    final importer = ImportCubit(
      music,
      vk,
      toolFinder: (name) async => name,
      workerFactory: () => worker,
    );
    addTearDown(importer.close);
    await importer.remote(ImportProvider.vk, 'https://vk.ru/music');
    expect(worker.renders, 1);
    expect(importer.state.error, contains('прямое подключение'));
    expect(repository.library.tracks, isEmpty);
  });

  test('Изменение лимита VK дополняет «Мою музыку» без дублей', () async {
    final worker = FakeProcess();
    final vk = FakeVkSession(root);
    final importer = ImportCubit(
      music,
      vk,
      toolFinder: (name) async => name,
      workerFactory: () => worker,
    );
    addTearDown(importer.close);
    vk.extraTracks.add({
      'ownerID': '1',
      'id': '3',
      'artist': 'Автор',
      'title': 'Второй',
      'duration': 11,
    });
    await importer.remote(ImportProvider.vk, 'https://vk.ru/music', limit: 1);
    final first = repository.library.playlists.single;
    expect(first.trackIDs, hasLength(1));
    await importer.remote(ImportProvider.vk, 'https://vk.com/audios1');
    expect(importer.state.error, isNull);
    expect(repository.library.playlists.single.id, first.id);
    expect(repository.library.playlists.single.trackIDs, [
      first.trackIDs.first,
      repository.library.tracks.last.id,
    ]);
    await importer.remote(ImportProvider.vk, 'https://vk.ru/music');
    expect(importer.state.status, contains('уже в списке 2'));
    expect(repository.library.playlists.single.trackIDs, hasLength(2));
    expect(worker.renders, 2);
  });

  test('Повтор VK распознаёт старый список по названию и составу', () async {
    final vk = FakeVkSession(root);
    final importer = ImportCubit(
      music,
      vk,
      toolFinder: (name) async => name,
      workerFactory: FakeProcess.new,
    );
    addTearDown(importer.close);
    await music.savePlaylist('VK test');
    final old = repository.library.selectedID;
    await importer.remote(ImportProvider.vk, 'https://vk.ru/audio1_2');
    vk.extraTracks.add({
      'ownerID': '1',
      'id': '4',
      'title': 'Нет доступа',
      'artist': 'Автор',
      'duration': 132,
      'noPlaybackData': true,
    });
    await importer.remote(
      ImportProvider.vk,
      'https://vk.ru/music/playlist/1_3',
    );
    expect(importer.state.status, contains('Автор — Нет доступа'));
    expect(importer.state.status, contains('пропущено 1'));
    expect(importer.state.error, isNull);
    expect(repository.library.playlists.single.id, old);
    expect(repository.library.playlists.single.trackIDs, hasLength(1));
    await music.accept(repository.library.tracks, newPlaylistName: 'VK test');
    await importer.remote(
      ImportProvider.vk,
      'https://vk.ru/music/playlist/1_3',
    );
    expect(importer.state.error, isNull);
    expect(repository.library.playlists, hasLength(2));
    expect(repository.library.selectedID, old);
  });

  test(
    'Импорт ссылки VK показывает причину сбоя единственного трека',
    () async {
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async => name,
        workerFactory: () => FakeProcess()..failAt = 1,
      );
      addTearDown(importer.close);
      await importer.remote(ImportProvider.vk, 'https://vk.ru/audio1_2');
      expect(importer.state.error, 'Ошибка нарезки');
      expect(repository.library.tracks, isEmpty);
    },
  );

  test(
    'YouTube, SoundCloud и VK сохраняют локальные треки и ID источника',
    () async {
      final vk = FakeVkSession(root);
      final importer = ImportCubit(
        music,
        vk,
        toolFinder: (name) async => name,
        workerFactory: FakeProcess.new,
      );
      await importer.remote(
        ImportProvider.youtube,
        'https://youtu.be/abcdefghijk',
      );
      expect(importer.state.error, isNull);
      expect(repository.library.tracks, hasLength(2));
      expect(repository.library.playlists.single.trackIDs, hasLength(2));
      await importer.remote(
        ImportProvider.soundcloud,
        'https://soundcloud.com/artist/track',
      );
      expect(importer.state.error, isNull);
      await importer.remote(ImportProvider.vk, 'https://vk.ru/audio1_2');
      expect(importer.state.error, isNull);
      expect(vk.releases, 1);
      final cancelledWorker = FakeProcess()..cancel();
      final cancelledImport = ImportCubit(
        music,
        vk,
        toolFinder: (name) async => name,
        workerFactory: () => cancelledWorker,
      );
      await cancelledImport.remote(ImportProvider.vk, 'https://vk.ru/audio1_2');
      expect(cancelledImport.state.error, contains('Импорт отменён'));
      expect(vk.releases, 2);
      await cancelledImport.close();
      expect(
        repository.library.tracks.any(
          (t) => t.sourceID == 'youtube:abcdefghijk:0.0:4.0',
        ),
        isTrue,
      );
      expect(
        repository.library.tracks.any((t) => t.sourceID == 'soundcloud:123'),
        isTrue,
      );
      await importer.remote(ImportProvider.vk, 'https://example.com/invalid');
      expect(importer.state.error, isNotNull);
      expect(vk.releases, 3);
      await importer.close();
    },
  );

  test(
    'SoundCloud сообщает ошибку загрузки вместо успешного нуля треков',
    () async {
      await add('Исходный', '10');
      final before = repository.library.toJson();
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async => name,
        workerFactory: () => FakeProcess()..failDownload = true,
      );
      try {
        await importer.remote(
          ImportProvider.soundcloud,
          'https://soundcloud.com/artist/track',
        );
        expect(importer.state.error, contains('Сервис не ответил'));
        expect(repository.library.toJson(), before);
      } finally {
        await importer.close();
      }
    },
  );

  test(
    'Источник ссылки определяется только для поддерживаемых HTTPS-адресов',
    () {
      for (final (url, provider) in [
        (' https://youtu.be/abcdefghijk ', ImportProvider.youtube),
        (
          'https://music.youtube.com/watch?v=abcdefghijk',
          ImportProvider.youtube,
        ),
        ('https://youtube.com/shorts/abcdefghijk', ImportProvider.youtube),
        ('https://soundcloud.com/artist/track', ImportProvider.soundcloud),
        ('https://soundcloud.com/artist/sets/album', ImportProvider.soundcloud),
        ('https://vk.ru/audio1_2', ImportProvider.vk),
        ('https://m.vk.com/music/playlist/-1_2_abc', ImportProvider.vk),
      ]) {
        expect(MusicLink.detect(url).provider, provider);
      }
      for (final url in [
        'https://example.com/song',
        'https://youtube.com.evil.test/watch?v=abcdefghijk',
        'http://youtu.be/abcdefghijk',
        'https://user@youtu.be/abcdefghijk',
        'https://youtu.be:444/abcdefghijk',
        'https://youtube.com/watch?v=bad',
        'https://vk.ru/feed',
      ]) {
        expect(() => MusicLink.detect(url), throwsFormatException, reason: url);
      }
    },
  );

  test('Проверка запуска отклоняет устаревший JavaScript runtime', () async {
    if (Platform.isWindows) return;
    final script = File(p.join(root.path, 'runtime'));
    for (final (tool, version, supported) in [
      ('node', 'v20.0.0', false),
      ('node', 'v22.0.0', true),
      ('deno', 'deno 2.2.0', false),
      ('deno', 'deno 2.3.0', true),
      ('deno', 'unexpected', false),
    ]) {
      await script.writeAsString('#!/bin/sh\necho "$version"\n');
      await Process.run('/bin/chmod', ['700', script.path]);
      if (supported) {
        await MusicProcess.verify(script.path, tool);
      } else {
        await expectLater(
          MusicProcess.verify(script.path, tool),
          throwsStateError,
        );
      }
    }
  });

  test(
    'Проверяются только компоненты источника и один подходящий runtime',
    () async {
      final calls = <String>[];
      var denoAvailable = true;
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async {
          calls.add(name);
          if (name == 'deno' && !denoAvailable) throw StateError('Отсутствует');
          return name;
        },
      );
      try {
        for (final (provider, playlist, expected) in [
          (ImportProvider.youtube, false, ['ffmpeg', 'yt-dlp', 'deno']),
          (ImportProvider.spotify, true, ['ffmpeg', 'yt-dlp']),
          (ImportProvider.spotify, false, ['ffmpeg', 'yt-dlp', 'spotdl']),
          (ImportProvider.soundcloud, false, ['ffmpeg', 'yt-dlp']),
          (ImportProvider.vk, false, ['ffmpeg']),
        ]) {
          calls.clear();
          final result = await importer.checkTools(
            provider: provider,
            spotifyPlaylist: playlist,
          );
          expect(calls, expected);
          expect(
            requiredImportTools(
              provider,
              spotifyPlaylist: playlist,
            ).every((name) => result[name]!),
            isTrue,
          );
        }
        calls.clear();
        denoAvailable = false;
        final result = await importer.checkTools(
          provider: ImportProvider.youtube,
        );
        expect(calls, ['ffmpeg', 'yt-dlp', 'deno', 'node']);
        expect(result['javascript'], isTrue);
      } finally {
        await importer.close();
      }
    },
  );

  test('Компоненты: альтернативный runtime, загрузка только недостающего и повторная проверка', () async {
    final available = {'ffmpeg', 'yt-dlp'};
    final installed = <String>[];
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      versionOutput: (name, path) =>
          installed.contains(name) ? '2026.12.12' : '2026.09.01',
      toolFinder: (name) async {
        if (!available.contains(name)) throw StateError('Нет $name');
        return name;
      },
      toolInstaller: (name, worker, temporary, status) async {
        installed.add(name);
        available.add(name == 'javascript' ? 'deno' : name);
      },
    );
    expect((await importer.checkTools())['javascript'], isFalse);
    await importer.installTools(ImportProvider.youtube);
    expect(installed, ['javascript']);
    expect(importer.state.error, isNull);
    expect((await importer.checkTools())['javascript'], isTrue);
    available.remove('deno');
    available.add('node');
    await importer.installTools(ImportProvider.youtube);
    expect(installed, ['javascript']);
    available.clear();
    await importer.installTools(ImportProvider.vk);
    expect(installed, ['javascript', 'ffmpeg']);
    available.add('yt-dlp');
    await importer.updateTool('yt-dlp', '2026.12.12');
    expect(importer.state.status, contains('2026.12.12'));
    await importer.updateTool('yt-dlp', '2026.12.12');
    expect(installed, ['javascript', 'ffmpeg', 'yt-dlp']);
    expect(importer.state.error, isNull);
    expect(requiredImportTools(ImportProvider.soundcloud), [
      'ffmpeg',
      'yt-dlp',
    ]);
    await importer.close();
  });

  test(
    'Сбой yt-dlp не мешает установить spotDL, повтор качает только недостающее',
    () async {
      final available = {'ffmpeg', 'deno'};
      final attempts = <String>[];
      var fail = true;
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async {
          if (!available.contains(name)) throw StateError('Отсутствует');
          return name;
        },
        toolInstaller: (name, worker, temporary, status) async {
          attempts.add(name);
          if (name == 'yt-dlp' && fail) throw StateError('Сеть недоступна');
          available.add(name);
        },
      );
      try {
        await importer.installTools(ImportProvider.spotify);
        expect(attempts, ['yt-dlp', 'spotdl']);
        expect(importer.state.error, contains('yt-dlp: Сеть недоступна'));
        expect((await importer.checkTools())['spotdl'], isTrue);
        fail = false;
        await importer.installTools(ImportProvider.spotify);
        expect(attempts, ['yt-dlp', 'spotdl', 'yt-dlp']);
        expect(importer.state.error, isNull);
      } finally {
        await importer.close();
      }
    },
  );

  test(
    'Ошибка загрузки компонентов не меняет медиатеку и допускает повтор',
    () async {
      final before = repository.library.toJson();
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (_) async => throw StateError('Отсутствует'),
        toolInstaller: (_, worker, temporary, status) async =>
            throw StateError('Сеть недоступна'),
      );
      await importer.installTools(ImportProvider.youtube);
      expect(importer.state.error, contains('Сеть недоступна'));
      expect(importer.state.busy, isFalse);
      expect(music.state.importing, isFalse);
      expect(repository.library.toJson(), before);
      await importer.close();
    },
  );

  test('Проверка обновлений объединяет запросы, повторяет сбой и учитывает ручную проверку', () async {
    var calls = 0;
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      latestVersion: (tool, version) async {
        if (++calls == 1) throw const SocketException('offline');
        return '4.6.0';
      },
    );
    addTearDown(importer.close);
    Future<String?> check({bool force = false}) =>
        importer.checkUpdate('spotdl', '4.5.2', force: force);
    expect(await check(), isNull);
    expect(await Future.wait([check(), check()]), ['4.6.0', '4.6.0']);
    expect(await check(), '4.6.0');
    expect(calls, 2);
    expect(await check(force: true), '4.6.0');
    expect(calls, 3);
  });

  testWidgets(
    'Окно импорта: автоисточник, ошибка ссылки и готовность компонентов',
    (tester) async {
      final available = {'ffmpeg', 'yt-dlp'};
      final release = Completer<String>();
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        versionOutput: (name, path) => switch (name) {
          'yt-dlp' => '2026.09.01',
          'ffmpeg' => 'ffmpeg version 9.1',
          'node' => 'v24.18.1',
          _ => null,
        },
        latestVersion: (name, current) async => switch (name) {
          'yt-dlp' => await release.future,
          'node' => '24.24.0',
          _ => current,
        },
        toolFinder: (name) async {
          if (!available.contains(name)) throw StateError('Нет $name');
          return name;
        },
      );
      addTearDown(importer.close);
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      if (const bool.fromEnvironment('CAPTURE_IMPORT_DIALOG')) {
        await tester.runAsync(() async {
          final font = FontLoader('Preview')
            ..addFont(
              Future.value(
                ByteData.sublistView(
                  await File(
                    '.fvm/flutter_sdk/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
                  ).readAsBytes(),
                ),
              ),
            );
          await font.load();
          final icons = FontLoader('MaterialIcons')
            ..addFont(
              Future.value(
                ByteData.sublistView(
                  await File(
                    '.fvm/flutter_sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
                  ).readAsBytes(),
                ),
              ),
            );
          await icons.load();
        });
      }
      final previewKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: previewKey,
          child: BlocProvider.value(
            value: importer,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: ThemeData(
                fontFamily: const bool.fromEnvironment('CAPTURE_IMPORT_DIALOG')
                    ? 'Preview'
                    : null,
                colorScheme: ColorScheme.fromSeed(
                  seedColor: const Color(0xFFFFAD32),
                  brightness: Brightness.dark,
                ),
              ),
              home: Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => BlocProvider.value(
                        value: importer,
                        child: const MusicImportDialog(),
                      ),
                    ),
                    child: const Text('Открыть'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      expect(find.text('Без cookies браузера'), findsOneWidget);
      await tester.runAsync(
        () => importer.remote(
          ImportProvider.youtube,
          'https://youtube.com/watch?v=invalid',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Некорректный ID видео'), findsOneWidget);
      await tester.tap(find.text('Без cookies браузера'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Firefox'));
      await tester.pumpAndSettle();
      expect(find.text('Firefox'), findsOneWidget);
      expect(find.text('Некорректный ID видео'), findsNothing);
      expect(find.byType(DropdownButton<ImportProvider>), findsNothing);
      expect(find.text('Скачать недостающее'), findsOneWidget);
      FilledButton importButton() => tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Импортировать'),
      );
      expect(importButton().onPressed, isNull);
      await tester.enterText(
        find.byType(TextField).first,
        'https://soundcloud.com/artist/track',
      );
      await tester.pumpAndSettle();
      expect(find.text('Firefox'), findsNothing);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'SoundCloud'))
            .selected,
        isTrue,
      );
      expect(importButton().onPressed, isNotNull);
      expect(find.textContaining('Обновить yt-dlp'), findsNothing);
      release.complete('2026.12.12');
      await tester.pumpAndSettle();
      expect(find.text('Обновить yt-dlp до 2026.12.12'), findsOneWidget);
      expect(find.textContaining('Обновить FFmpeg'), findsNothing);
      expect(importButton().onPressed, isNotNull);
      await tester.enterText(
        find.byType(TextField).first,
        'https://example.com/song',
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Источник не поддерживается.'),
        findsOneWidget,
      );
      expect(importButton().onPressed, isNull);
      await tester.enterText(
        find.byType(TextField).first,
        'https://youtu.be/abcdefghijk',
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'YouTube'))
            .selected,
        isTrue,
      );
      expect(importButton().onPressed, isNull);
      available.add('node');
      await tester.ensureVisible(find.text('Проверить снова'));
      await tester.tap(find.text('Проверить снова'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Обновите Node.js'), findsOneWidget);
      expect(importButton().onPressed, isNotNull);
      await tester.enterText(
        find.byType(TextField).first,
        'https://open.spotify.com/playlist/6li523Zf0m6rr9j2tixnjJ',
      );
      await tester.pumpAndSettle();
      expect(find.text('spotdl'), findsNothing);
      expect(importButton().onPressed, isNotNull);
      await tester.enterText(
        find.byType(TextField).first,
        'https://open.spotify.com/album/1234567890123456789012',
      );
      await tester.pumpAndSettle();
      expect(find.text('spotdl'), findsOneWidget);
      expect(importButton().onPressed, isNull);
      await tester.enterText(
        find.byType(TextField).first,
        'https://vk.ru/audio1_2',
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Обновить yt-dlp'), findsNothing);
      expect(find.text('Войти в VK'), findsOneWidget);
      expect(find.text('JavaScript runtime · Deno / Node.js'), findsNothing);
      for (final width in [420.0, 900.0]) {
        tester.view.physicalSize = Size(width, 900);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      if (const bool.fromEnvironment('CAPTURE_IMPORT_DIALOG')) {
        await tester.enterText(
          find.byType(TextField).first,
          'https://youtu.be/abcdefghijk',
        );
        await tester.pumpAndSettle();
        available.remove('node');
        await tester.tap(find.text('Проверить снова'));
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          final image =
              await (previewKey.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final data = await image.toByteData(format: ImageByteFormat.png);
          await File('/tmp/walone-import-dialog.png')
              .writeAsBytes(data!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
    },
  );

  test('Таймкоды, главы и ссылки: валидация до запуска инструментов', () {
    expect(AudioSection.timestamp('1:02:03'), 3723);
    expect(AudioSection.timestamp('1:70'), isNull);
    final sections = AudioSection.parse('0:02 Первый\n0:06 Второй', 10);
    expect(sections.first.title, 'Начало записи');
    expect(sections.last.end, 10);
    expect(
      () => AudioSection.parse('0:06 Первый\n0:02 Второй', 10),
      throwsFormatException,
    );
    expect(
      () => MusicLink.parse(
        ImportProvider.youtube,
        'https://youtube.com.evil.test/watch?v=abcdefghijk',
      ),
      throwsFormatException,
    );
    expect(
      () => MusicLink.parse(ImportProvider.vk, 'https://user@vk.ru/audio1_2'),
      throwsFormatException,
    );
    expect(
      MusicLink.parse(
        ImportProvider.vk,
        'https://vk.com/music/playlist/-1_2_abc',
      ).url,
      'https://m.vk.ru/audio?act=audio_playlist-1_2_abc',
    );
    expect(
      MusicLink.detect('https://m.vk.com/audio-7_42_key').url,
      'https://vk.ru/audio-7_42_key',
    );
    expect(VkSession.allows('https://id.vk.com/authorize'), isTrue);
    expect(VkSession.allows('https://vk.com.evil.test/'), isFalse);
    expect(VkSession.isLoginComplete('https://vk.ru/feed'), isTrue);
    expect(VkSession.isLoginComplete('https://vk.com/feed?from=login'), isTrue);
    expect(VkSession.isLoginComplete('https://id.vk.ru/feed'), isFalse);
    expect(VkSession.isLoginComplete('https://vk.ru.evil.test/feed'), isFalse);
    expect(VkSession.isLoginComplete('https://vk.ru/'), isFalse);
    expect(VkSession.isLoginComplete('https://id.vk.ru/authorize'), isFalse);
  });

  test(
    'Наборы атмосферы, отмена переключения, общая пауза и восстановление',
    () async {
      final keyboard = KeyboardCubit(FakeKeyboard());
      await keyboard.initialize();
      final environment = <(double, bool)>[];
      final backgroundPlayers = <FakeAudio>[];
      final atmosphere = AtmosphereCubit(
        store: JsonStore(File(p.join(root.path, 'atmosphere.json'))),
        audio: AtmosphereAudio(
          factory: () {
            final player = FakeAudio();
            backgroundPlayers.add(player);
            return player;
          },
        ),
        music: music,
        keyboard: keyboard,
        keyboardEnvironment: (volume, allowed) async {
          environment.add((volume, allowed));
        },
        lifecycle: const Stream.empty(),
      );
      await atmosphere.initialize();
      final originalMaster = atmosphere.state.master;
      final originalMusicVolume = music.state.library.volume;
      final originalKeyboardVolume = keyboard.state.volume;
      await atmosphere.setBackgroundVolume(0.4);
      expect(atmosphere.state.backgroundVolume, 0.4);
      expect(atmosphere.state.master, originalMaster);
      expect(music.state.library.volume, originalMusicVolume);
      expect(keyboard.state.volume, originalKeyboardVolume);
      await atmosphere.setLayer('rain', enabled: true, volume: 0.3);
      await atmosphere.savePreset('Дождь');
      final id = atmosphere.state.presets.single.id;
      await atmosphere.setLayer('rain', enabled: false);
      await atmosphere.selectPreset(id);
      expect(atmosphere.state.running, isTrue);
      expect(atmosphere.state.mix.layers['rain']!.enabled, isTrue);
      expect(
        backgroundPlayers.first.volume,
        closeTo(0.3 * originalMaster * 0.4, 0.0001),
      );
      await atmosphere.setBackgroundVolume(0.2);
      expect(
        backgroundPlayers.first.volume,
        closeTo(0.3 * originalMaster * 0.2, 0.0001),
      );
      await atmosphere.setBackgroundVolume(0.4);

      await atmosphere.undo();
      expect(atmosphere.state.mix.layers['rain']!.enabled, isFalse);
      await atmosphere.pause(duration: const Duration(milliseconds: 20));
      expect(environment.last.$2, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(atmosphere.state.paused, isFalse);
      await atmosphere.close();
      final saved = jsonDecode(
        await File(p.join(root.path, 'atmosphere.json')).readAsString(),
      ) as Map<String, dynamic>;
      expect((saved['presets'] as List<dynamic>), hasLength(1));
      expect(saved['backgroundVolume'], 0.4);
      await keyboard.close();
    },
  );

  test(
    'Событие сна останавливает все источники и очищает намерение Play',
    () async {
      final keyboard = KeyboardCubit(FakeKeyboard());
      await keyboard.initialize();
      final lifecycle = StreamController<dynamic>(sync: true);
      final environment = <bool>[];
      final players = <FakeAudio>[];
      final atmosphere = AtmosphereCubit(
        store: JsonStore(File(p.join(root.path, 'sleep-atmosphere.json'))),
        audio: AtmosphereAudio(
          factory: () {
            final player = FakeAudio();
            players.add(player);
            return player;
          },
        ),
        music: music,
        keyboard: keyboard,
        keyboardEnvironment: (_, allowed) async => environment.add(allowed),
        lifecycle: lifecycle.stream,
      );
      try {
        await atmosphere.initialize();
        await atmosphere.setLayer('rain', enabled: true);
        await atmosphere.toggleBackground();
        final track = await add('sleep-track', '30');
        await music.play(
          trackID: track.id,
          playlistID: repository.library.selectedID,
        );
        expect(music.state.playing, isTrue);
        expect(players.any((player) => player.playing), isTrue);
        final paused = atmosphere.stream.firstWhere((state) => state.paused);
        lifecycle.add({'reason': 'sleep'});
        // Ошибка плеера может прийти следом за отключением аудиовыхода.
        atmosphere.audio.onError!('Ошибка декодирования аудио');
        await paused.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(Duration.zero);
        expect(atmosphere.state.error, contains('аудиовыхода'));
        expect(atmosphere.state.running, isTrue);
        expect(environment.last, isFalse);
        expect(music.state.playing, isFalse);
        expect(players.every((player) => player.disposed), isTrue);
        await atmosphere.resume();
        expect(environment.last, isTrue);
        expect(music.state.playing, isFalse);
        await music.play();
        expect(music.state.playing, isTrue);
      } finally {
        await atmosphere.close();
        await lifecycle.close();
        await keyboard.close();
      }
    },
  );

  testWidgets('Импорт доступен при провайдерах внутри маршрута', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('desktop_drop'),
          (_) async => null,
        );
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
    );
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: music),
              BlocProvider.value(value: importer),
            ],
            child: const MusicPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Импорт по ссылке'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('HTTPS-ссылка'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await tester.pumpAndSettle();
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(importer.close);
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('Импорт сворачивается, обновляется и отменяется из панели', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final started = Completer<void>();
    final release = Completer<void>();
    final worker = FakeProcess();
    late void Function(String) progress;
    var toolChecks = 0;
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async {
        toolChecks++;
        return name;
      },
      workerFactory: () => worker,
      spotifyPlaylistLoader: (_, worker, _, status) async {
        progress = status;
        status('Получаем названия и исполнителей Spotify…');
        started.complete();
        await release.future;
        worker.check();
        return [];
      },
    );
    Future<void> waitUntil(bool Function() ready) async {
      for (var i = 0; i < 100 && !ready(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(ready(), isTrue, reason: importer.state.error);
    }

    Future<void> transition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
    }

    try {
      await tester.pumpWidget(
        BlocProvider.value(
          value: importer,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => showMusicImportDialog(context),
                  child: const Text('Открыть'),
                ),
                bottomNavigationBar: const MusicImportBar(),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Открыть'));
      await tester.pumpAndSettle();
      const link = 'https://open.spotify.com/playlist/6li523Zf0m6rr9j2tixnjJ';
      await tester.enterText(find.byType(TextField).first, link);
      await tester.enterText(find.byType(TextField).last, '0');
      expect(find.text('Браузер для входа в YouTube'), findsNothing);
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Импортировать'),
            )
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.text('Импортировать'));
      await waitUntil(() => started.isCompleted);
      expect(importer.state.busy, isTrue, reason: importer.state.error);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Свернуть'));
      await transition();
      expect(find.byType(MusicImportDialog), findsNothing);
      expect(importer.state.busy, isTrue);
      expect(worker.cancelled, isFalse);
      const status =
          'Spotify: трек 42 из 1166. Добавлено: 38. Пропущено: 3.\n'
          'Загружаем и сохраняем аудио…';
      progress(status);
      await tester.pump();
      expect(find.text(status), findsOneWidget);
      tester.view.physicalSize = const Size(380, 680);
      await tester.pump();
      expect(tester.takeException(), isNull);
      final beforeReopen = toolChecks;
      await tester.tap(find.byTooltip('Развернуть импорт'));
      await transition();
      expect(find.byType(MusicImportDialog), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller!.text,
        link,
      );
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        '0',
      );
      expect(find.text('Firefox'), findsNothing);
      expect(toolChecks, beforeReopen);
      await tester.tap(find.text('Свернуть'));
      await transition();
      await tester.tap(find.byTooltip('Отменить импорт'));
      expect(worker.cancelled, isTrue);
      release.complete();
      await waitUntil(() => !importer.state.busy);
      await tester.pump();
      expect(find.textContaining('Импорт отменён'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      await tester.tap(find.byTooltip('Скрыть импорт'));
      await tester.pump();
      expect(find.textContaining('Импорт отменён'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      if (!release.isCompleted) release.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      var closed = false;
      final closing = importer.close().then((_) => closed = true);
      await waitUntil(() => closed);
      await closing;
      var musicClosed = false;
      final closingMusic = music.close().then((_) => musicClosed = true);
      await waitUntil(() => musicClosed);
      await closingMusic;
    }
  });

  testWidgets('Пустая медиатека не занимает место плеером', (tester) async {
    await tester.pumpWidget(
      BlocProvider.value(
        value: music,
        child: const MaterialApp(home: Scaffold(body: MusicPlayerBar())),
      ),
    );
    expect(find.byType(IconButton), findsNothing);
    expect(find.byType(GainSlider), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('В компактном плеере пустой канал музыки сохраняет место', (
    tester,
  ) async {
    await tester.pumpWidget(
      BlocProvider.value(
        value: music,
        child: const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: 168, child: MusicPlayerBar(compact: true)),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Выберите трек в медиатеке'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is IconButton &&
                  widget.tooltip == 'Воспроизвести музыку',
            ),
          )
          .onPressed,
      isNull,
    );
    final position = tester.widget<GainSlider>(
      find.byWidgetPredicate(
        (widget) => widget is GainSlider && widget.label == 'Позиция',
      ),
    );
    expect(position.onChanged, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Разделы и плеер помещаются в 560×680, музыка сохраняется при переходах',
    (tester) async {
      Future<int> settle() => tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      tester.view.physicalSize = const Size(560, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('desktop_drop'),
            (_) async => null,
          );
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.soyjanks.walone/desktop'),
            (call) async =>
                call.method == 'initialize' || call.method == 'status'
                ? {'login': 'disabled', 'trayAvailable': true}
                : null,
          );
      const appearanceChannel = MethodChannel('dev.soyjanks.walone/appearance');
      double? systemTint;
      var reduceTransparency = false;
      var increaseContrast = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        appearanceChannel,
        (_) async => {
          'glassTint': systemTint,
          'reduceTransparency': reduceTransparency,
          'increaseContrast': increaseContrast,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          appearanceChannel,
          null,
        ),
      );
      final keyboard = KeyboardCubit(FakeKeyboard());
      await keyboard.initialize();
      final atmosphere = AtmosphereCubit(
        store: JsonStore(File(p.join(root.path, 'atmosphere.json'))),
        audio: AtmosphereAudio(factory: FakeAudio.new),
        music: music,
        keyboard: keyboard,
        keyboardEnvironment: (_, _) async {},
        lifecycle: const Stream.empty(),
      );
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async => name,
      );
      final timer = TimerCubit();
      late SettingsCubit settings;
      await tester.runAsync(() async {
        await atmosphere.initialize();
        settings = SettingsCubit(atmosphere);
        await settings.initialize();
        final track = await add('original', '10');
        final playlistID = repository.library.selectedID!;
        await music.accept([
          for (var i = 1; i <= 60; i++)
            MusicTrack(
              id: i.toRadixString(16).padLeft(64, '0'),
              title: 'Track $i',
              filename: '${i.toRadixString(16).padLeft(64, '0')}.wav',
              duration: 10,
            ),
        ], playlistID: playlistID);
        await music.reorder(playlistID, 0, 61);
        await music.play(trackID: track.id, playlistID: playlistID);
        await music.savePlaylist('Другой список');
      });
      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: music),
            BlocProvider.value(value: keyboard),
            BlocProvider.value(value: atmosphere),
            BlocProvider.value(value: importer),
            BlocProvider.value(value: settings),
            BlocProvider.value(value: timer),
          ],
          child: MaterialApp(
            theme: ThemeData(useMaterial3: true),
            darkTheme: ThemeData(
              useMaterial3: true,
              brightness: Brightness.dark,
            ),
            builder: (context, child) => WaloneGlassHost(
              // Непрерывная анимация логотипа не должна удерживать pumpAndSettle
              // в проверке компоновки; движение проверяется отдельными тестами.
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(disableAnimations: true),
                child: child!,
              ),
            ),
            home: const WorkspacePage(),
          ),
        ),
      );
      await settle();
      final appearance = WaloneGlassHost.maybeOf(
        tester.element(find.byType(WorkspacePage)),
      )!;
      appearance.setCompactPlayer(false);
      await settle();
      expect(tester.widget<GlassHost>(find.byType(GlassHost)).maxCaptures, 0);
      final floating = find.byKey(const ValueKey('floating-player'));
      final rail = find.byType(WorkspaceSidebar);
      final panelBody = find.byKey(const ValueKey('workspace-sheet'));
      expect(tester.getRect(rail).right, tester.getRect(panelBody).left);
      expect(find.byType(NavigationBar), findsNothing);
      final blur = find.descendant(
        of: floating,
        matching: find.byType(BackdropFilter),
      );
      expect(find.byType(MusicPage, skipOffstage: false), findsNothing);
      expect(find.byType(KeyboardPage, skipOffstage: false), findsNothing);
      expect(find.byType(SettingsPage, skipOffstage: false), findsNothing);
      expect(
        GlassBackdrop.maybeOf(tester.element(find.byType(AtmospherePage))),
        isNotNull,
      );
      void expectSharedGlass(double opacity, GlassTier tier) {
        final sheet = find.byKey(const ValueKey('workspace-sheet'));
        final decoration =
            tester.widget<DecoratedBox>(sheet).decoration as BoxDecoration;
        expect(
          decoration.color,
          Theme.of(tester.element(sheet)).colorScheme.surface,
        );
        expect(decoration.borderRadius, BorderRadius.circular(20));
        expect(
          decoration.boxShadow!.isEmpty,
          tier == GlassTier.opaque || increaseContrast,
        );
        expect(
          tester.widget<BackdropFilter>(blur).enabled,
          tier != GlassTier.opaque && !increaseContrast,
        );
        final material = tester.widget<Material>(
          find.descendant(of: floating, matching: find.byType(Material)).first,
        );
        final opaque = tier == GlassTier.opaque || increaseContrast;
        expect(material.color!.a, opaque ? 1 : lessThan(1));
        final context = tester.element(floating);
        expect(GlassTheme.of(context).finish.tint.a, closeTo(opacity, 0.001));
        if (increaseContrast) {
          final border = (material.shape! as RoundedRectangleBorder).side;
          expect(border.color, Theme.of(context).colorScheme.outline);
        }
      }

      for (final transparency in [0.3, 0.9, 0.0]) {
        appearance.setTransparency(transparency);
        await settle();
        expectSharedGlass(
          1 - transparency,
          transparency == 0 ? GlassTier.opaque : GlassTier.full,
        );
      }
      Future<void> refreshAppearance() async {
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          appearanceChannel.name,
          appearanceChannel.codec.encodeMethodCall(const MethodCall('changed')),
          (_) {},
        );
        await settle();
      }

      systemTint = 0.65;
      await refreshAppearance();
      expectSharedGlass(0.65, GlassTier.full);
      reduceTransparency = true;
      increaseContrast = true;
      await refreshAppearance();
      expectSharedGlass(1, GlassTier.opaque);
      reduceTransparency = false;
      increaseContrast = false;
      systemTint = null;
      await refreshAppearance();
      appearance.setTransparency(0.85);
      await settle();
      expectSharedGlass(0.15, GlassTier.full);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await settle();
      expect(
        Theme.of(tester.element(find.byType(WorkspacePage))).brightness,
        Brightness.dark,
      );
      expectSharedGlass(0.15, GlassTier.full);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await settle();
      expectSharedGlass(0.15, GlassTier.full);
      final expandedPlayer = find.byKey(const ValueKey('sound-panel'));
      Future<void> openSound() async {
        if (expandedPlayer.evaluate().isEmpty) {
          await tester.tap(find.byTooltip('Громкость звуков'));
          await settle();
        }
        expect(expandedPlayer, findsOneWidget);
      }

      // С клавиатуры: Enter открывает панель, Escape закрывает.
      Focus.of(
        tester.element(
          find.descendant(
            of: find.byTooltip('Громкость звуков'),
            matching: find.byType(Icon),
          ),
        ),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle();
      expect(expandedPlayer, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle();
      expect(expandedPlayer, findsNothing);
      await openSound();
      Finder expandedSlider(String label) => find.descendant(
        of: expandedPlayer,
        matching: find.byWidgetPredicate(
          (widget) => widget is GainSlider && widget.label == label,
        ),
      );
      for (final label in ['Громкость атмосферы', 'Громкость клавиатуры']) {
        expect(expandedSlider(label).hitTestable(), findsOneWidget);
      }
      expect(
        tester
            .widget<GainSlider>(expandedSlider('Громкость атмосферы'))
            .onChanged,
        isNotNull,
      );
      expect(
        tester
            .widget<GainSlider>(expandedSlider('Громкость клавиатуры'))
            .onChanged,
        isNotNull,
      );
      await tester.tap(
        find.descendant(of: expandedPlayer, matching: find.text('Клавиатура')),
      );
      await settle();
      expect(find.byType(KeyboardPage), findsOneWidget);
      await tester.runAsync(() async {
        final selected = music.stream.firstWhere(
          (state) => state.library.selectedID == state.library.playingID,
        );
        await tester.tap(
          find.descendant(
            of: find.byType(MusicPlayerBar),
            matching: find.text('original'),
          ),
        );
        await selected.timeout(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
      });
      await settle();
      expect(find.byType(MusicPage), findsOneWidget);
      expect(
        find.widgetWithText(MusicTrackTile, 'original').hitTestable(),
        findsOneWidget,
      );
      expect(repository.library.selectedID, repository.library.playingID);
      // Нажатие мимо закрыло панель.
      expect(expandedPlayer, findsNothing);
      await openSound();
      await tester.tap(
        find.descendant(of: expandedPlayer, matching: find.text('Атмосфера')),
      );
      await settle();
      expect(find.text('Звуки окружения'), findsOneWidget);
      expect(music.state.playing, isTrue);
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Моя музыка'),
        ),
      );
      await settle();
      expect(music.state.playing, isTrue);
      expect(
        tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.descendant(
                      of: find.byType(MusicPage),
                      matching: find.byType(CustomScrollView),
                    ),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position
            .pixels,
        greaterThan(0),
      );
      tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.descendant(
                    of: find.byType(MusicPage),
                    matching: find.byType(CustomScrollView),
                  ),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .jumpTo(0);
      await settle();
      await tester.tap(find.text('Добавить'));
      await settle();
      expect(find.text('Добавить файлы'), findsOneWidget);
      await tester.tap(find.text('Импорт по ссылке'));
      await settle();
      expect(find.text('Импорт музыки'), findsOneWidget);
      await tester.tap(find.text('Закрыть'));
      await settle();
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Клавиатура'),
        ),
      );
      await settle();
      expect(music.state.playing, isTrue);
      expect(tester.takeException(), isNull);
      await tester.enterText(
        find.widgetWithText(TextField, 'Поиск клавиатуры'),
        'сохранённый поиск',
      );
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Настройки'),
        ),
      );
      await settle();
      // В узком окне сначала список разделов.
      await tester.tap(find.widgetWithText(ListTile, 'Запуск и фон'));
      await settle();
      final settingsPosition = tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(SettingsPage),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position;
      for (
        var step = 0;
        step < 30 &&
            find.text('Запускать при входе в систему').evaluate().isEmpty;
        step++
      ) {
        settingsPosition.jumpTo(
          (settingsPosition.pixels + 200).clamp(
            0,
            settingsPosition.maxScrollExtent,
          ),
        );
        await settle();
      }
      expect(find.text('Запускать при входе в систему'), findsOneWidget);
      expect(find.byType(KeyboardPage, skipOffstage: false), findsNothing);
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Клавиатура'),
        ),
      );
      await settle();
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'Поиск клавиатуры'),
            )
            .controller!
            .text,
        'сохранённый поиск',
      );
      expect(music.state.playing, isTrue);
      expect(tester.takeException(), isNull);
      // В среднем окне меню сжато до значков с подсказками.
      tester.view.physicalSize = const Size(920, 820);
      await settle();
      final sidebar = find.byType(WorkspaceSidebar);
      final sheet = find.byKey(const ValueKey('workspace-sheet'));
      final sheetRect = tester.getRect(sheet);
      expect(sheetRect.left, tester.getRect(sidebar).right);
      expect(sheetRect.top, 12);
      expect(sheetRect.right, 920 - 12);
      expect(tester.getRect(find.byType(KeyboardPage)), sheetRect);
      final platform = Theme.of(tester.element(sidebar)).platform;
      expect(
        tester.getSize(sidebar).width,
        platform == TargetPlatform.macOS ? 78 : 64,
      );
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Атмосфера'),
        ),
      );
      await settle();
      expect(find.byType(AmbientLayerCard), findsWidgets);
      expect(tester.takeException(), isNull);
      for (final width in [1100.0, 1280.0]) {
        tester.view.physicalSize = Size(width, 820);
        await settle();
        expect(find.byType(WorkspaceSidebar), findsOneWidget);
        final bubble = find.byKey(const ValueKey('sidebar-selection-bubble'));
        expect(bubble, findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(WorkspaceSidebar),
            matching: find.byWidgetPredicate(
              (widget) => widget is ListTile && widget.selected,
            ),
          ),
          findsOneWidget,
        );
        // Выделение меню — стабильная заливка, независимо от прозрачности панелей.
        final selectedFill = Theme.of(tester.element(bubble))
            .colorScheme
            .surface;
        for (final transparency in [0.0, 0.5, 1.0]) {
          appearance.setTransparency(transparency);
          await settle();
          final decoration =
              tester.widget<DecoratedBox>(bubble).decoration as BoxDecoration;
          expect(decoration.color, selectedFill);
          expect(decoration.gradient, isNull);
          expect(
            find.descendant(of: bubble, matching: find.byType(GlassSurface)),
            findsNothing,
          );
        }
        appearance.setTransparency(0.85);
        await settle();
        await tester.tap(
          find.descendant(
            of: find.byType(WorkspaceSidebar),
            matching: find.text('Атмосфера'),
          ),
        );
        await settle();
        final rain = tester.getTopLeft(find.byType(AmbientLayerCard).at(0));
        final ocean = tester.getTopLeft(find.byType(AmbientLayerCard).at(1));
        expect(ocean.dy, rain.dy);
        expect(ocean.dx, greaterThan(rain.dx));
        expect(music.state.playing, isTrue);
        expect(tester.takeException(), isNull);
      }
      await openSound();
      await tester.tap(find.byTooltip('Убрать плеер в левое меню'));
      await settle();
      expect(find.byType(CompactPlayer), findsOneWidget);
      expect(
        GlassBackdrop.maybeOf(tester.element(find.byType(AtmospherePage))),
        isNotNull,
      );
      expect(tester.widget<GlassHost>(find.byType(GlassHost)).maxCaptures, 0);
      final compactPanel = find.byType(CompactPlayer);
      final playerCard = find.byKey(const ValueKey('sidebar-player-card'));
      expect(playerCard, findsOneWidget);
      expect(
        find.descendant(of: playerCard, matching: compactPanel),
        findsOneWidget,
      );
      expect(
        tester.getTopLeft(playerCard).dx,
        greaterThan(tester.getTopLeft(find.byType(WorkspaceSidebar)).dx),
      );
      for (final transparency in [0.0, 0.5, 1.0]) {
        appearance.setTransparency(transparency);
        await settle();
        final material = tester.widget<Material>(
          find
              .descendant(of: playerCard, matching: find.byType(Material))
              .first,
        );
        expect(material.color!.a, transparency == 0 ? 1 : lessThan(1));
        expect(
          find.descendant(of: playerCard, matching: find.byType(GlassSurface)),
          transparency == 0 ? findsNothing : findsOneWidget,
        );
      }
      appearance.setTransparency(0.85);
      await settle();
      await tester.tap(
        find.descendant(
          of: compactPanel,
          matching: find.byTooltip('Клавиатура'),
        ),
      );
      await settle();
      expect(find.byType(KeyboardPage), findsOneWidget);
      expect(music.state.playing, isTrue);
      await tester.tap(
        find.descendant(
          of: compactPanel,
          matching: find.byTooltip('Атмосфера'),
        ),
      );
      await settle();
      expect(find.text('Звуки окружения'), findsOneWidget);
      expect(music.state.playing, isTrue);
      Finder compactSlider(String label) => find.descendant(
        of: compactPanel,
        matching: find.byWidgetPredicate(
          (widget) => widget is GainSlider && widget.label == label,
        ),
      );
      expect(tester.getSize(compactPanel).height, lessThan(440));
      final channelPositions = {
        for (final label in [
          'Громкость музыки',
          'Громкость атмосферы',
          'Громкость клавиатуры',
          'Общая громкость',
        ])
          label: tester.getTopLeft(compactSlider(label)),
      };
      for (final section in [
        'Клавиатура',
        'Моя музыка',
        'Настройки',
        'Атмосфера',
      ]) {
        await tester.tap(
          find.descendant(
            of: find.byType(WorkspaceSidebar),
            matching: find.widgetWithText(ListTile, section),
          ),
        );
        await settle();
        for (final entry in channelPositions.entries) {
          expect(compactSlider(entry.key), findsOneWidget);
          expect(tester.getTopLeft(compactSlider(entry.key)), entry.value);
        }
      }
      // У каждого раздела настроек своя прокрутка.
      Future<void> openPage(String section) async {
        await tester.tap(
          find.descendant(
            of: find.byType(WorkspaceSidebar),
            matching: find.widgetWithText(ListTile, section),
          ),
        );
        await settle();
      }

      final viewport = tester.view.physicalSize;
      tester.view.physicalSize = Size(viewport.width, 560);
      await openPage('Настройки');
      final sections = find.byKey(const PageStorageKey('settings-sections'));
      final titles = tester
          .widgetList<Text>(
            find.descendant(of: sections, matching: find.byType(Text)),
          )
          .map((text) => text.data!)
          .toList();
      var scrolled = 0.0;
      for (final title in titles) {
        await tester.tap(
          find.descendant(of: sections, matching: find.text(title)),
        );
        await settle();
        final scroll = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byKey(PageStorageKey(title)),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        expect(scroll.pixels, 0, reason: title);
        scroll.jumpTo(scroll.maxScrollExtent);
        scrolled += scroll.pixels;
        await settle();
      }
      expect(scrolled, greaterThan(0));
      tester.view.physicalSize = viewport;
      await settle();
      await openPage('Атмосфера');
      final position = compactSlider('Позиция');
      await tester.runAsync(() async {
        final moved = music.stream.firstWhere((state) => state.position > 0);
        await tester.tapAt(
          tester.getTopLeft(position) +
              Offset(tester.getSize(position).width * 0.7, 13),
        );
        await moved.timeout(const Duration(seconds: 3));
      });
      await settle();
      expect(music.state.position, closeTo(7, 0.2));
      expect(music.state.playing, isTrue);
      await tester.tap(
        find.descendant(of: compactPanel, matching: find.text('original')),
      );
      await settle();
      expect(find.byType(MusicPage), findsOneWidget);
      expect(
        find.widgetWithText(MusicTrackTile, 'original').hitTestable(),
        findsOneWidget,
      );
      expect(music.state.playing, isTrue);
      await tester.tap(
        find.descendant(
          of: compactPanel,
          matching: find.byTooltip('Атмосфера'),
        ),
      );
      await settle();

      await tester.runAsync(() async {
        await atmosphere.setLayer('rain', enabled: true);
        await atmosphere.pause(duration: const Duration(minutes: 15));
      });
      await settle();
      expect(find.textContaining('До '), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AtmosphereBar),
          matching: find.text('На паузе'),
        ),
        findsOneWidget,
      );
      expect(music.state.playing, isFalse);
      expect(atmosphere.state.mix.layers['rain']!.enabled, isTrue);
      final levels = [
        atmosphere.state.master,
        atmosphere.state.backgroundVolume,
        keyboard.state.volume,
      ];
      await tester.runAsync(() async {
        final resumed = atmosphere.stream.firstWhere((state) => !state.paused);
        await tester.tap(find.text('Возобновить'));
        await resumed;
      });
      await settle();
      expect(atmosphere.state.paused, isFalse);
      expect(atmosphere.state.pausedUntil, isNull);
      expect(music.state.playing, isTrue);
      expect(find.textContaining('До '), findsNothing);
      expect([
        atmosphere.state.master,
        atmosphere.state.backgroundVolume,
        keyboard.state.volume,
      ], levels);

      expect(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byType(MusicPlayerBar),
        ),
        findsOneWidget,
      );
      expect(
        tester.getBottomRight(find.byType(CompactPlayer)).dx,
        lessThanOrEqualTo(
          tester.getBottomRight(find.byType(WorkspaceSidebar)).dx,
        ),
      );
      expect(
        MediaQuery.paddingOf(tester.element(find.byType(AtmospherePage)))
            .bottom,
        0,
      );
      expect(music.state.playing, isTrue);
      tester.view.physicalSize = const Size(560, 680);
      await settle();
      expect(find.byType(CompactPlayer), findsNothing);
      expect(find.byType(MusicPlayerBar), findsOneWidget);
      tester.view.physicalSize = const Size(920, 820);
      await settle();
      expect(find.byType(CompactPlayer), findsOneWidget);
      await tester.tap(find.byTooltip('Развернуть плеер'));
      await settle();
      expect(find.byType(CompactPlayer), findsNothing);
      expect(find.byTooltip('Громкость звуков'), findsOneWidget);
      expect(music.state.playing, isTrue);
      tester.view.physicalSize = const Size(560, 680);
      await settle();
      await openSound();
      await tester.runAsync(() async {
        final paused = atmosphere.stream.firstWhere((state) => state.paused);
        await tester.tap(find.text('Пауза всех звуков'));
        await paused;
      });
      await settle();
      expect(find.text('Все звуки на паузе'), findsOneWidget);
      expect(find.text('Возобновить все звуки'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final resumed = atmosphere.stream.firstWhere((state) => !state.paused);
        await tester.tap(find.text('Возобновить все звуки'));
        await resumed;
      });
      await settle();
      expect(music.state.playing, isTrue);
      expect(find.byType(WorkspaceSidebar), findsOneWidget);
      expect(tester.takeException(), isNull);
      final content = find.byKey(const ValueKey('workspace-content'));
      final player = find.byType(MusicPlayerBar);
      final page = find.byType(AtmospherePage);
      expect(tester.getBottomRight(page).dy, tester.getBottomRight(content).dy);
      final panel = tester.getRect(floating);
      final bounds = tester.getRect(page);
      expect(panel.left, greaterThan(bounds.left));
      expect(panel.right, lessThan(bounds.right));
      expect(panel.bottom, greaterThan(bounds.bottom));
      expect(bounds.bottom - panel.top, 56);
      expect(MediaQuery.paddingOf(tester.element(page)).bottom, 56);
      expect(tester.getRect(player), panel);
      final footer = find.text(
        'Звуки работают без интернета. Набор запоминает и клавиатуру с её громкостью.',
      );
      final atmosphereScroll = tester
          .state<ScrollableState>(
            find.descendant(of: page, matching: find.byType(Scrollable)).first,
          )
          .position;
      atmosphereScroll.jumpTo(atmosphereScroll.maxScrollExtent);
      await settle();
      await tester.ensureVisible(footer);
      await settle();
      expect(
        tester.getBottomRight(footer).dy,
        lessThan(tester.getTopLeft(player).dy),
      );
      expect(music.state.playing, isTrue);
      final master = atmosphere.state.master;
      // В узком окне они только в большом плеере.
      expect(find.byTooltip('Случайный порядок'), findsNothing);
      expect(find.byTooltip('Повтор выключен'), findsNothing);
      await openSound();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is GainSlider && widget.label == 'Громкость музыки',
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(MusicPlayerBar),
          matching: find.byType(PopupMenuButton<String>),
        ),
        findsNothing,
      );
      expect(atmosphere.state.master, master);
      expect(music.state.playing, isTrue);
      expect(tester.takeException(), isNull);
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Фокус'),
        ),
      );
      await settle();
      expect(find.text('Помодоро'), findsOneWidget);
      for (final width in [560.0, 640.0, 759.0, 760.0, 820.0, 560.0]) {
        tester.view.physicalSize = Size(width, 680);
        await settle();
        final playerRect = tester.getRect(floating);
        expect(tester.getRect(rail).right, tester.getRect(panelBody).left);
        expect(
          tester.getRect(find.byTooltip('Запустить')).bottom,
          lessThan(playerRect.top),
        );
        final position = find.descendant(
          of: floating,
          matching: find.byWidgetPredicate(
            (widget) => widget is GainSlider && widget.label == 'Позиция',
          ),
        );
        if (width <= 760) {
          expect(tester.getSize(position).width, greaterThan(240));
        }
        expect(tester.takeException(), isNull);
      }
      await Scrollable.ensureVisible(
        tester.element(find.byTooltip('Запустить')),
        alignment: 0,
      );
      await settle();
      await tester.tap(find.byTooltip('Запустить'));
      await tester.pump();
      expect(timer.state.pomodoro.running, isTrue);
      await tester.tap(
        find.descendant(
          of: find.byType(WorkspaceSidebar),
          matching: find.byTooltip('Атмосфера'),
        ),
      );
      await settle();
      expect(timer.state.pomodoro.running, isTrue);
      expect(music.state.playing, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await settle();
      await timer.close();
      await tester.runAsync(() async {
        await settings.close();
        await importer.close();
        await atmosphere.close();
        await keyboard.close();
      });
    },
    // Под нагрузкой полного прогона 30 секунд мало.
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('Ошибки сервиса понятны и не раскрывают диагностические URL', () async {
    if (Platform.isWindows) return;
    for (final (diagnostic, expected) in [
      (
        'ERROR: HTTP Error 429: Too Many Requests https://private.invalid/token',
        'Сервис ограничил число запросов',
      ),
      (
        'ERROR: Sign in to confirm you’re not a bot. https://private.invalid/token',
        'YouTube запросил проверку',
      ),
      (
        'WARNING: Read timed out https://private.invalid/token',
        'Сервис не ответил',
      ),
    ]) {
      await expectLater(
        MusicProcess().run('/bin/sh', [
          '-c',
          r'printf %s "$1" >&2; exit 1',
          'walone',
          diagnostic,
        ], root),
        throwsA(
          predicate(
            (error) =>
                error.toString().contains(expected) &&
                !error.toString().contains('private.invalid'),
          ),
        ),
      );
    }
  });

  test(
    'Срок ожидания возвращает понятную ошибку и завершает процесс',
    () async {
      if (Platform.isWindows) return;
      await expectLater(
        MusicProcess().run(
          '/bin/sh',
          ['-c', 'exec sleep 30'],
          root,
          timeout: const Duration(milliseconds: 50),
        ),
        throwsA(
          predicate((error) => error.toString().contains('Сервис не ответил')),
        ),
      );
    },
  );

  test('Процесс возвращает вывод и отменяет собственную задачу', () async {
    if (Platform.isWindows) return;
    final worker = MusicProcess();
    expect(
      await worker.run('/bin/sh', ['-c', 'printf ok'], root, capture: true),
      'ok',
    );
    final running = MusicProcess();
    final operation = running.run('/bin/sh', ['-c', 'exec sleep 30'], root);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    running.cancel();
    await expectLater(operation, throwsA(isA<ImportCancelled>()));
    worker.cancel();
    await expectLater(
      worker.run('/bin/sh', ['-c', 'printf no'], root),
      throwsA(isA<ImportCancelled>()),
    );
  });
}
