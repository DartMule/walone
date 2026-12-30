import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/atmosphere/data/atmosphere_audio.dart';
import 'package:walone/features/atmosphere/presentation/atmosphere_cubit.dart';
import 'package:walone/core/storage.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late MusicCubit music;
  late AtmosphereCubit atmosphere;
  late SleepTimerCubit sleep;
  late DateTime now;
  late FakeAudio player;
  late List<FakeAudio> layers;

  setUp(() async {
    now = DateTime.utc(2026, 1, 1);
    root = await Directory.systemTemp.createTemp('walone-sleep-');
    final repository = MusicRepository(
      Directory('${root.path}/Music'),
      audioFactory: () => player = FakeAudio(),
    );
    music = MusicCubit(repository)..setVisualizationVisible(false);
    await music.initialize();
    layers = [];
    atmosphere = AtmosphereCubit(
      store: JsonStore(File('${root.path}/mix.json')),
      music: music,
      lifecycle: const Stream.empty(),
      audio: AtmosphereAudio(
        factory: () {
          final audio = FakeAudio();
          layers.add(audio);
          return audio;
        },
      ),
    );
    await atmosphere.initialize();
    sleep = SleepTimerCubit(music, atmosphere, clock: () => now);
    final tracks = <MusicTrack>[];
    for (final n in [90, 120]) {
      final source = await File('${root.path}/$n.wav').writeAsString('$n');
      tracks.add(await repository.prepareFile(source.path));
    }
    await music.accept(tracks, playlistID: allMusicID);
    await music.play(trackID: tracks.first.id, playlistID: allMusicID);
  });

  tearDown(() async {
    await sleep.close();
    await atmosphere.close();
    await music.close();
    await root.delete(recursive: true);
  });

  Future<void> startRain() async {
    await atmosphere.setLayer('rain', enabled: true);
    await atmosphere.toggleBackground();
  }

  test(
    'Отмена возвращает громкость обоих слоёв без записи затухания в настройки',
    () async {
      await startRain();
      final initialMusic = player.volume;
      final initialRain = layers.first.volume;
      sleep.start(
        duration: const Duration(minutes: 15),
        target: SleepTarget.both,
        fade: true,
      );
      now = now.add(const Duration(minutes: 14, seconds: 45));
      sleep.tick();
      await Future<void>.delayed(Duration.zero);
      expect(sleep.state?.seconds, 15);
      expect(player.volume, closeTo(initialMusic / 2, 1e-6));
      expect(layers.first.volume, closeTo(initialRain / 2, 1e-6));
      await music.configure(volume: 0.4);
      expect(player.volume, closeTo(0.14, 1e-6));
      sleep.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(player.volume, closeTo(0.28, 1e-6));
      expect(layers.first.volume, initialRain);
      expect(music.repository.library.volume, 0.4);
      expect(atmosphere.state.backgroundVolume, 1);
    },
  );

  for (final target in SleepTarget.values) {
    test('Остановка по сроку — ${target.name}', () async {
      await startRain();
      sleep.start(
        duration: const Duration(minutes: 7),
        target: target,
        fade: false,
      );
      now = now.add(const Duration(minutes: 8));
      final stopped = <Future<Object>>[
        if (target != SleepTarget.atmosphere)
          music.stream.firstWhere((s) => !s.playing),
        if (target != SleepTarget.music)
          atmosphere.stream.firstWhere((s) => !s.running),
      ];
      sleep.tick();
      await Future.wait(stopped).timeout(const Duration(seconds: 4));
      expect(sleep.state, isNull);
      expect(music.state.playing, target == SleepTarget.atmosphere);
      expect(atmosphere.state.running, target == SleepTarget.music);
    });
  }

  test('Конец трека опережает повтор и учитывает перемотку', () async {
    await music.configure(repeatMode: MusicRepeat.track);
    sleep.start(target: SleepTarget.music, fade: true);
    await music.seek(75);
    sleep.tick();
    await Future<void>.delayed(Duration.zero);
    expect(sleep.state?.seconds, 15);
    await music.pause();
    now = now.add(const Duration(minutes: 2));
    sleep.tick();
    expect(sleep.state?.seconds, 15);
    await music.play();
    final stopped = music.stream.firstWhere(
      (s) => !s.playing && !music.wantsPlayback,
    );
    player.complete.add(null);
    await stopped.timeout(const Duration(seconds: 2));
    expect(sleep.state, isNull);
    expect(music.state.library.repeatMode, MusicRepeat.track);
    expect(music.state.position, 0);
    await music.play();
    expect(player.volume, closeTo(0.49, 1e-6));
  });

  test('Скачанный трек не снимает остановку в конце трека', () async {
    final track = MusicTrack.online(
      key: 'spotify:a',
      title: 'a',
      artists: const ['a'],
      duration: 10,
    );
    music.repository.online.loader = (_, target, _) async {
      await target.writeAsString('10');
    };
    await music.accept([track], playlistID: allMusicID);
    await music.play(trackID: track.id, playlistID: allMusicID);
    sleep.start(target: SleepTarget.music, fade: false);
    // Проверка скачанного файла заводит свой плеер.
    final output = player;
    await music.downloadOnline(track);
    await pumpEventQueue();
    // Песня та же, у неё только появился файл.
    expect(music.state.library.trackID, isNot(track.id));
    expect(sleep.state, isNotNull);
    output.complete.add(null);
    await pumpEventQueue();
    expect(music.state.playing, isFalse);
    expect(sleep.state, isNull);
  });

  test('Ручной переход отменяет остановку в конце трека', () async {
    sleep.start(target: SleepTarget.both, fade: true);
    await music.next();
    await Future<void>.delayed(Duration.zero);
    expect(sleep.state, isNull);
    expect(music.state.playing, isTrue);
  });

  test('Остановка только фона не мешает следующему треку', () async {
    await startRain();
    sleep.start(target: SleepTarget.atmosphere, fade: false);
    final stopped = atmosphere.stream.firstWhere((s) => !s.running);
    player.complete.add(null);
    await stopped.timeout(const Duration(seconds: 3));
    expect(music.state.playing, isTrue);
    expect(
      music.state.library.track(music.state.library.trackID)?.title,
      '120',
    );
  });
}
