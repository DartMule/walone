import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/mobile_audio_handler.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PlaybackSession session;
  late MobileAudioHandler controls;
  const widgets = MethodChannel('dev.soyjanks.walone/widgets');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final states = <Map<Object?, Object?>>[];
  Future<bool> command(String value) async {
    final result = Completer<bool>();
    await messenger.handlePlatformMessage(
      widgets.name,
      widgets.codec.encodeMethodCall(MethodCall('command', value)),
      (bytes) {
        result.complete(widgets.codec.decodeEnvelope(bytes!) as bool);
      },
    );
    return result.future;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-controls-');
    session = PlaybackSession(root, audio: FakeAudio.new);
    await session.initialize();
    states.clear();
    messenger.setMockMethodCallHandler(widgets, (call) async {
      if (call.method == 'clear') {
        states.clear();
      } else {
        states.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    controls = MobileAudioHandler(enableWidgets: true)..attach(session);
    final tracks = <MusicTrack>[];
    for (final seconds in [60, 90]) {
      final file = await File('${root.path}/$seconds.wav')
          .writeAsString('$seconds');
      tracks.add(await session.music.repository.prepareFile(file.path));
    }
    await session.music.accept(tracks, playlistID: allMusicID);
    expect(controls.mediaItem.value, isNull);
    await session.music.play(trackID: tracks.first.id, playlistID: allMusicID);
    await controls.playbackState.firstWhere((state) => state.playing);
  });

  tearDown(() async {
    await controls.detach();
    expect(states, isEmpty);
    messenger.setMockMethodCallHandler(widgets, null);
    await session.close();
    await root.delete(recursive: true);
  });

  test('Виджет управляет общей сессией и не публикует каждый тик', () async {
    expect(states.last['title'], '60');
    expect(states.last['playing'], isTrue);
    expect(states.last['skip'], isTrue);
    expect(await command('next'), isTrue);
    expect(states.last['title'], '90');
    expect(await command('previous'), isTrue);
    expect(await command('pause'), isTrue);
    expect(states.last['playing'], isFalse);
    expect(await command('play'), isTrue);
    expect(session.music.state.playing, isTrue);
    expect(await command('pomodoro.start'), isTrue);
    final first = states.last;
    expect(first['mode'], 'pomodoro');
    expect(first['active'], isTrue);
    expect(first['running'], isTrue);
    expect(first['anchor'], greaterThan(DateTime.now().millisecondsSinceEpoch));
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(identical(states.last, first), isTrue);
    await command('pomodoro.pause');
    expect(states.last['active'], isTrue);
    expect(states.last['running'], isFalse);
    expect(states.last['anchor'], 0);
    await command('pomodoro.reset');
    expect(states.last['active'], isFalse);
    await command('stopwatch.start');
    expect(states.last['mode'], 'stopwatch');
    expect(
      states.last['anchor'],
      lessThanOrEqualTo(DateTime.now().millisecondsSinceEpoch),
    );
    await command('stopwatch.reset');
    expect(await command('invalid.reset'), isFalse);
    expect(await command('stopwatch.other'), isFalse);
  });

  test(
    'Виджет показывает таймер сна и не отменяет его при сбросе секундомера',
    () async {
      session.sleep.start(
        duration: const Duration(minutes: 10),
        target: SleepTarget.both,
        fade: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(states.last['mode'], 'sleep');
      expect(states.last['running'], isTrue);
      await command('stopwatch.start');
      expect(states.last['mode'], 'stopwatch');
      await command('stopwatch.reset');
      expect(states.last['mode'], 'sleep');
      await command('sleep.cancel');
      expect(session.sleep.state, isNull);
      expect(states.last['active'], isFalse);
      expect(session.music.state.playing, isTrue);
    },
  );

  test('Системные команды перематывают трек и переключают очередь', () async {
    expect(controls.mediaItem.value?.duration, const Duration(minutes: 1));
    await controls.seek(const Duration(seconds: 11));
    expect(session.music.state.position, 11);
    await controls.skipToNext();
    expect(controls.mediaItem.value?.title, '90');
    await controls.skipToPrevious();
    expect(controls.mediaItem.value?.title, '60');
    await controls.stop();
    expect(controls.mediaItem.value, isNull);
    expect(
      controls.playbackState.value.processingState,
      AudioProcessingState.idle,
    );
    expect(session.music.state.playing, isFalse);
  });

  test(
    'Пауза микса сохраняет трек, а пауза одного фона не включает музыку',
    () async {
      await session.atmosphere.setLayer('rain', enabled: true);
      await session.atmosphere.toggleBackground();
      await controls.pause();
      expect(controls.playbackState.value.playing, isFalse);
      expect(controls.mediaItem.value?.title, '60');
      await controls.play();
      expect(session.music.state.playing, isTrue);
      await session.music.pause();
      await controls.mediaItem.firstWhere((item) => item?.id == '@ambient');
      expect(controls.mediaItem.value?.id, '@ambient');
      expect(controls.playbackState.value.playing, isTrue);
      expect(controls.playbackState.value.systemActions, isEmpty);
      await controls.skipToNext();
      await controls.pause();
      await controls.play();
      expect(session.music.state.playing, isFalse);
      expect(
        session.music.state.library
            .track(session.music.state.library.trackID)
            ?.title,
        '60',
      );
      expect(session.atmosphere.state.paused, isFalse);
    },
  );
}
