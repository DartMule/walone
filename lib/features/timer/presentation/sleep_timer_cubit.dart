import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../music/presentation/music_cubit.dart';

enum SleepTarget { both, music, atmosphere }

typedef SleepState = ({
  SleepTarget target,
  int seconds,
  Duration? duration,
  bool fade,
});

class SleepTimerCubit extends Cubit<SleepState?> {
  SleepTimerCubit(this.music, this.atmosphere, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now,
      super(null) {
    music.onTrackEnd = _trackEnded;
  }

  final MusicCubit music;
  final AtmosphereCubit atmosphere;
  final DateTime Function() _clock;
  Timer? _timer;
  DateTime? _deadline;
  String? _trackID;
  double _gain = 1;
  StreamSubscription<MusicState>? _trackChanges;

  bool get canUseTrack => music.state.library.trackID != null;

  // Отсутствие длительности означает остановку по событию завершения трека.
  void start({
    Duration? duration,
    required SleepTarget target,
    required bool fade,
  }) {
    if (duration == null && !canUseTrack) return;
    cancel();
    _deadline = duration == null ? null : _clock().add(duration);
    if (duration == null) {
      _trackID = music.state.library.trackID;
      _trackChanges = music.stream.listen((m) {
        final id = m.library.trackID;
        if (id == _trackID) return;
        // Скачанный трек получает новый ID, но доигрывает та же песня.
        if (id != null && music.renamed == (from: _trackID, to: id)) {
          _trackID = id;
        } else {
          cancel();
        }
      });
    }
    emit((target: target, seconds: 0, duration: duration, fade: fade));
    tick();
  }

  void tick() {
    _timer?.cancel();
    final plan = state;
    if (plan == null) return;
    final deadline = _deadline;
    final m = music.state;
    final left = deadline != null
        ? deadline.difference(_clock()).inMilliseconds
        : (((m.library.queued(_trackID)?.duration ?? 0) - m.position) * 1000)
              .round();
    if (deadline != null && left <= 0) {
      _finish(plan, completed: false);
      return;
    }
    // Округление позиции плеера не должно преждевременно переключить очередь.
    final seconds = left <= 0 ? 0 : (left / 1000).ceil();
    if (seconds != plan.seconds) {
      emit((
        target: plan.target,
        seconds: seconds,
        duration: plan.duration,
        fade: plan.fade,
      ));
    }
    final fading = plan.fade && left <= 30000;
    _setGain(plan.target, fading ? (left / 30000).clamp(0, 1) : 1);
    _timer = Timer(Duration(milliseconds: fading ? 250 : 1000), tick);
  }

  bool _trackEnded() {
    final plan = state;
    if (plan == null ||
        plan.duration != null ||
        music.state.library.trackID != _trackID) {
      return false;
    }
    _finish(plan, completed: true);
    return plan.target != SleepTarget.atmosphere;
  }

  void _finish(SleepState plan, {required bool completed}) {
    // Остановка и возврат усиления выполняются в очередях самих плееров.
    if (!completed && plan.target != SleepTarget.atmosphere) {
      unawaited(music.pause());
    }
    if (plan.target != SleepTarget.music) {
      unawaited(atmosphere.stopBackground());
    }
    cancel();
  }

  void _setGain(SleepTarget target, double value) {
    if (_gain == value) return;
    _gain = value;
    if (target != SleepTarget.atmosphere) unawaited(music.setSleepGain(value));
    if (target != SleepTarget.music) unawaited(atmosphere.setSleepGain(value));
  }

  void cancel() {
    _timer?.cancel();
    unawaited(_trackChanges?.cancel());
    _trackChanges = null;
    _trackID = null;
    if (state case final plan?) {
      _setGain(plan.target, 1);
      emit(null);
    }
  }

  @override
  Future<void> close() {
    cancel();
    music.onTrackEnd = null;
    return super.close();
  }
}
