import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/online_audio.dart';
import 'package:walone/features/music/data/track_search.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';
import 'package:walone/features/music/presentation/online_results.dart';

import 'media_fakes.dart';

Map<String, dynamic> row(int id, String title, {Object? time = 200000}) => {
  'trackId': id,
  'trackName': title,
  'artistName': 'Автор',
  'trackTimeMillis': time,
};

class BrokenVolume extends FakeAudio {
  BrokenVolume(this.broken);
  final bool Function() broken;
  bool played = false;
  @override
  Future<void> setVolume(double value) =>
      broken() ? Future.error(StateError('volume')) : super.setVolume(value);
  @override
  Future<void> play() {
    played = true;
    return super.play();
  }
}

void main() {
  test('Ответ каталога: повторы и неполные строки пропускаются', () {
    final tracks = TrackSearch.parse(
      jsonEncode({
        'results': [
          row(1, 'Песня'),
          row(2, 'песня'),
          row(3, 'Без длительности', time: null),
          row(4, ' '),
          'мусор',
          row(5, 'Другая'),
        ],
      }),
    );
    expect(tracks.map((t) => t.title), ['Песня', 'Другая']);
    expect(tracks.first.sourceID, 'online:itunes:1');
    expect(tracks.first.duration, 200);
    // Трек проходит ту же проверку, что при чтении медиатеки и архива.
    expect(MusicTrack.fromJson(tracks.first.toJson()).online, isTrue);
    expect(() => TrackSearch.parse('[]'), throwsFormatException);
  });

  test('YouTube Music: исполнители, длительность и лишние строки', () async {
    Map<String, dynamic> column(List<String> runs) => {
      'musicResponsiveListItemFlexColumnRenderer': {
        'text': {
          'runs': [
            for (final text in runs) {'text': text},
          ],
        },
      },
    };
    Map<String, dynamic> song(String id, String title, List<String> details) =>
        {
          'musicResponsiveListItemRenderer': {
            'playlistItemData': {'videoId': id},
            'flexColumns': [
              column([title]),
              column(details),
            ],
          },
        };
    final tracks = TrackSearch.parseYoutube(
      jsonEncode({
        'contents': {
          'shelf': [
            song('a', 'Enemy', [
              'Imagine Dragons',
              ' и ',
              'JID',
              ' • ',
              'Arcane',
              ' • ',
              '2:54',
            ]),
            song('b', 'Enemy', [
              'Imagine Dragons',
              ' и ',
              'JID',
              ' • ',
              '2:54',
            ]),
            song('c', 'Микс', ['Автор', ' • ', '1:02:03']),
            song('d', 'Без времени', ['Автор', ' • ', 'Альбом']),
            {'musicResponsiveListItemRenderer': <String, dynamic>{}},
          ],
        },
      }),
    );
    expect(tracks.map((t) => t.title), ['Enemy', 'Микс']);
    expect(tracks.first.artists, ['Imagine Dragons', 'JID']);
    expect(tracks.map((t) => t.duration), [174, 3723]);
    expect(tracks.first.sourceID, 'online:youtube:a');
    expect(MusicTrack.fromJson(tracks.first.toJson()).online, isTrue);
    final saved = MusicTrack.online(
      key: 'spotify:a',
      title: 'Enemy',
      artists: ['Imagine Dragons'],
      duration: 173.4,
    );
    expect(
      TrackSearch.inLibrary(tracks.first, MusicLibrary(tracks: [saved])),
      saved,
    );
    expect(() => TrackSearch.parseYoutube('{}'), throwsFormatException);

    // Запасной каталог нужен при сбое и при пустом ответе основного.
    Future<List<MusicTrack>> broken() async => throw const FormatException();
    Future<List<MusicTrack>> empty() async => [];
    Future<List<MusicTrack>> works() async => tracks;
    expect(await TrackSearch.firstAvailable([broken, works]), tracks);
    expect(await TrackSearch.firstAvailable([empty, works]), tracks);
    expect(await TrackSearch.firstAvailable([empty, broken]), isEmpty);
    expect(TrackSearch.firstAvailable([broken, broken]), throwsFormatException);
  });

  testWidgets('Найденный трек добавляется в плейлист без дублей', (
    tester,
  ) async {
    late Directory root;
    late MusicCubit music;
    final spotify = MusicTrack.online(
      key: 'spotify:a',
      title: 'Песня',
      artists: ['Автор'],
      duration: 201,
    );
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-search-test-');
      music = MusicCubit(MusicRepository(root, audioFactory: FakeAudio.new));
      await music.initialize();
      await music.accept([spotify], playlistID: allMusicID);
      await music.savePlaylist('Список');
    });
    final playlist = music.repository.library.playlists.single;
    final queries = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('desktop_drop'),
      (_) async => null,
    );
    final importer = ImportCubit(music, FakeVkSession(root));
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: music),
          BlocProvider.value(value: importer),
        ],
        child: MaterialApp(
          home: MusicPage(
            search: (query) {
              queries.add(query);
              Future<List<MusicTrack>> find() async {
                if (query == 'сбой') throw const SocketException('нет сети');
                return TrackSearch.parse(
                  jsonEncode({
                    'results': [row(1, 'Песня'), row(2, 'Новая')],
                  }),
                );
              }

              return {'Каталог': find()};
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'запрос');
    await tester.pumpAndSettle();
    // Набор текста ищет только в медиатеке.
    expect(queries, isEmpty);
    await tester.tap(find.text('Искать «запрос» в интернете'));
    await tester.pumpAndSettle();
    expect(queries, ['запрос']);
    for (var i = 0; i < 2; i++) {
      await tester.runAsync(() async {
        await tester.tap(find.byTooltip(RegExp('^Добавить «')).first);
        await music.stream.first.timeout(const Duration(seconds: 5));
      });
      await tester.pumpAndSettle();
    }
    expect(find.byTooltip('Уже добавлен'), findsNWidgets(2));
    final library = music.repository.library;
    expect(library.tracks, hasLength(2));
    // Новый трек сверху, а не под всей медиатекой.
    expect(library.tracks.last.id, spotify.id);
    expect(library.playlist(playlist.id)!.trackIDs, [
      library.tracks.first.id,
      spotify.id,
    ]);

    // Новый текст убирает выдачу прежнего запроса, но в сеть не уходит.
    await tester.enterText(find.byType(TextField), 'сбой');
    await tester.pumpAndSettle();
    expect(find.byType(OnlineResults), findsNothing);
    expect(queries, ['запрос']);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('Не ответил'), findsOneWidget);
    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pumpAndSettle();
    expect(find.byType(MusicTrackTile), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await importer.close();
      await music.close();
      await root.delete(recursive: true);
    });
  });

  testWidgets('После поиска видны все свои песни, а выделение не переживает '
      'смену плейлиста', (tester) async {
    late Directory root;
    late MusicCubit music;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-search-test-');
      music = MusicCubit(MusicRepository(root, audioFactory: FakeAudio.new));
      await music.initialize();
      await music.accept([
        for (final name in ['А', 'Б', 'В', 'Г', 'Д', 'Е', 'Ж'])
          MusicTrack.online(
            key: 'spotify:$name',
            title: 'Песня $name',
            artists: ['Автор'],
            duration: 200,
          ),
      ], playlistID: allMusicID);
      await music.createPlaylistWith(
        music.repository.library.tracks.first.id,
        'Список',
      );
      await music.select(allMusicID);
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('desktop_drop'),
      (_) async => null,
    );
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1000, 1200);
    addTearDown(tester.view.reset);
    final importer = ImportCubit(music, FakeVkSession(root));
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: music),
          BlocProvider.value(value: importer),
        ],
        child: MaterialApp(
          home: MusicPage(
            search: (_) => {'Каталог': Future.value(<MusicTrack>[])},
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'песня');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Искать «песня» в интернете'));
    await tester.pumpAndSettle();
    expect(find.byType(MusicTrackTile), findsNWidgets(5));
    await tester.tap(find.text('Показать все: 7'));
    await tester.pumpAndSettle();
    expect(find.byType(MusicTrackTile), findsNWidgets(7));
    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(find.text('Песня А'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(find.text('Закончить выделение'), findsOneWidget);
    // Скрытое режимом «Только скачанное» не остаётся отмеченным.
    expect(find.text('Выбрано: 1'), findsOneWidget);
    await tester.runAsync(() => music.setOffline(true));
    await tester.pumpAndSettle();
    await tester.runAsync(() => music.setOffline(false));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 0'), findsOneWidget);
    // Плейлист открыт из бокового меню.
    await tester.runAsync(
      () => music.select(music.repository.library.playlists.single.id),
    );
    await tester.pumpAndSettle();
    expect(find.text('Закончить выделение'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await importer.close();
      await music.close();
      await root.delete(recursive: true);
    });
  });

  testWidgets('Запись без файла не мешает добавить найденное', (tester) async {
    late Directory root;
    late MusicCubit music;
    final id = 'a' * 64;
    final found = TrackSearch.parse(
      jsonEncode({
        'results': [row(1, 'Песня')],
      }),
    ).single;
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-lost-test-');
      music = MusicCubit(MusicRepository(root, audioFactory: FakeAudio.new));
      await music.initialize();
      await music.accept([
        MusicTrack(
          id: id,
          title: 'Песня',
          filename: '$id.m4a',
          duration: 200,
          artists: ['Автор'],
        ),
      ], playlistID: allMusicID);
      await music.savePlaylist('Список');
    });
    final list = music.repository.library.playlists.single.id;
    final results = {
      'Каталог': Future.value([found]),
    };
    for (final target in [list, allMusicID]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              key: ValueKey(target),
              slivers: [
                OnlineResults(
                  results: results,
                  music: music,
                  library: music.repository.library,
                  playlist: music.repository.library.playlist(target)!,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      final add = find.byTooltip(RegExp('^Добавить «'));
      expect(add, findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(add);
        await music.stream.first.timeout(const Duration(seconds: 5));
      });
      expect(
        music.repository.library.playlist(target)!.trackIDs,
        contains(found.id),
      );
      if (target == list) {
        expect(music.repository.library.playlist(list)!.trackIDs, [found.id]);
        await tester.runAsync(() => music.removeTracks({found.id}));
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await music.close();
      await root.delete(recursive: true);
    });
  });

  testWidgets('Прослушивание не меняет медиатеку и уступает плееру', (
    tester,
  ) async {
    late Directory root;
    late MusicCubit music;
    final outputs = <BrokenVolume>[];
    var mute = false;
    final own = MusicTrack.online(
      key: 'spotify:own',
      title: 'Своя',
      artists: ['Автор'],
      duration: 10,
    );
    final found = [
      for (final title in ['Первая', 'Вторая', 'Нет записи'])
        MusicTrack.online(
          key: 'youtube:$title',
          title: title,
          artists: ['Автор'],
          duration: 10,
        ),
    ];
    // Файлы пишутся в реальном времени, кадры идут в тестовом.
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
      }
      await tester.pump();
      expect(done(), isTrue);
    }

    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-preview-test-');
      music = MusicCubit(
        MusicRepository(
          root,
          audioFactory: () {
            final output = BrokenVolume(() => mute);
            outputs.add(output);
            return output;
          },
        ),
      );
      await music.initialize();
      music.repository.online.loader = (track, target, _) async {
        if (track.title == 'Нет записи') throw OnlineUnavailable('Не найдено');
        await target.writeAsString('10');
      };
      await music.accept([own], playlistID: allMusicID);
      await music.play(trackID: own.id, playlistID: allMusicID);
      if (!music.state.playing) {
        await music.stream
            .firstWhere((s) => s.playing)
            .timeout(const Duration(seconds: 5));
      }
    });
    final results = {'Каталог': Future.value(found)};
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              OnlineResults(
                results: results,
                music: music,
                library: music.repository.library,
                playlist: music.repository.library.playlist(allMusicID)!,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    FakeAudio? playing() =>
        outputs.where((o) => o.playing && !o.disposed).singleOrNull;
    String? source() => playing()?.source;
    String path(MusicTrack track) => music.repository.online.file(track).path;

    await tester.tap(find.byTooltip('Послушать «Первая»'));
    await until(() => source() == path(found[0]));
    expect(music.state.playing, isFalse);
    expect(music.repository.library.tracks, [own]);
    expect(music.repository.library.trackID, own.id);

    await tester.tap(find.byTooltip('Послушать «Вторая»'));
    await until(() => source() == path(found[1]) || playing() == null);
    await until(() => outputs.last.source == path(found[1]));
    expect(
      outputs.firstWhere((o) => o.source == path(found[0])).disposed,
      isTrue,
    );

    await tester.tap(find.byTooltip('Послушать «Нет записи»'));
    await until(() => find.text('Не найдено').evaluate().isNotEmpty);
    expect(find.byTooltip('Остановить прослушивание'), findsNothing);

    await tester.tap(find.byTooltip('Послушать «Первая»'));
    await until(
      () => outputs.last.source == path(found[0]) && outputs.last.playing,
    );
    final preview = outputs.last;
    await tester.runAsync(music.play);
    await until(() => preview.disposed);
    expect(find.byTooltip('Остановить прослушивание'), findsNothing);
    expect(music.state.playing, isTrue);

    // Громкость меняется на ходу, прерывание и общая пауза останавливают звук.
    for (final silence in [
      () => music.environment(0.7, false, clearIntent: true),
      () => music.environment(0.7, false),
      music.pause,
    ]) {
      await tester.runAsync(() => music.environment(0.7, true));
      await tester.tap(find.byTooltip('Послушать «Первая»'));
      await until(
        () =>
            source() == path(found[0]) &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      final sounding = outputs.last;
      await tester.runAsync(() => music.environment(0.5, true));
      await tester.runAsync(() => music.configure(volume: 0.4));
      await until(() => (sounding.volume - 0.2).abs() < 0.001);
      expect(sounding.disposed, isFalse);
      await tester.runAsync(silence);
      await until(() => sounding.disposed);
      expect(find.byTooltip('Остановить прослушивание'), findsNothing);
    }

    // Громкость не установилась: звук не начинается.
    await tester.runAsync(() => music.environment(0, true));
    mute = true;
    await tester.tap(find.byTooltip('Послушать «Первая»'));
    await until(() => find.textContaining('Не удалось').evaluate().isNotEmpty);
    expect(outputs.last.played, isFalse);
    expect(outputs.last.disposed, isTrue);
    mute = false;

    // Прерывание во время загрузки отменяет отложенный старт.
    await tester.runAsync(() => music.environment(0.7, true));
    final slow = Completer<void>();
    var loading = false;
    music.repository.online.loader = (_, target, _) async {
      loading = true;
      await slow.future;
      await target.writeAsString('10');
    };
    await tester.tap(find.byTooltip('Послушать «Нет записи»'));
    await until(() => loading);
    final before = outputs.length;
    await tester.runAsync(
      () => music.environment(0.7, false, clearIntent: true),
    );
    slow.complete();
    await until(
      () => find.byTooltip('Остановить прослушивание').evaluate().isEmpty,
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(outputs, hasLength(before));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await music.close();
      await root.delete(recursive: true);
    });
  }, timeout: const Timeout(Duration(seconds: 30)));
}
