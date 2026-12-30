import '../../../core/storage.dart';
import '../../atmosphere/domain/atmosphere.dart';
import 'remote_catalog.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../music/presentation/music_cubit.dart';
import '../../timer/presentation/sleep_timer_cubit.dart';
import '../../timer/presentation/timer_cubit.dart';

class RemotePlayer {
  RemotePlayer(this.music, this.atmosphere, this.timer, this.sleep);
  final MusicCubit music;
  final AtmosphereCubit atmosphere;
  final TimerCubit timer;
  final SleepTimerCubit sleep;

  Future<Map<String, dynamic>> execute(
    List<dynamic> command, {
    bool catalog = false,
  }) async {
    Map<String, dynamic>? page;
    var unavailable = false;
    final browser = RemoteCatalog(music, atmosphere);
    switch (command) {
      case ['browse', String kind, String scope, String filter, int offset]
          when catalog:
        page = browser.page(kind, scope, filter, offset);
      case ['pick', String scope, String id] when catalog:
        unavailable = !await browser.pick(scope, id);
      case ['savePreset', String name] when catalog:
        await atmosphere.savePreset(checkedName(name), layersOnly: true);
        unavailable = atmosphere.state.error != null;
      case ['preset', String action, String id, String name] when catalog:
        final preset = atmosphere.state.presets
            .where((p) => p.id == id)
            .firstOrNull;
        if (preset == null) {
          unavailable = true;
          break;
        }
        switch (action) {
          case 'apply':
            await atmosphere.selectPreset(id, layersOnly: true);
          case 'rename':
            await atmosphere.savePreset(checkedName(name), id: id);
          case 'update':
            await atmosphere.savePreset(
              preset.name,
              id: id,
              update: true,
              layersOnly: true,
            );
          case 'delete':
            await atmosphere.deletePreset(id);
          default:
            throw const FormatException('Invalid preset action');
        }
        unavailable = atmosphere.state.error != null;
      case ['browse' || 'pick' || 'savePreset' || 'preset', ...] when !catalog:
        unavailable = true;
      case ['status']:
        break;
      case ['play']:
        await music.play();
      case ['pause']:
        await music.pause();
      case ['previous']:
        await music.previous();
      case ['next']:
        await music.next();
      case ['volume', int value] when value >= 0 && value <= 100:
        await music.configure(volume: value / 100);
      case ['backgroundVolume', int value] when value >= 0 && value <= 100:
        await atmosphere.setBackgroundVolume(value / 100);
      case ['layer', String id, bool enabled]
          when ambientTitles.containsKey(id):
        await atmosphere.setLayer(id, enabled: enabled);
      case ['background', false]:
        await atmosphere.stopBackground();
      case ['background', true]:
        if (!atmosphere.state.running) {
          await atmosphere.toggleBackground();
        } else if (atmosphere.state.paused) {
          await atmosphere.resume();
        }
      case ['mode', 'pomodoro']:
        timer.selectMode(TimerMode.pomodoro);
      case ['mode', 'stopwatch']:
        timer.selectMode(TimerMode.stopwatch);
      case ['timer', String mode, bool run] when mode == timer.state.mode.name:
        if (timer.state.current.running != run) timer.toggle();
      case ['reset', String mode] when mode == timer.state.mode.name:
        timer.reset();
      case ['skip', 'pomodoro'] when timer.state.mode == TimerMode.pomodoro:
        timer.skip();
      case ['sleep', int minutes] when minutes >= 1 && minutes <= 180:
        sleep.start(
          duration: Duration(minutes: minutes),
          target: SleepTarget.both,
          fade: true,
        );
      case ['cancelSleep']:
        sleep.cancel();
      default:
        throw const FormatException('Unknown remote command');
    }
    final m = music.state;
    final track = m.library.queued(m.library.trackID);
    final a = atmosphere.state;
    final t = timer.state;
    return {
      'catalog': catalog,
      'page': ?page,
      if (unavailable) 'unavailable': true,
      'track': track == null
          ? null
          : String.fromCharCodes(track.title.runes.take(256)),
      'artist': track == null
          ? null
          : String.fromCharCodes(track.artist.runes.take(256)),
      'playing': m.playing,
      'volume': (m.library.volume * 100).round(),
      'background': a.running && !a.paused,
      'backgroundVolume': (a.backgroundVolume * 100).round(),
      'layers': [
        for (final e in a.mix.layers.entries)
          if (e.value.enabled) e.key,
      ],
      'mode': t.mode.name,
      'time': t.time,
      'running': t.current.running,
      'resting': t.resting,
      'finished': t.current.finished,
      'sleep': sleep.state?.seconds,
    };
  }
}
