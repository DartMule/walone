import '../data/statistics_database.dart';
import '../domain/activity.dart';
import 'statistics_cubit.dart';

/// Четыре недели от старых дней к новым. Состояние ячейки меняется
/// только в начале активности и при выполнении цели.
Map<String, Object>? statisticsWidgetData(StatisticsState state) {
  final preferences = state.preferences;
  if (preferences == null || state.loading) return null;
  final now = state.now;
  final today = dayKey(now);
  final progress = preferences.goalMetric.progressMs(state.daysByKey[today]);
  final cells = StringBuffer();
  for (var offset = 27; offset >= 0; offset--) {
    final date = DateTime(now.year, now.month, now.day - offset);
    final day = state.daysByKey[dayKey(date)];
    if (day == null || day.goalMetric.progressMs(day) <= 0) {
      cells.write('0');
    } else {
      cells.write(day.goalCompleted ? '2' : '1');
    }
  }
  return {
    'day': today,
    'focus': preferences.goalFocus,
    'minutes': progress ~/ 60000,
    'goal': preferences.dailyGoalMinutes,
    'cells': cells.toString(),
    'streak': currentActivityStreak(
      now,
      (key) => state.daysByKey[key]?.goalCompleted == true,
    ),
  };
}
