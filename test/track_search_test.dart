import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/track_search.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';

import 'media_fakes.dart';

Map<String, dynamic> row(int id, String title, {Object? time = 200000}) => {
  'trackId': id,
  'trackName': title,
  'artistName': 'Автор',
  'trackTimeMillis': time,
};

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
            search: (query) async {
              queries.add(query);
              if (query == 'сбой') throw const SocketException('нет сети');
              return TrackSearch.parse(
                jsonEncode({
                  'results': [row(1, 'Песня'), row(2, 'Новая')],
                }),
              );
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'запрос');
    await tester.pumpAndSettle();
    // Набор текста ищет только в медиатеке.
    expect(queries, isEmpty);
    await tester.tap(find.text('В интернете'));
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
    expect(library.playlist(playlist.id)!.trackIDs, [
      spotify.id,
      library.tracks.last.id,
    ]);

    await tester.enterText(find.byType(TextField), 'сбой');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('Каталог не ответил'), findsOneWidget);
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
}
