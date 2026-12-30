import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/data/soundcloud_audio.dart';
import 'package:walone/features/music/data/web_library.dart';
import 'package:walone/features/music/presentation/online_sources.dart';
import 'package:walone/features/music/data/playlist_offer.dart';
import 'package:walone/features/music/data/track_search.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/domain/library_replica.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/domain/track_list.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';
import 'package:walone/features/music/presentation/music_storage.dart';
import 'package:walone/features/profile/data/backup_file.dart';

import 'media_fakes.dart';

MusicTrack online(String key, {String? title, double duration = 10}) =>
    MusicTrack.online(
      key: 'spotify:$key',
      title: title ?? key,
      artists: ['Автор'],
      duration: duration,
    );

class CountingRepository extends MusicRepository {
  CountingRepository(super.directory) : super(audioFactory: FakeAudio.new);
  int measured = 0;
  @override
  Future<({int cache, int saved})> usage() async {
    measured++;
    return (cache: 0, saved: 0);
  }
}

/// Отвечает на поиск, метаданные и загрузку без сети.
class SearchProcess extends MusicProcess {
  SearchProcess({
    this.soundcloud = const [],
    this.youtube = const [],
    this.soundcloudError,
    this.returnedID,
  });
  final String? returnedID;
  final Object? soundcloudError;
  final List<Map<String, dynamic>> soundcloud, youtube;
  final searches = <String>[];
  List<String>? render;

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
      render = arguments;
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
      return jsonEncode({
        ...[
          ...soundcloud,
          ...youtube,
        ].firstWhere((r) => target.contains(r['id'] as String)),
        'id': ?returnedID,
      });
    }
    await File(p.join(directory.path, 'source.m4a')).writeAsString('10');
    return '';
  }
}

