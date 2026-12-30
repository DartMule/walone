import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/widgets.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/music_bands.dart';
import 'package:walone/features/music/presentation/liquid_background.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/music/presentation/music_page.dart';
import 'package:walone/features/music/presentation/now_playing.dart';

import 'media_fakes.dart';

class _Beat extends FakeWaveform {
  @override
  double pulse(double seconds) => 1;
  @override
  MusicBands bandsAt(double seconds) => (bass: 1, mid: .7, high: .5);
}

void main() {
  late Directory root;
  late MusicCubit music;
  late MusicTrack track;
  final players = <FakeAudio>[];

  Future<void> settle(WidgetTester tester) async {
    // Файлы и база работают в реальном времени.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      // Фон движется всё время, поэтому pumpAndSettle не дождётся покоя.
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  /// Запись в базу на загруженной машине идёт дольше любой заданной паузы.
  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await settle(tester);
    }
    expect(done(), isTrue);
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    // Запись в базу идёт в реальном времени, поэтому и нажатие тоже.
    await tester.runAsync(() => tester.tap(target));
    await settle(tester);
  }

  Future<void> start(WidgetTester tester, {bool desktop = false}) async {
    players.clear();
    await tester.runAsync(() async {
      root = await Directory.systemTemp.createTemp('walone-player-');
      music = MusicCubit(
        MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: () {
            final audio = FakeAudio();
            players.add(audio);
            return audio;
          },
        ),
        waveformFactory: desktop ? _Beat.new : FakeWaveform.new,
      );
      await music.initialize();
      final file = await File('${root.path}/Sunrise.wav').writeAsString('120');
      track = await music.repository.prepareFile(file.path);
      await music.accept([track], playlistID: allMusicID);
      await Directory('${root.path}/LyricsCache').create();
      await music.repository.lyrics
          .file(track)
          .writeAsString(
            [
              for (var i = 0; i < 20; i++)
                '[00:${'${i * 3}'.padLeft(2, '0')}.00] Строка $i подлиннее, чтобы '
                    'переносилась',
            ].join('\n'),
          );
      await music.play(trackID: track.id, playlistID: allMusicID);
    });
    addTearDown(() async {
      tester.view.reset();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await music.close();
        await root.delete(recursive: true);
      });
    });
    await tester.pumpWidget(
      BlocProvider.value(
        value: music,
        child: MaterialApp(
          theme: WaloneDesign.theme(Brightness.dark),
          home: NowPlaying(desktop: desktop),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('Плеер на компьютере разделяет эффекты и скрывает кнопки', (
    tester,
  ) async {
    await start(tester, desktop: true);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    addTearDown(mouse.removePointer);
    final slider = find.byWidgetPredicate(
      (w) => w is GainSlider && w.label == 'Сила реакции фона на ритм',
    );
    LiquidPainter gradient() =>
        tester
                .widget<CustomPaint>(
                  find
                      .byWidgetPredicate(
                        (w) => w is CustomPaint && w.painter is LiquidPainter,
                      )
                      .last,
                )
                .painter!
            as LiquidPainter;
    double scale() => tester
        .widget<Transform>(find.byKey(const ValueKey('cover-pulse')))
        .transform
        .getMaxScaleOnAxis();
    expect(gradient().bass, 1);
    expect(gradient().mid, .7);
    expect(gradient().high, .5);
    expect(scale(), 1);
    await tester.tapAt(tester.getTopLeft(slider) + const Offset(4, 16));
    await tester.pump();
    expect(gradient().bass, lessThan(.1));
    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(scale(), greaterThan(1));
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 500));
    expect(slider, findsNothing);
    expect(scale(), greaterThan(1));
    await mouse.moveBy(const Offset(20, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(slider.hitTestable(), findsOneWidget);
    await tap(tester, find.text('Очередь'));
    await tester.pump(const Duration(seconds: 4));
    expect(slider.hitTestable(), findsOneWidget);
  }, semanticsEnabled: false);

  testWidgets('Включение диктора возвращает управление и отменяет таймер', (
    tester,
  ) async {
    await start(tester, desktop: true);
    final controls = find.text('Ритм фона');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controls, findsNothing);
    final handle = tester.ensureSemantics();
    try {
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 500));
      expect(controls.hitTestable(), findsOneWidget);
    } finally {
      handle.dispose();
    }
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controls, findsNothing);
  }, semanticsEnabled: false);

  testWidgets('При доступной навигации кнопки остаются на экране', (
    tester,
  ) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await start(tester, desktop: true);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Ритм фона').hitTestable(), findsOneWidget);
  }, semanticsEnabled: false);

  testWidgets('Прежняя палитра сохраняется до конца перехода', (tester) async {
    await start(tester, desktop: true);
    final backdrop = tester.widget<CoverBackdrop>(find.byType(CoverBackdrop));
    Future<void> show(Color color) => tester.pumpWidget(
      BlocProvider.value(
        value: music,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => backdrop.builder(
                context,
                const SizedBox(),
                List.filled(3, color),
              ),
            ),
          ),
        ),
      ),
    );
    List<Color> layers() => [
      for (final paint in tester.widgetList<CustomPaint>(
        find.byType(CustomPaint),
      ))
        if (paint.painter case LiquidPainter painter) painter.colors.first,
    ];
    await show(Colors.red);
    await show(Colors.blue);
    await tester.pump(const Duration(milliseconds: 50));
    expect(layers(), [Colors.red, Colors.blue]);
    await tester.pump(const Duration(milliseconds: 700));
    expect(layers(), [Colors.blue]);
  });

  testWidgets('Даже на белом фоне контраст вторичного текста не ниже 4,5', (
    tester,
  ) async {
    await start(tester, desktop: true);
    final overlay = tester
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .map((box) => box.gradient)
        .whereType<LinearGradient>()
        .singleWhere(
          (gradient) =>
              gradient.begin == Alignment.topCenter &&
              gradient.end == Alignment.bottomCenter &&
              gradient.colors.length == 3,
        );
    for (final shade in overlay.colors) {
      final back = Color.alphaBlend(shade, Colors.white);
      final text = Color.alphaBlend(Colors.white70, back);
      expect(
        (text.computeLuminance() + .05) / (back.computeLuminance() + .05),
        greaterThanOrEqualTo(4.5),
      );
    }
  });

  testWidgets('Текст следует за песней, нажатие на строку перематывает', (
    tester,
  ) async {
    await start(tester);
    await tap(tester, find.text('Текст'));
    Color? color(int i) => DefaultTextStyle.of(
      tester.element(find.textContaining('Строка $i подлиннее')),
    ).style.color;
    await tester.runAsync(() async {
      players
          .singleWhere((p) => p.playing)
          .position
          .add(const Duration(seconds: 7));
    });
    await settle(tester);
    expect(color(2), Colors.white);
    expect(color(3)!.a, closeTo(0.5, 0.01));

    await tap(tester, find.textContaining('Строка 3 подлиннее'));
    expect(music.state.position, 9);
    expect(color(3), Colors.white);
  });

  testWidgets('Сердечко складывает песню в «Любимые треки» и убирает', (
    tester,
  ) async {
    await start(tester);
    final opened = music.state.library.selectedID;
    // Плейлист появляется сразу с песней, и на миг не открывается.
    final seen = <(String?, int?)>{};
    final states = music.stream.listen((s) {
      seen.add((s.library.selectedID, s.library.liked?.trackIDs.length));
    });
    addTearDown(states.cancel);
    await tap(tester, find.byTooltip('В любимые'));
    await until(
      tester,
      () => music.state.library.liked?.trackIDs.isNotEmpty ?? false,
    );
    expect(music.state.library.liked?.name, 'Любимые треки');
    expect(music.state.library.liked?.trackIDs, [track.id]);
    expect(seen.map((s) => s.$1).toSet(), {opened});
    expect(seen.map((s) => s.$2), isNot(contains(0)));
    await tap(tester, find.byTooltip('Убрать из любимых'));
    await until(tester, () => music.state.library.liked!.trackIDs.isEmpty);
    expect(music.state.library.liked?.trackIDs, isEmpty);
    expect(music.state.library.tracks, hasLength(1));
  });

  testWidgets('«•••» в плеере открывает меню трека', (tester) async {
    await start(tester);
    final online = MusicTrack.online(
      key: 'itunes:1',
      title: 'Онлайн',
      artists: ['Автор'],
      duration: 200,
    );
    await tester.runAsync(() async {
      music.repository.online.loader = (_, file, _) =>
          file.writeAsString('200');
      await music.accept([online], playlistID: allMusicID);
      await music.play(trackID: online.id, playlistID: allMusicID);
    });
    final wanted = <String>[];
    await tester.pumpWidget(
      BlocProvider.value(
        value: music,
        child: MaterialApp(
          theme: WaloneDesign.theme(Brightness.light),
          home: Scaffold(
            body: MusicPlayerBar(onFindOther: (t) => wanted.add(t.title)),
          ),
        ),
      ),
    );
    await settle(tester);
    await tap(tester, find.byTooltip('Открыть плеер на всё окно'));
    await tap(tester, find.byTooltip('Действия с треком'));
    // Места в списке у плеера нет, переставлять и выделять нечего.
    expect(find.text('Выбрать несколько'), findsNothing);
    expect(find.text('Переместить выше'), findsNothing);
    await tap(tester, find.text('Добавить в плейлист…'));
    await tap(tester, find.text('Готово'));
    await tap(tester, find.byTooltip('Действия с треком'));
    // Песня сменилась при открытом меню: действие относится к прежней.
    await tester.runAsync(
      () => music.play(trackID: track.id, playlistID: allMusicID),
    );
    await settle(tester);
    await tap(tester, find.text('Найти другую запись…'));
    expect(wanted, ['Онлайн']);
    expect(find.byType(NowPlaying), findsNothing);
  });

  testWidgets('Текст и очередь берут системный размер шрифта', (tester) async {
    await start(tester);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final size in const [Size(320, 568), Size(360, 720), Size(667, 375)]) {
      tester.view.physicalSize = size;
      await tester.pump(const Duration(seconds: 1));
      for (final (panel, content) in [
        ('Текст', find.textContaining('Строка 0 подлиннее')),
        ('Очередь', find.widgetWithText(ListTile, 'Sunrise')),
      ]) {
        await tester.ensureVisible(find.text(panel));
        await tap(tester, find.text(panel));
        expect(tester.takeException(), isNull, reason: '$size $panel');
        expect(
          MediaQuery.textScalerOf(tester.element(content)).scale(10),
          20,
          reason: '$size $panel',
        );
      }
      await tap(tester, find.text('Очередь'));
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });

  testWidgets('Плеер помещается в окна любых размеров', (tester) async {
    await start(tester);
    tester.view.devicePixelRatio = 1;
    for (final size in const [
      Size(320, 568),
      Size(360, 720),
      Size(667, 375),
      Size(700, 700),
      Size(900, 600),
      Size(1280, 800),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump(const Duration(seconds: 1));
      for (final panel in ['Текст', 'Очередь']) {
        await tester.ensureVisible(find.text(panel));
        await tap(tester, find.text(panel));
        expect(tester.takeException(), isNull, reason: '$size $panel');
      }
      await tap(tester, find.text('Очередь'));
      expect(tester.takeException(), isNull, reason: '$size');
    }
  });
}
