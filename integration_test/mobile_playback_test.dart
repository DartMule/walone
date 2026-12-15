import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:walone/mobile_audio_handler.dart';
import 'package:integration_test/integration_test.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/domain/history_merge.dart';
import 'package:walone/main.dart';
import 'package:walone/mobile_workspace.dart';
import 'package:walone/playback_session.dart';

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
    const widgets = MethodChannel('dev.soyjanks.walone/widgets');
    Future<Map<String, bool>> snapshot() async =>
        (await widgets.invokeMapMethod<String, bool>('snapshot'))!;
    session.timer.toggle();
    await tester.pump(const Duration(seconds: 1));
    final active = await snapshot();
    expect(active['saved'], isTrue);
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
      debugPrint(
        'Walone: Live Activity pause intent reached the Flutter timer',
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
    await session.close();

    final restored = PlaybackSession(root);
    addTearDown(restored.close);
    await restored.initialize();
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
}
