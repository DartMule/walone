import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/storage.dart';
import '../../../playback_session.dart';
import '../../atmosphere/domain/atmosphere.dart';
import '../../music/data/music_database.dart';
import '../../music/domain/music.dart';
import '../../music/domain/library_replica.dart';
import '../../statistics/data/statistics_database.dart';
import '../../shared_playlists/shared_store.dart';
import 'backup_file.dart';
import 'profile_store.dart';

/// Исходная установка остаётся в корне. При восстановлении атомарно
/// переключается только указатель на полностью подготовленные данные.
class ProfileBackups {
  ProfileBackups(this.base, this.session);
  final Directory base;
  final PlaybackSession session;
  late final profile = ProfileStore(session.atmosphere.store.file.parent);

  static JsonStore _pointer(Directory base) =>
      JsonStore(File(p.join(base.path, 'active-profile.json')));

  static Future<Directory> _resolve(Directory base, String slot) async {
    if (slot == 'original') return base;
    if (!RegExp(r'^restored-[a-f0-9-]{36}$').hasMatch(slot)) {
      throw const FormatException('Unknown snapshot');
    }
    final dir = Directory(p.join(base.path, slot));
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
            FileSystemEntityType.directory ||
        !await File(p.join(dir.path, 'Music', 'library.sqlite')).exists() ||
        !await File(p.join(dir.path, 'statistics.sqlite')).exists() ||
        !await File(p.join(dir.path, 'profile.json')).exists()) {
      throw const FormatException('Incomplete snapshot');
    }
    return dir;
  }

  static Future<Directory> active(Directory base) async {
    final pointer = await _pointer(base).read();
    return pointer == null ? base : _resolve(base, pointer['active'] as String);
  }

  Future<bool> get canRevert async => await _pointer(base).file.exists();

  Future<void> revert() async {
    final pointer = _pointer(base);
    final data = (await pointer.read())!;
    await _resolve(base, data['previous'] as String);
    await pointer.write({
      'active': data['previous'],
      'previous': data['active'],
    });
  }

  Future<void> export(
    File output, {
    Set<String> allowMissing = const {},
  }) async {
    final current = (await profile.read())!;
    final key = await profile.recoveryKey(current);
    if (session.music.state.importing ||
        session.music.state.error != null ||
        session.atmosphere.state.error != null) {
      throw StateError('Library unavailable');
    }
    await session.statistics.tick();
    if (session.statistics.state.error != null) {
      throw StateError('Statistics unavailable');
    }
    final db = session.statistics.database;
    final stats = await db.transaction(
      () async => {
        'history': (await db.history()).toJson(),
        'preferences': (await db.preferences()).toJson(),
        'days': (await db.days()).map((d) => d.toJson()).toList(),
        'sources': (await db.select(db.listeningSources).get())
            .map((d) => d.toJson())
            .toList(),
        'sourceDays': (await db.select(db.sourceDays).get())
            .map((d) => d.toJson())
            .toList(),
      },
    );
    final music = session.music.state;
    final versions = session.music.repository.versions;
    final atmosphere = session.atmosphere.state;
    if (await output.exists() ||
        p.isWithin(p.absolute(base.path), p.absolute(output.path))) {
      throw StateError('Choose a new file outside the application directory');
    }
    await BackupFile.write(
      output,
      session.music.repository.directory,
      {
        'profile': current.portable,
        'sharedPlaylists': await SharedStore(profile, current).snapshot(),
        'libraryVersions': versions.toJson(),
        'library': music.library.copyWith(position: music.position).toJson(),
        'statistics': stats,
        'atmosphere': {
          'version': 1,
          'mix': atmosphere.mix.toJson(),
          'masterVolume': atmosphere.master,
          'backgroundVolume': atmosphere.backgroundVolume,
          'presets': atmosphere.presets.map((a) => a.toJson()).toList(),
          'selectedPresetID': atmosphere.selectedID,
        },
      },
      key,
      allowMissing: allowMissing,
    );
  }

  Future<void> restore(File source, String recovery) async {
    final key = decodeKey(recovery);
    final slot = 'restored-${const Uuid().v4()}';
    final staging = Directory(p.join(base.path, slot));
    final pointer = _pointer(base);
    final previous = (await pointer.read())?['active'] ?? 'original';
    await staging.create();
    try {
      final music = Directory(p.join(staging.path, 'Music'));
      final data = await BackupFile.read(source, music, key);
      final identity = jsonMap(data['profile']);
      if (identity['id'] != await ProfileStore.profileId(key)) {
        throw const FormatException('Profile mismatch');
      }
      await _materialize(staging, music, data);
      final store = ProfileStore(staging, vault: profile.vault);
      final created = await store.create(
        identity['name'] as String,
        avatar: identity['avatar'] as String?,
        recovery: key,
      );
      try {
        if (data['sharedPlaylists'] != null) {
          await SharedStore(
            store,
            created,
          ).restore(data['sharedPlaylists'] as List);
        }
        await pointer.write({'active': slot, 'previous': previous});
      } catch (_) {
        await store.discardKeys(created);
        rethrow;
      }
    } catch (_) {
      await staging.delete(recursive: true);
      rethrow;
    }
  }

  static Future<void> _materialize(
    Directory staging,
    Directory music,
    Map<String, dynamic> data,
  ) => Isolate.run(() async {
    final library = MusicLibrary.fromJson(jsonMap(data['library']));
    final db = MusicDatabase.open(File(p.join(music.path, 'library.sqlite')));
    try {
      await db.initializeLibrary(library);
      if (data['libraryVersions'] != null) {
        await db.writeVersions(
          LibraryVersions.fromJson(jsonMap(data['libraryVersions'])),
        );
      }
      if (await db.load() == null) {
        throw const FormatException('Incomplete library');
      }
    } finally {
      await db.close();
    }
    await _restoreStats(
      File(p.join(staging.path, 'statistics.sqlite')),
      jsonMap(data['statistics']),
      data['archiveOrigin'] as String,
    );
    final mix = jsonMap(data['atmosphere']);
    if (mix['version'] != 1) throw const FormatException('Invalid mix');
    AtmosphereMix.fromJson(jsonMap(mix['mix']));
    finiteNumber(mix['masterVolume'], max: 1);
    finiteNumber(mix['backgroundVolume'], max: 1);
    final ids = <String>{};
    for (final entry in mix['presets'] as List<dynamic>) {
      final preset = AtmospherePreset.fromJson(jsonMap(entry));
      if (!ids.add(preset.id)) throw const FormatException('Duplicate preset');
    }
    await JsonStore(File(p.join(staging.path, 'atmosphere.json'))).write(mix);
  });

  static Future<void> _restoreStats(
    File path,
    Map<String, dynamic> data,
    String archiveOrigin,
  ) async {
    final db = StatisticsDatabase.open(path);
    try {
      final preferences = StatisticsPreference.fromJson(
        jsonMap(data['preferences']),
      );
      if (preferences.id != 1) {
        throw const FormatException('Invalid preferences');
      }
      await db.batch((b) {
        if (data['history'] != null) {
          final history = StatisticsHistory.fromJson(jsonMap(data['history']));
          b.insertAll(db.historyOrigins, history.origins);
          b.insertAll(db.activitySpans, history.spans);
          b.insertAll(db.dailyKeyCounts, history.counts);
        } else {
          b.insert(
            db.historyOrigins,
            HistoryOrigin(
              origin: archiveOrigin,
              local: false,
              legacy: jsonEncode({
                'days': data['days'],
                'sources': data['sourceDays'],
              }),
            ),
          );
        }
        b.insert(db.statisticsPreferences, preferences);
        b.insertAll(db.activityDays, [
          for (final row in data['days'] as List<dynamic>)
            ActivityDay.fromJson(jsonMap(row)),
        ]);
        b.insertAll(db.listeningSources, [
          for (final row in data['sources'] as List<dynamic>)
            ListeningSource.fromJson(jsonMap(row)),
        ]);
        b.insertAll(db.sourceDays, [
          for (final row in data['sourceDays'] as List<dynamic>)
            SourceDay.fromJson(jsonMap(row)),
        ]);
      });
    } finally {
      await db.close();
    }
  }
}
