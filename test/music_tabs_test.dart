import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/widgets.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';
import 'package:walone/features/music/presentation/now_playing.dart';

import 'media_fakes.dart';

void main() {
  late Directory root;
  late MusicCubit music;
  late ImportCubit importer;

  Future<void> start(WidgetTester tester, Widget page) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('desktop_drop'),
      (_) async => null,
    );
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-tabs-');
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: FakeAudio.new,
        ),
        waveformFactory: FakeWaveform.new,
      );
      await music.initialize();
      importer = ImportCubit(music, FakeVkSession(root));
      final tracks = [
        for (final (i, artist) in ['Редкий', 'Частый', 'Частый'].indexed)
          MusicTrack.online(
            key: 'itunes:$i',
            title: 'Песня $i',
            artists: [artist],
            duration: 100,
          ),
      ];
      await music.accept(tracks, playlistID: allMusicID);
      await music.savePlaylist('Для дороги');
      await music.addToPlaylist({
        tracks.first.id,
      }, music.state.library.selectedID!);
      await music.savePlaylist('Пустой');
      await music.select(allMusicID);
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await importer.close();
        await music.close();
        await root.delete(recursive: true);
      });
    });
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: music),
          BlocProvider.value(value: importer),
        ],
        child: MaterialApp(
          theme: WaloneDesign.theme(Brightness.dark),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    // Запись в базу идёт в реальном времени, поэтому и нажатие тоже.
    await tester.runAsync(() async {
      await tester.tap(target);
      // Пустая операция встаёт в ту же очередь: после неё запись закончена.
      await music.reorder('', 0, 0);
      await Future<void>.delayed(const Duration(milliseconds: 60));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('Вкладки ведут к плейлистам и исполнителям и обратно', (
    tester,
  ) async {
    await start(tester, const MusicPage());
    expect(find.text('Песня 2'), findsOneWidget);

    await tap(tester, find.text('Плейлисты'));
    expect(find.text('Песня 2'), findsNothing);
    expect(find.text('0 треков'), findsOneWidget);
    await tap(tester, find.byTooltip('Действия с плейлистом и медиатекой'));
    expect(find.text('Удалить плейлист'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'дорог');
    await tester.pumpAndSettle();
    expect(find.text('Пустой'), findsNothing);
    await tap(tester, find.text('Для дороги'));
    expect(find.text('Песня 0'), findsOneWidget);
    expect(find.text('Песня 2'), findsNothing);
    expect(find.text('Слушать'), findsOneWidget);

    await tap(tester, find.byTooltip('Все плейлисты'));
    expect(find.text('Пустой'), findsOneWidget);

    await tap(tester, find.text('Исполнители'));
    expect(
      tester.getTopLeft(find.text('Частый')).dx,
      lessThan(tester.getTopLeft(find.text('Редкий')).dx),
    );
    await tap(tester, find.text('Частый'));
    expect(find.text('Песня 0'), findsNothing);
    expect(find.text('Песня 2'), findsOneWidget);

    // Нажатие на уже выбранную вкладку закрывает исполнителя.
    await tap(tester, find.text('Исполнители'));
    expect(find.text('Редкий'), findsOneWidget);
    await tap(tester, find.text('Треки'));
    expect(find.text('Песня 0'), findsOneWidget);
    expect(find.text('Песня 2'), findsOneWidget);
  });

  testWidgets('Играющий трек открывается сразу и в огромном списке', (
    tester,
  ) async {
    final page = GlobalKey<MusicPageState>();
    await start(tester, MusicPage(key: page));
    final tracks = [
      for (var i = 0; i < 3000; i++)
        MusicTrack.online(
          key: 'itunes:many$i',
          title: 'Номер $i',
          artists: ['Автор'],
          duration: 100,
        ),
    ];
    await tester.runAsync(() async {
      music.repository.online.loader = (_, target, _) =>
          target.writeAsString('100');
      await music.accept(tracks, playlistID: allMusicID);
      await music.play(trackID: tracks[2500].id, playlistID: allMusicID);
    });
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Номер 2500'), findsNothing);
    await tester.runAsync(() => page.currentState!.revealCurrentTrack());
    // Один кадр на прыжок и один на точное место.
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
    expect(find.text('Номер 2500').hitTestable(), findsOneWidget);
    await tester.runAsync(music.pause);
  });

  testWidgets('С витрины файлы не попадают в закрытый плейлист', (
    tester,
  ) async {
    await start(tester, const MusicPage());
    for (final (tab, open, back) in [
      ('Плейлисты', 'Для дороги', 'Все плейлисты'),
      ('Исполнители', 'Редкий', 'Все исполнители'),
    ]) {
      await tap(tester, find.text(tab));
      await tap(tester, find.text(open));
      await tap(tester, find.byTooltip(back));
      expect(find.text(open), findsOneWidget, reason: 'Витрина осталась');
      // Отсюда назначение берут меню, перетаскивание и импорт ссылки.
      expect(music.repository.library.selectedID, allMusicID);
      await tester.runAsync(() async {
        final file = File('${root.path}/$tab.mp3');
        await file.writeAsString('10 $tab');
        await importer.files([file.path]);
      });
      await tester.pumpAndSettle();
      expect(importer.state.error, isNull);
      expect(find.text(open), findsOneWidget);
    }
    final library = music.repository.library;
    expect(library.tracks, hasLength(5));
    expect(library.playlists.first.trackIDs, hasLength(1));
  });

  testWidgets('Новым плейлистом можно управлять сразу', (tester) async {
    await start(tester, const MusicPage());
    await tap(tester, find.text('Плейлисты'));
    await tester.runAsync(() => music.savePlaylist('Только что'));
    await tester.pumpAndSettle();
    expect(find.text('Слушать'), findsOneWidget);
    await tap(tester, find.byTooltip('Действия с плейлистом и медиатекой'));
    expect(find.text('Переименовать'), findsOneWidget);
    expect(find.text('Удалить плейлист'), findsOneWidget);
  });

  testWidgets('В компактном плеере видно включённый случайный порядок', (
    tester,
  ) async {
    await start(tester, const Scaffold(body: MusicPlayerBar(compact: true)));
    Color? color() =>
        IconTheme.of(tester.element(find.byIcon(Icons.shuffle_rounded))).color;
    final scheme = WaloneDesign.theme(Brightness.dark).colorScheme;
    expect(color(), scheme.onSurfaceVariant);
    await tap(tester, find.byTooltip('Случайный порядок'));
    // Под нагрузкой запись в базу дольше паузы в tap.
    for (var i = 0; i < 100 && !music.state.library.shuffle; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    await tester.pumpAndSettle();
    expect(color(), scheme.primary);
  });

  testWidgets('Escape закрывает плеер и после нажатия на ползунок', (
    tester,
  ) async {
    await start(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => NowPlaying.open(context),
          child: const Text('Открыть'),
        ),
      ),
    );
    await tap(tester, find.text('Открыть'));
    await tap(tester, find.bySemanticsLabel('Громкость музыки').first);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(NowPlaying), findsNothing);
  });
}
