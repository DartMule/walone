import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/mobile_audio_handler.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PlaybackSession session;
  late MobileAudioHandler controls;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('walone-controls-');
    session = PlaybackSession(root, audio: FakeAudio.new);
    await session.initialize();
    controls = MobileAudioHandler()..attach(session);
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
    await session.close();
    await root.delete(recursive: true);
  });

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
