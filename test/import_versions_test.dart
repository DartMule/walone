import 'package:flutter_test/flutter_test.dart';
import 'package:walone/features/music/data/import_tools.dart';

void main() {
  test(
    'Версии компонентов сравниваются по числам, с учётом формата сборки',
    () {
      for (final (output, installed, latest) in [
        ('2026.09.15', '2026.09.15', '2026.10.01'),
        (
          'deno 2.9.4 (stable, release, aarch64-apple-darwin)',
          '2.9.4',
          '2.10.0',
        ),
        ('v24.18.1', '24.18.1', '24.24.0'),
        ('4.5.2', '4.5.2', '4.6.0'),
        ('ffmpeg version 9.0.2 Copyright', '9.0.2', '9.1'),
        ('ffmpeg version N-99999-g123abc Copyright', 'N-99999', 'N-100000'),
      ]) {
        expect(ImportTools.parseVersion(output), installed);
        expect(ImportTools.isNewer(installed, latest), isTrue);
        expect(ImportTools.isNewer(latest, installed), isFalse);
        expect(ImportTools.isNewer(latest, latest), isFalse);
      }
      expect(ImportTools.isNewer('9.1', '9.1.0'), isFalse);
      expect(ImportTools.isNewer('9.1', 'N-129944'), isFalse);
      expect(ImportTools.parseVersion('unknown version'), isNull);
    },
  );

  test(
    'FFmpeg для Windows использует только сборку, соответствующую latest',
    () {
      final releases = [
        {'tag_name': 'latest', 'name': 'Latest Auto-Build (2026-12-13 12:49)'},
        {
          'tag_name': 'autobuild-2026-12-13-12-49',
          'assets': [
            {'name': 'ffmpeg-N-129944-ge061d2c014-win64-gpl.zip'},
          ],
        },
      ];
      expect(ImportTools.windowsFfmpegVersion(releases), 'N-129944');
      releases.last['tag_name'] = 'autobuild-2026-12-12-12-49';
      expect(ImportTools.windowsFfmpegVersion(releases), isNull);
    },
  );

  test('Каталог FFmpeg исключает снимки разработки и другие архитектуры', () {
    const catalog = '''
<a href="/download/macos/arm64/1_N-129895-g2e35c08f41/ffmpeg.zip">
<a href="/download/macos/amd64/2_9.0/ffmpeg.zip">
<a href="/download/macos/arm64/3_9.1/ffprobe.zip">
<a href="/download/macos/arm64/3_9.1/ffmpeg.zip">
''';
    expect(
      ImportTools.macFfmpegPath(catalog, 'arm64'),
      '/download/macos/arm64/3_9.1/ffmpeg.zip',
    );
    expect(
      ImportTools.macFfmpegPath(catalog, 'amd64'),
      '/download/macos/amd64/2_9.0/ffmpeg.zip',
    );
    expect(() => ImportTools.macFfmpegPath('', 'arm64'), throwsStateError);
  });

  test('Проверка версий у источников без скачивания компонентов', () async {
    await Future.wait([
      for (final (tool, version) in [
        ('yt-dlp', '2026.12.12'),
        ('ffmpeg', '9.0.2'),
        ('node', '24.18.1'),
        ('deno', '2.3.0'),
        ('spotdl', '4.5.2'),
      ])
        () async {
          final latest = await ImportTools.latestVersion(tool, version);
          expect(latest, isNotNull, reason: tool);
        }(),
    ]);
  }, skip: !const bool.fromEnvironment('VERIFY_IMPORT_VERSIONS'));
}
