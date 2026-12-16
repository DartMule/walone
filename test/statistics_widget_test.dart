import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/domain/activity.dart';
import 'package:walone/features/statistics/presentation/statistics_cubit.dart';
import 'package:walone/features/statistics/presentation/statistics_widget_data.dart';
import 'package:walone/features/timer/presentation/focus_widget_data.dart';
import 'package:walone/features/timer/presentation/timer_cubit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StatisticsDatabase db;
  late StatisticsCubit stats;
  late StatisticsPreference preferences;
  late DateTime now;
  setUp(() async {
    now = DateTime(2028, 3, 1, 12);
    db = StatisticsDatabase(NativeDatabase.memory());
    preferences = await db.preferences();
    stats = StatisticsCubit(db, clock: () => now, syncKeys: null);
    addTearDown(stats.close);
  });

  test(
    'Цель фокуса не зависит от цели прослушивания и обнуляется в полночь',
    () async {
      await db.record(
        {
          '2028-03-01': ActivityIncrement()
            ..listeningMs = 1800000
            ..focusMs = 3599999,
        },
        preferences,
        {},
      );
      await stats.initialize();
      expect(statisticsWidgetData(stats.state)!['minutes'], 30);
      expect(focusProgress(stats.state), (
        day: '2028-03-01',
        minutes: 59,
        goal: 60,
      ));
      await stats.configure(focusGoalMinutes: 45);
      final data = focusWidgetData(
        stats.state,
        const TimerState(
          mode: TimerMode.stopwatch,
          pomodoro: TimerSession(phase: 4, finished: true),
        ),
        now,
      )!;
      expect(data['goal'], 45);
      expect(data['minutes'], 59);
      expect(data['seconds'], 0);
      expect(data['anchor'], 0);
      now = DateTime(2028, 3, 2);
      await stats.tick();
      expect(focusProgress(stats.state), (
        day: '2028-03-02',
        minutes: 0,
        goal: 45,
      ));
    },
  );

  test(
    'До загрузки нет снимка, после загрузки без истории цель видна',
    () async {
      expect(statisticsWidgetData(stats.state), isNull);
      await stats.initialize();
      expect(statisticsWidgetData(stats.state), {
        'day': '2028-03-01',
        'minutes': 0,
        'goal': 30,
        'focus': false,
        'cells': '0' * 28,
        'streak': 0,
      });
    },
  );

  test(
    'Календарь учитывает прошлые цели, смену метрики и границу месяца',
    () async {
      await db.record(
        {
          '2028-02-28': ActivityIncrement()..listeningMs = 1,
          '2028-02-29': ActivityIncrement()..listeningMs = 1800000,
          '2028-03-01': ActivityIncrement()..focusMs = 959999,
        },
        preferences,
        {},
      );
      await stats.initialize();
      final initial = statisticsWidgetData(stats.state)!;
      expect(initial['cells'], endsWith('120'));
      expect(initial['streak'], 1);
      expect(initial['minutes'], 0);
      await stats.configure(
        goalMetric: DailyGoalMetric.focus,
        focusGoalMinutes: 16,
      );
      final partial = statisticsWidgetData(stats.state)!;
      expect(partial['cells'], endsWith('121'));
      expect(partial['minutes'], 15);
      expect(partial['focus'], true);
      expect(partial['goal'], 16);
      expect(partial['streak'], 1);
      await stats.configure(focusGoalMinutes: 15);
      final completed = statisticsWidgetData(stats.state)!;
      expect(completed['cells'], endsWith('122'));
      expect(completed['streak'], 2);
      now = DateTime(2028, 3, 2);
      await stats.tick();
      expect(statisticsWidgetData(stats.state)!['minutes'], 0);
      expect(statisticsWidgetData(stats.state)!['streak'], 2);
      now = DateTime(2028, 3, 3);
      await stats.tick();
      expect(statisticsWidgetData(stats.state)!['streak'], 0);
    },
  );

  test('Длинная серия не обрезается по ширине календаря', () async {
    await db.record(
      {
        for (var i = 0; i < 41; i++)
          dayKey(DateTime(2028, 3, 1 - i)): ActivityIncrement()
            ..listeningMs = 1800000,
      },
      preferences,
      {},
    );
    await stats.initialize();
    final data = statisticsWidgetData(stats.state)!;
    expect(data['cells'], '2' * 28);
    expect(data['streak'], 41);
    expect(data['streak'], activityStreaks(stats.state.days, now).current);
  });
}
