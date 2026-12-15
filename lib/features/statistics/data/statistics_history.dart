part of 'statistics_database.dart';

class StatisticsHistory {
  StatisticsHistory(this.origins, this.spans, this.counts);
  final List<HistoryOrigin> origins;
  final List<ActivitySpan> spans;
  final List<DailyKeyCount> counts;

  Map<String, dynamic> toJson() => {
    'version': 1,
    'origins': origins.map((o) => o.copyWith(local: false).toJson()).toList(),
    'spans': spans.map((s) => s.toJson()).toList(),
    'counts': counts.map((c) => c.toJson()).toList(),
  };

  factory StatisticsHistory.fromJson(Map<String, dynamic> data) {
    if (data['version'] != 1) {
      throw const FormatException('Unknown statistics history');
    }
    return StatisticsHistory(
      [
        for (final row in data['origins'] as List)
          HistoryOrigin.fromJson(row as Map<String, dynamic>)
              .copyWith(local: false),
      ],
      [
        for (final row in data['spans'] as List)
          ActivitySpan.fromJson(row as Map<String, dynamic>),
      ],
      [
        for (final row in data['counts'] as List)
          DailyKeyCount.fromJson(row as Map<String, dynamic>),
      ],
    );
  }
}

extension StatisticsJournal on StatisticsDatabase {
  // При первом экспорте или начислении фиксируем исходные суммы ровно один раз.
  Future<String> _origin() async {
    final query = selectOnly(historyOrigins)
      ..addColumns([historyOrigins.origin])
      ..where(historyOrigins.local);
    final existing = (await query.getSingleOrNull())?.read(
      historyOrigins.origin,
    );
    if (existing != null) return existing;
    final id = const Uuid().v4();
    final initial =
        await (select(historyOrigins)..limit(1)).getSingleOrNull() == null;
    await into(historyOrigins).insert(
      HistoryOrigin(
        origin: id,
        local: true,
        legacy: jsonEncode({
          'days': initial
              ? (await days()).map((d) => d.toJson()).toList()
              : <Map<String, dynamic>>[],
          'sources': initial
              ? (await select(sourceDays).get()).map((d) => d.toJson()).toList()
              : <Map<String, dynamic>>[],
        }),
      ),
    );
    return id;
  }

  Future<void> _appendHistory(Map<String, ActivityIncrement> increments) async {
    final id = await _origin();
    for (final entry in increments.entries) {
      final increment = entry.value;
      // Импорт суточных итогов без точных временных границ.
      if (increment.slices.isEmpty &&
          (increment.listeningMs > 0 || increment.focusMs > 0)) {
        final day = ActivityDay(
          day: entry.key,
          listeningMs: increment.listeningMs,
          musicMs: increment.musicMs,
          atmosphereMs: increment.atmosphereMs,
          keyPresses: increment.keys,
          focusMs: increment.focusMs,
          pomodoroMs: increment.pomodoroMs,
          stopwatchMs: increment.stopwatchMs,
          goalMinutes: 0,
          focusGoalMinutes: 0,
          goalFocus: false,
        );
        await into(historyOrigins).insert(
          HistoryOrigin(
            origin: const Uuid().v4(),
            local: false,
            legacy: jsonEncode({
              'days': [day.toJson()],
              'sources': [
                for (final e in increment.sources.entries)
                  SourceDay(
                    day: entry.key,
                    kind: e.key.$1,
                    sourceId: e.key.$2,
                    listeningMs: e.value,
                  ).toJson(),
              ],
            }),
          ),
        );
        continue;
      }
      if (increment.keys > 0) {
        await customUpdate(
          'INSERT INTO daily_key_counts (origin, day, presses) VALUES (?, ?, ?) '
          'ON CONFLICT(origin,day) DO UPDATE SET presses = presses + excluded.presses',
          variables: [
            Variable(id),
            Variable(entry.key),
            Variable(increment.keys),
          ],
          updates: {dailyKeyCounts},
        );
      }
      for (final slice in increment.slices) {
        if (slice.endMs <= slice.startMs) continue;
        final focus = slice.pomodoro || slice.stopwatch;
        final last =
            await (select(activitySpans)
                  ..where(
                    (t) =>
                        t.origin.equals(id) &
                        (t.pomodoro | t.stopwatch).equals(focus),
                  )
                  ..orderBy([(t) => OrderingTerm.desc(t.sequence)])
                  ..limit(1))
                .getSingleOrNull();
        if (last != null &&
            last.endMs == slice.startMs &&
            last.playlist == slice.activity.playlistId &&
            last.atmosphere == slice.activity.atmosphereId &&
            last.pomodoro == slice.pomodoro &&
            last.stopwatch == slice.stopwatch &&
            slice.endMs - last.startMs <= 3600000) {
          await update(activitySpans)
              .replace(last.copyWith(endMs: slice.endMs));
        } else {
          final max = activitySpans.sequence.max();
          final row =
              await (selectOnly(activitySpans)
                    ..addColumns([max])
                    ..where(activitySpans.origin.equals(id)))
                  .getSingle();
          await into(activitySpans).insert(
            ActivitySpan(
              origin: id,
              sequence: (row.read(max) ?? 0) + 1,
              startMs: slice.startMs,
              endMs: slice.endMs,
              playlist: slice.activity.playlistId,
              atmosphere: slice.activity.atmosphereId,
              pomodoro: slice.pomodoro,
              stopwatch: slice.stopwatch,
            ),
          );
        }
      }
    }
  }

  Future<StatisticsHistory> history() => transaction(() async {
    await _origin();
    return StatisticsHistory(
      await select(historyOrigins).get(),
      await select(activitySpans).get(),
      await select(dailyKeyCounts).get(),
    );
  });
}
