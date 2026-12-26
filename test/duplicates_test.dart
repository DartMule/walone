import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/features/music/data/merged_copies.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_dialogs.dart';

import 'media_fakes.dart';

bool same(
  String a,
  String b, {
  String first = 'Автор',
  String second = 'Автор',
  double gap = 0,
  bool sameService = false,
}) => sameRecording(
  (title: a, artists: [first], duration: 200),
  (title: b, artists: [second], duration: 200 + gap),
  sameService: sameService,
);

void main() {
  test(
    'Память о копиях складывается, когда трек получает занятый ID',
    () async {
      final root = await Directory.systemTemp.createTemp('walone-copies-');
      addTearDown(() => root.delete(recursive: true));
      final file = File(p.join(root.path, 'copies.json'));
      Recording song(String title) =>
          (title: title, artists: ['Автор'], duration: 200);
      final copies = MergedCopies(file);
      await copies.add({
        'old': {'vk:1': song('Theme (from A)')},
        'new': {'spotify:2': song('Theme')},
      });
      await copies.move({'old': 'new'});
      final saved = MergedCopies(file);
      await saved.load({'new'});
      expect(saved.of('new').keys, unorderedEquals(['vk:1', 'spotify:2']));
      expect(saved.of('old'), isEmpty);
    },
  );

  test('Непрочитанная память о копиях не перезаписывается', () async {
    final root = await Directory.systemTemp.createTemp('walone-copies-');
    addTearDown(() => root.delete(recursive: true));
    final file = File(p.join(root.path, 'copies.json'));
    for (final broken in [
      '{"a": {"vk:1"',
      '{"a": {"vk:1": {"title": 1}}}',
      '{"a": {"vk:1": {"title": "T", "artists": [null], "duration": 1}}}',
    ]) {
      await file.writeAsString(broken);
      final copies = MergedCopies(file);
      await expectLater(copies.load({'a'}), throwsA(anything));
      await copies.add({
        'b': {
          'vk:2': (title: 'Theme', artists: ['Автор'], duration: 200),
        },
      });
      expect(copies.of('b'), isNotEmpty, reason: 'До выхода память работает');
      expect(await file.readAsString(), broken);
    }
  });

  TestWidgetsFlutterBinding.ensureInitialized();

  test('Приписки не разделяют одну запись', () {
    for (final note in [
      '[Рифмы и Панчи]',
      '[NR]',
      '(feat. Гость)',
      'ft. Гость',
      '(from "Фильм")',
      '(из сериала «Двор»)',
      '(OST Кино)',
      '(zaycev.net)',
      '[vk.com/public]',
      '[ #ONLIAUDIO ]',
      '(Official Audio)',
      '(Original Mix)',
      '(Автор)',
    ]) {
      expect(same('Песня', 'ПЕСНЯ  $note'), isTrue, reason: note);
    }
    expect(same('Что это?', 'Что это'), isTrue);
    expect(
      same('Песня', 'Песня', first: 'Первый & Второй', second: 'Второй'),
      isTrue,
    );
  });

  test('Другая запись не сливается', () {
    for (final note in [
      '(Remix)',
      '(Cover)',
      '(Russian Cover)',
      '(Live)',
      '(Acoustic)',
      '[instrumental]',
      '(Sped Up)',
      '(Slowed & Reverb)',
      '(Nightcore)',
      '[BASS BOOSTED]',
      '(Demo)',
      '(TV edit)',
      '(Alternative Version)',
      '(минус)',
      '(ремикс)',
      '(кавер)',
      '(концерт)',
      '(акустика)',
      '(ускоренная)',
      '(замедленная)',
      '(вагон № 2)',
      '(#2)',
      '(2017)',
      '(Alternate Ending)',
      '(Sad Ending)',
      'from Tokyo',
      '(rus)',
      '(feat. Гость, Remix)',
      '(from "Фильм" Live)',
      '(OST Кино, инструментал)',
      'feat. Гость - Remix',
    ]) {
      expect(same('Песня', 'Песня $note'), isFalse, reason: note);
    }
    expect(same('Песня', 'Песня', second: 'Автор Второй'), isFalse);
    expect(same('Песня', 'Песня', gap: 3), isFalse);
    expect(same('Тема (from "А")', 'Тема (from "Б")'), isFalse);
    expect(same('Песня (feat. Один)', 'Песня (feat. Два)'), isFalse);
    // Общий гость не доказывает общий источник, и наоборот.
    expect(same('Тема (from A) (feat. X)', 'Тема (from B) (feat. X)'), isFalse);
    expect(same('Тема (from A) (feat. X)', 'Тема (from A) (feat. Y)'), isFalse);
    expect(same('Тема (from A) (feat. X)', 'Тема (feat. X)'), isTrue);
    expect(same('Песня feat. Один', 'Песня [ft. Один]'), isTrue);
    expect(same('Песня - from "А"', 'Песня'), isTrue);
    expect(same('Песня', 'Песня', gap: 2, sameService: true), isFalse);
    expect(
      same('Песня', 'Песня', second: 'Автор, Гость', sameService: true),
      isFalse,
    );
  });

  testWidgets('Длинный список помещается в окно и ждёт согласия', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(700, 480);
    addTearDown(tester.view.reset);
    MusicTrack online(String key, String title) => MusicTrack.online(
      key: key,
      title: title,
      artists: ['Автор'],
      duration: 200,
    );
    final pairs = duplicateTracks([
      for (var i = 0; i < 60; i++) ...[
        online('vk:1_$i', 'Песня $i [NR]'),
        online('spotify:$i', 'Песня $i'),
      ],
    ]);
    expect(pairs, hasLength(60));
    bool? answer;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answer = await showDialog<bool>(
              context: context,
              builder: (_) => DuplicatesDialog(pairs: pairs),
            ),
            child: const Text('Открыть'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.text('Автор — Песня 0 · VK'), findsOneWidget);
    expect(find.text('убрать: Автор — Песня 0 · Spotify'), findsOneWidget);
    await tester.tap(find.text('Объединить'));
    await tester.pumpAndSettle();
    expect(answer, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('Копия сравнивается со всеми, кто уже слился', () {
    MusicTrack online(String key, List<String> artists) => MusicTrack.online(
      key: key,
      title: 'Песня',
      artists: artists,
      duration: 200,
    );
    final pairs = duplicateTracks([
      online('vk:1_1', ['А']),
      online('spotify:b', ['А', 'Б']),
      online('spotify:v', ['А', 'В']),
    ]);
    expect(pairs.single.drop.sourceID, 'online:spotify:b');
  });

  group('Объединение', () {
    late Directory root;
    late MusicCubit music;
    late ImportCubit importer;
    MusicLibrary library() => music.repository.library;

    MusicTrack online(String key, String title) => MusicTrack.online(
      key: key,
      title: title,
      artists: ['Автор'],
      duration: 200,
    );
    Map<String, dynamic> song(String id, String title) => {
      'song_id': id,
      'name': title,
      'artists': ['Автор'],
      'duration': 200,
    };

    setUp(() async {
      root = await Directory.systemTemp.createTemp('walone-duplicates-');
      music = MusicCubit(
        MusicRepository(Directory(p.join(root.path, 'Music'))),
      );
      await music.initialize();
      importer = ImportCubit(music, FakeVkSession(root));
    });
    tearDown(() async {
      await importer.close();
      await music.close();
      await root.delete(recursive: true);
    });

    test(
      'VK остаётся на месте копии, играющий трек и удаление записаны',
      () async {
        final spotify = online('spotify:a', 'Песня');
        final other = online('spotify:b', 'Другая');
        final vk = online('vk:1_1', 'Песня [NR]');
        await music.accept(
          [spotify, other],
          importPlaylistID: 'one',
          newPlaylistName: 'one',
        );
        await music.accept(
          [other, vk],
          importPlaylistID: 'two',
          newPlaylistName: 'two',
        );
        await music.repository.commit(
          library().copyWith(playingID: 'one', trackID: spotify.id),
        );

        final pairs = await music.findDuplicates();
        expect(pairs.single.keep.id, vk.id);
        await music.mergeDuplicates(pairs);

        expect(music.state.error, isNull);
        expect(library().playlist('one')!.trackIDs, [vk.id, other.id]);
        expect(library().playlist('two')!.trackIDs, [other.id, vk.id]);
        expect(library().trackID, vk.id);
        expect(library().track(vk.id)!.title, 'Песня', reason: 'Без [NR]');
        expect(library().playingID, 'one');
        expect(music.repository.versions.deleted, contains(spotify.id));
      },
    );

    test('Скачанный файл остаётся и узнаёт ключ убранной копии', () async {
      final id = 'a' * 64;
      final file = MusicTrack(
        id: id,
        title: 'Песня',
        filename: '$id.mp3',
        duration: 200,
        artists: ['Автор'],
      );
      await File(music.repository.pathFor(file)).writeAsString('audio');
      await music.accept([online('vk:1_1', 'Песня (OST Кино)'), file]);

      await music.mergeDuplicates(await music.findDuplicates());

      expect(library().tracks.single.id, id);
      expect(library().tracks.single.sourceIDs, ['vk:1_1']);
      expect(await File(music.repository.pathFor(file)).exists(), isTrue);
    });

    test('Копии из одной партии приходят одним треком', () async {
      final added = await importer.addSynced(
        [song('a', 'Песня'), song('b', 'Другая'), song('c', 'Песня [NR]')],
        service: 'Spotify',
        playlistID: 'online:tracks',
        name: 'Любимые',
        onTop: false,
        check: () {},
      );
      expect(added, 2);
      expect(library().tracksIn('online:tracks').map((track) => track.title), [
        'Песня',
        'Другая',
      ]);
      expect(await music.findDuplicates(), isEmpty);
    });

    test('Песня без пометки не сливает две разные темы', () async {
      final added = await importer.addSynced(
        [
          song('a', 'Theme'),
          song('b', 'Theme (from A)'),
          song('c', 'Theme (from B)'),
        ],
        service: 'Spotify',
        playlistID: 'online:tracks',
        name: 'Любимые',
        onTop: false,
        check: () {},
      );
      expect(added, 2);
      expect(library().tracksIn('online:tracks').map((track) => track.title), [
        'Theme',
        'Theme (from B)',
      ]);
    });

    /// Приходят ли две песни отдельными треками после [songs].
    Future<void> add(
      List<Map<String, dynamic>> songs, {
      String service = 'Spotify',
    }) async {
      await importer.addSynced(
        songs,
        service: service,
        playlistID: 'online:tracks',
        name: 'Любимые',
        onTop: false,
        check: () {},
      );
    }

    List<String> titles() =>
        [for (final t in library().tracks) t.title]..sort();

    test('Скачанный файл наследует память онлайн-трека', () async {
      await add([song('a', 'Theme'), song('b', 'Theme (from A)')]);
      final id = 'b' * 64;
      final file = MusicTrack(
        id: id,
        title: 'Theme',
        filename: '$id.mp3',
        duration: 200,
        artists: ['Автор'],
        sourceID: 'spotify:a',
      );
      await File(music.repository.pathFor(file)).writeAsString('audio');
      await music.accept([file]);
      expect(library().tracks.single.id, id);
      await add([song('c', 'Theme (from B)')]);
      expect(titles(), ['Theme', 'Theme (from B)']);
    });

    test('Повторное объединение помнит первое название', () async {
      await music.accept([
        online('spotify:b', 'Theme (from A)'),
        online('spotify:a', 'Theme'),
      ]);
      await music.mergeDuplicates(await music.findDuplicates());
      await music.accept([online('vk:1_1', 'Theme')]);
      await music.mergeDuplicates(await music.findDuplicates());
      expect(library().tracks.single.sourceID, 'online:vk:1_1');
      await music.accept([online('spotify:c', 'Theme (from B)')]);
      expect(await music.findDuplicates(), isEmpty);
    });

    test('Ручная замена забывает копии другой песни', () async {
      Future<void> replace(String title) async {
        expect(
          await music.replaceOnline(
            library().tracks.single.id,
            online('youtube:$title', title),
          ),
          isTrue,
        );
      }

      await add([song('a', 'Theme'), song('b', 'Theme (from A)')]);
      await replace('Theme (from B)');
      await add([song('c', 'Theme (from B)')]);
      expect(titles(), ['Theme (from B)']);
      await replace('Other');
      await add([song('d', 'Other')]);
      expect(titles(), ['Other']);
      expect(await music.findDuplicates(), isEmpty);
    });

    for (final service in ['Spotify', 'VK']) {
      test('Копия из $service не мешает узнать точный дубль замены', () async {
        await add([song('1_1', 'Theme')]);
        await add([song('1_2', 'Theme')], service: service);
        expect(titles(), ['Theme']);
        const artists = ['Автор', 'Гость'];
        await music.replaceOnline(
          library().tracks.single.id,
          MusicTrack.online(
            key: 'youtube:x',
            title: 'Theme',
            artists: artists,
            duration: 200,
          ),
        );
        await add([
          {...song('1_3', 'Theme'), 'artists': artists},
        ], service: service);
        expect(titles(), ['Theme']);
        expect(await music.findDuplicates(), isEmpty);
      });
    }

    test('Смена только источника звука не стирает память о копиях', () async {
      const artists = ['Автор', 'Гость'];
      await add([
        {...song('a', 'Theme'), 'artists': artists},
      ]);
      await add([song('1_1', 'Theme (from A)')], service: 'VK');
      expect(titles(), ['Theme']);
      await music.replaceOnline(
        library().tracks.single.id,
        MusicTrack.online(
          key: 'youtube:x',
          title: 'Theme',
          artists: artists,
          duration: 200,
        ),
      );
      await add([
        {...song('b', 'Theme (from B)'), 'artists': artists},
      ]);
      expect(titles(), ['Theme', 'Theme (from B)']);
    });

    test('Память уходит вместе с удалённым треком', () async {
      await add([song('a', 'Theme'), song('b', 'Theme (from A)')]);
      final track = library().tracks.single;
      await music.removeTracks({track.id}, playlistID: 'online:tracks');
      expect(music.repository.copies.of(track.id), isNotEmpty);
      await music.removeTracks({track.id});
      expect(music.repository.copies.of(track.id), isEmpty);
      await add([song('a', 'Theme'), song('c', 'Theme (from B)')]);
      expect(titles(), ['Theme']);
    });

    test('Переименование при открытом диалоге не откатывается', () async {
      await music.accept([
        online('vk:1_1', 'Old [NR]'),
        online('spotify:a', 'Old'),
      ]);
      final pairs = await music.findDuplicates();
      await music.repository.commit(
        library().copyWith(
          tracks: [
            for (final track in library().tracks)
              track.copyWith(title: 'Corrected title'),
          ],
        ),
      );
      await music.mergeDuplicates(pairs);
      expect(library().tracks.single.title, 'Corrected title');
    });

    test('Устаревший список пар не убирает изменившуюся запись', () async {
      final keep = online('vk:1_1', 'Песня');
      final drop = online('spotify:a', 'Песня [NR]');
      await music.accept([keep, drop]);
      final pairs = await music.findDuplicates();
      expect(pairs, hasLength(1));
      // Пока открыт диалог, обмен с другим устройством заменил запись.
      await music.repository.commit(
        library().copyWith(
          tracks: [
            for (final track in library().tracks)
              track.id == drop.id
                  ? track.copyWith(title: 'Совсем другая песня')
                  : track,
          ],
        ),
      );
      await music.mergeDuplicates(pairs);
      expect(library().tracks, hasLength(2));
      expect(music.state.error, contains('изменил'));
    });

    test('Синхронизация и CSV не возвращают убранную копию', () async {
      await music.accept([
        online('spotify:${'a' * 22}', 'Песня'),
        online('vk:1_1', 'Песня [NR]'),
        online('vk:1_2', 'Песня [Рифмы и Панчи]'),
      ]);
      await music.mergeDuplicates(await music.findDuplicates());
      expect(library().tracks.single.sourceID, 'online:vk:1_1');

      for (final (service, id, title) in [
        ('Spotify', 'a' * 22, 'Песня'),
        ('VK', '1_2', 'Песня [Рифмы и Панчи]'),
      ]) {
        final added = await importer.addSynced(
          [song(id, title)],
          service: service,
          playlistID: 'online:$service',
          name: service,
          onTop: false,
          check: () {},
        );
        expect(added, 0, reason: service);
      }
      final csv = File(p.join(root.path, 'list.csv'));
      await csv.writeAsString(
        'Track URI,Track Name,Artist Name(s),Track Duration (ms)\n'
        'spotify:track:${'a' * 22},Песня,Автор,200000\n',
      );
      await importer.importTrackList(csv.path);
      expect(library().tracks, hasLength(1));
    });
  });
}
