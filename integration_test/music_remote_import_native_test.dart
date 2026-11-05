import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:walone/core/audio.dart';
import 'package:walone/features/music/data/music_process.dart';
import 'package:walone/features/music/data/music_repository.dart';
import 'package:walone/features/music/data/vk_session.dart';
import 'package:walone/features/music/domain/import.dart';
import 'package:walone/features/music/presentation/import_cubit.dart';
import 'package:walone/features/music/presentation/music_cubit.dart';

class _SilentAudio extends DesktopAudio {
  @override
  Future<void> setVolume(double volume) => super.setVolume(0);
}

// Сохраняем только публичные метаданные, без подписанных адресов аудиопотоков.
class _ImportProcess extends MusicProcess {
  final catalogIDs = <String>{};
  final downloads = <Map<String, dynamic>>[];
  final successfulDownloads = <String>{};
  final timings = <Map<String, dynamic>>[];

  @override
  Future<String> run(
    String tool,
    List<String> arguments,
    Directory directory, {
    Duration timeout = const Duration(minutes: 60),
    bool capture = false,
  }) async {
    String? downloadID;
    if (arguments.contains('--load-info-json')) {
      final metadata = jsonDecode(
        await File(arguments[arguments.indexOf('--load-info-json') + 1])
            .readAsString(),
      ) as Map<String, dynamic>;
      downloadID = '${metadata['id']}';
      final track = {
        for (final key in [
          'id',
          'title',
          'artists',
          'uploader',
          'duration',
          'webpage_url',
        ])
          key: metadata[key],
      };
      downloads.add(track);
      debugPrint('LIVE IMPORT source: ${jsonEncode(track)}');
    }
    final watch = Stopwatch()..start();
    late final String output;
    try {
      output = await super.run(
        tool,
        arguments,
        directory,
        timeout: timeout,
        capture: capture,
      );
    } finally {
      timings.add({
        'tool': p.basename(tool),
        'stage': arguments.contains('--dump-single-json')
            ? 'metadata'
            : arguments.contains('--load-info-json')
            ? 'download'
            : p.basename(tool) == 'ffmpeg'
            ? 'render'
            : 'tool-setup',
        'milliseconds': watch.elapsedMilliseconds,
      });
    }
    if (downloadID != null) successfulDownloads.add(downloadID);
    if (arguments.contains('--dump-single-json') &&
        arguments.last.endsWith('/tracks')) {
      final metadata = jsonDecode(output) as Map<String, dynamic>;
      catalogIDs.addAll(
        (metadata['entries'] as List).whereType<Map<String, dynamic>>().map(
          (row) => '${row['id']}',
        ),
      );
      debugPrint('LIVE IMPORT catalog: ${catalogIDs.length} tracks');
    }
    return output;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final results = <Map<String, dynamic>>[];
  for (final (provider, url, limit) in [
    (
      ImportProvider.spotify,
      'https://open.spotify.com/playlist/6li523Zf0m6rr9j2tixnjJ',
      1,
    ),
    (
      ImportProvider.soundcloud,
      'https://soundcloud.com/linalifonova',
      const int.fromEnvironment('REMOTE_IMPORT_LIMIT', defaultValue: 0),
    ),
  ]) {
    const onlyProvider = String.fromEnvironment('REMOTE_IMPORT_PROVIDER');
    if (onlyProvider.isNotEmpty && onlyProvider != provider.name) continue;
    testWidgets(
      'Реальный импорт ${provider.name}, лимит $limit',
      (tester) async {
        const resumeDirectory = String.fromEnvironment(
          'REMOTE_IMPORT_DIRECTORY',
        );
        final root = resumeDirectory.isEmpty
            ? await Directory.systemTemp.createTemp('walone-live-import-')
            : Directory(resumeDirectory);
        if (resumeDirectory.isNotEmpty) {
          final resolved = await root.resolveSymbolicLinks();
          final temporaryRoots = [
            await Directory.systemTemp.resolveSymbolicLinks(),
            '/private/tmp',
          ];
          if (!p.basename(resolved).startsWith('walone-live-import-') ||
              !temporaryRoots.any((base) => p.isWithin(base, resolved))) {
            throw ArgumentError(
              'Продолжение разрешено только во временной папке walone-live-import-*',
            );
          }
        }
        final repository = MusicRepository(
          Directory('${root.path}/Music'),
          audioFactory: _SilentAudio.new,
        );
        final music = MusicCubit(repository);
        final worker = _ImportProcess();
        final importer = ImportCubit(
          music,
          VkSession(Directory('${root.path}/Vk')),
          workerFactory: () => worker,
        );
        final progress = importer.stream.listen((state) {
          debugPrint(
            'LIVE IMPORT ${provider.name}: ${state.error ?? state.status}',
          );
        });
        final report = <String, dynamic>{
          'provider': provider.name,
          'url': url,
          'limit': limit,
        };
        try {
          await tester.pumpWidget(const MaterialApp(home: Scaffold()));
          await music.initialize();
          expect(music.state.error, isNull);
          final existingSourceIDs = repository.library.tracks
              .map((track) => track.sourceID)
              .whereType<String>()
              .toSet();
          final importWatch = Stopwatch()..start();
          await importer.remote(provider, url, limit: limit);
          report.addAll({
            'importMilliseconds': importWatch.elapsedMilliseconds,
            'error': importer.state.error,
            'status': importer.state.status,
            'catalogCount': worker.catalogIDs.length,
            'sources': worker.downloads,
            'timings': worker.timings,
            'tracks': [
              for (final track in repository.library.tracks)
                {
                  'title': track.title,
                  'artists': track.artists,
                  'sourceID': track.sourceID,
                  'duration': track.duration,
                  'bytes': await File(repository.pathFor(track)).length(),
                },
            ],
          });
          expect(importer.state.error, isNull);
          expect(repository.library.tracks, isNotEmpty);
          if (provider == ImportProvider.spotify) {
            expect(repository.library.tracks, hasLength(1));
            expect(
              repository.library.tracks.single.sourceID,
              startsWith('spotify:'),
            );
            expect(worker.downloads, hasLength(1));
          } else {
            // Одинаковое аудио разных публикаций может храниться одним файлом.
            expect(importer.state.status, endsWith('пропущено 0.'));
            expect(
              {
                ...existingSourceIDs,
                ...worker.successfulDownloads.map((id) => 'soundcloud:$id'),
              }.containsAll(worker.catalogIDs.map((id) => 'soundcloud:$id')),
              isTrue,
            );
          }
          for (final track in repository.library.tracks) {
            expect(
              await File(repository.pathFor(track)).length(),
              greaterThan(1024),
            );
            expect(track.duration, greaterThan(0));
          }
          await music.play(trackID: repository.library.tracks.first.id);
          await Future<void>.delayed(const Duration(seconds: 2));
          expect(music.state.error, isNull);
          expect(music.state.playing, isTrue);
          expect(music.state.position, greaterThan(0.1));
          await music.pause();
          report['playbackChecked'] = true;
        } finally {
          results.add(report);
          await File(
            '/private/tmp/walone-live-import-results.json',
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(results));
          await progress.cancel();
          await importer.close();
          await music.close();
          await tester.pumpWidget(const SizedBox.shrink());
          await root.delete(recursive: true);
        }
      },
      skip:
          !Platform.isMacOS ||
          !const bool.fromEnvironment('VERIFY_REMOTE_IMPORT'),
      timeout: const Timeout(Duration(hours: 2)),
    );
  }
}
