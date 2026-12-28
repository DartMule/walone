import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart'
    show AudioSession, AudioSessionConfiguration;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import 'features/statistics/presentation/statistics_widget_data.dart';
import 'features/timer/presentation/focus_widget_data.dart';
import 'features/timer/presentation/sleep_timer_cubit.dart';
import 'features/timer/presentation/timer_cubit.dart';

import 'features/music/data/track_covers.dart';
import 'features/music/domain/music.dart';
import 'features/music/presentation/music_cubit.dart';
import 'features/music/presentation/wave.dart';
import 'playback_session.dart';
import 'widget_favorites.dart';

part 'mobile_widgets.dart';

/// Системные кнопки управляют тем же миксом, что и приложение.
class MobileAudioHandler extends BaseAudioHandler {
  MobileAudioHandler({bool? enableWidgets, bool? desktop})
    : _desktop = desktop ?? Platform.isMacOS,
      _enableWidgets = enableWidgets ?? (Platform.isIOS || Platform.isAndroid);
  // На компьютере клавиши управляют только музыкой: фон и звук клавиш
  // продолжают играть, как от кнопок плеера.
  final bool _desktop;
  final bool _enableWidgets;
  _MobileWidgets? _widgets;
  static final Future<MobileAudioHandler> instance = _create();

