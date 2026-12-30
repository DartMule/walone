import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/presentation/music_dialogs.dart';
import 'package:walone/core/storage.dart';
import 'package:walone/features/music/data/import_queue.dart';
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/public_media.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';

import 'media_fakes.dart';
import 'music_library_test.dart' show PlaylistProcess;

class WaitingPlaylist extends PlaylistProcess {
  WaitingPlaylist({this.pauseAt = '--flat-playlist'});
  final String pauseAt;
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<String> run(
    String tool,
    List<String> arguments,
    Directory directory, {
    Duration timeout = const Duration(minutes: 60),
    bool capture = false,
  }) async {
    if (arguments.contains(pauseAt)) {
      started.complete();
      await resume.future;
    }
    return super.run(
      tool,
      arguments,
      directory,
      timeout: timeout,
      capture: capture,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const video = 'https://youtu.be/abcdefghijk';
  const playlist = 'https://www.youtube.com/playlist?list=PLabcdefghij';
  const profile = 'https://soundcloud.com/artist';
  test('Разные формы одной ссылки занимают одно место', () {
    final links = parseBatch(
      '$video\n$profile https://youtube.com/watch?v=abcdefghijk&t=12\n$profile/tracks',
    );
    expect(links.map((link) => link.provider), [
      ImportProvider.youtube,
      ImportProvider.soundcloud,
    ]);
    expect(() => parseBatch('$video bad'), throwsFormatException);
    expect(
      () => parseBatch(List.generate(101, (i) => '$profile/t$i').join('\n')),
      throwsFormatException,
    );
  });

  test('Другие сайты требуют явного выбора и публичного HTTPS', () {
    const url = 'https://media.example.org/track.MP3?download=1';
    expect(() => parseBatch(url), throwsFormatException);
    expect(parseBatch(url, other: true).single.provider, ImportProvider.web);
    expect(directAudio(mediaUri(url)), isTrue);
    for (final value in [
      'https://localhost/a.mp3',
      'https://a.local/a',
      'http://media.example.org/a',
      'https://a.example.org:8000/a',
      'https://user@a.example.org/a',
      'https://127.0.0.1/a',
      'https://[::1]/a',
      'file:///tmp/a',
    ]) {
      expect(() => mediaUri(value), throwsFormatException, reason: value);
    }
  });

  test('DNS по HTTPS только для подменённых ответов VPN и с повторной проверкой IP', () async {
    final public = InternetAddress('104.20.23.154');
    final vpn = InternetAddress('198.18.1.62');
    final local = InternetAddress('192.168.1.1');
    var queries = 0;
    Future<InternetAddress> resolve(
      List<InternetAddress> system,
      List<InternetAddress> fallback,
    ) => resolveMediaHost(
      'example.com',
      lookup: (_) async => system,
      httpsLookup: (host) async {
        expect(host, 'example.com');
        queries++;
        return fallback;
      },
    );
    expect(await resolve([public], []), public);
    await expectLater(resolve([vpn, local], [public]), throwsFormatException);
    await expectLater(resolve([local], [public]), throwsFormatException);
    await expectLater(resolve([], [public]), throwsFormatException);
    expect(queries, 0);
    expect(
      await resolve([vpn, InternetAddress('198.19.255.254')], [public]),
      public,
    );
    expect(queries, 1);
    await expectLater(resolve([vpn], [public, local]), throwsFormatException);
    await expectLater(resolve([vpn], [vpn]), throwsFormatException);
    await expectLater(resolve([vpn], []), throwsFormatException);
  });

  test('Прогресс отображает только числовые поля', () {
    expect(
      MusicProcess.progressText('walone|50|100|NA|1048576|63'),
      '50% · 1.0 МБ/с · осталось 1:03',
    );
    expect(MusicProcess.progressText('walone|50|NA|200|NA|NA'), '25%');
    expect(
      MusicProcess.progressText('walone|https://example.org|NA|NA|NA|NA'),
      isNull,
    );
  });

  late Directory root;
  late JsonStore store;
  late MusicCubit music;
  late ImportCubit cubit;
  late FakeProcess worker;
  ImportCubit create() => ImportCubit(
    music,
    FakeVkSession(root),
    workerFactory: () => worker,
    toolFinder: (name) async => name,
  );
  group('Задания профиля', () {
    setUp(() async {
      root = await Directory.systemTemp.createTemp('walone-jobs-');
      store = JsonStore(File('${root.path}/imports.json'));
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: FakeAudio.new,
        ),
      );
      await music.initialize();
      worker = FakeProcess();
      cubit = create();
      await cubit.startQueue(store);
    });
    tearDown(() async {
      await cubit.close();
      await music.close();
      await root.delete(recursive: true);
    });
    test('В файле нет произвольных URL, браузера и ключа VK', () async {
      final queue = cubit.queue;
      queue.pending.addAll([
        ImportJob.create(MusicLink.detect(video), 10, null, browser: 'firefox'),
        ImportJob.create(
          MusicLink.detect('https://vk.ru/audio-7_42_key'),
          10,
          null,
        ),
        ImportJob.create(
          parseBatch(
            'https://example.org/audio.mp3?private=1',
            other: true,
          ).single,
          10,
          null,
        ),
        ImportJob.create(MusicLink.detect(profile), 10, null, follow: true),
      ]);
      await queue.save();
      final raw = await store.file.readAsString();
      expect(raw, isNot(contains(RegExp('firefox|vk.ru|private|youtu'))));
      final restored = ImportQueue();
      await restored.restore(store);
      expect(restored.pending.single.follow, isTrue);
      expect(restored.pending.single.target, queue.pending.last.target);
    });
    test('Ошибка одной ссылки не мешает остальным. После перезапуска повторяем только остаток', () async {
      worker = FakeProcess(youtubeMetadata: {'id': 'wrong'});
      await cubit.runQueue(links: parseBatch('$video\n$profile/track'));
      expect(cubit.state.error, isNotNull);
      expect(cubit.queue.pending.single.link.id, 'abcdefghijk');
      expect(music.repository.library.tracks.length, 1);
      await cubit.close();
      cubit = create();
      await cubit.startQueue(store);
      expect(cubit.queue.pending.length, 1);
      worker = FakeProcess();
      await cubit.runQueue();
      expect(cubit.state.error, isNull);
      expect(cubit.queue.pending, isEmpty);
      expect((await store.read())!['pending'], isEmpty);
    });
    test(
      'Подписка добавляет записи в тот же список и не меняет открытый',
      () async {
        final rows = <String, Map<String, dynamic>>{
          '1': {'id': '1', 'title': 'One', 'duration': 10},
        };
        final process = PlaylistProcess(soundcloudTracks: rows);
        worker = process;
        await cubit.runQueue(links: parseBatch(profile), follow: true);
        expect(cubit.state.error, isNull);
        final id = cubit.queue.subscriptions.single.target!;
        await music.select(allMusicID);
        rows['2'] = {'id': '2', 'title': 'Two', 'duration': 11};
        await cubit.refreshSubscriptions();
        expect(process.downloadedIDs, ['1']);
        await cubit.refreshSubscriptions(force: true);
        expect(cubit.state.error, isNull);
        expect(process.downloadedIDs, ['1', '2']);
        expect(music.repository.library.playlist(id)!.trackIDs.length, 2);
        expect(music.repository.library.selectedID, allMusicID);
        await cubit.removeJob(cubit.queue.subscriptions.single);
        expect(cubit.queue.subscriptions, isEmpty);
        expect(music.repository.library.playlist(id), isNotNull);
      },
    );
    test('Подписка повторяет только неудачные загрузки', () async {
      final failed = {'abcdefghij1'};
      final process = PlaylistProcess(failedDownloads: failed);
      worker = process;
      await cubit.runQueue(links: parseBatch(playlist), follow: true);
      expect(cubit.state.error, isNull);
      await cubit.refreshSubscriptions(force: true);
      expect(cubit.state.status, contains('Не удалось обновить подписки: 1'));
      failed.clear();
      await cubit.refreshSubscriptions(force: true);
      await cubit.refreshSubscriptions(force: true);
      expect(process.downloadedIDs, [
        'abcdefghij0',
        'abcdefghij1',
        'abcdefghij2',
        'abcdefghij1',
        'abcdefghij1',
      ]);
      expect(music.repository.library.playlists.single.trackIDs.length, 3);
    });

    for (final fromLibrary in [false, true]) {
      test(
        'Подписка помнит удаление после перезапуска, из медиатеки: $fromLibrary',
        () async {
          final rows = <String, Map<String, dynamic>>{
            '1': {'id': '1', 'title': 'One', 'duration': 10},
          };
          final process = PlaylistProcess(soundcloudTracks: rows);
          worker = process;
          await cubit.runQueue(links: parseBatch(profile), follow: true);
          final id = cubit.queue.subscriptions.single.target!;
          rows['2'] = {'id': '2', 'title': 'Two', 'duration': 11};
          await cubit.refreshSubscriptions(force: true);
          final trackIDs = music.repository.library.playlist(id)!.trackIDs;
          await music.removeTracks(
            trackIDs.toSet(),
            playlistID: fromLibrary ? null : id,
          );
          await cubit.close();
          cubit = create();
          await cubit.startQueue(store);
          rows['3'] = {'id': '3', 'title': 'Three', 'duration': 12};
          await cubit.refreshSubscriptions(force: true);
          expect(process.downloadedIDs, ['1', '2', '3']);
          expect(music.repository.library.playlist(id)!.trackIDs.length, 1);
          expect(
            music.repository.library
                .playlist(id)!
                .trackIDs
                .toSet()
                .intersection(trackIDs.toSet()),
            isEmpty,
          );
        },
      );
    }
    for (final deleteList in [false, true]) {
      test(
        'Медиатека доступна во время запроса подписки, удалить список: $deleteList',
        () async {
          worker = PlaylistProcess();
          await cubit.runQueue(links: parseBatch(playlist), follow: true);
          final job = cubit.queue.subscriptions.single;
          final id = job.target!;
          job.checked = null;
          final process = WaitingPlaylist();
          worker = process;
          final refresh = cubit.refreshSubscriptions();
          await process.started.future;
          final removed = music.repository.library.playlist(id)!.trackIDs.first;
          try {
            if (deleteList) {
              await music.deletePlaylist(id);
              expect(music.repository.library.playlist(id), isNull);
            } else {
              await music.removeTrack(removed, id);
              expect(
                music.repository.library.playlist(id)!.trackIDs,
                isNot(contains(removed)),
              );
            }
          } finally {
            process.resume.complete();
            await refresh;
          }
          if (deleteList) {
            expect(music.repository.library.playlist(id), isNull);
          } else {
            expect(
              music.repository.library.playlist(id)!.trackIDs,
              isNot(contains(removed)),
            );
          }
          expect(process.downloadedIDs, isEmpty);
        },
      );
    }

    test(
      'После удаления плейлиста во время загрузки нет сообщения о повторе',
      () async {
        worker = PlaylistProcess(failedDownloads: {'abcdefghij1'});
        await cubit.runQueue(links: parseBatch(playlist), follow: true);
        final id = cubit.queue.subscriptions.single.target!;
        final process = WaitingPlaylist(pauseAt: '--load-info-json');
        worker = process;
        final refresh = cubit.refreshSubscriptions(force: true);
        await process.started.future;
        try {
          await music.deletePlaylist(id);
        } finally {
          process.resume.complete();
          await refresh;
        }
        expect(process.downloadedIDs, ['abcdefghij1']);
        expect(music.repository.library.playlist(id), isNull);
        expect(cubit.queue.subscriptions, isEmpty);
        expect((await store.read())!['subscriptions'], isEmpty);
        expect(cubit.state.error, isNull);
        expect(cubit.state.status, isNot(contains('Повторим позже')));
      },
    );

    test('Остановка при нарезке сохраняет задание', () async {
      worker.cancelAt = 1;
      await cubit.runQueue(links: parseBatch(video));
      expect(cubit.queue.pending.length, 1);
      final id = cubit.queue.pending.single.target;
      worker = FakeProcess();
      await cubit.runQueue();
      expect(music.repository.library.playlist(id)!.trackIDs.length, 2);
    });
    test(
      'Другой сайт использует один туннель без cookies и повторного извлечения',
      () async {
        await cubit.runQueue(
          links: parseBatch('https://media.example.org/record', other: true),
          browser: 'firefox',
        );
        expect(cubit.state.error, isNull);
        final commands = worker.calls
            .where((args) => args.contains('--proxy'))
            .toList();
        expect(commands.length, 2);
        expect(commands.first, contains('--dump-single-json'));
        expect(commands.last, contains('--load-info-json'));
        expect(commands.last, contains('--progress-template'));
        expect(
          commands
              .map((args) => args[args.indexOf('--proxy') + 1])
              .toSet()
              .length,
          1,
        );
        expect(
          commands.expand((args) => args),
          isNot(contains('--cookies-from-browser')),
        );
        expect(
          music.repository.library.tracks.single.sourceID,
          startsWith('web:'),
        );
      },
    );

    test(
      'Удалённый список не появляется заново при обновлении подписки',
      () async {
        worker = PlaylistProcess();
        await cubit.runQueue(links: parseBatch(playlist), follow: true);
        final id = cubit.queue.subscriptions.single.target!;
        await music.deletePlaylist(id);
        await cubit.refreshSubscriptions(force: true);
        expect(cubit.queue.subscriptions, isEmpty);
        expect(music.repository.library.playlist(id), isNull);
      },
    );

    testWidgets(
      'Смешанный список и восстановленные задания видны в окне импорта',
      (tester) async {
        final importer = ImportCubit(
          music,
          FakeVkSession(root),
          toolFinder: (name) async => name,
          versionOutput: (_, _) => null,
        );
        importer.queue.pending.add(
          ImportJob.create(MusicLink.detect(playlist), 10, null),
        );
        await tester.pumpWidget(
          BlocProvider.value(
            value: importer,
            child: const MaterialApp(home: Scaffold(body: MusicImportDialog())),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Продолжить очередь'), findsOneWidget);
        await tester.enterText(
          find.byType(TextField).first,
          '$video\n$profile\n$video',
        );
        await tester.pumpAndSettle();
        expect(find.text('Уникальных ссылок: 2'), findsOneWidget);
        expect(
          find.text('Добавлять новые треки каждые 6 часов'),
          findsOneWidget,
        );
        expect(find.textContaining('в конце списка'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await importer.close();
      },
    );

    test('Предпросмотр не загружает аудио', () async {
      worker = PlaylistProcess();
      await cubit.preview(MusicLink.detect(playlist));
      expect(worker.calls.single, contains('--skip-download'));
      expect(music.repository.library.tracks, isEmpty);
    });
  });
}
