part of 'mobile_audio_handler.dart';

/// Системные часы ведут отсчёт по одной отметке, без обновления виджета на каждом тике.
class _MobileWidgets {
  _MobileWidgets(this.handler);
  final MobileAudioHandler handler;
  static const channel = MethodChannel('dev.soyjanks.walone/widgets');
  Map<String, Object>? _last;
  AppLifecycleListener? _lifecycle;

  void attach(PlaybackSession session) {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'command' || handler._session != session) return false;
      final command = call.arguments;
      switch (command) {
        case 'play':
          await handler.play();
        case 'pause':
          await handler.pause();
        case 'previous':
          await handler.skipToPrevious();
        case 'next':
          await handler.skipToNext();
        case 'sleep.cancel':
          session.sleep.cancel();
        case String action:
          final parts = action.split('.');
          if (parts.length != 2 ||
              !['start', 'pause', 'reset'].contains(parts.last)) {
            return false;
          }
          final mode = TimerMode.values
              .where((m) => m.name == parts.first)
              .firstOrNull;
          if (mode == null) return false;
          final timer = session.timer;
          timer.tick();
          final previous = timer.state.mode;
          timer.selectMode(mode);
          if (parts.last == 'reset') {
            timer.reset();
          } else if (timer.state.current.running != (parts.last == 'start')) {
            timer.toggle();
          }
          if (previous != mode) timer.selectMode(previous);
        default:
          return false;
      }
      update();
      return true;
    });
    _lifecycle = AppLifecycleListener(
      onResume: () {
        session.timer.tick();
        update(force: true);
      },
    );
    handler._subscriptions.add(session.timer.stream.listen((_) => update()));
    handler._subscriptions.add(session.sleep.stream.listen((_) => update()));
    update(force: true);
  }

  void update({bool force = false}) {
    final session = handler._session;
    if (session == null) return;
    final timer = session.timer.state;
    final sleep = session.sleep.state;
    final mode = timer.current.running
        ? timer.mode
        : timer.pomodoro.running
        ? TimerMode.pomodoro
        : timer.stopwatch.running
        ? TimerMode.stopwatch
        : timer.mode;
    final watch = mode == TimerMode.stopwatch;
    final current = watch ? timer.stopwatch : timer.pomodoro;
    final sleeping =
        sleep != null &&
        !current.running &&
        (current.finished || current.elapsed == Duration.zero);
    final running = current.running || sleeping;
    final active =
        running ||
        !current.finished &&
            (current.elapsed > Duration.zero || current.phase > 0);
    final now = DateTime.now().millisecondsSinceEpoch;
    final duration = sleeping
        ? Duration(seconds: sleep.seconds)
        : watch
        ? current.elapsed
        : timer.remaining;
    final elapsed = watch && !sleeping;
    var anchor = running
        ? now + (elapsed ? -1 : 1) * duration.inMilliseconds
        : 0;
    final old = _last?['anchor'] as int?;
    if (old != null && (old - anchor).abs() < 1100) anchor = old;
    final item = handler.mediaItem.value;
    final music = session.music.state.library;
    final track = music.track(music.trackID);
    final snapshot = <String, Object>{
      'title': String.fromCharCodes(
        (item?.title ?? track?.title ?? 'Walone').runes.take(100),
      ),
      'artist': String.fromCharCodes(
        (item?.artist ?? (item == null ? track?.artist : null) ?? '').runes
            .take(80),
      ),
      'playing': handler.playbackState.value.playing,
      'skip': handler._trackControls != null,
      'mode': sleeping ? 'sleep' : mode.name,
      'rest': !sleeping && !watch && timer.resting,
      'active': active,
      'running': running,
      'anchor': anchor,
      'seconds': running ? 0 : (duration.inMilliseconds / 1000).ceil(),
    };
    if (!force && mapEquals(snapshot, _last)) return;
    _last = snapshot;
    unawaited(_publish(snapshot));
  }

  Future<void> _publish(Map<String, Object>? state) async {
    try {
      await channel.invokeMethod<void>(
        state == null ? 'clear' : 'publish',
        state,
      );
    } on PlatformException catch (error) {
      debugPrint('Walone widget: ${error.code}');
    } on MissingPluginException {
      // Нативный виджет может быть недоступен в тестовом движке.
    }
  }

  Future<void> detach() async {
    _lifecycle?.dispose();
    channel.setMethodCallHandler(null);
    await _publish(null);
  }
}
