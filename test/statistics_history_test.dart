import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/domain/activity.dart';
import 'package:walone/features/statistics/domain/history_merge.dart';

import 'statistics_migrations/schema.dart';

void main() {
  const minute = 60000;
  DateTime at(int minutes) => DateTime(2026, 12, 15, 12, minutes);
  StatisticsDatabase open() {
    final db = StatisticsDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  Future<StatisticsHistory> write(
    StatisticsDatabase db,
    ActivityAccumulator changes,
  ) async {
    await db.record(changes.days, await db.preferences(), {});
    return db.history();
  }

  test('Более новая статистика не перезаписывается', () async {
    final folder = await Directory.systemTemp.createTemp('walone-future-');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/statistics.sqlite');
    final initial = StatisticsDatabase.open(file);
    await initial.preferences();
    await initial.close();
    final future = sqlite3.open(file.path);
    future.userVersion = future.userVersion + 1;
    future.close();
    final bytes = await file.readAsBytes();
    final db = StatisticsDatabase.open(file);
    await expectLater(
      db.preferences(),
      throwsA(
        predicate<Object>(
          (error) => error.toString().contains('Обновите Walone'),
        ),
      ),
    );
    await db.close();
    expect(await file.readAsBytes(), bytes);
  });

  test('Файловая миграция проверяет копию v3, очистка удаляет её', () async {
    final folder = await Directory.systemTemp.createTemp('walone-history-');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/statistics.sqlite');
    final old = GeneratedHelper().databaseForVersion(NativeDatabase(file), 3);
    await old.customStatement(
      "INSERT INTO activity_days(day,listening_ms,music_ms,goal_minutes) VALUES ('2026-12-15',123,123,30)",
    );
    await old.close();
    final db = StatisticsDatabase.open(file);
    addTearDown(db.close);
    expect((await db.days()).single.musicMs, 123);
    final copy = File('${file.path}.before-v4');
    final saved = sqlite3.open(copy.path, mode: OpenMode.readOnly);
    try {
      expect(saved.userVersion, 3);
      expect(
        saved.select('SELECT music_ms FROM activity_days').single['music_ms'],
        123,
      );
    } finally {
      saved.close();
    }
    await db.clearHistory();
    expect(await copy.exists(), isFalse);
  });

  test('v3 → v4 сохраняет исходные итоги и источники ровно один раз', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final schema = await verifier.schemaAt(3);
    schema.rawDatabase.execute(
      "INSERT INTO activity_days(day,listening_ms,music_ms,key_presses,goal_minutes) VALUES ('2026-12-15',3000,3000,9,30)",
    );
    schema.rawDatabase.execute(
      "INSERT INTO source_days(day,kind,source_id,listening_ms) VALUES ('2026-12-15','music','p',3000)",
    );
    final db = StatisticsDatabase(schema.newConnection());
    addTearDown(db.close);
    await verifier.migrateAndValidate(db, 4);
    final first = await db.history();
    expect(first.spans, isEmpty);
    final next = await write(
      db,
      ActivityAccumulator()
        ..record(at(0), at(1), const PlaybackActivity(playlistId: 'p'), 3),
    );
    final result = HistoryTotals(mergeHistories([first, next, next]));
    expect(result.legacyDays, {'2026-12-15'});
    expect(result.days.values.single.listeningMs, 63000);
    expect(result.days.values.single.sources[('music', 'p')], 63000);
    expect(result.days.values.single.keys, 12);
    expect((await db.days()).single.listeningMs, 63000);
    await db.clearHistory();
    final reset = await db.history();
    expect(reset.origins.single.origin, isNot(first.origins.single.origin));
    expect(HistoryTotals(reset).days, isEmpty);
  });

  test(
    'A → B → C → A, повтор и запоздавший снимок не удваивают время и нажатия',
    () async {
      final db = open();
      const rain = PlaybackActivity(atmosphereId: 'rain');
      const song = PlaybackActivity(playlistId: 'p');
      final early = await write(
        db,
        ActivityAccumulator()..record(at(0), at(5), rain, 2),
      );
      final a = await write(
        db,
        ActivityAccumulator()
          ..record(at(5), at(60), rain, 3)
          ..recordFocus(at(0), at(45), pomodoro: true, stopwatch: false),
      );
      expect(a.spans, hasLength(2));
      await db.close();
      final second = open();
      final b = await write(
        second,
        ActivityAccumulator()
          ..record(at(30), at(90), song, 4)
          ..recordFocus(at(15), at(60), pomodoro: false, stopwatch: true),
      );
      await second.close();
      final c = await write(
        open(),
        ActivityAccumulator()..record(at(40), at(50), song, 0),
      );
      final ab = mergeHistories([a, b]);
      final abc = mergeHistories([ab, c]);
      final copy = StatisticsHistory.fromJson(
        jsonDecode(jsonEncode(abc)) as Map<String, dynamic>,
      );
      for (final snapshots in [
        [a, copy, early, b],
        [early, b, c, a],
        [copy, copy],
      ]) {
        final history = mergeHistories(snapshots);
        final total = HistoryTotals(history).days.values.single;
        expect(total.listeningMs, 90 * minute);
        expect(total.atmosphereMs, 60 * minute);
        expect(total.musicMs, 60 * minute);
        expect(total.sources[('music', 'p')], 60 * minute);
        expect(total.sources[('atmosphere', 'rain')], 60 * minute);
        expect(total.focusMs, 60 * minute);
        expect(total.pomodoroMs, 45 * minute);
        expect(total.stopwatchMs, 45 * minute);
        expect(total.keys, 9);
        expect(
          HistoryTotals(
            history,
            selected: {a.origins.single.origin},
          ).days.values.single.keys,
          5,
        );
      }
      final altered = early.spans.single.copyWith(
        startMs: at(1).millisecondsSinceEpoch,
      );
      expect(
        () => mergeHistories([
          a,
          StatisticsHistory(early.origins, [altered], []),
        ]),
        throwsFormatException,
      );
    },
  );

  test('Дни разделяются в полночь, пауза остаётся пустой', () async {
    const audio = PlaybackActivity(playlistId: 'p', atmosphereId: 'rain');
    final snapshot = await write(
      open(),
      ActivityAccumulator()
        ..record(at(710), at(730), audio, 2)
        ..record(at(740), at(745), audio, 3),
    );
    final days = HistoryTotals(snapshot).days;
    expect(days['2026-12-15']!.listeningMs, 10 * minute);
    expect(days['2026-12-16']!.listeningMs, 15 * minute);
    expect(days['2026-12-16']!.keys, 5);
  });
}
