part of 'mobile_audio_handler.dart';

/// Системные часы ведут отсчёт по одной отметке, без обновления виджета на каждом тике.
class _MobileWidgets {
  _MobileWidgets(this.handler);
  final MobileAudioHandler handler;
  static const channel = MethodChannel('dev.soyjanks.walone/widgets');
  Map<String, Object>? _last;
  AppLifecycleListener? _lifecycle;

  List<(String, String, String)>? _catalog;

  List<WidgetItem>? _favorites;
  Map<String, Object>? _statistics;
  Map<String, Object>? _focus;

  void _updateFocus(PlaybackSession session) {
    final data = focusWidgetData(
      session.statistics.state,
      session.timer.state,
      DateTime.now(),
      previous: _focus,
    );
    if (data == null || mapEquals(data, _focus)) return;
    _focus = data;
    unawaited(_publish(data, method: 'focus'));
  }

  void _updateStatistics(PlaybackSession session) {
    if (handler._session != session) return;
    _updateFocus(session);
    final data = statisticsWidgetData(session.statistics.state);
    if (data == null || mapEquals(data, _statistics)) return;
    _statistics = data;
    unawaited(_publish(data, method: 'statistics'));
  }

  void _updateCatalog(PlaybackSession session) {
    if (handler._session != session) return;
    final favorites = session.favorites.selected;
    if (!listEquals(favorites, _favorites)) {
      _favorites = favorites;
      unawaited(
        _publish({
          'items': [
            for (final item in favorites) {'key': item.key, 'name': item.name},
          ],
        }, method: 'favorites'),
      );
    }
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final items = [
      for (final list in session.music.state.library.playlists)
        if (list.trackIDs.isNotEmpty) ('playlist', list.id, list.name),
      for (final preset in session.atmosphere.state.presets)
        ('preset', preset.id, preset.name),
    ];
    if (listEquals(items, _catalog)) return;
    _catalog = items;
    unawaited(
      _publish({
        for (final kind in ['playlist', 'preset'])
          kind: [
            for (final item in items)
              if (item.$1 == kind) {'id': item.$2, 'name': item.$3},
          ],
      }, method: 'catalog'),
    );
  }

  void attach(PlaybackSession session) {
    channel.setMethodCallHandler((call) async {
      if (call.method != 'command' || handler._session != session) return false;
      Object? command = call.arguments;
      if (command is String && command.startsWith('favorite:')) {
        final key = command.substring('favorite:'.length);
        if (!session.favorites.state.contains(key)) return false;
        final split = key.indexOf(':');
        if (split < 1) return false;
        command = {key.substring(0, split): key.substring(split + 1)};
      }
      switch (command) {
        case {'playlist': String id}:
          final music = session.music;
          final list = music.state.library.playlists
              .where((p) => p.id == id)
              .firstOrNull;
          if (list == null || list.trackIDs.isEmpty) return false;
          if (session.atmosphere.state.paused) {
            await session.atmosphere.resume();
          }
          if (handler._session != session) return false;
          await music.play(playlistID: id, trackID: list.trackIDs.first);
          return music.state.playing &&
              music.state.library.playingID == id &&
              music.state.library.trackID == list.trackIDs.first;
        case {'preset': String id}:
          final sounds = session.atmosphere;
          if (!sounds.state.presets.any((p) => p.id == id)) return false;
          await sounds.selectPreset(id);
          return sounds.state.error == null &&
              sounds.state.running &&
              sounds.state.selectedID == id;
        case {'sleep': int minutes} when minutes >= 1 && minutes <= 1440:
          session.sleep.start(
            duration: Duration(minutes: minutes),
            target: SleepTarget.both,
            fade: true,
          );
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
              (action != 'pomodoro.skip' &&
                  !['start', 'pause', 'reset'].contains(parts.last))) {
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
          if (parts.last == 'skip') {
            timer.skip();
          } else if (parts.last == 'reset') {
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
    _updateStatistics(session);
    handler._subscriptions.add(
      session.statistics.stream.listen((_) => _updateStatistics(session)),
    );
    _updateCatalog(session);
    handler._subscriptions.add(
      session.favorites.stream.listen((_) => _updateCatalog(session)),
    );
    handler._subscriptions.add(
      session.music.stream
          .map((state) => state.library.playlists)
          .distinct()
          .listen((_) => _updateCatalog(session)),
    );
    handler._subscriptions.add(
      session.atmosphere.stream
          .map((state) => state.presets)
          .distinct()
          .listen((_) => _updateCatalog(session)),
    );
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
    _updateFocus(session);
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
    final track = music.queued(music.trackID);
    final snapshot = <String, Object>{
      'title': String.fromCharCodes(
        (item?.title ?? track?.title ?? 'Walone').runes.take(100),
      ),
      'artist': String.fromCharCodes(
        (item?.artist ?? (item == null ? track?.artist : null) ?? '').runes
            .take(80),
      ),
      'cover': item?.artUri?.toFilePath() ?? '',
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

  Future<void> _publish(
    Map<String, Object>? state, {
    String method = 'publish',
  }) async {
    try {
      await channel.invokeMethod<void>(state == null ? 'clear' : method, state);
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
