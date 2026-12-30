import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/data/source_chain.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/offline_bar.dart';

import 'media_fakes.dart';

MusicTrack online(String key) => MusicTrack.online(
  key: 'spotify:$key',
  title: key,
  artists: ['Автор'],
  duration: 10,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusicRepository repository;
  late MusicCubit music;
  final tracks = [
    for (final key in ['a', 'b', 'c', 'd']) online(key),
  ];

  Future<void> open() async {
    repository = MusicRepository(
      Directory(p.join(root.path, 'Music')),
      audioFactory: FakeAudio.new,
    );
    music = MusicCubit(repository);
    await music.initialize();
    repository.online.loader = (track, target, _) =>
        target.writeAsString('1${tracks.indexWhere((t) => t.id == track.id)}');
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-offline-');
    await open();
  });
  tearDown(() async {
    await music.close();
    await root.delete(recursive: true);
  });

  Future<String> playlist() async {
    await music.accept(tracks, playlistID: allMusicID);
    await music.savePlaylist('Дорога');
    final id = repository.library.playlists.single.id;
    await music.addToPlaylist({for (final t in tracks) t.id}, id);
    return id;
  }

  test('Очередь берёт только то, что есть на устройстве', () async {
    final id = await playlist();
    await repository.online.fetch(tracks[1]);
    await repository.online.fetch(tracks[3]);
    await music.setOffline(true);
    final library = repository.library;
    expect(music.visible(library.tracksIn(id)).map((t) => t.title), ['b', 'd']);
    await music.play(trackID: tracks[1].id, playlistID: id);
    expect(music.playbackQueue, [tracks[1].id, tracks[3].id]);
    await music.next();
    expect(repository.library.trackID, tracks[3].id);
    await music.previous();
    expect(repository.library.trackID, tracks[1].id);
    await music.setOffline(false);
    expect(music.playbackQueue, hasLength(3));
  });

  test('Недоступный текущий трек уступает место скачанному', () async {
    final id = await playlist();
    await repository.online.fetch(tracks[2]);
    await repository.commit(
      repository.library.copyWith(trackID: tracks[0].id, playingID: id),
    );
    await music.setOffline(true);
    await music.play();
    expect(repository.library.trackID, tracks[2].id);
    expect(repository.library.playingID, id);
    expect(music.state.playing, isTrue);
  });

  test('Режим сохраняется, потерянный файл в нём не виден', () async {
    final id = await playlist();
    await music.downloadAll(repository.library.tracksIn(id).take(2).toList());
    final lost = repository.library.tracksIn(id).first;
    await File(repository.pathFor(lost)).delete();
    await music.setOffline(true);
    await music.close();
    await open();
    expect(music.offline.value, isTrue);
    expect(music.visible(repository.library.tracksIn(id)).map((t) => t.title), [
      'b',
    ]);
  });

  test('Обрыв связи останавливает загрузку, повтор её продолжает', () async {
    final id = await playlist();
    final working = repository.online.loader!;
    final asked = <String>[];
    repository.online.loader = (track, target, worker) {
      asked.add(track.title);
      if (track.title != 'a') throw ImportTemporaryFailure('Нет связи');
      return working(track, target, worker);
    };
    final first = await music.downloadAll(repository.library.tracksIn(id));
    expect(first, (saved: 1, failed: 2, error: 'Нет связи'));
    expect(asked, ['a', 'b', 'c']);
    expect(music.downloads.value, isNull);
    repository.online.loader = working;
    final second = await music.downloadAll(repository.library.tracksIn(id));
    expect(second, (saved: 3, failed: 0, error: null));
    final saved = repository.library.tracksIn(id);
    expect(saved.map((t) => t.title), ['a', 'b', 'c', 'd']);
    expect(saved.any((t) => t.online), isFalse);
  });

  test('Компьютер тоже останавливается после двух отказов подряд', () async {
    final id = await playlist();
    // Импорт ставит свой загрузчик, поэтому прежний берём до него.
    final working = repository.online.loader!;
    final importer = ImportCubit(music, FakeVkSession(root));
    final asked = <String>[];
    void refuse(Set<String> titles) {
      asked.clear();
      repository.online.loader = (track, target, worker) {
        asked.add(track.title);
        if (titles.contains(track.title)) {
          throw ImportTemporaryFailure('Нет связи');
        }
        return working(track, target, worker);
      };
    }

    Set<String> ids() => {
      for (final t in repository.library.tracksIn(id))
        if (t.online) t.id,
    };
    refuse({'b', 'c'});
    await importer.downloadOnline(ids());
    expect(asked, ['a', 'b', 'c']);
    expect(importer.state.error, isNull);
    expect(importer.state.status, contains('Скачано: 1 из 4'));
    expect(importer.state.status, contains('Загрузка остановлена'));
    // Одиночный отказ остальным не мешает.
    refuse({'b'});
    await importer.downloadOnline(ids());
    expect(asked, ['b', 'c', 'd']);
    expect(importer.state.status, contains('Скачано: 2 из 3'));
    expect(importer.state.status, isNot(contains('остановлена')));
    await importer.close();
  });

  test('Включение офлайна отменяет волну, которая подбирается', () async {
    await playlist();
    await repository.online.fetch(tracks[0]);
    await music.play(trackID: tracks[0].id, playlistID: allMusicID);
    final found = Completer<List<MusicTrack>>();
    music.wave.radio = (_) => found.future;
    final starting = music.wave.start();
    await music.setOffline(true);
    found.complete([online('новая')]);
    await starting;
    expect(repository.library.playingID, allMusicID);
    expect(repository.library.trackID, tracks[0].id);
    expect(music.state.playing, isTrue);
    // И напрямую: проверка не зависит от того, кто запускает.
    await music.playWave([online('новая')]);
    expect(repository.library.playingID, allMusicID);
    expect(music.state.playing, isTrue);
  });

  test('Текст другой версии не достаётся скачанной', () async {
    final track = online('a');
    final other = MusicTrack.online(
      key: 'youtube:a',
      title: track.title,
      artists: track.artists,
      duration: 200,
    );
    final file = repository.lyrics.file(track);
    await file.create(recursive: true);
    await file.writeAsString('[00:01.00]Слова');
    await repository.carryExtras(track, other);
    expect(await repository.lyrics.file(other).exists(), isFalse);
  });

  test('Песня, которую сервис не отдаёт, не мешает остальным', () async {
    final id = await playlist();
    final working = repository.online.loader!;
    repository.online.loader = (track, target, worker) {
      // Так YouTube отвечает и на запись с ограничением по возрасту.
      if (track.title == 'b') throw ImportTemporaryFailure('Отказ');
      return working(track, target, worker);
    };
    final result = await music.downloadAll(repository.library.tracksIn(id));
    expect(result, (saved: 3, failed: 1, error: null));
  });

  test('Без места на диске загрузка встаёт сразу и говорит почему', () async {
    final id = await playlist();
    final asked = <String>[];
    // Настоящая цепочка источников: второй сервис места не добавит.
    repository.online.loader = (track, target, worker) =>
        loadFromSources(repository.online, track, worker, {
          for (final source in AudioSource.values)
            source: () async {
              asked.add('${track.title} ${source.name}');
              throw const FileSystemException('No space left on device');
            },
        }, advice: '');
    final result = await music.downloadAll(repository.library.tracksIn(id));
    expect(asked, hasLength(1));
    expect(result!.error, contains('свободное место'));
    await music.play(trackID: tracks[0].id, playlistID: id);
    while (music.state.loading) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(music.state.error, contains('свободное место'));
    expect(music.networkLost.value, isFalse);
  });

  test('Обложка и текст остаются у скачанного трека', () async {
    // Обложку ищут только у настоящих номеров сервиса.
    final track = online('a' * 22);
    repository.online.loader = (_, target, _) => target.writeAsString('10');
    await music.accept([track], playlistID: allMusicID);
    final old = track.id;
    final covers = repository.covers.directory.path;
    for (final file in [
      File(p.join(covers, '$old.jpg')),
      File(p.join(covers, '${old}_large.jpg')),
      repository.lyrics.file(track),
    ]) {
      await file.create(recursive: true);
      await file.writeAsString('[00:01.00]Слова');
    }
    await music.downloadAll([track]);
    final saved = repository.library.tracks.single;
    expect(saved.id, isNot(old));
    for (final large in [false, true]) {
      final cover = await repository.covers.request(saved, large: large);
      repository.covers.release(saved);
      expect(cover, isNotNull);
    }
    expect((await repository.lyrics.request(saved)).single.text, 'Слова');
  });

  test('Остановка сохраняет скачанное', () async {
    final id = await playlist();
    final working = repository.online.loader!;
    repository.online.loader = (track, target, worker) {
      if (track.title == 'b') music.cancelDownloads();
      worker.check();
      return working(track, target, worker);
    };
    final result = await music.downloadAll(repository.library.tracksIn(id));
    expect(result, (saved: 1, failed: 0, error: null));
  });

  test(
    'Скачанное предлагается при сбое связи, а не когда записи нет',
    () async {
      final id = await playlist();
      for (final (error, lost) in [
        (OnlineUnavailable('Не найдено'), false),
        (ImportTemporaryFailure('Нет связи'), true),
      ]) {
        repository.online.loader = (_, _, _) => Future.error(error);
        await music.play(trackID: tracks[0].id, playlistID: id);
        // Поиск записи читает диск: ждём его конца, а не числа шагов.
        while (music.state.loading) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(music.state.error, isNotNull);
        expect(music.networkLost.value, lost);
      }
      await music.setOffline(true);
      expect(music.networkLost.value, isFalse);
    },
  );

  testWidgets('Строка предлагает режим и выключает его', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: OfflineBar(music: music, shown: 2, total: 5)),
      ),
    );
    expect(find.byType(TextButton), findsNothing);
    music.networkLost.value = true;
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(find.text('Только скачанное'));
      while (!music.offline.value) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pump();
    expect(find.text('Только скачанное: 2 из 5'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('Показать всё'));
      while (music.offline.value) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pump();
    expect(music.offline.value, isFalse);
    expect(find.byType(TextButton), findsNothing);
  });
}
