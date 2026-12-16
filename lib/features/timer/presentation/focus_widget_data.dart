import '../../statistics/domain/activity.dart';
import '../../statistics/presentation/statistics_cubit.dart';
import 'timer_cubit.dart';

/// Дневная цель концентрации не зависит от метрики календаря.
({String day, int minutes, int goal})? focusProgress(StatisticsState stats) {
  final preferences = stats.preferences;
  if (preferences == null || stats.loading) return null;
  final day = dayKey(stats.now);
  return (
    day: day,
    minutes: (stats.daysByKey[day]?.focusMs ?? 0) ~/ 60000,
    goal: preferences.focusGoalMinutes,
  );
}

Map<String, Object>? focusWidgetData(
  StatisticsState stats,
  TimerState timer,
  DateTime now, {
  Map<String, Object>? previous,
}) {
  final progress = focusProgress(stats);
  if (progress == null) return null;
  final session = timer.pomodoro;
  var anchor = session.running
      ? now.add(timer.remaining).millisecondsSinceEpoch
      : 0;
  final old = previous?['anchor'] as int?;
  if (session.running &&
      old != null &&
      previous?['phase'] == session.phase &&
      (old - anchor).abs() < 1100) {
    anchor = old;
  }
  return {
    'day': progress.day,
    'minutes': progress.minutes,
    'goal': progress.goal,
    'phase': session.phase,
    'repeats': timer.repeats,
    'work': timer.workMinutes,
    'rest': timer.restMinutes,
    'anchor': anchor,
    'seconds': session.running
        ? 0
        : (timer.remaining.inMilliseconds / 1000).ceil(),
  };
}
