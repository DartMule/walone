import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/domain/track_list.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/profile/data/backup_file.dart';

import 'media_fakes.dart';

MusicTrack online(String key, {String? title, double duration = 10}) =>
    MusicTrack.online(
      key: 'spotify:$key',
      title: title ?? key,
      artists: ['Автор'],
      duration: duration,
    );

/// Отвечает на поиск, метаданные и загрузку без сети.
class SearchProcess extends MusicProcess {
  SearchProcess({
    this.soundcloud = const [],
    this.youtube = const [],
    this.soundcloudError,
  });
  final Object? soundcloudError;
  final List<Map<String, dynamic>> soundcloud, youtube;
  final searches = <String>[];

  @override
  Future<String> run(
    String tool,
    List<String> arguments,
    Directory directory, {
    Duration timeout = const Duration(minutes: 60),
    bool capture = false,
  }) async {
    check();
    if (tool == 'ffmpeg') {
      await File(arguments.last)
          .writeAsString(arguments[arguments.indexOf('-t') + 1]);
      return '';
    }
    final target = arguments.last;
    if (target.contains('search')) {
      searches.add(target);
      if (target.startsWith('scsearch')) {
        if (soundcloudError case final error?) throw error;
      }
      return jsonEncode({
        'entries': target.startsWith('scsearch') ? soundcloud : youtube,
      });
    }
    if (arguments.contains('--dump-single-json')) {
      return jsonEncode(
        [
          ...soundcloud,
          ...youtube,
        ].firstWhere((r) => target.contains(r['id'] as String)),
      );
    }
    await File(p.join(directory.path, 'source.m4a')).writeAsString('10');
    return '';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusicRepository repository;
  late MusicCubit music;
  late FakeAudio output;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-online-test-');
    repository = MusicRepository(
      Directory(p.join(root.path, 'Music')),
      audioFactory: () => output = FakeAudio(),
    );
    music = MusicCubit(repository);
    await music.initialize();
  });
  tearDown(() async {
    await music.close();
    await root.delete(recursive: true);
  });

  Future<void> until(bool Function(MusicState) test) async {
    if (!test(music.state)) {
      await music.stream.firstWhere(test).timeout(const Duration(seconds: 5));
    }
  }

  Future<String> playlist(List<MusicTrack> tracks) async {
    await music.accept(tracks, newPlaylistName: 'Онлайн');
    return repository.library.playlists.last.id;
  }

  test('Онлайн-трек переживает перезапуск и не создаёт файл', () async {
    final track = online('a');
    await playlist([track]);
    final reopened = MusicRepository(repository.directory);
    await reopened.initialize();
    expect(reopened.library.track(track.id)!.online, isTrue);
    expect(await File(repository.pathFor(track)).exists(), isFalse);
    await reopened.close();
  });

  test('Трек загружается в кэш, следующий готовится заранее', () async {
    final tracks = [online('a'), online('b'), online('c')];
    final loaded = <String>[];
    repository.online.loader = (track, target, _) async {
      loaded.add(track.title);
      await target.writeAsString('10');
    };
    final id = await playlist(tracks);
    await music.play(trackID: tracks.first.id, playlistID: id);
    await until((s) => s.playing);
    await repository.online.fetch(tracks[1]);
    expect(loaded, ['a', 'b']);
    expect(await repository.online.ready(tracks[1]), isTrue);
    expect(await File(repository.pathFor(tracks.first)).exists(), isFalse);
    await music.next();
    expect(music.state.playing, isTrue);
  });

  test('Пауза и переключение не ждут загрузку', () async {
    final tracks = [online('slow'), online('fast')];
    final slow = Completer<void>();
    late MusicProcess slowWorker;
    repository.online.loader = (track, target, worker) async {
      if (track.title == 'slow') {
        slowWorker = worker;
        await slow.future;
      }
      await target.writeAsString('10');
    };
    final id = await playlist(tracks);
    await music.play(trackID: tracks.first.id, playlistID: id);
    expect(music.state.loading, isTrue);
    await music.pause();
    expect(music.state.loading, isFalse);
    await music.play();
    expect(music.state.loading, isTrue);
    await music.next();
    await until((s) => s.playing);
    expect(music.state.library.trackID, tracks.last.id);
    expect(slowWorker.cancelled, isTrue);
    slow.complete();
    await pumpEventQueue();
    expect(music.state.library.trackID, tracks.last.id);
    expect(await repository.online.ready(tracks.first), isFalse);
  });

  test('Пауза во время загрузки не запускает трек', () async {
    final track = online('a');
    final gate = Completer<void>();
    repository.online.loader = (_, target, _) async {
      await gate.future;
      await target.writeAsString('10');
    };
    final id = await playlist([track]);
    await music.play(trackID: track.id, playlistID: id);
    await music.pause();
    gate.complete();
    await repository.online.fetch(track);
    await pumpEventQueue();
    expect(music.state.playing, isFalse);
    await music.play();
    expect(music.state.playing, isTrue);
  });

  test(
    'Очередь пропускает ненайденное, ручной запуск показывает ошибку',
    () async {
      final tracks = [online('a'), online('missing'), online('c')];
      repository.online.loader = (track, target, _) async {
        if (track.title == 'missing') throw OnlineUnavailable('Не найдено');
        await target.writeAsString('10');
      };
      final id = await playlist(tracks);
      await music.play(trackID: tracks[1].id, playlistID: id);
      await until((s) => s.error != null);
      expect(music.state.error, contains('Не найдено'));
      expect(music.state.loading, isFalse);
      expect(music.state.library.trackID, tracks[1].id);

      await music.play(trackID: tracks[0].id, playlistID: id);
      await until((s) => s.playing);
      output.complete.add(null);
      await until((s) => s.playing && s.library.trackID == tracks[2].id);
    },
  );

  test('Кэш вытесняет старые записи по лимиту', () async {
    final cache = OnlineAudio(Directory(p.join(root.path, 'Cache')), limit: 10)
      ..loader = (_, target, _) => target.writeAsString('12345');
    final tracks = [online('a'), online('b'), online('c')];
    for (var i = 0; i < 2; i++) {
      await cache.fetch(tracks[i]);
      await cache
          .file(tracks[i])
          .setLastModified(DateTime.now().subtract(Duration(hours: 5 - i)));
    }
    // Обращение обновляет давность: вытеснится b, а не a.
    await cache.fetch(tracks[0]);
    await cache.fetch(tracks[2]);
    expect(await cache.ready(tracks[0]), isTrue);
    expect(await cache.ready(tracks[1]), isFalse);
    expect(await cache.ready(tracks[2]), isTrue);
  });

  for (final (name, soundcloud, found) in [
    ('полная запись SoundCloud', 200, 'scsearch'),
    ('превью SoundCloud заменяется YouTube', 30, 'ytsearch'),
  ]) {
    test('Поиск: $name', () async {
      final worker = SearchProcess(
        soundcloud: [
          {
            'id': '100',
            'title': 'Песня',
            'uploader': 'Автор',
            'duration': soundcloud,
          },
        ],
        youtube: [
          {
            'id': 'abcdefghijk',
            'title': 'Автор - Песня',
            'uploader': 'Другой',
            'duration': 200,
          },
        ],
      );
      final importer = ImportCubit(
        music,
        FakeVkSession(root),
        toolFinder: (name) async => name,
      );
      final track = online('song', title: 'Песня', duration: 200);
      final target = File(p.join(root.path, 'target.m4a'));
      await importer.loadOnline(track, target, worker);
      expect(await target.readAsString(), '200.0');
      expect(worker.searches.last, startsWith(found));
      expect(importer.state.busy, isFalse);
      await importer.close();
    });
  }

  test('Поиск без совпадений сообщает о недоступности', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
    );
    await expectLater(
      importer.loadOnline(
        online('song', title: 'Песня'),
        File(p.join(root.path, 'target.m4a')),
        SearchProcess(),
      ),
      throwsA(isA<OnlineUnavailable>()),
    );
    await importer.close();
  });

  test('Сбой поиска SoundCloud не выдаётся за ненайденный трек', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
    );
    await expectLater(
      importer.loadOnline(
        online('song', title: 'Песня'),
        File(p.join(root.path, 'target.m4a')),
        SearchProcess(soundcloudError: StateError('Нужна полная сборка')),
      ),
      throwsA(isNot(isA<OnlineUnavailable>())),
    );
    await importer.close();
  });

  test('Ссылка Spotify добавляет онлайн-треки без загрузки', () async {
    final worker = SearchProcess();
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      toolFinder: (name) async => name,
      workerFactory: () => worker,
      spotifyPlaylistLoader: (_, _, _, _) async => [
        {
          'song_id': 'song',
          'name': 'Песня',
          'artist': 'Автор',
          'duration': 200,
          'list_name': 'Список',
        },
      ],
    );
    const url = 'https://open.spotify.com/playlist/1234567890123456789012';
    for (var i = 0; i < 2; i++) {
      await importer.remote(ImportProvider.spotify, url, online: true);
      expect(importer.state.error, isNull);
      expect(repository.library.tracks.single.online, isTrue);
      expect(repository.library.playlists.single.name, 'Список');
    }
    expect(worker.searches, isEmpty);
    await importer.close();
  });

  test('CSV создаёт плейлисты, повторный импорт не дублирует', () async {
    final csv = File(p.join(root.path, 'Любимые.csv'));
    await csv.writeAsString(
      '\uFEFFTrack URI,Track Name,Artist Name(s),Track Duration (ms),Playlist\r\n'
      'spotify:track:1234567890123456789012,"Песня, ""та самая""",Автор;Гость,185000,sad\r\n'
      'spotify:track:2234567890123456789012,Вторая,Автор,120000,\r\n'
      'spotify:track:1234567890123456789012,"Песня, ""та самая""",Автор;Гость,185000,\r\n'
      ',Без длительности,Автор,,\r\n',
    );
    final importer = ImportCubit(music, FakeVkSession(root));
    for (var i = 0; i < 2; i++) {
      await importer.importTrackList(csv.path);
      expect(importer.state.error, isNull);
      expect(importer.state.status, contains('Пропущено: 1'));
      final library = repository.library;
      expect(library.tracks, hasLength(2));
      expect(library.tracks.first.title, 'Песня, "та самая"');
      expect(library.tracks.first.artists, ['Автор', 'Гость']);
      expect(library.tracks.first.duration, 185);
      expect(
        {for (final p in library.playlists) p.name: p.trackIDs.length},
        {'sad': 1, 'Любимые': 2},
      );
    }
    await importer.close();
  });

  test('CSV без нужных колонок и с незакрытой кавычкой отклоняется', () {
    expect(() => parseTrackList('a,b\n1,2', 'x'), throwsFormatException);
    expect(() => parseCsv('"a'), throwsFormatException);
  });

  test('Архив и резервная копия сохраняют онлайн-треки', () async {
    final file = await File(p.join(root.path, 'local.wav')).writeAsString('10');
    final local = await repository.prepareFile(file.path, title: 'Файл');
    final track = online('a');
    await playlist([local, track]);

    final zip = p.join(root.path, 'export.zip');
    await repository.exportArchive(zip);
    final target = MusicRepository(
      Directory(p.join(root.path, 'Copy', 'Music')),
      audioFactory: FakeAudio.new,
    );
    await target.importArchive(zip);
    expect(target.library.playlists.single.trackIDs, [local.id, track.id]);
    expect(target.library.track(track.id)!.online, isTrue);
    await target.close();

    final backup = File(p.join(root.path, 'backup'));
    final key = List.filled(32, 1);
    await BackupFile.write(backup, repository.directory, {
      'library': repository.library.toJson(),
    }, key);
    final restored = await BackupFile.read(
      backup,
      Directory(p.join(root.path, 'Restored')),
      key,
    );
    expect(
      MusicLibrary.fromJson(restored['library'] as Map<String, dynamic>)
          .track(track.id)!
          .online,
      isTrue,
    );
  });
}