  static Future<MobileAudioHandler> _create() async {
    final handler = await AudioService.init(
      builder: MobileAudioHandler.new,
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'dev.soyjanks.walone.playback',
        androidNotificationChannelName: 'Walone',
        androidNotificationIcon: 'drawable/ic_playback',
      ),
    );
    if (handler._desktop) return handler;
    // Всем слоям микса нужен один общий аудиофокус.
    if (Platform.isAndroid) {
      await AudioPlayer.global.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            audioFocus: AndroidAudioFocus.none,
          ),
        ),
      );
    }
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.music());
    handler._audio = session;
    session.becomingNoisyEventStream.listen((_) => handler.pause());
    session.interruptionEventStream.listen((event) {
      if (event.begin) unawaited(handler.pause());
    });
    return handler;
  }

  /// Чуть дольше, чем [TrackCovers] помнит неудачу.
  @visibleForTesting
  static Duration coverRetry =
      TrackCovers.cooldown + const Duration(seconds: 1);

  AudioSession? _audio;
  PlaybackSession? _session;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  void attach(PlaybackSession session) {
    if (_session != null) throw StateError('Аудиосессия уже подключена');
    _session = session;
    if (_enableWidgets) _widgets = _MobileWidgets(this)..attach(session);
    _subscriptions.add(session.music.stream.listen((_) => _update()));
    _subscriptions.add(session.atmosphere.stream.listen((_) => _update()));
    _update();
  }

  Future<void> detach() async {
    _session = null;
    await _widgets?.detach();
    _widgets = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    _idle();
  }

  void _idle() {
    if (playbackState.value.playing) unawaited(_focus(false));
    playbackState.add(PlaybackState());
    mediaItem.add(null);
  }

  Future<void> _focus(bool active) async {
    if (!Platform.isAndroid || _audio == null) return;
    try {
      if (!await _audio!.setActive(active) && active) await pause();
    } catch (error) {
      debugPrint('Не удалось изменить аудиофокус: $error');
      if (active) await pause();
    }
  }

  void _update() {
    _updatePlayback();
    _widgets?.update();
  }

  void _updatePlayback() {
    final session = _session;
    if (session == null) return;
    final m = session.music.state;
    final a = session.atmosphere.state;
    final track = m.library.queued(m.library.trackID);
    final background = a.running && a.mix.layers.values.any((l) => l.enabled);
    final playing = _desktop
        ? m.active && session.music.allowed
        : // Пока трек загружается, сервис должен жить и при погасшем экране.
          !a.paused && (m.active || background);
    final previous = playbackState.value;
    if (!playing && mediaItem.value == null) return;
    final useMusic =
        track != null &&
        (_desktop || m.active || session.music.wantsPlayback || !background);
    if (!useMusic && (_desktop || !background)) {
      _idle();
      return;
    }
    final item = useMusic
        ? MediaItem(
            id: track.id,
            title: track.title,
            artist: track.artist,
            duration: Duration(milliseconds: (track.duration * 1000).round()),
          )
        : MediaItem(id: '@ambient', title: a.selected?.name ?? 'Walone');
    final last = mediaItem.value;
    final changed =
        last?.id != item.id ||
        last?.title != item.title ||
        last?.artist != item.artist ||
        last?.duration != item.duration;
    final position = useMusic
        ? Duration(milliseconds: (m.position * 1000).round())
        : Duration.zero;
    if (changed) {
      mediaItem.add(item);
      if (useMusic && !Platform.isWindows) unawaited(_showCover(track, item));
    }
    // Пока трек загружается, полоса в шторке не должна бежать.
    final state = useMusic && m.loading
        ? AudioProcessingState.loading
        : AudioProcessingState.ready;
    final controls = [
      if (useMusic) MediaControl.skipToPrevious,
      playing ? MediaControl.pause : MediaControl.play,
      if (useMusic) MediaControl.skipToNext,
      if (useMusic) ..._extraControls(track, m.library),
    ];
    if (playing != previous.playing) {
      unawaited(_focus(playing));
    } else if (!changed &&
        listEquals(
          [for (final c in controls) c.androidIcon],
          [for (final c in previous.controls) c.androidIcon],
        ) &&
        state == previous.processingState &&
        (!useMusic ||
            (position - previous.position).abs() <
                const Duration(milliseconds: 500))) {
      return;
    }
    playbackState.add(
      PlaybackState(
        processingState: state,
        playing: playing,
        controls: controls,
        systemActions: {if (useMusic) MediaAction.seek},
        updatePosition: position,
        speed: useMusic && !m.loading ? 1 : 0,
      ),
    );
  }

  /// Рядом с тремя главными кнопками Android показывает ещё две.
  List<MediaControl> _extraControls(MusicTrack track, MusicLibrary library) {
    if (_desktop || defaultTargetPlatform != TargetPlatform.android) return [];
    final russian = PlatformDispatcher.instance.locale.languageCode == 'ru';
    MediaControl button(String name, String icon, String ru, String en) =>
        MediaControl.custom(
          androidIcon: 'drawable/$icon',
          label: russian ? ru : en,
          name: name,
        );
    // Порядок волны и так всегда новый, повторять её незачем.
    if (MusicWave.playing(library)) {
      return [
        library.tracks.any((t) => t.id == track.id)
            ? button('like', 'media_liked', 'Уже в медиатеке', 'In library')
            : button('like', 'media_like', 'Нравится', 'Like'),
      ];
    }
    return [
      library.shuffle
          ? button(
              'shuffle',
              'media_shuffle_on',
              'Не перемешивать',
              'Unshuffle',
            )
          : button('shuffle', 'media_shuffle', 'Перемешать', 'Shuffle'),
      switch (library.repeatMode) {
        MusicRepeat.off => button(
          'repeat',
          'media_repeat',
          'Повторять очередь',
          'Repeat queue',
        ),
        MusicRepeat.playlist => button(
          'repeat',
          'media_repeat_on',
          'Повторять трек',
          'Repeat track',
        ),
        MusicRepeat.track => button(
          'repeat',
          'media_repeat_one',
          'Не повторять',
          'Repeat off',
        ),
      },
    ];
  }

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    final music = _trackControls;
    if (music == null) return;
    final library = music.state.library;
    switch (name) {
      case 'shuffle':
        await music.configure(shuffle: !library.shuffle);
      case 'repeat':
        await music.configure(repeatMode: library.repeatMode.next);
      case 'like':
        final track = library.queued(library.trackID);
        if (track == null || library.tracks.any((t) => t.id == track.id)) {
          return;
        }
        await music.wave.like(track);
    }
    _update();
  }

  /// Обложка для экрана блокировки, шторки и виджета: трек её не ждёт.
  Future<void> _showCover(MusicTrack track, MediaItem item) async {
    final covers = _session?.music.repository.covers;
    if (covers == null) return;
    // Сеть могла пропасть на минуту: пока играет тот же трек, пробуем ещё.
    while (true) {
      for (final large in [true, false]) {
        final file = await covers.request(track, large: large);
        covers.release(track);
        if (!identical(mediaItem.value, item)) return;
        if (file == null) continue;
        mediaItem.add(item.copyWith(artUri: file.uri));
        _widgets?.update();
        return;
      }
      if (TrackCovers.source(track) == null) return;
      await Future<void>.delayed(coverRetry);
      if (!identical(mediaItem.value, item)) return;
    }
  }

  @override
  Future<void> play() async {
    final session = _session;
    if (session == null || playbackState.value.playing) return;
    if (_desktop) {
      await session.atmosphere.allowMusic();
      await session.music.play();
    } else if (session.atmosphere.state.paused) {
      await session.atmosphere.resume();
    } else {
      await session.music.play();
    }
    _update();
  }

  @override
  Future<void> pause() async {
    final session = _session;
    if (session == null || !playbackState.value.playing) return;
    await (_desktop ? session.music.pause() : session.atmosphere.pause());
    _update();
  }

  @override
  Future<void> stop() async {
    await pause();
    _idle();
  }

  // Команды гарнитуры могут приходить и без кнопок на экране.
  MusicCubit? get _trackControls =>
      playbackState.value.systemActions.contains(MediaAction.seek)
      ? _session?.music
      : null;

  @override
  Future<void> seek(Duration position) async {
    await _trackControls?.seek(position.inMilliseconds / 1000);
  }

  @override
  Future<void> skipToNext() async {
    await _trackControls?.next();
    _update();
  }

  @override
  Future<void> skipToPrevious() async {
    await _trackControls?.previous();
    _update();
  }
}
