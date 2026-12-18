import 'dart:async';
import 'dart:io';

import 'package:audio_session/audio_session.dart' show AVAudioSession;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:walone/mobile_audio_handler.dart';
import 'package:integration_test/integration_test.dart';
import 'package:walone/features/music/data/shared_audio.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/domain/history_merge.dart';
import 'package:walone/main.dart';
import 'package:walone/mobile_workspace.dart';
import 'package:walone/playback_session.dart';

Widget workspace(PlaybackSession session) => MultiBlocProvider(
  providers: [
    RepositoryProvider.value(value: session),
    BlocProvider.value(value: session.music),
    BlocProvider.value(value: session.atmosphere),
    BlocProvider.value(value: session.timer),
    BlocProvider.value(value: session.sleep),
    BlocProvider.value(value: session.statistics),
  ],
  child: const MaterialApp(home: MobileWorkspace()),
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Мобильная оболочка и воспроизведение двух локальных источников', (
    tester,
  ) async {
    await tester.pumpWidget(const WaloneApp(mobile: true));
    for (
      var i = 0;
      i < 100 && find.byType(MobileWorkspace).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(MobileWorkspace), findsOneWidget);
    await tester.tap(find.byIcon(Icons.account_circle_outlined));
    final restore = find.byIcon(Icons.restore);
    for (var i = 0; i < 60 && restore.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(restore, findsOneWidget);
    final route = ModalRoute.of(tester.element(restore))!;
    for (
      var i = 0;
      i < 60 &&
          (!route.animation!.isCompleted ||
              find.byType(LinearProgressIndicator).evaluate().isNotEmpty);
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.tap(find.byType(BackButton));
    for (var i = 0; i < 60 && restore.evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(restore, findsNothing);
    final initial = tester
        .element(find.byType(MobileWorkspace))
        .read<PlaybackSession>();
    await tester.pumpWidget(const SizedBox.shrink());
    await initial.close();

    // Проверяем нативный проигрыватель отдельно от личной медиатеки.
    final root = await Directory.systemTemp.createTemp('walone-playback-');
    addTearDown(() => root.delete(recursive: true));
    final session = PlaybackSession(root);
    addTearDown(session.close);
    await session.initialize();
    final controls = await MobileAudioHandler.instance;
    controls.attach(session);
    addTearDown(controls.detach);
    final bytes = await rootBundle.load('assets/atmosphere/ocean.wav');
    final source = await File('${root.path}/ocean.wav')
        .writeAsBytes(Uint8List.sublistView(bytes));
    final music = session.music;
    final track = await music.repository.prepareFile(source.path);
    await music.accept([track], playlistID: allMusicID);
    await session.atmosphere.setMaster(0.02);
    await music.play(trackID: track.id, playlistID: allMusicID);
    await session.atmosphere.setLayer('rain', enabled: true);
    await session.atmosphere.toggleBackground();
    await tester.pump(const Duration(seconds: 1));
    expect(session.atmosphere.state.error, isNull);
    expect(session.atmosphere.state.running, isTrue);
    expect(music.state.error, isNull);
    expect(music.state.position, greaterThan(0));
    expect(controls.mediaItem.value?.title, track.title);
    expect(controls.playbackState.value.playing, isTrue);
    if (Platform.isIOS) {
      await tester.pumpWidget(workspace(session));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.expand_less));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      Future<void> checkOutput() async {
        final output = find.byKey(const ValueKey('audio-output'));
        for (var i = 0; i < 30 && output.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final route = await AVAudioSession().currentRoute;
        expect(route.outputs, isNotEmpty);
        expect(
          tester.widget<Text>(output).data,
          route.outputs.map((p) => p.portName).join(', '),
        );
        expect(
          tester.widget<UiKitView>(find.byType(UiKitView)).viewType,
          'dev.soyjanks.walone/airplay',
        );
      }

      await checkOutput();
      await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Sounds'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await checkOutput();
      expect(music.state.playing, isTrue);
      expect(session.atmosphere.state.running, isTrue);
      debugPrint('Walone: AirPlay picker and audio output verified');
      await tester.tap(find.text('Timer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.ensureVisible(find.text('Daily focus goal'));
      await tester.tap(find.text('Daily focus goal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextFormField), '0');
      await tester.tap(find.text('Save'));
      await tester.pump();
      expect(find.text('Enter 1 to 1440 minutes'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '40');
      await tester.tap(find.text('Save'));
      for (
        var i = 0;
        i < 30 && find.text('40 min left').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('40 min left'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    const widgets = MethodChannel('dev.soyjanks.walone/widgets');
    Future<Map<String, bool>> snapshot() async =>
        (await widgets.invokeMapMethod<String, bool>('snapshot'))!;
    session.timer.toggle();
    await tester.pump(const Duration(seconds: 1));
    final active = await snapshot();
    expect(active['saved'], isTrue);
    expect(active['statistics'], isTrue);
    expect(active['focus'], isTrue);
    expect(active['focusRunning'], isTrue);
    if (Platform.isIOS) {
      expect(active['running'], isTrue);
      if (active['enabled'] == true) expect(active['live'], isTrue);
    }
    if (active['simulator'] == true) {
      expect(
        await widgets.invokeMethod<bool>('performIntent', 'pomodoro.pause'),
        isTrue,
      );
      expect(session.timer.state.pomodoro.running, isFalse);
      await tester.pump(const Duration(milliseconds: 200));
      expect((await snapshot())['focusRunning'], isFalse);
      for (final action in ['skip', 'start', 'reset']) {
        expect(
          await widgets.invokeMethod<bool>('performIntent', 'pomodoro.$action'),
          isTrue,
        );
        await tester.pump(const Duration(milliseconds: 250));
        final focus = await snapshot();
        expect(focus['focusBreak'], action != 'reset');
        expect(focus['focusRunning'], action == 'start');
      }
      debugPrint(
        'Walone: Pomodoro widget pause, skip, resume and reset verified',
      );
    } else {
      session.timer.toggle();
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect((await snapshot())['saved'], isTrue);
    session.timer.reset();
    await tester.pump(const Duration(seconds: 1));
    final cleared = await snapshot();
    if (Platform.isIOS) expect(cleared['live'], isFalse);
    debugPrint(
      'Walone: native widget snapshot and timer verified, live=${active['live']}',
    );
    await music.savePlaylist('Ocean');
    final id = music.state.library.playlists.single.id;
    await music.addToPlaylist({track.id}, id);
    await session.atmosphere.savePreset('Rain');
    await tester.pumpWidget(workspace(session));
    await tester.pump();
    await tester.tap(find.text('Widget favorites'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Rain'));
    await tester.pump();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Ocean'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pump();
    for (var i = 0; i < 30 && !(await snapshot())['favorites']!; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect((await snapshot())['favorites'], isTrue);
    expect(session.favorites.selected.map((e) => e.name), ['Rain', 'Ocean']);
    await tester.pumpWidget(const SizedBox.shrink());
    if (active['simulator'] == true) {
      await controls.pause();
      for (final item in session.favorites.selected) {
        expect(
          await widgets.invokeMethod<bool>(
            'performIntent',
            'favorite:${item.key}',
          ),
          isTrue,
        );
      }
      expect(music.state.library.playingID, id);
      expect(music.state.playing, isTrue);
      expect(session.atmosphere.state.running, isTrue);
      debugPrint('Walone: favorites widget intents verified');
      Future<void> shortcut(String name) async {
        expect(
          await widgets.invokeMethod<bool>('performShortcut', name),
          isTrue,
          reason: name,
        );
      }

      await shortcut('playlist');
      expect((await snapshot())['privateCatalog'], isTrue);
      expect(music.state.library.playingID, id);
      expect(music.state.playing, isTrue);
      await shortcut('preset');
      expect(session.atmosphere.state.running, isTrue);
      await shortcut('sleep');
      expect(session.sleep.state?.duration, const Duration(minutes: 15));
      await shortcut('cancel');
      expect(session.sleep.state, isNull);
      debugPrint(
        'Walone: playlist, sound preset and timer App Intents verified',
      );
    }
    if (const bool.fromEnvironment('WALONE_TEST_BACKGROUND')) {
      final paused = Completer<void>();
      final resumed = Completer<void>();
      final listener = AppLifecycleListener(
        onPause: () {
          if (!paused.isCompleted) paused.complete();
        },
        onResume: () {
          if (paused.isCompleted && !resumed.isCompleted) resumed.complete();
        },
      );
      try {
        debugPrint('WALONE_BACKGROUND_READY');
        await paused.future.timeout(const Duration(seconds: 20));
        final before = music.state.position;
        await Future<void>.delayed(const Duration(seconds: 4));
        expect(resumed.isCompleted, isFalse);
        expect(music.state.position, greaterThan(before + 3));
        debugPrint('WALONE_BACKGROUND_VERIFIED');
        await resumed.future.timeout(const Duration(seconds: 20));
      } finally {
        listener.dispose();
      }
    }
    await controls.pause();
    await tester.pump();
    expect(session.atmosphere.state.paused, isTrue);
    expect(music.state.playing, isFalse);
    await controls.play();
    await tester.pump();
    expect(session.atmosphere.state.paused, isFalse);
    expect(music.state.playing, isTrue);
    session.sleep.start(
      duration: const Duration(seconds: 2),
      target: SleepTarget.music,
      fade: true,
    );
    await tester.pump(const Duration(seconds: 3));
    expect(music.state.playing, isFalse);
    expect(session.atmosphere.state.running, isTrue);
    expect(controls.mediaItem.value?.id, '@ambient');
    expect(session.sleep.state, isNull);
    await controls.detach();
    expect((await snapshot())['favorites'], isFalse);
    expect((await snapshot())['statistics'], isFalse);
    expect((await snapshot())['focus'], isFalse);
    if (active['simulator'] == true) {
      expect((await snapshot())['privateCatalog'], isFalse);
    }
    await session.close();

    final restored = PlaybackSession(root);
    addTearDown(restored.close);
    await restored.initialize();
    expect(restored.favorites.selected.map((e) => e.name), ['Rain', 'Ocean']);
    expect(restored.music.state.library.tracks.single.id, track.id);
    expect(restored.statistics.state.days.last.listeningMs, greaterThan(0));
    final history = await restored.statistics.database.history();
    final totals = HistoryTotals(history);
    expect(
      history.spans.any((s) => s.playlist != null && s.atmosphere != null),
      isTrue,
    );
    for (final day in restored.statistics.state.days) {
      expect(totals.days[day.day]?.listeningMs, day.listeningMs);
    }
    expect(restored.music.state.playing, isFalse);
  }, skip: !Platform.isIOS && !Platform.isAndroid);

  testWidgets('Входящее аудио при запуске и возврате в приложение', (
    tester,
  ) async {
    final path = await SharedAudio.channel.invokeMethod<String>('directory');
    expect(path, endsWith('/Incoming'));
    final root = await Directory.systemTemp.createTemp('walone-share-');
    addTearDown(() => root.delete(recursive: true));
    final session = PlaybackSession(root);
    addTearDown(session.close);
    await session.initialize();
    final inbox = Directory('${root.path}/Incoming');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SharedAudio.channel,
      (_) async => inbox.path,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SharedAudio.channel, null),
    );
    final batch = Directory(
      '${inbox.path}/f92cdbae-7d7a-4241-b9ac-0aa067112157',
    );
    final audio = await rootBundle.load('assets/atmosphere/ocean.wav');
    Future<void> stage() async {
      final file = File('${batch.path}/0/ocean.wav');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(Uint8List.sublistView(audio));
    }

    Future<void> respond(String action) async {
      for (var i = 0; i < 80 && find.text(action).evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('ocean.wav'), findsOneWidget);
      await tester.tap(find.text(action));
      for (var i = 0; i < 100 && await batch.exists(); i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(await batch.exists(), isFalse);
      await tester.pump(const Duration(milliseconds: 400));
    }

    await stage();
    await tester.pumpWidget(workspace(session));
    await respond('Cancel');
    expect(session.music.state.library.tracks, isEmpty);
    for (var i = 0; i < 2; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await stage();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await respond('Import');
      expect(session.music.state.library.tracks.single.title, 'ocean');
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !Platform.isIOS && !Platform.isAndroid);
}
