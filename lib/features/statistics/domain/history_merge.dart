import 'dart:convert';

import '../data/statistics_database.dart';
import 'activity.dart';

/// Объединяет локальные снимки. Проверка доверия к отправителю должна
/// предшествовать этой операции. Пересчитанные дни в обмен не попадают.
StatisticsHistory mergeHistories(Iterable<StatisticsHistory> snapshots) {
  final origins = <String, HistoryOrigin>{};
  final spans = <(String, int), ActivitySpan>{};
  final counts = <(String, String), DailyKeyCount>{};
  for (final snapshot in snapshots) {
    for (final origin in snapshot.origins) {
      final old = origins[origin.origin];
      if (old != null && old.legacy != origin.legacy) {
        throw const FormatException('Conflicting baseline');
      }
      origins[origin.origin] = origin.copyWith(local: false);
    }
    for (final span in snapshot.spans) {
      final key = (span.origin, span.sequence);
      final previous = spans[key];
      final audio = span.playlist != null || span.atmosphere != null;
      if (span.sequence <= 0 ||
          span.endMs <= span.startMs ||
          audio == (span.pomodoro || span.stopwatch) ||
          span.startMs < 0 ||
          span.endMs > 253402300799999 ||
          span.endMs - span.startMs > 86400000) {
        throw const FormatException('Invalid interval');
      }
      // При записи текущего отрезка растёт только его правая граница.
      if (previous != null && previous.copyWith(endMs: span.endMs) != span) {
        throw const FormatException('Conflicting interval');
      }
      if (previous == null || span.endMs > previous.endMs) spans[key] = span;
    }
    for (final count in snapshot.counts) {
      if (count.presses < 0) throw const FormatException('Negative key count');
      final key = (count.origin, count.day);
      if ((counts[key]?.presses ?? -1) < count.presses) counts[key] = count;
    }
  }
  if (spans.values.any((s) => !origins.containsKey(s.origin)) ||
      counts.values.any((c) => !origins.containsKey(c.origin))) {
    throw const FormatException('Unknown statistics origin');
  }
  return StatisticsHistory(
    origins.values.toList(),
    spans.values.toList(),
    counts.values.toList(),
  );
}

class HistoryTotals {
  final days = <String, ActivityIncrement>{};
  final legacyDays = <String>{};

  ActivityIncrement _day(String key) =>
      days.putIfAbsent(key, ActivityIncrement.new);

  /// Границы дня определяет локальный часовой пояс принимающего устройства.
  HistoryTotals(StatisticsHistory history, {Set<String>? selected}) {
    bool include(String id) => selected == null || selected.contains(id);
    for (final origin in history.origins.where((o) => include(o.origin))) {
      final legacy = jsonDecode(origin.legacy) as Map<String, dynamic>;
      for (final row in legacy['days'] as List) {
        final day = ActivityDay.fromJson(row as Map<String, dynamic>);
        legacyDays.add(day.day);
        final target = _day(day.day);
        target.listeningMs += day.listeningMs;
        target.musicMs += day.musicMs;
        target.atmosphereMs += day.atmosphereMs;
        target.focusMs += day.focusMs;
        target.pomodoroMs += day.pomodoroMs;
        target.stopwatchMs += day.stopwatchMs;
        target.keys += day.keyPresses;
      }
      for (final row in legacy['sources'] as List) {
        final source = SourceDay.fromJson(row as Map<String, dynamic>);
        final sources = _day(source.day).sources;
        final key = (source.kind, source.sourceId);
        sources[key] = (sources[key] ?? 0) + source.listeningMs;
      }
    }
    for (final count in history.counts.where((c) => include(c.origin))) {
      _day(count.day).keys += count.presses;
    }

    final ordered = history.spans.where((s) => include(s.origin)).toList()
      ..sort((a, b) => a.startMs.compareTo(b.startMs));
    final ends = <(String, String?), int>{};
    for (final span in ordered) {
      // Для каждой метрики учитываем только хвост за уже покрытой границей.
      void accumulate(
        String metric,
        String? source,
        void Function(ActivityIncrement, int) add,
      ) {
        final key = (metric, source);
        final until = ends[key] ?? span.startMs;
        if (until >= span.endMs) return;
        ends[key] = span.endMs;
        var start = until > span.startMs ? until : span.startMs;
        while (start < span.endMs) {
          final date = DateTime.fromMillisecondsSinceEpoch(start);
          final midnight = DateTime(
            date.year,
            date.month,
            date.day + 1,
          ).millisecondsSinceEpoch;
          final stop = midnight < span.endMs ? midnight : span.endMs;
          add(_day(dayKey(date)), stop - start);
          start = stop;
        }
      }

      void channel(String kind, String id) {
        accumulate(kind, id, (day, ms) {
          final key = (kind, id);
          day.sources[key] = (day.sources[key] ?? 0) + ms;
        });
      }

      if (span.playlist != null || span.atmosphere != null) {
        accumulate('listening', null, (d, n) => d.listeningMs += n);
      }
      if (span.playlist case final id?) {
        accumulate('music', null, (d, n) => d.musicMs += n);
        channel('music', id);
      }
      if (span.atmosphere case final id?) {
        accumulate('atmosphere', null, (d, n) => d.atmosphereMs += n);
        channel('atmosphere', id);
      }
      if (span.pomodoro || span.stopwatch) {
        accumulate('focus', null, (d, n) => d.focusMs += n);
      }
      if (span.pomodoro) {
        accumulate('pomodoro', null, (d, n) => d.pomodoroMs += n);
      }
      if (span.stopwatch) {
        accumulate('stopwatch', null, (d, n) => d.stopwatchMs += n);
      }
    }
  }
}
