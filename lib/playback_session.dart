import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'widget_favorites.dart';
import 'core/audio.dart';
import 'core/storage.dart';
import 'features/atmosphere/data/atmosphere_audio.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/keyboard/presentation/keyboard_cubit.dart';
import 'features/music/data/music_repository.dart';
import 'features/music/presentation/music_cubit.dart';
import 'features/pairing/data/remote_player.dart';
import 'features/pairing/data/statistics_service.dart';
import 'features/profile/data/profile_store.dart';
import 'features/statistics/data/statistics_database.dart';
import 'features/statistics/presentation/statistics_cubit.dart';
import 'features/timer/data/timer_sound.dart';
import 'features/timer/presentation/sleep_timer_cubit.dart';
import 'features/timer/presentation/timer_cubit.dart';

/// Одна сессия на приложение, независимо от открытого раздела.
class PlaybackSession {
  PlaybackSession(
    Directory directory, {
    KeyboardCubit? keyboard,
    AudioFactory audio = DesktopAudio.new,
  }) : _sound = TimerSound(factory: audio) {
    final desktop = keyboard != null;
    music = MusicCubit(
      MusicRepository(
        Directory(p.join(directory.path, 'Music')),
        audioFactory: audio,
      ),
    )..setVisualizationVisible(desktop);
    atmosphere = AtmosphereCubit(
      store: JsonStore(File(p.join(directory.path, 'atmosphere.json'))),
      audio: AtmosphereAudio(factory: audio),
      music: music,
      keyboard: keyboard,
      lifecycle: desktop ? null : const Stream.empty(),
    );
    favorites = WidgetFavorites(
      JsonStore(File(p.join(directory.path, 'widget-favorites.json'))),
      music,
      atmosphere,
    );
    sleep = SleepTimerCubit(music, atmosphere);
    timer = TimerCubit(onPhaseComplete: (phase) => unawaited(_signal(phase)));
    final database = StatisticsDatabase.open(
      File(p.join(directory.path, 'statistics.sqlite')),
    );
    statistics = desktop
        ? StatisticsCubit(database)
        : StatisticsCubit(database, syncKeys: null);
    sync = StatisticsService(
      ProfileStore(directory),
      statistics,
      music: music,
      player: desktop ? RemotePlayer(music, atmosphere, timer, sleep) : null,
    );
  }

  final TimerSound _sound;
  late final WidgetFavorites favorites;
  late final MusicCubit music;
  late final AtmosphereCubit atmosphere;
  late final TimerCubit timer;
  late final SleepTimerCubit sleep;
  late final StatisticsCubit statistics;
  late final StatisticsService sync;
  Future<void>? _closing;

  Future<void> initialize() async {
    await music.initialize();
    if (_closing != null) return;
    await atmosphere.initialize();
    if (_closing != null) return;
    if (Platform.isIOS || Platform.isAndroid) await favorites.initialize();
    if (_closing != null) return;
    await statistics.initialize();
    if (_closing == null) unawaited(sync.refresh());
    if (_closing == null) statistics.attach(music, atmosphere, timer: timer);
  }

  Future<void> _signal(PomodoroPhase phase) async {
    if (_closing != null) return;
    try {
      await _sound.play(phase);
    } catch (error) {
      debugPrint('Не удалось воспроизвести сигнал таймера: $error');
    }
  }

  Future<void> close() => _closing ??= _dispose();

  Future<void> _dispose() async {
    await favorites.close();
    await sync.close();
    await sleep.close();
    await timer.close();
    await _sound.dispose();
    await statistics.close();
    await atmosphere.pause();
    await atmosphere.close();
    await music.close();
  }
}