/// Берёт записи из [SearchProcess], чтобы тесты не ходили в сеть.
class FakeSoundcloud extends SoundcloudAudio {
  @override
  Future<double> load(
    MusicTrack track,
    File target,
    MusicProcess worker, {
    String? own,
  }) async {
    final process = worker as SearchProcess;
    process.searches.add('scsearch');
    if (process.soundcloudError case final error?) throw error;
    final row = ownFirst(own, {
      'name': track.title,
      'artists': track.artists,
      'duration': track.duration,
    }, process.soundcloud).firstOrNull;
    if (row == null) throw OnlineUnavailable('записи нет');
    await target.writeAsString('${row['id']}');
    return (row['duration'] as num).toDouble();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusicRepository repository;
  late MusicCubit music;
  late FakeAudio output;
  Future<void> openLibrary() async {
    repository = MusicRepository(
      Directory(p.join(root.path, 'Music')),
      audioFactory: () => output = FakeAudio(),
    );
    music = MusicCubit(repository);
    await music.initialize();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-online-test-');
    await openLibrary();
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

  test('«Дальше» и предзагрузка обходят ненайденные треки', () async {
    final tracks = [
      online('a'),
      for (var i = 0; i < 4; i++) online('missing$i'),
      online('z'),
    ];
    final searched = <String>[];
    repository.online.loader = (track, target, _) async {
      searched.add(track.title);
      if (track.title.startsWith('missing')) {
        throw OnlineUnavailable('Не найдено');
      }
      await target.writeAsString('10');
    };
    final id = await playlist(tracks);
    await music.play(trackID: tracks.first.id, playlistID: id);
    await until((s) => s.playing);
    for (var i = 0; i < 100 && !searched.contains('z'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    // Готов ближайший доступный трек, хотя перед ним четыре ненайденных.
    await repository.online.fetch(tracks.last);
    expect(repository.online.missing.value, hasLength(4));
    await music.next();
    await until((s) => s.playing && s.library.trackID == tracks.last.id);
    expect(searched, hasLength(6));
  });

  test('Случайный порядок сразу готовит новый следующий трек', () async {
    final tracks = [for (var i = 0; i < 30; i++) online('t$i')];
    repository.online.loader = (_, target, _) => target.writeAsString('10');
    final id = await playlist(tracks);
    await music.play(trackID: tracks.first.id, playlistID: id);
    await until((s) => s.playing);
    for (var i = 0; i < 3; i++) {
      await music.configure(shuffle: i.isEven);
      final next = music.playbackQueue[1];
      for (
        var wait = 0;
        wait < 100 && !repository.online.cached.value.contains(next);
        wait++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(repository.online.cached.value, contains(next));
    }
  });

  test('«Дальше» через ненайденный трек не обрывает загрузку за ним', () async {
    final tracks = [online('a'), online('missing'), online('c')];
    final gate = Completer<void>();
    var started = 0;
    repository.online.loader = (track, target, worker) async {
      if (track.title == 'missing') throw OnlineUnavailable('Не найдено');
      if (track.title == 'c') {
        started++;
        await gate.future;
        worker.check();
      }
      await target.writeAsString('10');
    };
    final id = await playlist(tracks);
    await music.play(trackID: tracks[0].id, playlistID: id);
    await until((s) => s.playing);
    for (var i = 0; i < 200 && started == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await music.next();
    await until((s) => s.library.trackID == tracks[2].id);
    gate.complete();
    await until((s) => s.playing && s.library.trackID == tracks[2].id);
    expect(started, 1);

    // «Назад» проходит мимо ненайденного, а не возвращается к тому же треку.
    for (final shuffle in [false, true]) {
      await music.configure(shuffle: shuffle);
      if (shuffle) {
        await music.play(trackID: tracks[0].id, playlistID: id);
        await until((s) => s.playing);
        await music.next();
        await until((s) => s.playing && s.library.trackID == tracks[2].id);
      }
      await music.previous();
      await until((s) => s.playing);
      expect(music.state.library.trackID, tracks[0].id);
    }
  });

  test('Ключ скачанного трека важнее названия, запись без файла не в счёт', () {
    final found = MusicTrack.online(
      key: 'youtube:x',
      title: 'Песня',
      artists: ['Автор'],
      duration: 10,
    );
    final id = 'a' * 64;
    MusicTrack file(String id, {String? source, String title = 'Песня'}) =>
        MusicTrack(
          id: id,
          title: title,
          filename: '$id.m4a',
          duration: 10,
          sourceID: 'spotify:$id',
          sourceIDs: [?source],
          artists: ['Автор'],
        );
    final renamed = file(id, source: 'youtube:x', title: 'Моё имя');
    final similar = file('b' * 64);
    final library = MusicLibrary(tracks: [similar, renamed]);
    expect(TrackSearch.inLibrary(found, library), renamed);
    expect(TrackSearch.inLibrary(found, library, lost: {id}), similar);
    expect(
      TrackSearch.inLibrary(found, library, lost: {id, similar.id}),
      isNull,
    );
  });

  test('Слияние медиатек не сбрасывает порядок «Всех треков»', () async {
    await playlist([online('a'), online('b')]);
    await music.accept([online('c')], playlistID: allMusicID, onTop: true);
    final order = repository.library.tracks.map((t) => t.id).toList();
    final next = repository.versions.materialize(repository.library);
    expect(next.tracks.map((t) => t.id), order);
  });

  test(
    'Слитый дубль продолжает звучать, трек из Spotify не сливается',
    () async {
      final old = online('Песня (from Кино)');
      final twin = online('twin', title: 'Песня');
      final found = MusicTrack.online(
        key: 'youtube:x',
        title: 'Песня',
        artists: ['Автор'],
        duration: 10,
      );
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      final id = await playlist([old, found]);
      await music.play(trackID: found.id, playlistID: id);
      await until((s) => s.playing);
      expect(await music.replaceOnline(old.id, found), isTrue);
      expect(music.state.playing, isTrue);
      expect(music.state.library.trackID, old.id);
      await music.accept([twin], playlistID: id);
      expect(await music.replaceOnline(old.id, found), isTrue);
      expect(repository.library.playlist(id)!.trackIDs, [old.id, twin.id]);

      music.setImporting(true);
      expect(await music.replaceOnline(old.id, found), isFalse);
      expect(music.state.error, contains('окончания импорта'));
      music.setImporting(false);
    },
  );

  testWidgets('Размер музыки пересчитывается только при смене треков', (
    tester,
  ) async {
    final counted = CountingRepository(Directory(p.join(root.path, 'Count')));
    late MusicCubit cubit;
    await tester.runAsync(() async {
      cubit = MusicCubit(counted);
      await cubit.initialize();
      await cubit.accept([online('a')], playlistID: allMusicID);
    });
    await tester.pumpWidget(
      BlocProvider.value(
        value: cubit,
        child: const MaterialApp(home: Scaffold(body: MusicStorageSettings())),
      ),
    );
    await tester.pump();
    expect(counted.measured, 1);
    await tester.runAsync(() async {
      await cubit.configure(volume: 0.3);
      await cubit.seek(5);
    });
    await tester.pump();
    expect(counted.measured, 1);
    await tester.runAsync(
      () => cubit.accept([online('b')], playlistID: allMusicID),
    );
    await tester.pump();
    expect(counted.measured, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(cubit.close);
  });

  test('Приписка «from» и «feat.» не мешает найти запись', () {
    expect(searchTitle('Worth It (from Cyberpunk: Edgerunners 2)'), 'Worth It');
    expect(searchTitle('Enemy - From the series Arcane'), 'Enemy');
    expect(searchTitle('Тема - From "Spider-Man" - Live'), 'Тема - Live');
    expect(searchTitle('Песня [feat. Гость] (Remix)'), 'Песня (Remix)');
    expect(searchTitle('Letter from Home'), 'Letter from Home');
    expect(searchTitle('(from X)'), '(from X)');
    final song = {
      'name': 'Worth It (from Cyberpunk: Edgerunners 2)',
      'artists': ['Corbin'],
      'duration': 161,
    };
    Map<String, dynamic> row(String title) => {
      'title': title,
      'uploader': 'Corbin',
      'duration': 162,
    };
    expect(spotifyMatch(song, row('Worth It')), isTrue);
    expect(spotifyMatch(song, row('Worth It (Remix)')), isFalse);
  });

  test('Найденное встаёт наверх и остаётся там после перезапуска', () async {
    final tracks = [online('a'), online('b')];
    final id = await playlist(tracks);
    final added = online('c');
    await music.accept([added], playlistID: id, onTop: true);
    final order = [added.id, tracks[0].id, tracks[1].id];
    expect(repository.library.playlist(id)!.trackIDs, order);
    expect(repository.library.tracks.map((t) => t.id), order);
    final reopened = MusicRepository(repository.directory);
    await reopened.initialize();
    expect(reopened.library.tracks.map((t) => t.id), order);
    await reopened.close();
  });

  test('Другая запись сливается с дублем и сохраняет ключ Spotify', () async {
    final old = online('Worth It (from Cyberpunk)');
    final other = online('b');
    final found = MusicTrack.online(
      key: 'youtube:x',
      title: 'Worth It',
      artists: ['Corbin'],
      duration: 162,
    );
    final id = await playlist([old, other, found]);
    repository.online.loader = (track, target, _) =>
        target.writeAsString(track.id == found.id ? '162' : '1');
    await repository.online.fetch(old);
    await repository.online.fetch(found);
    await music.play(trackID: found.id, playlistID: id);
    await until((s) => s.playing);

    await music.replaceOnline(old.id, found);
    expect(music.state.error, isNull);
    final library = repository.library;
    expect(library.playlist(id)!.trackIDs, [old.id, other.id]);
    expect(library.tracks, hasLength(2));
    expect(library.track(old.id)!.title, 'Worth It');
    expect(library.track(old.id)!.artists, ['Corbin']);
    expect(library.track(old.id)!.sourceID, old.sourceID);
    expect(library.trackID, old.id);
    // Прежняя запись не подошла: звучит уже загруженная у найденного трека.
    expect(await repository.online.file(old).readAsString(), '162');
    expect(await repository.online.ready(found), isFalse);

    // Повторный импорт из Spotify не возвращает заменённый трек.
    await music.accept([old], playlistID: id);
    expect(repository.library.tracks, hasLength(2));
    expect(repository.library.track(old.id)!.title, 'Worth It');
  });

  MusicTrack catalog(String title) => MusicTrack.online(
    key: 'youtube:$title',
    title: title,
    artists: ['Автор'],
    duration: 10,
  );

  test('После замены записи каталога находятся и звучат независимо', () async {
    final a = catalog('A'), b = catalog('B');
    repository.online.loader = (track, target, _) =>
        target.writeAsString(track.title);
    final id = await playlist([a]);
    await repository.online.fetch(b);
    expect(await music.replaceOnline(a.id, b), isTrue);
    expect(repository.library.playlist(id)!.trackIDs, [b.id]);
    expect(TrackSearch.inLibrary(a, repository.library), isNull);
    expect(TrackSearch.inLibrary(b, repository.library)!.id, b.id);
    for (final track in [a, b]) {
      await repository.online.fetch(track);
      expect(await repository.online.file(track).readAsString(), track.title);
    }
  });

  test('Выбранная запись встаёт на место прежней в каждом списке', () async {
    for (final a in [catalog('A'), online('A')]) {
      final b = catalog('B'), c = online('c');
      final both = await playlist([b, c, a]);
      final before = await playlist([a, c, b]);
      final only = await playlist([c, b]);
      expect(await music.replaceOnline(a.id, b), isTrue);
      final result = a.sourceID!.contains('spotify') ? a.id : b.id;
      final library = repository.library;
      expect(library.playlist(both)!.trackIDs, [c.id, result]);
      expect(library.playlist(before)!.trackIDs, [result, c.id]);
      expect(library.playlist(only)!.trackIDs, [c.id, result]);
      await music.removeTracks({for (final t in library.tracks) t.id});
    }
  });

  group('Замена с другого устройства', () {
    Future<void> sync(MusicTrack old) => music.applyLibrary(
      repository.versions.changed(
        repository.library,
        repository.library.copyWith(
          tracks: [
            for (final track in repository.library.tracks)
              track.id == old.id ? online('a', title: 'Новая') : track,
          ],
        ),
        replaced: {old.id},
      ),
      const {},
      const {},
      () {},
    );

    test('сбрасывает отметку о ненайденной записи', () async {
      final old = online('a');
      await playlist([old]);
      repository.online.loader = (_, _, _) async =>
          throw OnlineUnavailable('Не найдено');
      await expectLater(repository.online.fetch(old), throwsStateError);
      expect(repository.online.missing.value, contains(old.id));
      await sync(old);
      expect(repository.library.track(old.id)!.title, 'Новая');
      expect(repository.online.missing.value, isEmpty);
    });

    test('не даёт скачанному прежнему звуку занять место новой', () async {
      final old = online('a');
      await playlist([old]);
      final gate = Completer<void>();
      final asked = Completer<void>();
      repository.online.loader = (_, target, _) async {
        asked.complete();
        await gate.future;
        await target.writeAsString('10');
      };
      final download = music.downloadOnline(old);
      final failed = expectLater(download, throwsStateError);
      await asked.future;
      await sync(old);
      gate.complete();
      await failed;
      final track = repository.library.tracks.single;
      expect(track.online, isTrue);
      expect(track.title, 'Новая');
    });

    test('после перезапуска начинается с нуля и молчит', () async {
      final old = online('a');
      final id = await playlist([old]);
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      await music.play(trackID: old.id, playlistID: id);
      await until((s) => s.playing);
      await music.seek(5);
      await music.close();
      await openLibrary();
      expect(music.state.position, 5);
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      await sync(old);
      expect(music.state.playing, isFalse);
      expect(music.state.position, 0);
      expect(repository.library.position, 0);
      await music.play();
      await until((s) => s.playing);
      expect(music.state.position, lessThan(1));
    });

    test('не касается звука, если изменилось только название', () async {
      final old = catalog('a');
      final id = await playlist([old]);
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      await music.play(trackID: old.id, playlistID: id);
      await until((s) => s.playing);
      await music.seek(5);
      repository.online.loader = (_, _, _) async => throw StateError('offline');
      final library = repository.library;
      await music.applyLibrary(
        repository.versions.changed(
          library,
          library.copyWith(
            tracks: [library.tracks.single.copyWith(title: 'A')],
          ),
        ),
        const {},
        const {},
        () {},
      );
      expect(repository.library.track(old.id)!.title, 'A');
      expect(music.state.error, isNull);
      expect(music.state.playing, isTrue);
      expect(music.state.position, 5);
      expect(await repository.online.file(old).exists(), isTrue);
    });

    test('с теми же названием и длительностью сбрасывает звук', () async {
      final old = online('a');
      await playlist([old]);
      final other = MusicCubit(
        MusicRepository(
          Directory(p.join(root.path, 'Same', 'Music')),
          audioFactory: FakeAudio.new,
        ),
      );
      await other.initialize();
      await other.applyLibrary(repository.versions, const {}, const {}, () {});
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      await repository.online.fetch(old);
      expect(await repository.online.file(old).exists(), isTrue);
      final found = MusicTrack.online(
        key: 'youtube:same',
        title: old.title,
        artists: old.artists,
        duration: old.duration,
      );
      expect(await other.replaceOnline(old.id, found), isTrue);
      await music.applyLibrary(
        other.repository.versions,
        const {},
        const {},
        () {},
      );
      expect(await repository.online.file(old).exists(), isFalse);
      await other.close();
    });

    test('не путается с независимым импортом той же песни', () async {
      final old = online('a');
      final other = MusicCubit(
        MusicRepository(
          Directory(p.join(root.path, 'Twin', 'Music')),
          audioFactory: FakeAudio.new,
        ),
      );
      await other.initialize();
      await other.accept([old.copyWith(title: 'Своё')], newPlaylistName: 'A');
      await playlist([old]);
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      await repository.online.fetch(old);
      for (final (from, to) in [(other, music), (music, other)]) {
        await to.applyLibrary(
          from.repository.versions,
          const {},
          const {},
          () {},
        );
      }
      expect(await repository.online.file(old).exists(), isTrue);
      await other.close();
    });

    test('не возвращает прежнюю запись в плейлист', () async {
      final a = catalog('A'), b = catalog('B');
      final first = await playlist([a]);
      expect(await music.replaceOnline(a.id, b), isTrue);
      final second = await playlist([a]);
      final other = MusicCubit(
        MusicRepository(
          Directory(p.join(root.path, 'Other')),
          audioFactory: FakeAudio.new,
        ),
      );
      await other.initialize();
      await other.applyLibrary(repository.versions, const {}, const {}, () {});
      final library = other.repository.library;
      expect(library.playlist(first)!.trackIDs, [b.id]);
      expect(library.playlist(second)!.trackIDs, [a.id]);
      await other.close();
    });

    for (final failed in [false, true]) {
      test('не принимает запоздавший ${failed ? 'отказ' : 'звук'}', () async {
        final old = online('a');
        final id = await playlist([old]);
        final slow = Completer<void>();
        final started = Completer<void>();
        repository.online.loader = (track, target, _) async {
          if (track.title == 'a') {
            started.complete();
            await slow.future;
            if (failed) throw OnlineUnavailable('Не найдено');
          }
          await target.writeAsString(track.title);
        };
        await music.play(trackID: old.id, playlistID: id);
        await started.future;
        final late = repository.online.fetch(old);
        await sync(old);
        slow.complete();
        await expectLater(late, throwsA(isA<ImportCancelled>()));
        // Плеер ждал прежнюю запись и сам берёт новую.
        await until((s) => s.playing);
        final track = repository.library.track(old.id)!;
        expect(output.source, repository.online.file(track).path);
        expect(await repository.online.file(track).readAsString(), 'Новая');
        expect(repository.online.missing.value, isEmpty);
      });
    }
  });

  testWidgets('Прыжок по списку не строит строки по пути', (tester) async {
    final tracks = [for (var i = 0; i < 1200; i++) online('t$i')];
    await tester.runAsync(() => playlist(tracks));
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('desktop_drop'),
      (_) async => null,
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: music),
          BlocProvider.value(value: importer),
        ],
        child: const MaterialApp(home: MusicPage()),
      ),
    );
    await tester.pumpAndSettle();
    var built = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is MusicTrackTile) built++;
    };
    final scroll = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final end = scroll.position.maxScrollExtent;
    scroll.jumpTo(end);
    await tester.pump();
    debugOnRebuildDirtyWidget = previous;
    expect(find.text('t1199'), findsOneWidget);
    expect(built, inInclusiveRange(1, 60));
    expect(scroll.position.maxScrollExtent, end);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(importer.close);
  });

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
    expect(cache.cached.value, {tracks[0].id, tracks[2].id});
    final reopened = OnlineAudio(cache.directory);
    await reopened.prune();
    expect(reopened.cached.value, cache.cached.value);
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
        soundcloud: FakeSoundcloud(),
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

  test('Источники перебираются по порядку, выключенные пропускаются', () async {
    final asked = <String>[];
    final vkRows = [
      for (final (id, title) in [('1_1', 'Песня'), ('1_2', 'Песня')])
        {
          'id': id,
          'title': title,
          'artist': 'Автор',
          'duration': 200,
          'url': 'https://example.com/$id.mp3',
        },
    ];
    final importer =
        ImportCubit(
            music,
            FakeVkSession(root),
            soundcloud: FakeSoundcloud(),
            toolFinder: (name) async => name,
          )
          ..vkSearch = (query, _) async {
            asked.add(query);
            return vkRows;
          };
    final cache = repository.online;
    SearchProcess process() => SearchProcess(
      soundcloud: [
        {'id': '100', 'title': 'Песня', 'uploader': 'Автор', 'duration': 200},
      ],
    );
    final target = File(p.join(root.path, 'target.m4a'));
    final song = online('song', title: 'Песня', duration: 200);

    await cache.setSources(
      order: [AudioSource.vk, AudioSource.youtube, AudioSource.soundcloud],
    );
    var worker = process();
    await importer.loadOnline(song, target, worker);
    expect(asked, ['Автор Песня']);
    expect(worker.searches, isEmpty);

    expect(foundTrack('vk', vkRows.last)!.sourceID, 'online:vk:1_2');

    await cache.setSources(off: {AudioSource.vk, AudioSource.youtube});
    worker = process();
    await importer.loadOnline(song, target, worker);
    expect(asked, hasLength(1));
    expect(worker.searches.single, startsWith('scsearch'));

    // Причина названа для каждого источника.
    await cache.setSources(off: {AudioSource.youtube});
    importer.vkSearch = (_, _) => throw const LoginRequired('VK');
    await expectLater(
      importer.loadOnline(song, target, SearchProcess()),
      throwsA(
        isA<OnlineUnavailable>().having(
          (e) => e.message,
          'message',
          contains('VK — нужен вход, SoundCloud — записи нет'),
        ),
      ),
    );

    // Лимит кэша и источники лежат в одном файле и не затирают друг друга.
    await cache.setSources(browser: () => 'firefox');
    await cache.setLimit(5);
    final reopened = OnlineAudio(cache.directory);
    await reopened.loadSettings();
    expect(reopened.limit, 5);
    expect(reopened.order, cache.order);
    expect(reopened.order.first, AudioSource.vk);
    expect(reopened.off, {AudioSource.youtube});
    expect(reopened.browser, 'firefox');
    await cache.setSources(browser: () => null);
    await reopened.loadSettings();
    expect(reopened.browser, isNull);
    await importer.close();
  });

  testWidgets('Карточка источников меняет порядок и не выключает последний', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: music,
          child: const Scaffold(
            body: SingleChildScrollView(child: OnlineSourcesSettings()),
          ),
        ),
      ),
    );
    final cache = repository.online;
    Future<void> act(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pumpAndSettle();
      }
    }

    await act(find.byTooltip('VK: искать раньше'));
    expect(cache.order.first, AudioSource.vk);
    await act(find.byType(Switch).at(0));
    await act(find.byType(Switch).at(1));
    expect(cache.off, {AudioSource.vk, AudioSource.soundcloud});
    expect(tester.widget<Switch>(find.byType(Switch).at(2)).onChanged, isNull);
    expect(find.text('Вход в YouTube'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('Поиск без совпадений сообщает о недоступности', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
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
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => name,
    );
    await expectLater(
      importer.loadOnline(
        online('song', title: 'Песня'),
        File(p.join(root.path, 'target.m4a')),
        SearchProcess(soundcloudError: ImportTemporaryFailure('Нет связи')),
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
      soundcloud: FakeSoundcloud(),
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

  test('Синхронизация ждёт, пока пользователь добавляет файлы', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
    );
    music.setImporting(true);
    final added = importer.addSynced(
      [
        {
          'song_id': 'x',
          'name': 'Песня',
          'artists': ['Автор'],
          'duration': 200,
        },
      ],
      service: 'Spotify',
      playlistID: 'online:x',
      name: 'Список',
      onTop: false,
      check: () {},
    );
    await pumpEventQueue();
    music.setImporting(false);
    expect(await added, 1);
    await importer.close();
  });

  test('Плейлист Spotify онлайн читается без программ компьютера', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => throw StateError('На телефоне нет $name'),
      spotifyPlaylistLoader: (_, _, limit, _) async {
        expect(limit, 0);
        return [
          {
            'song_id': 'song',
            'name': 'Песня',
            'artist': 'Автор',
            'duration': 200,
            'list_name': 'Список',
          },
        ];
      },
    );
    const url = 'https://open.spotify.com/playlist/1234567890123456789012';
    await importer.remote(ImportProvider.spotify, url, limit: 0, online: true);
    expect(importer.state.error, isNull);
    expect(repository.library.tracks.single.online, isTrue);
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
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
    );
    for (var i = 0; i < 2; i++) {
      await importer.importTrackList(csv.path);
      expect(importer.state.error, isNull);
      expect(importer.state.status, contains('Пропущено: 1'));
      expect(
        importer.state.status,
        contains('Новых онлайн-треков: ${i == 0 ? 2 : 0}'),
      );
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

  test('Скачивание заменяет онлайн-трек файлом на его месте', () async {
    final tracks = [
      online('a'),
      online('b', title: 'Моё название'),
      online('c'),
    ];
    repository.online.loader = (track, target, _) => target.writeAsString(
      '${10 + tracks.indexWhere((t) => t.id == track.id)}',
    );
    final id = await playlist(tracks);
    await music.play(trackID: tracks[1].id, playlistID: id);
    await until((s) => s.playing);
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => throw StateError('Сеть не нужна'),
    );
    // b уже в кэше, поэтому поиск и инструменты не нужны.
    await importer.downloadOnline({tracks[1].id});
    expect(importer.state.error, isNull);
    final library = repository.library;
    final saved = library.tracks[1];
    expect(saved.online, isFalse);
    expect(saved.title, 'Моё название');
    expect(saved.sourceID, 'spotify:b');
    expect(await File(repository.pathFor(saved)).exists(), isTrue);
    expect(library.playlist(id)!.trackIDs, [
      tracks[0].id,
      saved.id,
      tracks[2].id,
    ]);
    expect(library.trackID, saved.id);
    expect(music.state.playing, isTrue);
    await importer.close();
  });

  test('Два быстрых нажатия на сердечко заводят один плейлист', () async {
    final track = online('a');
    await music.accept([track], playlistID: allMusicID);
    final before = repository.library.playlists.length;
    await Future.wait([
      for (var i = 0; i < 2; i++)
        music.toggleLike(track.id, name: likedPlaylistName),
    ]);
    expect(repository.library.playlists, hasLength(before + 1));
    expect(repository.library.liked!.trackIDs, isEmpty);
  });

  test('Скачивание не повторяется и не затирает выбранную запись', () async {
    final track = online('a');
    final gate = Completer<void>();
    var loads = 0;
    repository.online.loader = (_, target, _) async {
      loads++;
      await gate.future;
      await target.writeAsString('10');
    };
    await music.accept([track], playlistID: allMusicID);
    final first = music.downloadOnline(track);
    final second = music.downloadOnline(track);
    expect(await music.replaceOnline(track.id, online('b')), isFalse);
    gate.complete();
    await Future.wait([first, second]);
    expect(loads, 1);
    expect(repository.library.tracks.single.online, isFalse);
  });

  test('Скачанный во время поиска трек начинает играть из файла', () async {
    final track = online('a');
    final gate = Completer<void>();
    repository.online.loader = (_, _, _) => gate.future;
    final id = await playlist([track]);
    await music.play(trackID: track.id, playlistID: id);
    final file = await File(p.join(root.path, 'a.m4a')).writeAsString('10');
    final saved = await repository.prepareFile(
      file.path,
      sourceID: 'spotify:a',
    );
    await music.accept([saved], playlistID: allMusicID);
    expect(repository.library.tracks.single.id, saved.id);
    // Файл играет сразу, хотя поиск ещё не ответил.
    expect(music.state.playing, isTrue);
    expect(output.source, repository.pathFor(saved));
    gate.completeError(OnlineUnavailable('Не найдено'));
    await pumpEventQueue();
    expect(music.state.playing, isTrue);
    expect(music.state.error, isNull);
  });

  test('Файл не начинает играть, если поиск поставили на паузу', () async {
    final track = online('a');
    final gate = Completer<void>();
    repository.online.loader = (_, _, _) => gate.future;
    final id = await playlist([track]);
    await music.play(trackID: track.id, playlistID: id);
    await music.pause();
    final file = await File(p.join(root.path, 'a.m4a')).writeAsString('10');
    await music.accept([
      await repository.prepareFile(file.path, sourceID: 'spotify:a'),
    ], playlistID: allMusicID);
    gate.complete();
    await pumpEventQueue();
    expect(music.state.playing, isFalse);
    expect(music.state.loading, isFalse);
  });

  const spotifyID = 'aaaaaaaaaaaaaaaaaaaaaa';
  Future<ImportCubit> importCsv() async {
    final csv = File(p.join(root.path, 'Из Spotify.csv'));
    await csv.writeAsString(
      'Track URI,Track Name,Artist Name(s),Track Duration (ms)\n'
      'spotify:track:$spotifyID,Песня,Автор,10000\n',
    );
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => throw StateError('Сеть не нужна'),
    );
    await importer.importTrackList(csv.path);
    expect(importer.state.error, isNull);
    return importer;
  }

  test('CSV не меняет онлайн-трек на запись без файла', () async {
    final track = online(spotifyID, title: 'Песня');
    final lost = MusicTrack(
      id: 'f' * 64,
      title: 'Песня',
      filename: '${'f' * 64}.m4a',
      duration: 10,
      sourceID: 'spotify:$spotifyID',
      artists: ['Автор'],
    );
    final id = await playlist([track]);
    await music.accept([lost], playlistID: allMusicID);
    expect(repository.library.playlist(id)!.trackIDs, [track.id]);
    final importer = await importCsv();
    final library = repository.library;
    expect(library.playlist(id)!.trackIDs, [track.id]);
    expect(library.playlists.last.trackIDs, [track.id]);
    expect(library.track(track.id)!.online, isTrue);
    await importer.close();
  });

  test('CSV после скачивания в уже добавленный файл не даёт дубля', () async {
    final file = await File(p.join(root.path, 'my.m4a')).writeAsString('10');
    final own = await repository.prepareFile(file.path);
    await music.accept([own], playlistID: allMusicID);
    final importer = await importCsv();
    final track = repository.library.tracks.singleWhere((t) => t.online);
    repository.online.loader = (_, target, _) => target.writeAsString('10');
    await repository.online.fetch(track);
    await importer.downloadOnline({track.id});
    expect(importer.state.error, isNull);
    await importer.close();
    await (await importCsv()).close();
    final library = repository.library;
    expect(library.tracks.single.id, own.id);
    expect(library.tracks.single.title, own.title);
    expect(library.tracks.single.sourceID, 'spotify:$spotifyID');
    expect(library.playlists.single.trackIDs, [own.id]);
  });

  for (final source in ['soundcloud:123', 'spotify:bbbbbbbbbbbbbbbbbbbbbb']) {
    test('CSV после перезапуска узнаёт файл из $source', () async {
      final file = await File(p.join(root.path, 'my.m4a')).writeAsString('10');
      final own = await repository.prepareFile(file.path, sourceID: source);
      await music.accept([own], playlistID: allMusicID);
      final importer = await importCsv();
      final track = repository.library.tracks.singleWhere((t) => t.online);
      repository.online.loader = (_, target, _) => target.writeAsString('10');
      await repository.online.fetch(track);
      await importer.downloadOnline({track.id});
      expect(importer.state.error, isNull);
      await importer.close();
      expect(repository.library.playlists.single.trackIDs, [own.id]);

      await music.close();
      await openLibrary();
      await (await importCsv()).close();
      final library = repository.library;
      expect(library.playlists.single.trackIDs, [own.id]);
      expect(library.tracks.single.sourceID, source);
      expect(library.tracks.single.title, own.title);
      final keys = [source, 'spotify:$spotifyID'];
      expect(library.tracks.single.sourceIDs, keys);
      expect(repository.versions.track(own.id).sourceIDs, keys);
      expect(
        PlaylistOffer.publicTrack(library.tracks.single).sourceIDs,
        isEmpty,
      );
    });
  }

  for (final sameFile in [true, false]) {
    test(
      'Скачивание из подборки исполнителя: файл ${sameFile ? 'без него' : 'новый'}',
      () async {
        if (sameFile) {
          final file = await File(p.join(root.path, 'my.m4a'))
              .writeAsString('10');
          await music.accept([
            await repository.prepareFile(file.path),
          ], playlistID: allMusicID);
        }
        final importer = await importCsv();
        final track = repository.library.tracks.singleWhere((t) => t.online);
        final artist = artistMusicID('Автор');
        repository.online.loader = (_, target, _) => target.writeAsString('10');
        await music.select(artist);
        await music.play(trackID: track.id, playlistID: artist);
        await until((s) => s.playing);
        await importer.downloadOnline({track.id});
        expect(importer.state.error, isNull);
        final library = repository.library;
        expect(library.tracks.single.online, isFalse);
        expect(library.trackID, library.tracks.single.id);
        // Файл без исполнителя в подборку не входит, она исчезает.
        final view = sameFile ? allMusicID : artist;
        expect(library.playingID, view);
        expect(library.selectedID, view);
        expect(music.state.playing, isTrue);
        final reopened = MusicRepository(repository.directory);
        await reopened.initialize();
        expect(reopened.library.trackID, library.trackID);
        await reopened.close();
        await importer.close();
      },
    );
  }

  for (final found in [true, false]) {
    test(
      'Импорт Spotify загружает запись без файла: ${found ? 'нашлась' : 'не нашлась'}',
      () async {
        final lost = MusicTrack(
          id: 'f' * 64,
          title: 'Песня',
          filename: '${'f' * 64}.m4a',
          duration: 10,
          sourceID: 'spotify:$spotifyID',
          artists: ['Автор'],
        );
        await music.accept([lost], playlistID: allMusicID);
        final worker = SearchProcess(
          soundcloud: [
            if (found)
              {
                'id': '100',
                'title': 'Песня',
                'uploader': 'Автор',
                'duration': 10,
              },
          ],
        );
        final importer = ImportCubit(
          music,
          FakeVkSession(root),
          soundcloud: FakeSoundcloud(),
          toolFinder: (name) async => name,
          workerFactory: () => worker,
          spotifyPlaylistLoader: (_, _, _, _) async => [
            {
              'song_id': spotifyID,
              'name': 'Песня',
              'artist': 'Автор',
              'duration': 10,
              'list_name': 'Список',
            },
          ],
        );
        await importer.remote(
          ImportProvider.spotify,
          'https://open.spotify.com/playlist/1234567890123456789012',
        );
        expect(worker.searches, isNotEmpty);
        final library = repository.library;
        if (found) {
          expect(importer.state.error, isNull);
          expect(importer.state.status, contains('добавлено 1'));
          final id = library.playlists.single.trackIDs.single;
          final saved = library.track(id)!;
          expect(await File(repository.pathFor(saved)).exists(), isTrue);
          expect(saved.sourceID, 'spotify:$spotifyID');
        } else {
          expect(importer.state.error, isNotNull);
          expect(library.playlists, isEmpty);
          expect(library.tracks.single.id, lost.id);
        }
        await importer.close();
      },
    );
  }

  test('Выбранная вручную запись переживает кэш и перезапуск', () async {
    final row = {
      'id': '1_2',
      // Скобки со словом live не проходят обычную сверку версии.
      'title': 'Песня (with Live Band)',
      'artist': 'Автор',
      'duration': 200,
      'url': 'https://example.com/1_2.mp3',
    };
    final other = {...row, 'id': '1_1', 'title': 'Песня', 'duration': 201};
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => name,
    );
    importer.vkSearch = (_, _) async => [other, row];
    importer.vkPlayerPort = () => 32124;
    final old = online('old', title: 'Песня', duration: 201);
    await playlist([old]);
    final worker = SearchProcess(
      soundcloud: [
        {'id': '100', 'title': 'Песня', 'uploader': 'Автор', 'duration': 201},
      ],
    );
    expect(await music.replaceOnline(old.id, foundTrack('vk', row)!), isTrue);
    final track = repository.library.track(old.id)!;
    final target = File(p.join(root.path, 'target.m4a'));
    // SoundCloud стоит раньше, но пользователь выбрал запись VK.
    await importer.loadOnline(track, target, worker);
    expect(worker.searches, isEmpty);
    expect(await target.readAsString(), '200.0');
    expect(
      worker.render,
      containsAllInOrder(['-http_proxy', 'http://127.0.0.1:32124', '-i']),
    );

    final reopened = OnlineAudio(repository.online.directory);
    await reopened.loadSettings();
    expect(reopened.ownID(track, AudioSource.vk), '1_2');

    // Другое устройство заменило запись: прежний выбор больше не действует.
    await repository.online.reset(track);
    expect(repository.online.ownID(track, AudioSource.vk), isNull);
    await importer.loadOnline(track, target, worker);
    expect(worker.searches, ['scsearch']);
    await importer.close();
  });

  test('Лимит VK не помечает трек ненайденным', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => name,
    )..vkSearch = (_, _) => throw ImportTemporaryFailure('VK просит подождать');
    await expectLater(
      importer.loadOnline(
        online('song', title: 'Песня'),
        File(p.join(root.path, 'target.m4a')),
        SearchProcess(),
      ),
      throwsA(isA<ImportTemporaryFailure>()),
    );
    await importer.close();
  });

  test('Подменённый ответ с чужим ID не загружается', () async {
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
      toolFinder: (name) async => name,
    );
    final target = File(p.join(root.path, 'result.m4a'));
    await expectLater(
      importer.loadOnline(
        online('a', title: 'Песня'),
        target,
        SearchProcess(
          returnedID: 'zzzzzzzzzzz',
          youtube: [
            {
              'id': 'abcdefghijk',
              'title': 'Автор - Песня',
              'uploader': 'Другой',
              'duration': 10,
            },
          ],
        ),
      ),
      throwsA(isA<OnlineUnavailable>()),
    );
    expect(await target.exists(), isFalse);
    await importer.close();
  });

  test('Последний ненайденный трек очереди показывает причину', () async {
    final tracks = [online('a'), online('missing')];
    repository.online.loader = (track, target, _) async {
      if (track.title == 'missing') throw OnlineUnavailable('Не найдено');
      await target.writeAsString('10');
    };
    final id = await playlist(tracks);
    await music.play(trackID: tracks.first.id, playlistID: id);
    await until((s) => s.playing);
    output.complete.add(null);
    await until((s) => s.error != null);
    expect(music.state.error, contains('Не найдено'));
    expect(music.state.active, isFalse);
  });

  test('Длинное имя CSV не ломает обмен медиатекой', () async {
    final csv = File(p.join(root.path, '${'歌' * 60}.csv'));
    await csv.writeAsString(
      'Track Name,Artist Name(s),Track Duration (ms)\nПесня,Автор,1000\n',
    );
    final importer = ImportCubit(
      music,
      FakeVkSession(root),
      soundcloud: FakeSoundcloud(),
    );
    await importer.importTrackList(csv.path);
    expect(importer.state.error, isNull);
    final json = jsonDecode(jsonEncode(repository.versions.toJson()));
    LibraryVersions.fromJson(json as Map<String, dynamic>);
    await importer.close();
  });

  testWidgets('Меню трека на компьютере отмечает плейлисты', (tester) async {
    final track = online('a');
    late String id;
    await tester.runAsync(() async {
      id = await playlist([track]);
      await music.savePlaylist('Второй');
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: BlocProvider.value(
            value: music,
            child: MusicTrackTile(
              track: track,
              playlist: repository.library.playlist(id)!,
              index: 0,
              state: music.state,
            ),
          ),
        ),
      ),
    );
    bool within(String name) => repository.library.playlists.any(
      (p) => p.name == name && p.trackIDs.contains(track.id),
    );
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    Future<void> open() async {
      await tester.tap(find.byTooltip('Действия с треком'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Добавить в плейлист…'));
      await tester.pumpAndSettle();
    }

    await open();
    await tester.tap(find.text('Второй'));
    await until(() => within('Второй'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Второй'));
    await until(() => !within('Второй'));
    await tester.tap(find.text('Готово'));
    await tester.pumpAndSettle();
    await open();
    await tester.tap(find.text('Новый'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Третий');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await until(() => within('Третий'));
    await tester.pumpAndSettle();
    // Очередь начата в тестовом времени: до закрытия её надо дождаться.
    var idle = false;
    await tester.runAsync(() async {
      unawaited(music.pause().then((_) => idle = true));
    });
    await until(() => idle);
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 30)));

  testWidgets('Метка трека меняется, когда он попадает в кэш', (tester) async {
    final track = online('a');
    late String id;
    await tester.runAsync(() async => id = await playlist([track]));
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: BlocProvider.value(
            value: music,
            child: MusicTrackTile(
              track: track,
              playlist: repository.library.playlist(id)!,
              index: 0,
              state: music.state,
            ),
          ),
        ),
      ),
    );
    // У обычного онлайн-трека значка нет.
    expect(find.byIcon(Icons.cloud_queue), findsNothing);
    expect(find.byIcon(Icons.cloud_done_outlined), findsNothing);
    repository.online.loader = (_, target, _) => target.writeAsString('10');
    await tester.runAsync(() => repository.online.fetch(track));
    await tester.pump();
    expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    await tester.tap(find.byTooltip('Действия с треком'));
    await tester.pumpAndSettle();
    expect(find.text('Скачать'), findsOneWidget);
    expect(find.text('Разделить на треки…'), findsNothing);

    await tester.tap(find.text('Удалить из медиатеки'));
    await tester.pumpAndSettle();
    expect(find.textContaining('восстановить его из корзины нельзя'), findsOne);
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(repository.library.tracks, hasLength(1));
    await tester.tap(find.byTooltip('Действия с треком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить из медиатеки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    // Пауза встаёт в очередь за удалением и отмечает его полное завершение.
    var idle = false;
    // Из реальной зоны: иначе tearDown ждал бы очередь в тестовом времени.
    await tester.runAsync(() async {
      unawaited(music.pause().then((_) => idle = true));
    });
    for (var i = 0; i < 200 && !idle; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(idle, isTrue);
    expect(repository.library.playlist(id)!.trackIDs, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('Лимит кэша сохраняется, скачанные треки он не трогает', () async {
    final tracks = [online('a'), online('b')];
    repository.online.loader = (_, target, _) => target.writeAsString('10');
    final file = await File(p.join(root.path, 'my.m4a')).writeAsString('1234');
    await music.accept([
      await repository.prepareFile(file.path),
    ], playlistID: allMusicID);
    for (final track in tracks) {
      await repository.online.fetch(track);
    }
    expect(await repository.usage(), (cache: 4, saved: 4));
    await repository.online.setLimit(2);
    expect(await repository.usage(), (cache: 2, saved: 4));
    final reopened = OnlineAudio(repository.online.directory);
    await reopened.loadSettings();
    expect(reopened.limit, 2);
  });

  test('Получатель плейлиста сохраняет онлайн-трек, подделка отклоняется', () {
    final track = online('a');
    expect(PlaylistOffer.publicTrack(track).online, isTrue);
    expect(
      () => MusicTrack.fromJson({...track.toJson(), 'sourceID': 'online:x'}),
      throwsFormatException,
    );
    expect(
      () => MusicTrack.fromJson({
        ...track.toJson(),
        'additionalSourceIDs': ['soundcloud:123'],
      }),
      throwsFormatException,
    );
  });

  test('Архив и резервная копия сохраняют онлайн-треки', () async {
    final file = await File(p.join(root.path, 'local.wav')).writeAsString('10');
    final local = (await repository.prepareFile(
      file.path,
      title: 'Файл',
    )).withSources(['soundcloud:123', 'spotify:$spotifyID']);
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
    expect(target.library.track(local.id)!.sourceIDs, local.sourceIDs);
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
    final library = MusicLibrary.fromJson(
      restored['library'] as Map<String, dynamic>,
    );
    expect(library.track(track.id)!.online, isTrue);
    expect(library.track(local.id)!.sourceIDs, local.sourceIDs);
  });
}
