import 'dart:convert';
import 'dart:isolate';

import 'package:drift/drift.dart';

import '../../../core/storage.dart';
import '../domain/activity.dart';
import '../domain/history_merge.dart';
import 'statistics_database.dart';

class StatisticsSnapshot {
  StatisticsSnapshot(this.history, this.names);
  final StatisticsHistory history;
  final List<ListeningSource> names;

  static Future<Uint8List> encode(StatisticsSnapshot snapshot) =>
      Isolate.run(() {
        final data = snapshot.history;
        final used = <(String, String)>{
          for (final span in data.spans) ...[
            if (span.playlist != null) ('music', span.playlist!),
            if (span.atmosphere != null) ('atmosphere', span.atmosphere!),
          ],
        };
        for (final origin in data.origins) {
          final legacy = jsonMap(jsonDecode(origin.legacy));
          for (final row in legacy['sources'] as List<dynamic>) {
            final source = SourceDay.fromJson(jsonMap(row));
            used.add((source.kind, source.sourceId));
          }
        }
        int compare(String a, String b, int secondary) =>
            a == b ? secondary : a.compareTo(b);
        data.origins.sort((a, b) => a.origin.compareTo(b.origin));
        data.spans.sort(
          (a, b) =>
              compare(a.origin, b.origin, a.sequence.compareTo(b.sequence)),
        );
        data.counts.sort(
          (a, b) => compare(a.origin, b.origin, a.day.compareTo(b.day)),
        );
        snapshot.names.sort(
          (a, b) => compare(a.kind, b.kind, a.sourceId.compareTo(b.sourceId)),
        );
        return utf8.encode(
          jsonEncode({
            'history': data.toJson(),
            'names': [
              for (final n in snapshot.names)
                if (used.contains((n.kind, n.sourceId))) n.toJson(),
            ],
          }),
        );
      });

  static Future<StatisticsSnapshot> decode(Uint8List bytes) => Isolate.run(() {
    final data = jsonMap(jsonDecode(utf8.decode(bytes)));
    final history = mergeHistories([
      StatisticsHistory.fromJson(jsonMap(data['history'])),
    ]);
    final names = [
      for (final entry in data['names'] as List<dynamic>)
        ListeningSource.fromJson(jsonMap(entry)),
    ];
    for (final source in names) {
      if (!['music', 'atmosphere'].contains(source.kind) ||
          source.sourceId.isEmpty ||
          source.sourceId.length > 256 ||
          source.name.length > 512) {
        throw const FormatException('Invalid source');
      }
    }
    for (final origin in history.origins) {
      if (origin.origin.isEmpty || origin.origin.length > 128) {
        throw const FormatException('Invalid origin');
      }
    }
    final totals = HistoryTotals(history);
    for (final entry in totals.days.entries) {
      final d = entry.value;
      if (entry.key.length != 10 ||
          dayKey(DateTime.parse(entry.key)) != entry.key ||
          [
            d.keys,
            d.listeningMs,
            d.musicMs,
            d.atmosphereMs,
            d.focusMs,
            d.stopwatchMs,
            d.pomodoroMs,
            ...d.sources.values,
          ].any((n) => n < 0)) {
        throw const FormatException('Invalid statistics');
      }
    }
    return StatisticsSnapshot(history, names);
  });
}

extension SyncStatistics on StatisticsDatabase {
  Future<String?> currentOrigin() async {
    final result = await (select(
      historyOrigins,
    )..where((t) => t.local)).getSingleOrNull();
    return result?.origin;
  }

  Future<StatisticsSnapshot> snapshot(String origin) => transaction(() async {
    if (await currentOrigin() != origin) throw StateError('History cleared');
    return StatisticsSnapshot(
      await history(),
      await select(listeningSources).get(),
    );
  });

  /// Повторно читаем историю под блокировкой после сетевого обмена.
  /// За время передачи могли появиться новые локальные интервалы.
  Future<int> applySnapshot(
    StatisticsSnapshot remote,
    String origin, {
    required void Function() check,
  }) => transaction(() async {
    check();
    if (await currentOrigin() != origin) throw StateError('History cleared');
    final local = await history();
    final merged = mergeHistories([local, remote.history]);
    final spans = {for (final s in local.spans) (s.origin, s.sequence): s};
    final counts = {for (final c in local.counts) (c.origin, c.day): c};
    final origins = {for (final o in local.origins) o.origin};
    final addedOrigins = merged.origins
        .where((o) => !origins.contains(o.origin))
        .toList();
    final changedSpans = merged.spans
        .where((s) => spans[(s.origin, s.sequence)] != s)
        .toList();
    final changedCounts = merged.counts
        .where((c) => counts[(c.origin, c.day)] != c)
        .toList();
    if (changedSpans.any((s) => s.origin == origin) ||
        changedCounts.any((c) => c.origin == origin)) {
      throw const FormatException('Cannot rewrite local history');
    }
    final old = {for (final day in await days()) day.day: day};
    final goals = await preferences();
    final totals = HistoryTotals(merged);
    final rows = <ActivityDay>[];
    final sources = <SourceDay>[];
    for (final entry in totals.days.entries) {
      final day = entry.key;
      final d = entry.value;
      final prior = old[day];
      rows.add(
        ActivityDay(
          day: day,
          listeningMs: d.listeningMs,
          musicMs: d.musicMs,
          atmosphereMs: d.atmosphereMs,
          focusMs: d.focusMs,
          pomodoroMs: d.pomodoroMs,
          stopwatchMs: d.stopwatchMs,
          keyPresses: d.keys,
          goalMinutes: prior?.goalMinutes ?? goals.goalMinutes,
          focusGoalMinutes: prior?.focusGoalMinutes ?? goals.focusGoalMinutes,
          goalFocus: prior?.goalFocus ?? goals.goalFocus,
          keyGoal: prior == null ? goals.keyGoal : prior.keyGoal,
        ),
      );
      for (final s in d.sources.entries) {
        sources.add(
          SourceDay(
            day: day,
            kind: s.key.$1,
            sourceId: s.key.$2,
            listeningMs: s.value,
          ),
        );
      }
    }
    check();
    await delete(sourceDays).go();
    await delete(activityDays).go();
    await batch((b) {
      b.insertAll(historyOrigins, addedOrigins);
      b.insertAllOnConflictUpdate(activitySpans, changedSpans);
      b.insertAllOnConflictUpdate(dailyKeyCounts, changedCounts);
      b.insertAll(
        listeningSources,
        remote.names,
        mode: InsertMode.insertOrIgnore,
      );
      b.insertAll(activityDays, rows);
      b.insertAll(sourceDays, sources);
    });
    check();
    return totals.legacyDays.length;
  });
}
