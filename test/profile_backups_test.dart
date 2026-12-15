import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/profile/data/backup_file.dart';
import 'package:walone/features/profile/data/profile_backups.dart';
import 'package:walone/features/profile/data/profile_store.dart';
import 'package:walone/features/statistics/domain/activity.dart';
import 'package:walone/features/statistics/data/statistics_database.dart';
import 'package:walone/features/statistics/domain/history_merge.dart';

import 'package:walone/features/shared_playlists/shared_store.dart';
import 'package:walone/playback_session.dart';

import 'media_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root, base;
  late PlaybackSession session;
  late ProfileBackups backups;
  late LocalProfile profile;
  late String recovery;
  late File output;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('walone-profile-');
    base = await Directory('${root.path}/app').create();
    session = PlaybackSession(base, audio: FakeAudio.new);
    await session.initialize();
    backups = ProfileBackups(base, session);
    profile = await backups.profile.create('Кирилл', avatar: '🎧');
    recovery = encodeKey(await backups.profile.recoveryKey(profile));
    output = File('${root.path}/copy.walonebackup');
  });
  tearDown(() async {
    await session.close();
    await root.delete(recursive: true);
  });

  test(
    'Профиль сохраняет идентичность, а подмена ключа устройства не проходит',
    () async {
      final edited = await backups.profile.edit('Updated', '🌊');
      expect(edited.id, profile.id);
      expect(edited.deviceId, profile.deviceId);
      expect((await ProfileStore(base).read())?.avatar, '🌊');
      expect(
        await LocalProfile(
          edited.name,
          edited.id,
          encodeKey(randomBytes(32)),
          edited.certificate,
        ).verify(),
        isFalse,
      );
      expect(
        await File('${base.path}/profile.json').readAsString(),
        isNot(contains(recovery)),
      );
      FlutterSecureStorage.setMockInitialValues({});
      await expectLater(backups.profile.recoveryKey(edited), throwsStateError);
      await expectLater(backups.profile.create('Other'), throwsStateError);
    },
  );

  test('Восстановление на чистой установке переносит данные и меняет ключ установки', () async {
    final audio = await File('${root.path}/private-song.wav')
        .writeAsString('a' * 1100000);
    final track = await session.music.repository.prepareFile(audio.path);
    await session.music.accept([track], newPlaylistName: 'Study');
    await session.atmosphere.setLayer('rain', enabled: true);
    await session.atmosphere.savePreset('Focus');
    await session.statistics.configure(goalMinutes: 45);
    final db = session.statistics.database;
    final activity = ActivityAccumulator()
      ..record(
        DateTime(2025, 1, 2),
        DateTime(2025, 1, 2, 0, 0, 6),
        const PlaybackActivity(playlistId: 'a'),
        7,
      );
    await db.record(activity.days, await db.preferences(), {
      ('music', 'a'): 'Study',
    });
    final before = await db.history();
    final list = await SharedStore(
      backups.profile,
      profile,
    ).create('Together', [track]);
    await backups.export(output);
    final raw = latin1.decode(await output.readAsBytes());
    for (final value in [
      'private-song',
      'Study',
      'Focus',
      profile.id,
      profile.deviceId,
      recovery,
      'a' * 64,
    ]) {
      expect(raw.contains(value), isFalse);
    }
    await session.close();
    FlutterSecureStorage.setMockInitialValues({});
    final fresh = await Directory('${root.path}/fresh').create();
    final empty = PlaybackSession(fresh, audio: FakeAudio.new);
    await empty.initialize();
    final target = ProfileBackups(fresh, empty);
    await target.restore(output, recovery);
    await empty.close();
    final dir = await ProfileBackups.active(fresh);
    final restored = PlaybackSession(dir, audio: FakeAudio.new);
    try {
      await restored.initialize();
      final identity = (await ProfileStore(dir).read())!;
      final restoredGroups = SharedStore(ProfileStore(dir), identity);
      final shared = (await restoredGroups.find(list.id))!;
      expect(shared.owner, (await restoredGroups.key(list.id)).id);
      expect(shared.tracks.single.id, track.id);
      expect(identity.id, profile.id);
      expect(identity.deviceId, isNot(profile.deviceId));
      expect(
        encodeKey(await ProfileStore(dir).recoveryKey(identity)),
        recovery,
      );
      expect(restored.music.state.library.tracks.single.id, track.id);
      expect(restored.music.state.library.playlists.single.name, 'Study');
      expect(
        await File(restored.music.repository.pathFor(track)).length(),
        1100000,
      );
      expect(restored.atmosphere.state.presets.single.name, 'Focus');
      expect(restored.statistics.state.preferences?.goalMinutes, 45);
      expect(
        (await restored.statistics.database.days()).first.listeningMs,
        6000,
      );
      final after = await restored.statistics.database.history();
      expect(
        after.origins.singleWhere((o) => o.local).origin,
        isNot(before.origins.single.origin),
      );
      final merged = HistoryTotals(mergeHistories([before, after]));
      expect(merged.days['2025-01-02']!.listeningMs, 6000);
      expect(merged.days['2025-01-02']!.keys, 7);
      await target.revert();
      expect((await ProfileBackups.active(fresh)).path, fresh.path);
      await target.revert();
      expect((await ProfileBackups.active(fresh)).path, dir.path);
    } finally {
      await restored.close();
    }
  });

  test(
    'Два восстановления одной старой копии не дублируют исходные дни',
    () async {
      final db = session.statistics.database;
      await db.record(
        {'2025-01-02': ActivityIncrement()..keys = 8},
        await db.preferences(),
        {},
      );
      await backups.export(output);
      final key = decodeKey(recovery);
      final music = Directory('${root.path}/unpacked');
      final data = await BackupFile.read(output, music, key);
      (data['statistics'] as Map<String, dynamic>).remove('history');
      data.remove('archiveOrigin');
      final legacy = File('${root.path}/old.walonebackup');
      await BackupFile.write(legacy, music, data, key);
      await session.close();
      final snapshots = <StatisticsHistory>[];
      for (var i = 0; i < 2; i++) {
        await backups.restore(legacy, recovery);
        final dir = await ProfileBackups.active(base);
        final restored = StatisticsDatabase.open(
          File('${dir.path}/statistics.sqlite'),
        );
        try {
          snapshots.add(await restored.history());
        } finally {
          await restored.close();
        }
      }
      final totals = HistoryTotals(mergeHistories(snapshots));
      expect(totals.days['2025-01-02']!.keys, 8);
      expect(totals.legacyDays, contains('2025-01-02'));
    },
  );

  test(
    'Неверный ключ, подмена блока, лишние байты и обрыв не меняют установку',
    () async {
      final input = await File('${root.path}/test.wav').writeAsString('60');
      final track = await session.music.repository.prepareFile(input.path);
      await session.music.accept([track], newPlaylistName: 'Local');
      await backups.export(output);
      final bytes = await output.readAsBytes();
      await expectLater(
        backups.restore(output, encodeKey(randomBytes(32))),
        throwsA(anything),
      );
      for (final bad in [
        bytes.sublist(0, 20),
        bytes.sublist(0, bytes.length - 1),
        [...bytes, 0],
        [...bytes]..last ^= 1,
        [...bytes]..[48] ^= 1,
      ]) {
        await output.writeAsBytes(bad);
        await expectLater(backups.restore(output, recovery), throwsA(anything));
        expect((await ProfileBackups.active(base)).path, base.path);
        expect(await backups.canRevert, isFalse);
        expect(
          base.listSync().where((e) => e.path.contains('restored-')),
          isEmpty,
        );
        expect(session.music.state.library.tracks.single.id, track.id);
      }
    },
  );

  test(
    'Нет файла — экспорт прерывается, готовая копия не перезаписывается',
    () async {
      await backups.export(output);
      final bytes = await output.readAsBytes();
      await expectLater(backups.export(output), throwsStateError);
      expect(await output.readAsBytes(), bytes);
      final input = await File('${root.path}/test.wav').writeAsString('60');
      final track = await session.music.repository.prepareFile(input.path);
      await session.music.accept([track], newPlaylistName: 'Local');
      await File(session.music.repository.pathFor(track)).delete();
      final other = File('${root.path}/other');
      await expectLater(backups.export(other), throwsFormatException);
      expect(await other.exists(), isFalse);
      await backups.export(other, allowMissing: {track.id});
      final music = Directory('${root.path}/restored-music');
      final data = await BackupFile.read(other, music, decodeKey(recovery));
      expect(data['lengths'], [0]);
      expect(data['library']['playlists'].single['trackIDs'], [track.id]);
      expect(await music.list().isEmpty, isTrue);
    },
  );
}
