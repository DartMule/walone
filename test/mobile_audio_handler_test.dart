import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/statistics/presentation/statistics_cubit.dart';
import 'package:walone/features/music/domain/music.dart';
import 'package:walone/mobile_audio_handler.dart';
import 'package:walone/features/timer/presentation/sleep_timer_cubit.dart';
import 'package:walone/features/timer/presentation/timer_cubit.dart';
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
  final focus = <Map<Object?, Object?>>[];
  final statistics = <Map<Object?, Object?>>[];
  final states = <Map<Object?, Object?>>[];
  List<dynamic> favorites = [];
  Future<bool> command(Object value) async {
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
    statistics.clear();
    focus.clear();
    messenger.setMockMethodCallHandler(widgets, (call) async {
      if (call.method == 'clear') {
        states.clear();
      } else if (call.method == 'focus') {
        focus.add(call.arguments as Map<Object?, Object?>);
      } else if (call.method == 'statistics') {
        statistics.add(call.arguments as Map<Object?, Object?>);
      } else if (call.method == 'favorites') {
        favorites = (call.arguments as Map)['items'] as List;
      } else {
        states.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    controls = MobileAudioHandler(enableWidgets: true, desktop: false)
      ..attach(session);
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

  test('Клавиши компьютера управляют музыкой, а фон не трогают', () async {
    final keys = MobileAudioHandler(enableWidgets: false, desktop: true)
      ..attach(session);
    addTearDown(keys.detach);
    final music = session.music;
    await session.atmosphere.setLayer('rain', enabled: true);
    final first = music.state.library.trackID;
    await keys.click();
    expect(music.state.playing, isFalse);
    expect(session.atmosphere.state.paused, isFalse);
    expect(keys.mediaItem.value!.id, first);
    await keys.click();
    expect(music.state.playing, isTrue);
    await keys.skipToNext();
    expect(music.state.library.trackID, isNot(first));
    await keys.skipToPrevious();
    expect(music.state.library.trackID, first);
  });

  test('Загрузка онлайн-трека не снимает сервис, пауза её отменяет', () async {
    final music = session.music;
    final gate = Completer<void>();
    music.repository.online.loader = (_, _, _) => gate.future;
    final track = MusicTrack.online(
      key: 'spotify:1',
      title: 'Онлайн',
      artists: ['Автор'],
      duration: 60,
    );
    await music.accept([track], playlistID: allMusicID);
    final seen = <bool>[];
    final watch = controls.playbackState.listen((s) => seen.add(s.playing));
    await music.play(trackID: track.id, playlistID: allMusicID);
    await pumpEventQueue();
    expect(music.state.loading, isTrue);
    await controls.playbackState.firstWhere(
      (s) => s.processingState == AudioProcessingState.loading,
    );
    expect(controls.playbackState.value.speed, 0);
    expect(controls.mediaItem.value!.id, track.id);
    expect(seen, everyElement(isTrue));
    await controls.pause();
    await pumpEventQueue();
    expect(controls.playbackState.value.playing, isFalse);
    expect(music.allowed, isFalse);
    await watch.cancel();
    gate.complete();
  });

  test('Смена трека в фоне не отдаёт сервис и аудиофокус', () async {
    final music = session.music;
    final first = music.state.library.trackID;
    final seen = <bool>[];
    final watch = controls.playbackState.listen((s) => seen.add(s.playing));
    await music.next();
    await pumpEventQueue();
    expect(music.state.library.trackID, isNot(first));
    expect(music.state.playing, isTrue);
    expect(seen, everyElement(isTrue));
    await watch.cancel();
  });

  test('После прерывания клавиша возвращает музыку, но не фон', () async {
    final keys = MobileAudioHandler(enableWidgets: false, desktop: true)
      ..attach(session);
    addTearDown(keys.detach);
    final atmosphere = session.atmosphere;
    await atmosphere.setLayer('rain', enabled: true);
    if (!atmosphere.state.running) await atmosphere.toggleBackground();
    await atmosphere.interrupt();
    expect(session.music.state.playing, isFalse);
    await keys.play();
    expect(session.music.state.playing, isTrue);
    expect(keys.playbackState.value.playing, isTrue);
    expect(atmosphere.state.paused, isTrue);
    final heard = playbackActivity(session.music.state, atmosphere.state);
    expect(heard.playlistId, allMusicID);
    expect(heard.atmosphereId, isNull);
    await keys.pause();
    expect(session.music.state.playing, isFalse);
    // Новое прерывание снова останавливает и музыку.
    await keys.play();
    await atmosphere.interrupt();
    expect(session.music.state.playing, isFalse);
    await atmosphere.resume();
    expect(atmosphere.state.paused, isFalse);
  });

  test('Виджет статистики обновляется при смене цели без повторов', () async {
    expect(statistics.single['goal'], 30);
    await session.statistics.configure(goalMinutes: 45);
    await session.statistics.configure(focusGoalMinutes: 90);
    await Future<void>.delayed(Duration.zero);
    expect(statistics.map((data) => data['goal']), [30, 45]);
  });

  test(
    'Команды сохраняют выбор при переименовании и отклоняют удалённые записи',
    () async {
      final music = session.music;
      await music.savePlaylist('Дорога');
      final id = music.state.library.playlists.single.id;
      final play = {'playlist': id};
      expect(await command(play), isFalse);
      final track = music.state.library.tracks.last;
      await music.addToPlaylist({track.id}, id);
      await music.savePlaylist('В пути', id: id);
      await controls.pause();
      expect(await command(play), isTrue);
      expect(music.state.library.trackID, track.id);
      expect(music.state.library.playingID, id);
      await music.deletePlaylist(id);
      expect(await command(play), isFalse);
      final sounds = session.atmosphere;
      await sounds.setLayer('rain', enabled: true);
      await sounds.savePreset('Дождь');
      final preset = sounds.state.presets.single.id;
      expect(await command({'preset': preset}), isTrue);
      expect(sounds.state.running, isTrue);
      await sounds.deletePreset(preset);
      expect(await command({'preset': preset}), isFalse);
    },
  );

  test('Команда сна проверяет длительность до замены таймера', () async {
    expect(await command({'sleep': 20}), isTrue);
    expect(await command({'sleep': 0}), isFalse);
    expect(await command({'sleep': 1441}), isFalse);
    expect(await command({'sleep': '20'}), isFalse);
    expect(session.sleep.state?.duration, const Duration(minutes: 20));
    expect(session.sleep.state?.target, SleepTarget.both);
    expect(session.sleep.state?.fade, isTrue);
    expect(await command('sleep.cancel'), isTrue);
    expect(session.sleep.state, isNull);
  });

  test(
    'Виджет публикует только выбранное и не запускает устаревшие кнопки',
    () async {
      final music = session.music;
      final sounds = session.atmosphere;
      await music.savePlaylist('Утро');
      final id = music.state.library.playlists.single.id;
      await music.addToPlaylist({music.state.library.tracks.last.id}, id);
      await sounds.setLayer('rain', enabled: true);
      await sounds.savePreset('Дождь');
      final preset = sounds.state.presets.single.id;
      final keys = ['preset:$preset', 'playlist:$id'];
      await session.favorites.save(keys);
      await Future<void>.delayed(Duration.zero);
      expect(favorites.map((e) => e['name']), ['Дождь', 'Утро']);
      await music.savePlaylist('Утро 2', id: id);
      await Future<void>.delayed(Duration.zero);
      expect(favorites.last['name'], 'Утро 2');
      expect(await command('favorite:playlist:$id'), isTrue);
      expect(await command('favorite:preset:$preset'), isTrue);
      await session.favorites.save(['playlist:$id']);
      expect(await command('favorite:preset:$preset'), isFalse);
      await music.deletePlaylist(id);
      expect(await command('favorite:playlist:$id'), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(favorites, isEmpty);
    },
  );

  test('Лимит избранного проверяется до записи', () async {
    for (var i = 0; i < 5; i++) {
      await session.atmosphere.savePreset('Набор $i');
    }
    final keys = session.favorites.available.map((e) => e.key);
    await session.favorites.save(keys.take(4));
    await expectLater(session.favorites.save(keys), throwsArgumentError);
    expect(session.favorites.state, keys.take(4));
  });

  test('Помодоро на виджете независимо от секундомера и таймера сна', () async {
    expect(focus.single['seconds'], 1500);
    expect(focus.single['goal'], 60);
    await session.statistics.configure(focusGoalMinutes: 45);
    session.timer.selectMode(TimerMode.stopwatch);
    await command('stopwatch.start');
    await command({'sleep': 20});
    expect(await command('pomodoro.start'), isTrue);
    expect(focus.last['goal'], 45);
    final started = focus.last;
    expect(
      started['anchor'],
      greaterThan(DateTime.now().millisecondsSinceEpoch),
    );
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(identical(focus.last, started), isTrue);
    await command('pomodoro.pause');
    expect(focus.last['anchor'], 0);
    expect(focus.last['seconds'], greaterThan(1497));
    await command('pomodoro.skip');
    expect(focus.last['phase'], 1);
    expect(focus.last['seconds'], 300);
    await command('pomodoro.start');
    expect(focus.last['anchor'], greaterThan(0));
    await command('pomodoro.reset');
    expect(focus.last['phase'], 0);
    expect(focus.last['anchor'], 0);
    expect(focus.last['seconds'], 1500);
    expect(session.timer.state.mode, TimerMode.stopwatch);
    expect(session.timer.state.stopwatch.running, isTrue);
    expect(session.sleep.state, isNotNull);
  });

  test('Обложка трека попадает в системный плеер и виджет', () async {
    expect(states.last['cover'], '');
    final repository = session.music.repository;
    final file = await File('${root.path}/75.wav').writeAsString('75');
    final saved = await repository.prepareFile(file.path);
    final track = MusicTrack(
      id: saved.id,
      title: saved.title,
      filename: saved.filename,
      duration: saved.duration,
      sourceID: 'youtube:abcdefghijk',
    );
    await session.music.accept([track], playlistID: allMusicID);
    final cover = File(
      '${repository.covers.directory.path}/${track.id}_large.jpg',
    );
    await cover.create(recursive: true);
    await session.music.play(trackID: track.id, playlistID: allMusicID);
    await controls.mediaItem.firstWhere((item) => item?.artUri != null);
    expect(controls.mediaItem.value!.artUri, cover.uri);
    expect(states.last['cover'], cover.path);
    await session.music.play(
      trackID: session.music.state.library.tracks
          .firstWhere((other) => other.id != track.id)
          .id,
      playlistID: allMusicID,
    );
    await controls.mediaItem.firstWhere((item) => item?.id != track.id);
    expect(controls.mediaItem.value!.artUri, isNull);
    expect(states.last['cover'], '');
    // В системный плеер Windows обложка намеренно не передаётся.
  }, skip: Platform.isWindows);

  test('Обложка появляется в шторке и после сбоя сети', () async {
    final retry = MobileAudioHandler.coverRetry;
    MobileAudioHandler.coverRetry = const Duration(milliseconds: 20);
    addTearDown(() => MobileAudioHandler.coverRetry = retry);
    final repository = session.music.repository;
    final file = await File('${root.path}/80.wav').writeAsString('80');
    final saved = await repository.prepareFile(file.path);
    final track = MusicTrack(
      id: saved.id,
      title: saved.title,
      filename: saved.filename,
      duration: saved.duration,
      sourceID: 'youtube:abcdefghijl',
    );
    await session.music.accept([track], playlistID: allMusicID);
    await session.music.play(trackID: track.id, playlistID: allMusicID);
    // В тестах сети нет: первая попытка неудачна.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(controls.mediaItem.value!.id, track.id);
    expect(controls.mediaItem.value!.artUri, isNull);
    final cover = File('${repository.covers.directory.path}/${track.id}.jpg');
    await cover.create(recursive: true);
    await controls.mediaItem
        .firstWhere((item) => item?.artUri != null)
        .timeout(const Duration(seconds: 5));
  }, skip: Platform.isWindows);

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

  test(
    'Кнопки шторки перемешивают и повторяют, их вид меняется сразу',
    () async {
      List<String> icons() => [
        for (final c in controls.playbackState.value.controls.skip(3))
          c.androidIcon.split('/').last,
      ];
      expect(icons(), ['media_shuffle', 'media_repeat']);
      await controls.customAction('shuffle');
      expect(session.music.state.library.shuffle, isTrue);
      expect(icons(), ['media_shuffle_on', 'media_repeat']);
      for (final (mode, icon) in [
        (MusicRepeat.playlist, 'media_repeat_on'),
        (MusicRepeat.track, 'media_repeat_one'),
        (MusicRepeat.off, 'media_repeat'),
      ]) {
        await controls.customAction('repeat');
        expect(session.music.state.library.repeatMode, mode);
        expect(icons().last, icon);
      }
      // Значки ищутся по имени: опечатка видна только на телефоне.
      for (final name in [
        for (final kind in ['shuffle', 'repeat']) ...[kind, '${kind}_on'],
        'repeat_one',
        'like',
        'liked',
      ]) {
        expect(
          File('android/app/src/main/res/drawable/media_$name.xml')
              .existsSync(),
          isTrue,
          reason: name,
        );
      }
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
