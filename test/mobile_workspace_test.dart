import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/core/widgets.dart' show WaloneGlassHost;
import 'package:walone/core/design_system.dart';
import 'package:walone/features/atmosphere/domain/atmosphere.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/playlist_shelf.dart';
import 'package:walone/features/profile/data/profile_backups.dart';
import 'package:walone/features/statistics/domain/activity.dart';
import 'package:walone/features/profile/presentation/profile_page.dart';
import 'package:walone/mobile_workspace.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-mobile-');
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'Музыка и дождь без desktop-каналов, статистика после перезапуска',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      for (final name in ['keyboard', 'lifecycle', 'desktop', 'workspace']) {
        final channel = MethodChannel('dev.soyjanks.walone/$name');
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add('$name/${call.method}');
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      final players = <FakeAudio>[];
      final session = PlaybackSession(
        root,
        audio: () {
          final player = FakeAudio();
          players.add(player);
          return player;
        },
      );
      addTearDown(session.close);
      final mix = AtmosphereMix(
        keyboardID: 'desktop-only',
        keyboard: const SoundLayer(enabled: true, volume: 0.65),
        layers: const {'rain': SoundLayer(enabled: true)},
      );
      await session.atmosphere.store.write({
        'version': 1,
        'masterVolume': 0.7,
        'mix': mix.toJson(),
        'presets': [
          AtmospherePreset(id: 'one', name: 'Дождь', mix: mix).toJson(),
        ],
      });
      await session.initialize();
      expect(session.atmosphere.state.error, isNull);
      final source = await File('${root.path}/music.wav').writeAsString('60');
      final music = session.music;
      final track = await music.repository.prepareFile(source.path);
      await music.accept([track], playlistID: allMusicID);
      await music.play(trackID: track.id, playlistID: allMusicID);
      await session.atmosphere.selectPreset('one');
      expect(players.where((p) => p.playing && !p.disposed), hasLength(2));
      await session.atmosphere.setBackgroundVolume(0.5);
      await session.statistics.tick();
      expect(session.statistics.state.keyboardError, isNull);
      await session.close();
      expect(players.every((p) => p.disposed), isTrue);
      final next = PlaybackSession(root, audio: FakeAudio.new);
      addTearDown(next.close);
      await next.initialize();
      expect(next.music.state.library.tracks.single.id, track.id);
      expect(next.music.state.playing, isFalse);
      expect(next.atmosphere.state.running, isFalse);
      expect(next.atmosphere.state.mix.toJson(), mix.toJson());
      expect(next.atmosphere.state.backgroundVolume, 0.5);
      expect(next.statistics.state.days.last.listeningMs, greaterThan(0));
      expect(next.statistics.state.days.last.atmosphereMs, greaterThan(0));
      expect(next.statistics.state.days.last.musicMs, greaterThan(0));
      await next.close();
      expect(calls, isEmpty);
    },
  );

  testWidgets('Навигация телефона и планшета без клавиатуры', (tester) async {
    // Фон плеера движется всё время, и pumpAndSettle не дождался бы покоя.
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final players = <FakeAudio>[];
    final session = (await tester.runAsync(
      () async => PlaybackSession(
        root,
        audio: () {
          final player = FakeAudio();
          players.add(player);
          return player;
        },
      ),
    ))!;
    var closed = false;
    addTearDown(() async {
      if (!closed) await session.close();
    });
    // Нажатия сохраняют выбор в базу: чередуем настоящее и тестовое время.
    Future<void> saved(bool Function() done, {bool settle = true}) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
      if (settle) await tester.pumpAndSettle();
    }

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    ThemeMode? theme;
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          RepositoryProvider<ProfileAccess>.value(
            value: (
              backups: ProfileBackups(root, session),
              reload: () async {},
            ),
          ),
          BlocProvider.value(value: session.music),
          BlocProvider.value(value: session.atmosphere),
          BlocProvider.value(value: session.timer),
          BlocProvider.value(value: session.sleep),
          BlocProvider.value(value: session.statistics),
        ],
        child: MaterialApp(
          builder: (_, child) => WaloneGlassHost(
            flat: true,
            onThemeModeChanged: (mode) => theme = mode,
            child: child!,
          ),
          theme: WaloneDesign.theme(Brightness.light),
          locale: const Locale('ru'),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('ru'), Locale('en')],
          home: const MobileWorkspace(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(find.byTooltip('Профиль и устройства'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Вид'));
    await tester.pumpAndSettle();
    expect(find.text('Использовать системный цвет'), findsNothing);
    expect(find.text('Глубина интерфейса'), findsNothing);
    await tester.tap(find.text('Тёмная'));
    await tester.pumpAndSettle();
    expect(theme, ThemeMode.dark);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Профиль и устройства'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Подключить устройство'));
    await tester.pump();
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 50 && find.text('Создать профиль').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('Создать профиль'), findsOneWidget);
    expect(find.text('Восстановить из файла'), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await session.music.initialize();
      final file = await File('${root.path}/Sunrise.wav').writeAsString('120');
      final track = await session.music.repository.prepareFile(file.path);
      await session.music.accept([track], playlistID: allMusicID);
      await session.music.play(trackID: track.id, playlistID: allMusicID);
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sunrise'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Свернуть'), findsOneWidget);
    expect(find.text('2:00'), findsOneWidget);
    // После поворота мини-плеер под большим уже другой, меню работает.
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с треком'));
    await tester.pumpAndSettle();
    expect(find.text('Изменить трек…'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    tester.view.physicalSize = const Size(360, 720);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Таймер сна'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Своё время'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '7');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Запустить'));
    await tester.pumpAndSettle();
    expect(session.sleep.state?.seconds, 420);
    await tester.tap(find.byTooltip('Свернуть'));
    await tester.pumpAndSettle();
    expect(find.text('00:07:00'), findsOneWidget);
    await tester.tap(find.text('00:07:00'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отключить'));
    await tester.pumpAndSettle();
    expect(session.sleep.state, isNull);
    for (final (tab, label) in [
      ('Музыка', '1 трек'),
      ('Атмосфера', 'Дождь'),
      ('Статистика', 'Дней подряд с целью: 0'),
      ('Фокус', 'Готово к работе'),
    ]) {
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text(tab),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
    }
    Future<void> openTab(String tab) async {
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text(tab),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Светлые значки тёмной сцены не остаются на светлых вкладках.
    Brightness? icons() => SystemChrome.latestStyle?.statusBarIconBrightness;
    session.timer.toggle();
    await tester.pumpAndSettle();
    expect(icons(), Brightness.light);
    await openTab('Музыка');
    expect(icons(), Brightness.dark);
    session.timer.toggle();
    session.timer.reset();
    await tester.pumpAndSettle();
    // Серия считается по выбранной вкладке, а не по цели с компьютера.
    await tester.runAsync(() async {
      final stats = session.statistics;
      await stats.initialize();
      final now = DateTime.now();
      await stats.database.record(
        {
          for (final day in [now, previousDay(now)])
            dayKey(day): ActivityIncrement()..focusMs = 3600000,
        },
        await stats.database.preferences(),
        {},
      );
      await stats.selectPeriod(StatisticsPeriod.all);
    });
    await openTab('Статистика');
    expect(find.text('Дней подряд с целью: 2'), findsOneWidget);
    await openTab('Музыка');
    // Позиция трека не перестраивает вкладку целиком.
    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    // Прежние сохранения закончены: дальше медиатеку никто не меняет.
    await tester.runAsync(() => session.music.select(allMusicID));
    await tester.pumpAndSettle();
    final rebuilt = <String>[];
    debugOnRebuildDirtyWidget = (element, _) =>
        rebuilt.add('${element.widget.runtimeType}');
    final library = session.music.state.library;
    await tester.runAsync(() async {
      players
          .singleWhere((p) => p.playing)
          .position
          .add(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pump();
    debugOnRebuildDirtyWidget = null;
    expect(session.music.state.position, 1);
    expect(session.music.state.library, same(library));
    expect(rebuilt, isNotEmpty);
    expect(rebuilt, isNot(contains('_Library')));
    await tester.tap(find.text('Треки'));
    await tester.pumpAndSettle();
    // Телефон боком: список доступен, шапка прокручивается вместе с ним.
    for (final size in const [Size(667, 375), Size(800, 360)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(ListTile, 'Sunrise').hitTestable(),
        findsOneWidget,
      );
    }
    tester.view.physicalSize = const Size(360, 720);
    await tester.pumpAndSettle();
    await openTab('Фокус');
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    await tester.tap(find.text('Sunrise'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Очередь'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Sunrise'), findsOneWidget);
    await tester.tap(find.byTooltip('Свернуть'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Музыка'));
    await tester.pumpAndSettle();
    expect(find.text('1 трек'), findsOneWidget);
    await tester.runAsync(() async {
      await session.music.savePlaylist('Новый список');
      await session.music.addToPlaylist({
        session.music.state.library.tracks.single.id,
      }, session.music.state.library.selectedID!);
    });
    await tester.pumpAndSettle();
    // Созданный плейлист открыт; «Треки» возвращают ко всей медиатеке.
    expect(find.text('Новый список'), findsOneWidget);
    await tester.tap(find.text('Треки'));
    await tester.pumpAndSettle();
    await saved(() => session.music.state.library.selectedID == allMusicID);
    expect(find.text('Новый список'), findsNothing);
    await tester.tap(find.text('Исполнители'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Новый список'));
    await saved(() => session.music.state.library.selectedID != allMusicID);
    // «Назад» из плейлиста ведёт к полке, повторно — в него же.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistShelf), findsOneWidget);
    // С полки скрытый плейлист уже не изменить.
    await saved(() => session.music.state.library.selectedID == allMusicID);
    await tester.tap(find.byTooltip('Плейлисты и файлы'));
    await tester.pumpAndSettle();
    expect(find.text('Создать плейлист'), findsOneWidget);
    expect(find.text('Удалить плейлист'), findsNothing);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    // Уход к полке во время импорта: плейлист не остаётся выбранным скрыто,
    // даже если импорт выбрал его снова.
    final list = session.music.state.library.playlists
        .firstWhere((p) => p.name == 'Новый список')
        .id;
    await tester.tap(find.text('Новый список'));
    await saved(() => session.music.state.library.selectedID == list);
    await tester.pumpAndSettle();
    // Индикатор импорта крутится всё время, поэтому кадры по одному.
    session.music.setImporting(true);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await saved(
      () => session.music.state.library.selectedID == allMusicID,
      settle: false,
    );
    await tester.runAsync(
      () => session.music.accept([
        session.music.state.library.tracks.single,
      ], importPlaylistID: list),
    );
    session.music.setImporting(false);
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistShelf), findsOneWidget);
    await saved(() => session.music.state.library.selectedID == allMusicID);
    // «Треки» открываются и во время импорта, а файлы идут в исходный список.
    await tester.tap(find.text('Новый список'));
    await saved(() => session.music.state.library.selectedID == list);
    final chosen = Completer<List<String>>();
    const files = MethodChannel('plugins.flutter.io/file_selector');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      files,
      (_) => chosen.future,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        files,
        null,
      ),
    );
    await tester.tap(find.byTooltip('Плейлисты и файлы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Добавить файлы'));
    await saved(() => session.music.state.importing, settle: false);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Треки'));
    await saved(
      () => session.music.state.library.selectedID == allMusicID,
      settle: false,
    );
    final second = File('${root.path}/Second.wav')..writeAsStringSync('90');
    chosen.complete([second.path]);
    await saved(() => !session.music.state.importing);
    expect(session.music.state.library.playlist(list)!.trackIDs, hasLength(2));
    expect(session.music.state.library.selectedID, allMusicID);
    // Подсветка трека рисуется внутри списка и не заходит под шапку.
    final ink = Material.of(
      tester.element(find.byTooltip('Действия с треком').first),
    ) as RenderBox;
    expect(
      ink.localToGlobal(Offset.zero).dy,
      greaterThan(tester.getBottomLeft(find.text('Плейлисты')).dy),
    );
    // Лист трека: плейлист отмечается и снимается, не закрывая листа.
    await tester.tap(find.byTooltip('Действия с треком').first);
    await tester.pumpAndSettle();
    final first = session.music.state.library.tracks.first.id;
    bool inList() =>
        session.music.state.library.playlist(list)!.trackIDs.contains(first);
    final key = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('Новый список'),
    );
    expect(inList(), isTrue);
    await tester.tap(key);
    await saved(() => !inList());
    await tester.tap(key);
    await saved(inList);
    // Новый плейлист получает трек, а открытый список не меняется.
    await tester.tap(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.text('Новый'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'Из листа',
    );
    await tester.tap(find.text('Сохранить'));
    await saved(
      () => session.music.state.library.playlists.any(
        (p) => p.name == 'Из листа' && p.trackIDs.contains(first),
      ),
    );
    await saved(() => session.music.state.library.selectedID == allMusicID);
    ScaffoldMessenger.of(tester.element(find.byType(NavigationRail)))
        .clearSnackBars();
    await tester.pumpAndSettle();
    // Отметка текущего плейлиста переставляет трек: действия листа следуют
    // за его новым местом.
    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Новый список'));
    await saved(() => session.music.state.library.selectedID == list);
    List<String> order() =>
        session.music.state.library.playlist(list)!.trackIDs;
    final [top, bottom] = order();
    await tester.tap(find.byTooltip('Действия с треком').first);
    await tester.pumpAndSettle();
    expect(find.text('Ниже'), findsOneWidget);
    expect(find.text('Выше'), findsNothing);
    await tester.tap(key);
    await saved(() => !order().contains(top));
    expect(find.text('Убрать из плейлиста'), findsNothing);
    await tester.tap(key);
    await saved(() => order().last == top);
    expect(find.text('Ниже'), findsNothing);
    await tester.tap(find.text('Выше'));
    await saved(() => order().first == top);
    expect(order(), [top, bottom]);
    await tester.pumpAndSettle();
    // Плейлист, созданный с вкладки «Исполнители», открывается сразу.
    await tester.tap(find.text('Исполнители'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Плейлисты и файлы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать плейлист'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      'Пустой',
    );
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    await tester.pumpAndSettle();
    await saved(
      () => session.music.state.library.playlists.any(
        (p) =>
            p.name == 'Пустой' &&
            p.id == session.music.state.library.selectedID,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistShelf), findsNothing);
    expect(find.text('Пустой'), findsOneWidget);
    // А с самой полки поиск идёт по всей медиатеке.
    await tester.tap(find.text('Исполнители'));
    await tester.pumpAndSettle();
    await saved(() => session.music.state.library.selectedID == allMusicID);
    await tester.enterText(find.byType(TextField), 'Sunrise');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Sunrise'), findsOneWidget);
    // При поиске видны только результаты.
    expect(find.text('Плейлисты'), findsNothing);
    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pumpAndSettle();
    // Новый плейлист сразу открывается: отмеченное в прежнем списке не
    // должно попасть под удаление.
    await tester.longPress(find.widgetWithText(ListTile, 'Sunrise'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 1'), findsOneWidget);
    await tester.tap(find.byTooltip('Плейлисты и файлы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать плейлист'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'Пока пусто');
    await tester.tap(find.text('Сохранить'));
    await saved(() => session.music.state.library.selectedID != allMusicID);
    expect(find.text('Выбрано: 1'), findsNothing);
    expect(find.text('Пока пусто'), findsWidgets);
    expect(find.widgetWithIcon(IconButton, Icons.delete_outline), findsNothing);
    final empty = session.music.state.library.selectedID!;
    await tester.runAsync(() => session.music.deletePlaylist(empty));
    await saved(() => session.music.state.library.selectedID == allMusicID);
    // Долгое нажатие отмечает трек, «Назад» снимает отметку.
    await tester.longPress(find.widgetWithText(ListTile, 'Sunrise'));
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 1'), findsOneWidget);
    // Во время импорта медиатека не меняется, и кнопки об этом говорят.
    final delete = find.widgetWithIcon(IconButton, Icons.delete_outline);
    expect(tester.widget<IconButton>(delete).onPressed, isNotNull);
    session.music.setImporting(true);
    await tester.pump();
    await tester.pump();
    expect(tester.widget<IconButton>(delete).onPressed, isNull);
    session.music.setImporting(false);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Выбрано: 1'), findsNothing);
    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    // Телефон боком: поле сохраняет фокус, полка сбрасывает запрос.
    tester.view.physicalSize = const Size(667, 375);
    await tester.pumpAndSettle();
    await tester.showKeyboard(find.byType(TextField));
    tester.testTextInput.enterText('S');
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistShelf), findsNothing);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    await tester.tap(find.byTooltip('Очистить поиск'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistShelf), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    tester.view.physicalSize = const Size(1024, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Статистика'));
    await tester.pumpAndSettle();
    // Соседние недели стоят в одних колонках.
    expect(
      tester.getCenter(find.text('8')).dx,
      moreOrLessEquals(tester.getCenter(find.text('1')).dx),
    );
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Музыка').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Новый список'));
    await saved(() => session.music.state.library.selectedID != allMusicID);
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistShelf), findsNothing);
    expect(find.text('Sunrise'), findsWidgets);
    await tester.tap(find.byTooltip('Плейлисты и файлы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Обмен плейлистами'));
    await tester.pumpAndSettle();
    expect(find.text('Получить плейлист'), findsOneWidget);
    expect(
      tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
      isFalse,
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Плейлисты и файлы'));
    await tester.pumpAndSettle();
    expect(find.text('Добавить файлы'), findsOneWidget);
    expect(find.text('Удалить плейлист'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    unawaited(session.close().whenComplete(() => closed = true));
    await saved(() => closed);
  });
}
