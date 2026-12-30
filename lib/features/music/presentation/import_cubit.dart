import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:path/path.dart' as p;

import '../../../core/storage.dart' show JsonStore;
import '../data/import_queue.dart';
import '../data/public_media.dart';
import '../data/music_process.dart';
import '../data/import_tools.dart';
import '../data/online_audio.dart';
import '../data/vk_session.dart';
import '../data/vk_route.dart';
import '../data/web_library.dart';
import '../data/soundcloud_audio.dart';
import '../data/source_chain.dart';
import '../data/spotify_catalog.dart';
import '../data/track_search.dart';
import '../domain/import.dart';
import '../domain/music.dart';
import '../domain/track_list.dart';
import 'music_cubit.dart';

part 'import_jobs.dart';

class ImportState {
  const ImportState({this.busy = false, this.status = '', this.error});
  final bool busy;
  final String status;
  final String? error;
}

class ImportCubit extends Cubit<ImportState> {
  ImportCubit(
    this.music,
    this.vk, {
    this.toolFinder,
    this.versionOutput = MusicProcess.versionOutput,
    this.latestVersion = ImportTools.latestVersion,
    this.spotifyPlaylistLoader = SpotifyCatalog.playlist,
    this.workerFactory = MusicProcess.new,
    this.toolInstaller = ImportTools.install,
    SoundcloudAudio? soundcloud,
  }) : soundcloud = soundcloud ?? SoundcloudAudio(),
       super(const ImportState()) {
    music.repository.online.loader = loadOnline;
  }
  final Future<List<Map<String, dynamic>>> Function(
    MusicLink,
    MusicProcess,
    int,
    void Function(String),
  )
  spotifyPlaylistLoader;
  final SoundcloudAudio soundcloud;
  final Future<String> Function(String)? toolFinder;
  Future<String> _findTool(
    String name, {
    bool force = false,
    MusicProcess? worker,
  }) async {
    worker ??= _worker;
    worker?.check();
    final result =
        await (toolFinder?.call(name) ??
            MusicProcess.executable(name, worker: worker, force: force));
    worker?.check();
    return result;
  }

  final _completedLinks = <String>{};
  ({ImportProvider provider, String link, int limit, String? youtubeBrowser})?
  lastRequest;
  bool hasImported(ImportProvider provider, String text) {
    if (provider != ImportProvider.spotify) return false;
    try {
      return _completedLinks.contains(MusicLink.parse(provider, text).url);
    } on FormatException {
      return false;
    }
  }

  final MusicProcess Function() workerFactory;
  final Future<void> Function(
    String,
    MusicProcess,
    Directory,
    void Function(String),
  )
  toolInstaller;

  final String? Function(String, String) versionOutput;
  final Future<String?> Function(String, String) latestVersion;
  final _versionChecks = <String, ({DateTime time, Future<String?> result})>{};

  Future<String?> checkUpdate(
    String tool,
    String installed, {
    bool force = false,
  }) {
    final key = '$tool:$installed';
    final cached = _versionChecks[key];
    final now = DateTime.now();
    if (!force &&
        cached != null &&
        now.difference(cached.time) < const Duration(hours: 6)) {
      return cached.result;
    }
    Future<String?> lookup() async {
      try {
        return await latestVersion(tool, installed);
      } catch (_) {
        // Без сети локальные инструменты остаются доступными для импорта.
        return null;
      }
    }

    final result = lookup();
    _versionChecks[key] = (time: now, result: result);
    result.then((value) {
      if (value == null && identical(_versionChecks[key]?.result, result)) {
        _versionChecks.remove(key);
      }
    });
    return result;
  }

  Future<Map<String, bool>> checkTools({
    ImportProvider? provider,
    List<String>? requiredTools,
    bool spotifyPlaylist = false,
    bool force = false,
    void Function(String tool, String version)? onVersion,
  }) async {
    Future<bool> available(String name) async {
      try {
        final path = await _findTool(name, force: force);
        final version = ImportTools.parseVersion(
          versionOutput(name, path) ?? '',
        );
        if (version != null) onVersion?.call(name, version);
        return true;
      } on ImportCancelled {
        rethrow;
      } catch (_) {
        return false;
      }
    }

    final found = {
      'ffmpeg': false,
      'yt-dlp': false,
      'javascript': false,
      'spotdl': false,
    };
    final needed =
        requiredTools ??
        (provider == null
            ? ['ffmpeg', 'yt-dlp', 'javascript', if (!spotifyPlaylist) 'spotdl']
            : requiredImportTools(provider, spotifyPlaylist: spotifyPlaylist));
    for (final name in needed) {
      found[name] = name == 'javascript'
          ? await available('deno') || await available('node')
          : await available(name);
    }
    return found;
  }

  Future<void> updateTool(String tool, String target) => _run((
    worker,
    root,
  ) async {
    if (!const {'yt-dlp', 'deno', 'ffmpeg', 'spotdl'}.contains(tool)) {
      throw StateError('Этот компонент обновляется отдельно');
    }
    Future<String?> current() async {
      final path = await _findTool(tool, force: true);
      return ImportTools.parseVersion(versionOutput(tool, path) ?? '');
    }

    final installed = await current();
    if (installed == null) {
      throw StateError('Не удалось определить версию $tool');
    }
    if (!ImportTools.isNewer(installed, target)) return '$tool уже обновлён.';
    await toolInstaller(tool, worker, root, _status);
    final version = await current();
    if (version == null || !ImportTools.isNewer(installed, version)) {
      throw StateError(
        'Не удалось подтвердить обновление $tool. Проверьте версию снова.',
      );
    }
    return '$tool обновлён до версии $version.';
  });

  Future<void> installTools(
    ImportProvider provider, {
    bool spotifyPlaylist = false,
    List<String>? requiredTools,
  }) => _run((worker, root) async {
    final needed =
        requiredTools ??
        requiredImportTools(provider, spotifyPlaylist: spotifyPlaylist);
    final tools = await checkTools(
      provider: provider,
      requiredTools: needed,
      spotifyPlaylist: spotifyPlaylist,
    );
    final errors = <String, String>{};
    for (final name in needed) {
      worker.check();
      if (tools[name]!) continue;
      try {
        await toolInstaller(name, worker, root, _status);
      } on ImportCancelled {
        rethrow;
      } catch (error) {
        worker.check();
        errors[name] = error is StateError ? error.message : '$error';
      }
    }
    final checked = await checkTools(
      provider: provider,
      requiredTools: needed,
      spotifyPlaylist: spotifyPlaylist,
    );
    final missing = needed.where((name) => !checked[name]!).toList();
    if (missing.isNotEmpty) {
      throw StateError(
        'Не удалось подготовить компоненты:\n'
        '${missing.map((name) => '$name: ${errors[name] ?? 'не проходит проверку запуска'}').join('\n')}\n'
        'Готовые компоненты сохранены. Повторите загрузку недостающих.',
      );
    }
    return 'Компоненты установлены. Можно импортировать музыку.';
  });
  final MusicCubit music;
  final VkSession vk;
  MusicProcess? _worker;
  Future<void>? _task;

  Future<void> startQueue(JsonStore store) async {
    try {
      await queue.restore(store);
      if (isClosed) return;
      if (queue.pending.isNotEmpty) {
        emit(
          ImportState(
            status:
                'Незавершённые задания: ${queue.pending.length}. Откройте импорт, чтобы продолжить.',
          ),
        );
      }
      _poll = Timer.periodic(
        const Duration(minutes: 5),
        (_) => refreshSubscriptions(),
      );
    } catch (_) {
      if (!isClosed) {
        emit(
          const ImportState(
            error: 'Не удалось прочитать очередь импорта. Файл сохранён без изменений.',
          ),
        );
      }
    }
  }

  final queue = ImportQueue();
  Timer? _poll;
  String _prefix = '';
  void _status(String text) {
    if (!isClosed) emit(ImportState(busy: true, status: _prefix + text));
  }

  void _restoreResult(ImportState previous) => emit(previous);

  void clearResult() {
    if (!state.busy) emit(const ImportState());
  }

  Future<void> cancel() async {
    _worker?.cancel();
    await vk.cancel();
  }

  Future<void> login() async {
    try {
      await vk.open();
    } catch (error) {
      if (!isClosed) emit(ImportState(error: '$error'));
    }
  }

  /// Выход вместе с синхронизацией VK, если она подключена.
  Future<void> Function()? vkSignOut;

  Future<void> forget() async {
    if (state.busy) return;
    try {
      await (vkSignOut ?? vk.forget)();
      if (!isClosed) emit(const ImportState(status: 'Вход VK удалён'));
    } catch (_) {
      if (!isClosed) {
        emit(const ImportState(error: 'Не удалось удалить вход VK'));
      }
    }
  }

  Future<void> _run(
    Future<String> Function(MusicProcess, Directory) action, {
    bool lockLibrary = true,
  }) async {
    if (state.busy || music.state.importing) return;
    final worker = workerFactory();
    _worker = worker;
    worker.progress = _status;
    if (lockLibrary) music.setImporting(true);
    _status('Подготовка…');
    final task = () async {
      Directory? directory;
      try {
        directory = await Directory.systemTemp.createTemp('walone-import-');
        final message = await action(worker, directory);
        worker.check();
        if (!isClosed) emit(ImportState(status: message));
      } catch (error) {
        if (!isClosed) {
          emit(
            ImportState(
              error: switch (error) {
                StateError() => error.message.toString(),
                FormatException() => error.message,
                _ => '$error',
              },
            ),
          );
        }
      } finally {
        _worker = null;
        if (lockLibrary) music.setImporting(false);
        try {
          await directory?.delete(recursive: true);
        } catch (_) {
          /* Неудачная очистка временных файлов не меняет медиатеку. */
        }
      }
    }();
    _task = task;
    await task;
    _task = null;
  }

  Future<void> files(
    List<String> paths, {
    Future<String?> Function(String, List<String>)? chooseArtist,
  }) {
    if (state.busy) return Future.value();
    _chooseArtist = chooseArtist;
    _artistChoices.clear();
    final destination = music.repository.library.selectedID;
    return _run((worker, directory) async {
      if (destination == null) throw StateError('Сначала создайте плейлист');
      var added = 0;
      final errors = <String>[];
      for (var i = 0; i < paths.length; i++) {
        worker.check();
        _status('Файл ${i + 1} из ${paths.length}');
        MusicTrack? track;
        try {
          final details = trackDetails({
            'title': p.basenameWithoutExtension(paths[i]),
          });
          track = await music.repository.prepareFile(
            paths[i],
            title: details.title,
            artists: await _artists(details.artists),
          );
          worker.check();
          await music.accept([track], playlistID: destination);
          added++;
        } on ImportCancelled {
          rethrow;
        } catch (error) {
          if (track != null) await music.repository.discard([track]);
          worker.check();
          errors.add('${p.basename(paths[i])}: $error');
        }
      }
      return 'Обработано: $added. Пропущено: ${errors.length}.${errors.isEmpty ? '' : '\n${errors.take(20).join('\n')}'}';
    });
  }

  Future<void> exportArchive(String path) => _run((worker, _) async {
    _status('Экспорт медиатеки…');
    await music.exportArchive(path, check: worker.check);
    return 'Медиатека экспортирована: $path';
  });

  Future<void> importArchive(
    String path, {
    Future<String?> Function(String, List<String>)? chooseArtist,
  }) {
    if (state.busy) return Future.value();
    _chooseArtist = chooseArtist;
    _artistChoices.clear();
    return _run((worker, _) async {
      _status('Проверка и импорт архива…');
      await music.importArchive(
        path,
        check: worker.check,
        resolveArtist: _artist,
      );
      return 'Медиатека импортирована. Плейлисты добавлены.';
    });
  }

  Future<List<String>> _arguments(
    ImportProvider provider,
    String? browser, {
    MusicProcess? worker,
  }) async {
    if (browser != null && !youtubeBrowsers.containsKey(browser)) {
      throw const FormatException('Выберите браузер из списка');
    }
    final args = [
      if (browser != null && provider == ImportProvider.youtube) ...[
        '--cookies-from-browser',
        browser,
        // Диагностика сессии разбирается только в памяти MusicProcess.
        '--verbose',
      ],
      if (provider == ImportProvider.soundcloud ||
          provider == ImportProvider.spotify) ...[
        '--impersonate',
        'chrome',
      ],
      '--ignore-config',
      '--no-plugin-dirs',
      '--no-remote-components',
      if (provider == ImportProvider.soundcloud ||
          provider == ImportProvider.spotify)
        '--no-warnings',
      '--no-progress',
      if (provider == ImportProvider.soundcloud ||
          provider == ImportProvider.spotify) ...[
        '--cache-dir',
        p.join(music.repository.directory.parent.path, 'ImportCache'),
      ] else
        '--no-cache-dir',
      '--socket-timeout',
      '30',
      '--retries',
      '2',
      '--fragment-retries',
      '2',
      '--encoding',
      'utf-8',
    ];
    var runtimeFound = false;
    for (final name in [
      if (provider == ImportProvider.youtube) ...['deno', 'node'],
    ]) {
      try {
        args.addAll([
          '--js-runtimes',
          '$name:${await _findTool(name, worker: worker)}',
        ]);
        runtimeFound = true;
        break;
      } on ImportCancelled {
        rethrow;
      } catch (_) {
        /* Другой runtime может быть установлен. */
      }
    }
    if (provider == ImportProvider.youtube && !runtimeFound) {
      throw StateError(
        'Для YouTube нужен JavaScript runtime. Скачайте Deno в окне импорта.',
      );
    }
    return args;
  }

  Future<T> _soundcloudRetry<T>(
    MusicProcess worker,
    Future<T> Function() operation, {
    bool quiet = false,
  }) async {
    for (var attempt = 0; ; attempt++) {
      worker.check();
      try {
        return await operation();
      } catch (error) {
        if ((error is! ImportTemporaryFailure && error is! TimeoutException) ||
            attempt >= 2) {
          rethrow;
        }
        if (!quiet) {
          _status('SoundCloud: временная ошибка. Повтор ${attempt + 1} из 2…');
        }
        await worker.wait(Duration(seconds: 1 << attempt));
      }
    }
  }

  Future<Map<String, dynamic>> _metadata(
    String link,
    MusicProcess worker,
    Directory root,
    String tool,
    List<String> args, {
    bool flat = false,
    int limit = 500,
  }) async {
    final text = await worker.run(
      tool,
      [
        ...args,
        // Не даём недоступному служебному JS занять весь срок метаданных.
        '--socket-timeout',
        '5',
        '--retries',
        '0',
        if (flat) ...[
          '--flat-playlist',
          if (limit > 0) ...['--playlist-end', '$limit'],
        ] else
          '--no-playlist',
        '--dump-single-json',
        '--skip-download',
        '--',
        link,
      ],
      root,
      capture: true,
      timeout: const Duration(minutes: 2),
    );
    try {
      return jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      throw const FormatException(
        'Сервис вернул неподдерживаемые данные. Обновите yt-dlp.',
      );
    }
  }

  double _duration(Map<String, dynamic> row) {
    final duration = (row['duration'] as num?)?.toDouble();
    if (row['is_live'] == true ||
        duration == null ||
        !duration.isFinite ||
        duration <= 0 ||
        duration > 86400) {
      throw const FormatException(
        'Поддерживаются завершённые записи до 24 часов',
      );
    }
    return duration;
  }

  Future<String> _download(
    Map<String, dynamic> metadata,
    MusicProcess worker,
    Directory root,
    String tool,
    List<String> args, {
    bool soundcloud = false,
    bool web = false,
  }) async {
    // Используем уже полученные форматы: повторный запрос может истечь/зависнуть.
    final info = File(p.join(root.path, 'source.info.json'));
    await info.writeAsString(jsonEncode(metadata));
    worker.check();
    await worker.run(tool, [
      ...args,
      '--progress',
      '--newline',
      '--progress-template',
      'download:walone|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.eta)s',
      '--load-info-json',
      info.path,
      '--no-playlist',
      '--downloader',
      'native',
      if (soundcloud) ...[
        '--concurrent-fragments',
        '4',
        '--abort-on-unavailable-fragments',
      ],
      '--fixup',
      'never',
      '--max-filesize',
      '2G',
      '-f',
      web
          ? 'bestaudio[protocol=https]/best[protocol=https][acodec!=none]/best[protocol=m3u8_native][acodec!=none]'
          : soundcloud
          ? 'bestaudio[format_id!*=preview]'
          : 'bestaudio[ext=m4a]/bestaudio',
      '-o',
      'source.%(ext)s',
    ], root);
    final files = await root
        .list()
        .where(
          (entry) =>
              entry is File &&
              p.basenameWithoutExtension(entry.path) == 'source' &&
              [
                '.m4a',
                '.mp3',
                '.webm',
                '.opus',
                '.mp4',
                '.ogg',
                '.wav',
                '.flac',
                '.aac',
                '.aiff',
              ].contains(p.extension(entry.path)),
        )
        .toList();
    if (files.length != 1) throw StateError('Полный аудиофайл не получен');
    return files.single.path;
  }

  Future<String> _render(
    String input,
    AudioSection section,
    Directory root,
    MusicProcess worker,
    String ffmpeg,
    int index, {
    int? vkProxyPort,
    bool copy = false,
  }) async {
    final remote = vkProxyPort != null;
    final path = p.join(root.path, 'part$index.m4a');
    await worker.run(
      ffmpeg,
      [
        '-nostdin',
        '-v',
        'error',
        '-n',
        '-protocol_whitelist',
        remote ? 'https,tls,tcp,crypto,httpproxy' : 'file,crypto',
        if (remote) ...[
          '-http_proxy',
          'http://127.0.0.1:$vkProxyPort',
          '-tls_verify',
          '1',
          '-rw_timeout',
          '30000000',
          if (!Platform.isWindows &&
              await File('/etc/ssl/cert.pem').exists()) ...[
            '-ca_file',
            '/etc/ssl/cert.pem',
          ],
        ],
        if (!remote) ...['-ss', '${section.start}'],
        '-i',
        input,
        '-t',
        '${section.end - section.start}',
        '-map',
        '0:a:0',
        '-vn',
        '-map_metadata',
        '-1',
        '-map_chapters',
        '-1',
        '-c:a',
        if (copy) 'copy' else ...['aac', '-b:a', '192k'],
        '-metadata',
        'title=${section.title}',
        '-fflags',
        '+bitexact',
        '-flags:a',
        '+bitexact',
        '-fs',
        remote ? '268435456' : '2147483648',
        path,
      ],
      root,
      timeout: remote ? const Duration(minutes: 3) : const Duration(hours: 1),
    );
    if (await File(path).length() >=
        (remote ? 268435456 : 2147483648) - 65536) {
      throw StateError('Аудио превышает лимит размера');
    }
    return path;
  }

  Future<MusicTrack> _prepared(
    String path,
    AudioSection section,
    String sourceID, {
    List<String> artists = const [],
  }) async {
    final track = await music.repository.prepareFile(
      path,
      title: section.title,
      sourceID: sourceID,
      artists: await _artists(artists),
    );
    if ((track.duration - (section.end - section.start)).abs() >
        max(0.5, (section.end - section.start) * 0.02)) {
      await music.repository.discard([track]);
      throw ImportTemporaryFailure(
        'Получен неполный фрагмент. Исходная запись сохранена.',
      );
    }
    return track;
  }

  Future<void> split(MusicTrack track, String playlistID, String text) => _run((
    worker,
    root,
  ) async {
    final sections = AudioSection.parse(text, track.duration);
    final ffmpeg = await _findTool('ffmpeg');
    final prepared = <MusicTrack>[];
    try {
      for (var i = 0; i < sections.length; i++) {
        worker.check();
        _status('Нарезка: ${i + 1} из ${sections.length}');
        final output = await _render(
          music.repository.pathFor(track),
          sections[i],
          root,
          worker,
          ffmpeg,
          i,
        );
        prepared.add(
          await _prepared(
            output,
            sections[i],
            'split:${track.id}:${sections[i].start}:${sections[i].end}',
            artists: track.artists,
          ),
        );
      }
      worker.check();
      await music.accept(prepared, playlistID: playlistID, replacing: track.id);
      return 'Нарезка сохранена: ${sections.length} треков';
    } finally {
      await music.repository.discard(prepared);
    }
  });

  Future<String?> Function(String, List<String>)? _chooseArtist;
  final _artistChoices = <String, String>{};
  Future<List<String>> _artists(List<String> names) async =>
      cleanArtistNames([for (final name in names) await _artist(name)]);

  Future<String> _artist(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return '';
    if (_artistChoices.containsKey(clean)) return _artistChoices[clean]!;
    final saved = {
      ...music.repository.library.artists,
      ..._artistChoices.values,
    };
    if (saved.contains(clean)) return _artistChoices[clean] = clean;
    final matches = saved
        .where((a) => a.toLowerCase() == clean.toLowerCase())
        .toList();
    if (matches.isEmpty) return _artistChoices[clean] = clean;
    if (_chooseArtist == null) {
      throw StateError('Выберите исполнителя для «$clean» в окне импорта');
    }
    final choice = await _chooseArtist!(clean, matches);
    _worker?.check();
    if (choice == null) throw ImportCancelled();
    if (choice != clean && !matches.contains(choice)) {
      throw StateError('Неизвестный исполнитель');
    }
    return _artistChoices[clean] = choice;
  }

  Future<void> remote(
    ImportProvider provider,
    String text, {
    int limit = 500,
    bool online = false,
    String? youtubeBrowser,
    Future<String?> Function(String, List<String>)? chooseArtist,
  }) {
    if (state.busy || hasImported(provider, text)) return Future.value();
    if (limit < 0 || limit > 100000) {
      emit(const ImportState(error: 'Лимит должен быть от 0 до 100000'));
      return Future.value();
    }
    lastRequest = (
      provider: provider,
      link: text,
      limit: limit,
      youtubeBrowser: youtubeBrowser,
    );
    _chooseArtist = chooseArtist;
    _artistChoices.clear();
    final destination = music.repository.library.selectedID;
    return _run((worker, root) async {
      await music.configure(importLimit: limit);
      return _importLink(
        provider,
        text,
        worker,
        root,
        destination,
        limit,
        online,
        youtubeBrowser,
      );
    });
  }

  Future<String> _importLink(
    ImportProvider provider,
    String text,
    MusicProcess worker,
    Directory root,
    String? destination,
    int limit,
    bool online,
    String? youtubeBrowser, {
    String? playlistKey,
    Set<String>? seen,
    bool background = false,
  }) async {
    if (provider == ImportProvider.web) {
      return _web(mediaUri(text), worker, root, destination);
    }
    if (provider == ImportProvider.vk) {
      try {
        final link = MusicLink.parse(provider, text);
        return await _vk(link, destination, worker, root, limit);
      } finally {
        vk.release();
      }
    }
    final link = MusicLink.parse(provider, text);
    if (provider == ImportProvider.spotify &&
        online &&
        link.url.contains('/playlist/')) {
      // Список без файлов читается сам: так импорт работает и на телефоне.
      return _spotify(
        link,
        destination,
        worker,
        root,
        '',
        const [],
        '',
        limit,
        true,
      );
    }
    final ffmpeg = await _findTool('ffmpeg');
    var tool = await _findTool('yt-dlp');
    if (toolFinder == null &&
        Platform.isMacOS &&
        provider != ImportProvider.youtube &&
        MusicProcess.hasSlowStartup(tool, 'yt-dlp') &&
        !await Directory(p.join(p.dirname(tool), '_internal')).exists()) {
      _status('Устанавливаем быструю runtime-сборку yt-dlp…');
      try {
        await toolInstaller('yt-dlp', worker, root, _status);
        tool = await _findTool('yt-dlp', force: true);
      } on ImportCancelled {
        rethrow;
      } catch (_) {
        worker.check();
        _status('Быстрая сборка недоступна. Используем установленный yt-dlp…');
      }
    }
    final args = await _arguments(provider, youtubeBrowser);
    if (provider == ImportProvider.spotify) {
      final message = await _spotify(
        link,
        destination,
        worker,
        root,
        tool,
        args,
        ffmpeg,
        limit,
        online,
      );
      worker.check();
      return message;
    }
    _status('Получаем список и разметку…');
    Future<Map<String, dynamic>> loadMetadata() => _metadata(
      link.url,
      worker,
      root,
      tool,
      args,
      flat: link.playlist,
      limit: limit,
    );
    final metadata = provider == ImportProvider.soundcloud
        ? await _soundcloudRetry(worker, loadMetadata)
        : await loadMetadata();
    if (provider == ImportProvider.youtube && !link.playlist) {
      if (metadata['id'] != link.id) {
        throw StateError('YouTube вернул другую запись');
      }
      final duration = _duration(metadata);
      final title = metadata['title'] as String;
      var sections = <AudioSection>[];
      var warning = '';
      try {
        final chapters = metadata['chapters'] as List<dynamic>?;
        sections = chapters != null && chapters.isNotEmpty
            ? AudioSection.fromMarks(
                chapters.map((r) {
                  final row = r as Map<String, dynamic>;
                  return (
                    (row['start_time'] as num).toDouble(),
                    row['title'] as String? ?? 'Трек',
                  );
                }).toList(),
                duration,
              )
            : AudioSection.parse(
                metadata['description'] as String? ?? '',
                duration,
                strict: false,
              );
      } catch (_) {
        warning = 'Разметка некорректна. Запись сохранена целиком.';
      }
      if (sections.isEmpty) {
        sections = [AudioSection(0, duration, title)];
        if (warning.isEmpty) {
          warning = 'Разметки нет. Запись можно разделить вручную.';
        }
      }
      if (limit > 0) sections = sections.take(limit).toList();
      String? input;
      final prepared = <MusicTrack>[];
      try {
        for (var i = 0; i < sections.length; i++) {
          worker.check();
          _status('Подготовка: ${i + 1} из ${sections.length}');
          final section = sections[i];
          final details = trackDetails({'title': section.title});
          final artists = details.artists.isEmpty
              ? metadataArtistNames(metadata)
              : details.artists;
          final resolvedSection = AudioSection(
            section.start,
            section.end,
            details.title,
          );
          final sourceID = 'youtube:${link.id}:${section.start}:${section.end}';
          final existing = await _savedTrack(sourceID);
          if (existing != null) {
            prepared.add(
              existing.artists.isEmpty &&
                      existing.title == section.title &&
                      artists.isNotEmpty
                  ? existing.copyWith(
                      title: details.title,
                      artists: await _artists(artists),
                    )
                  : existing,
            );
            continue;
          }
          if (input == null) {
            _status('Загружаем аудио YouTube…');
            input = await _download(metadata, worker, root, tool, args);
            _status('Подготовка: ${i + 1} из ${sections.length}');
          }
          prepared.add(
            await _prepared(
              await _render(input, resolvedSection, root, worker, ffmpeg, i),
              resolvedSection,
              sourceID,
              artists: artists,
            ),
          );
        }
        worker.check();
        await music.accept(
          prepared,
          repairMissingArtists: true,
          importPlaylistID: playlistKey,
          newPlaylistName: title.trim().substring(
            0,
            min(80, title.trim().length),
          ),
        );
      } finally {
        await music.repository.discard(prepared);
      }
      return 'Плейлист создан: ${sections.length} треков. $warning';
    }
    final entries = link.playlist
        ? metadata['entries'] as List<dynamic>?
        : [metadata];
    if (entries == null || entries.isEmpty) {
      throw StateError('Плейлист пуст или недоступен');
    }
    return _onlineEntries(
      link,
      limit == 0 ? entries : entries.take(limit).toList(),
      metadata['title'] as String? ?? provider.name,
      destination,
      worker,
      root,
      tool,
      args,
      ffmpeg,
      playlistKey: playlistKey,
      seen: seen,
      background: background,
    );
  }

  /// Ранее импортированный трек. Запись без файла не подходит: после частичного
  /// восстановления аудио нужно загрузить заново.
  Future<MusicTrack?> _savedTrack(String sourceID) async {
    for (final track in music.repository.library.tracks) {
      if (track.sourceIDs.contains(sourceID) &&
          await File(music.repository.pathFor(track)).exists()) {
        return track;
      }
    }
    return null;
  }

  /// Общая проверка записи перед загрузкой: та самая, полная и нужная песня.
  double _checkedDuration(
    Map<String, dynamic> track,
    String id, {
    required bool youtube,
    Map<String, dynamic>? song,
  }) {
    if ('${track['id']}' != id) {
      throw StateError(
        '${youtube ? 'YouTube' : 'SoundCloud'} вернул другой трек',
      );
    }
    if (!youtube && soundcloudPreviewOnly(track)) {
      throw StateError(
        'SoundCloud отдаёт только превью. Для импорта нужна ссылка на полную запись.',
      );
    }
    final duration = _duration(track);
    if (song != null && !spotifyMatch(song, track)) {
      throw StateError(
        'Название, исполнитель, версия или длительность найденной записи не совпадают',
      );
    }
    return duration;
  }

  Future<String> _onlineEntries(
    MusicLink link,
    List<dynamic> entries,
    String name,
    String? destination,
    MusicProcess worker,
    Directory root,
    String tool,
    List<String> args,
    String ffmpeg, {
    String? playlistKey,
    Set<String>? seen,
    bool background = false,
  }) async {
    String? playlistID = link.playlist ? null : destination;
    final label = link.provider == ImportProvider.youtube
        ? 'YouTube'
        : link.provider == ImportProvider.spotify
        ? 'Spotify'
        : 'SoundCloud';
    var added = 0, skipped = 0, known = 0;
    Object? lastError;
    for (var i = 0; i < entries.length; i++) {
      worker.check();
      if (link.provider != ImportProvider.spotify) {
        _status('$label: ${i + 1} из ${entries.length}');
      }
      final row = entries[i];
      final youtube = link.provider == ImportProvider.youtube;
      if (row is! Map<String, dynamic> ||
          !(youtube ? RegExp(r'^[A-Za-z0-9_-]{11}$') : RegExp(r'^\d+$'))
              .hasMatch('${row['id']}')) {
        skipped++;
        continue;
      }
      final id = '${row['id']}';
      if (background &&
          !music.repository.library.isSavedPlaylist(playlistKey)) {
        return '';
      }
      if (seen?.contains(id) == true) {
        known++;
        continue;
      }
      final sourceID = row['spotifyID'] is String
          ? 'spotify:${row['spotifyID']}'
          : '${youtube ? 'youtube' : 'soundcloud'}:$id';
      MusicTrack? prepared;
      try {
        prepared = await _savedTrack(sourceID);
        if (background &&
            prepared != null &&
            music.repository.library
                    .playlist(playlistKey)
                    ?.trackIDs
                    .contains(prepared.id) ==
                true) {
          seen?.add(id);
          known++;
          continue;
        }
        if (prepared == null) {
          var useInitialMetadata =
              !link.playlist && row['spotifyID'] is! String;
          Future<MusicTrack> prepare() async {
            final folder = await root.createTemp('track-');
            try {
              final url = youtube
                  ? 'https://www.youtube.com/watch?v=$id'
                  : 'https://api.soundcloud.com/tracks/$id';
              final cached = useInitialMetadata;
              useInitialMetadata = false;
              final track = cached
                  ? row
                  : await _metadata(url, worker, folder, tool, args);
              final duration = _checkedDuration(
                track,
                id,
                youtube: youtube,
                song: row['spotifyID'] is String
                    ? {
                        'name': row['spotifyTitle'],
                        'artists': row['spotifyArtists'],
                        'duration': row['spotifyDuration'],
                      }
                    : null,
              );
              final details = trackDetails(track);
              final artists =
                  details.artists.isEmpty &&
                      link.provider == ImportProvider.soundcloud &&
                      link.url.endsWith('/tracks')
                  ? splitArtistNames(track['uploader'] as String? ?? '')
                  : details.artists;
              final section = AudioSection(
                0,
                duration,
                row['spotifyTitle'] as String? ?? details.title,
              );
              final input = await _download(
                track,
                worker,
                folder,
                tool,
                args,
                soundcloud: !youtube,
              );
              return await _prepared(
                await _render(input, section, folder, worker, ffmpeg, 0),
                section,
                sourceID,
                artists: row['spotifyArtists'] is List
                    ? (row['spotifyArtists'] as List).cast<String>()
                    : artists,
              );
            } finally {
              await folder.delete(recursive: true);
            }
          }

          prepared = youtube
              ? await prepare()
              : await _soundcloudRetry<MusicTrack>(worker, prepare);
        }
      } on ImportCancelled {
        rethrow;
      } on YoutubeAccessRequired {
        rethrow;
      } on ImportRateLimited {
        rethrow;
      } catch (error) {
        worker.check();
        lastError = error;
        skipped++;
        continue;
      }
      try {
        worker.check();
        await music.accept(
          [prepared],
          playlistID: background ? playlistKey : playlistID,
          importPlaylistID: playlistKey,
          background: background,
          newPlaylistName: name.trim().isEmpty
              ? label
              : name.trim().substring(0, min(80, name.trim().length)),
        );
        seen?.add(id);
        playlistID ??= playlistKey ?? music.repository.library.selectedID;
        added++;
      } finally {
        await music.repository.discard([prepared]);
      }
    }
    if (added == 0 && (known == 0 || lastError != null)) {
      throw lastError ?? StateError('$label не вернул доступные полные записи');
    }
    return '$label: добавлено $added, пропущено $skipped.';
  }

  /// Онлайн-треки, на которые рассчитывает каждый сервис: ID трека
  /// и ключ той же песни в этом сервисе.
  final claims = <String, Map<String, String> Function()>{};

  /// Ищет в медиатеке песню сервиса [source]: по ключу, затем по данным.
  /// Копии внутри одной партии находятся по [batch], куда её складывают.
  Future<MusicTrack? Function(Map<String, dynamic>)> songFinder(
    String source, {
    List<MusicTrack> batch = const [],
  }) async {
    final known = <String, MusicTrack>{};
    for (final track in music.repository.library.tracks) {
      if (track.sourceIDs.isEmpty) continue;
      if (track.online ||
          await File(music.repository.pathFor(track)).exists()) {
        for (final source in track.sourceIDs) {
          known[source] = track;
        }
      }
    }
    // Одна запись не должна занимать две строки медиатеки, даже с припиской.
    final titles = <String, List<MusicTrack>>{};
    void index(MusicTrack track) => titles
        .putIfAbsent(recordingTitle(track.title, track.artists), () => [])
        .add(track);
    known.values.toSet().forEach(index);
    var indexed = 0;
    // Копия должна совпасть со всеми, кто уже слился с тем же треком: песня
    // без пометки подходит и к «from A», и к «from B».
    // Прежние импорты тоже считаются, поэтому партии ничего не меняют.
    final merged = <String, Map<String, Recording>>{};
    MusicTrack? same(String key, Map<String, dynamic> song) {
      final recording = _recording(song);
      final found = titles[recordingTitle(recording.title, recording.artists)]
          ?.where(
            (t) =>
                sameRecording(
                  recordingOf(t),
                  recording,
                  sameService: t.sourceIDs.any(
                    (key) => key.contains('$source:'),
                  ),
                ) &&
                {
                  ...music.repository.copies.of(t.id),
                  ...?merged[t.id],
                }.entries.every(
                  (copy) =>
                      copy.key == key ||
                      sameRecording(
                        copy.value,
                        recording,
                        sameService: copy.key.startsWith('$source:'),
                      ),
                ),
          )
          .firstOrNull;
      if (found != null) (merged[found.id] ??= {})[key] = recording;
      return found;
    }

    return (Map<String, dynamic> song) {
      while (indexed < batch.length) {
        index(batch[indexed++]);
      }
      final key = '$source:${song['song_id']}';
      // Уже скачанный файл лучше онлайн-копии той же записи.
      return known[key] ?? known['online:$key'] ?? same(key, song);
    };
  }

  static Recording _recording(Map<String, dynamic> song) => (
    title: '${song['name']}',
    artists: metadataArtistNames(song),
    duration: (song['duration'] as num).toDouble(),
  );

  /// Запоминает песни сервиса [source], которые [find] узнал в чужом треке.
  Future<void> rememberCopies(
    String source,
    Iterable<Map<String, dynamic>> songs,
    MusicTrack? Function(Map<String, dynamic>) find,
  ) {
    final copies = <String, Map<String, Recording>>{};
    for (final song in songs) {
      final key = '$source:${song['song_id']}';
      if (find(song) case final track?
          when !track.sourceIDs.contains(key) &&
              !track.sourceIDs.contains('online:$key')) {
        (copies[track.id] ??= {})[key] = _recording(song);
      }
    }
    return music.repository.copies.add(copies);
  }

  /// Возвращает число новых для медиатеки треков.
  Future<int> _addOnline(
    List<Map<String, dynamic>> songs, {
    required String name,
    String source = 'spotify',
    String? playlistID,
    String? importPlaylistID,
    bool onTop = false,
    bool background = false,
    void Function()? check,
  }) async {
    final tracks = <MusicTrack>[];
    final find = await songFinder(source, batch: tracks);
    for (final song in songs) {
      _worker?.check();
      tracks.add(
        find(song) ??
            MusicTrack.online(
              key: '$source:${song['song_id']}',
              title: song['name'] as String,
              artists: await _artists(metadataArtistNames(song)),
              duration: (song['duration'] as num).toDouble(),
            ),
      );
    }
    final before = music.repository.library.tracks.map((t) => t.id).toSet();
    check?.call();
    await music.accept(
      tracks,
      playlistID: playlistID,
      importPlaylistID: importPlaylistID,
      newPlaylistName: String.fromCharCodes(name.trim().runes.take(80)),
      onTop: onTop,
      background: background,
    );
    await rememberCopies(source, songs, find);
    return tracks.map((t) => t.id).toSet().difference(before).length;
  }

  String _trackListID(String name) {
    final id = 'online:csv:${sha256.convert(utf8.encode(name))}';
    final library = music.repository.library;
    if (library.isSavedPlaylist(id)) return id;
    // Первые сборки записывали в ID само имя, а не его хеш.
    return library.playlists
            .where((p) => p.id.startsWith('online:csv:') && p.name == name)
            .firstOrNull
            ?.id ??
        id;
  }

  /// Плейлист Walone для списка сервиса: сначала уже импортированный
  /// из CSV (Spotify) или по ссылке (VK).
  String syncPlaylistID(String service, String name, String id) {
    if (service == 'VK') return 'vk:playlist:$id';
    final saved = _trackListID(name);
    return music.repository.library.isSavedPlaylist(saved)
        ? saved
        : 'online:$id';
  }

  /// Добавляет треки синхронизации и возвращает число новых в медиатеке.
  /// [check] прерывает работу, пока медиатека ещё не изменилась.
  Future<int> addSynced(
    List<Map<String, dynamic>> songs, {
    required String service,
    required String playlistID,
    required String name,
    required bool onTop,
    required void Function() check,
  }) async {
    // Ждём импорт пользователя, выбор файлов и обновление другого сервиса.
    while (_task != null || music.state.importing) {
      await (_task ?? music.stream.firstWhere((s) => !s.importing));
    }
    check();
    final before = state;
    int? added;
    await _run((_, _) async {
      _status('Обновляем плейлисты $service…');
      // В фоне спросить некого: берём написание, которое уже есть.
      _chooseArtist = (_, matches) async => matches.first;
      _artistChoices.clear();
      added = await _addOnline(
        songs,
        name: name,
        source: service.toLowerCase(),
        importPlaylistID: playlistID,
        onTop: onTop,
        background: true,
        check: check,
      );
      return '';
    });
    final error = state.error;
    // Итог прошлого импорта остаётся на экране.
    if (!isClosed) emit(before);
    if (added case final count?) return count;
    throw StateError(
      error ?? 'Идёт другой импорт. Обновите $service после него.',
    );
  }

  /// Онлайн-треки из CSV: личные плейлисты и «Любимые треки» Spotify
  /// недоступны по ссылке, но выгружаются через Exportify.
  Future<void> importTrackList(
    String path, {
    Future<String?> Function(String, List<String>)? chooseArtist,
  }) {
    if (state.busy) return Future.value();
    _chooseArtist = chooseArtist;
    _artistChoices.clear();
    return _run((worker, _) async {
      _status('Читаем список треков…');
      final file = File(path);
      if (await file.length() > 16 * 1024 * 1024) {
        throw const FormatException('CSV больше 16 МиБ');
      }
      final list = parseTrackList(
        await file.readAsString(),
        p.basenameWithoutExtension(path),
      );
      var added = 0;
      for (final MapEntry(key: name, value: songs) in list.playlists.entries) {
        added += await _addOnline(
          songs,
          name: name,
          importPlaylistID: _trackListID(name),
        );
      }
      return 'Новых онлайн-треков: $added. Плейлистов: ${list.playlists.length}. Пропущено: ${list.skipped}.';
    });
  }

  Future<List<Map<String, dynamic>>> _candidates(
    Map<String, dynamic> song,
    MusicProcess worker,
    Directory root,
    String tool,
    List<String> args, {
    bool youtube = false,
  }) async {
    Future<Map<String, dynamic>> search() => _metadata(
      '${youtube ? 'ytsearch10' : 'scsearch15'}:${songQuery(song)}',
      worker,
      root,
      tool,
      args,
      flat: true,
      limit: 15,
    );
    final result = youtube
        ? await search()
        : await _soundcloudRetry(worker, search);
    final id = RegExp(youtube ? r'^[A-Za-z0-9_-]{11}$' : r'^\d+$');
    return rankedSpotifyMatches(
      song,
      (result['entries'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .where((row) => id.hasMatch('${row['id']}')),
    );
  }

  /// Сохраняет онлайн-треки файлами: они остаются на своих местах в плейлистах.
  Future<void> downloadOnline(Set<String> ids) => _run((worker, _) async {
    final repository = music.repository;
    final tracks = repository.library.tracks
        .where((t) => t.online && ids.contains(t.id))
        .toList();
    if (tracks.isEmpty) throw StateError('Нет онлайн-треков для скачивания');
    final (:saved, :failures, :error) = await music.downloadEach(
      [for (final track in tracks) track.id],
      worker,
      onStep: (done, track) =>
          _status('Скачиваем ${done + 1} из ${tracks.length}: ${track.title}'),
    );
    if (error is ImportCancelled ||
        error is ImportRateLimited ||
        error is StorageFailure) {
      throw error!;
    }
    final reasons = failures.toSet().take(5);
    if (saved == 0) {
      throw StateError(
        reasons.isEmpty
            ? 'Нет онлайн-треков для скачивания'
            : reasons.join('\n'),
      );
    }
    return [
      'Скачано: $saved из ${tracks.length}.',
      ...reasons,
      if (error is ImportTemporaryFailure &&
          saved + failures.length < tracks.length)
        'Загрузка остановлена. Повторите, когда появится связь.',
    ].join('\n');
  });

  /// Адрес аудио записи VK, если вход выполнен. Его даёт синхронизация.
  int Function()? vkPlayerPort;
  Future<Uri?> Function(String id, void Function() check)? vkAudio;

  /// Поиск по VK: `title`, `artist`, `duration`, `url`.
  Future<List<Map<String, dynamic>>> Function(
    String query,
    void Function() check,
  )?
  vkSearch;

  Future<void> _loadVk(
    MusicTrack track,
    File target,
    Directory root,
    MusicProcess worker,
    String ffmpeg,
  ) => loadFromVk(
    music.repository.online,
    track,
    worker,
    audio: (id) async => vkAudio?.call(id, worker.check),
    search: (query) async =>
        await vkSearch?.call(query, worker.check) ?? const [],
    save: (url, duration) => _saveFound(
      '$url',
      duration,
      target,
      root,
      worker,
      ffmpeg,
      remote: true,
    ),
  );

  Future<void> _saveFound(
    String input,
    double duration,
    File target,
    Directory root,
    MusicProcess worker,
    String ffmpeg, {
    bool remote = false,
  }) async {
    final folder = await root.createTemp('found-');
    final probe = music.repository.audioFactory();
    try {
      final output = await _render(
        input,
        AudioSection(0, duration, 'Walone'),
        folder,
        worker,
        ffmpeg,
        0,
        vkProxyPort: remote ? (vkPlayerPort?.call() ?? vk.proxyPort) : null,
      );
      final actual = await probe
          .load(output)
          .timeout(const Duration(seconds: 30));
      worker.check();
      if ((actual.inMilliseconds / 1000 - duration).abs() > 5) {
        // Вместо недоступной записи VK отдаёт короткую заглушку.
        throw remote
            ? OnlineUnavailable('получен неполный фрагмент')
            : ImportTemporaryFailure('Получен неполный фрагмент записи.');
      }
      await File(output).copy(target.path);
    } finally {
      await probe.dispose();
    }
  }

  int _searches = 0;

  /// Поиск новых треков сразу в нескольких сервисах, каждый отвечает сам.
  Map<String, Future<List<MusicTrack>>> search(String query) {
    _searches++;
    final online = music.repository.online;
    return {
      for (final source in online.order)
        if (source == AudioSource.youtube)
          'YouTube Music': TrackSearch.find(query)
        else if (!online.off.contains(source))
          source.label: source == AudioSource.vk
              ? _searchVk(query)
              : soundcloud.search(query),
    };
  }

  Future<List<MusicTrack>> _searchVk(String query) async {
    final find = vkSearch;
    if (find == null) throw const LoginRequired('VK');
    final request = _searches;
    // Прежний поиск не занимает очередь перед новым и перед плеером.
    void check() {
      if (request != _searches) throw ImportCancelled();
    }

    return [for (final row in await find(query, check)) ?foundTrack('vk', row)];
  }

  /// Перебирает источники в порядке из настроек.
  Future<void> loadOnline(
    MusicTrack track,
    File target,
    MusicProcess worker,
  ) async {
    final root = await Directory.systemTemp.createTemp('walone-online-');
    try {
      final ffmpeg = await _findTool('ffmpeg', worker: worker);
      final song = {
        'name': track.title,
        'artists': track.artists,
        'duration': track.duration,
      };
      await loadFromSources(
        music.repository.online,
        track,
        worker,
        {
          AudioSource.vk: () => _loadVk(track, target, root, worker, ffmpeg),
          AudioSource.soundcloud: () =>
              _loadSoundcloud(track, target, root, worker, ffmpeg),
          AudioSource.youtube: () =>
              _loadYoutube(track, song, target, root, worker, ffmpeg),
        },
        advice: 'Попробуйте «Найти другую запись…» или другие источники в настройках.',
      );
    } finally {
      await root.delete(recursive: true);
    }
  }

  Future<void> _loadSoundcloud(
    MusicTrack track,
    File target,
    Directory root,
    MusicProcess worker,
    String ffmpeg,
  ) async {
    final file = File(p.join(root.path, 'soundcloud'));
    final duration = await _soundcloudRetry(
      worker,
      () => soundcloud.load(
        track,
        file,
        worker,
        own: music.repository.online.ownID(track, AudioSource.soundcloud),
      ),
      quiet: true,
    );
    await _saveFound(file.path, duration, target, root, worker, ffmpeg);
  }

  Future<void> _loadYoutube(
    MusicTrack track,
    Map<String, dynamic> song,
    File target,
    Directory root,
    MusicProcess worker,
    String ffmpeg,
  ) async {
    final online = music.repository.online;
    final String tool;
    try {
      tool = await _findTool('yt-dlp', worker: worker);
    } on StateError catch (error) {
      // Без программы не найдётся ничего: трек в этом не виноват.
      throw ImportTemporaryFailure(error.message);
    }
    final args = await _arguments(
      ImportProvider.youtube,
      online.browser,
      worker: worker,
    );
    Object? failure;
    Future<bool> first(Iterable<String> ids) async {
      for (final id in ids) {
        try {
          await _loadMatch(song, id, target, root, worker, tool, ffmpeg, args);
          return true;
        } on ImportCancelled {
          rethrow;
        } on ImportRateLimited {
          rethrow;
        } on YoutubeAccessRequired {
          rethrow;
        } catch (error) {
          worker.check();
          failure = error;
        }
      }
      return false;
    }

    final own = online.ownID(track, AudioSource.youtube);
    if (own != null &&
        RegExp(r'^[\w-]{11}$').hasMatch(own) &&
        await first([own])) {
      return;
    }
    final candidates = await _candidates(
      song,
      worker,
      root,
      tool,
      args,
      youtube: true,
    );
    if (await first(candidates.take(2).map((row) => '${row['id']}'))) return;
    throw failure ?? OnlineUnavailable('записи нет');
  }

  Future<void> _loadMatch(
    Map<String, dynamic> song,
    String id,
    File target,
    Directory root,
    MusicProcess worker,
    String tool,
    String ffmpeg,
    List<String> args,
  ) async {
    final folder = await root.createTemp('track-');
    final probe = music.repository.audioFactory();
    try {
      final row = await _metadata(
        'https://www.youtube.com/watch?v=$id',
        worker,
        folder,
        tool,
        args,
      );
      final duration = _checkedDuration(row, id, youtube: true, song: song);
      final input = await _download(
        row,
        worker,
        folder,
        tool,
        args,
        soundcloud: false,
      );
      final output = await _render(
        input,
        AudioSection(0, duration, song['name'] as String),
        folder,
        worker,
        ffmpeg,
        0,
        // AAC переносится как есть: быстрее и без повторного сжатия.
        copy: p.extension(input) == '.m4a',
      );
      final actual = await probe
          .load(output)
          .timeout(const Duration(seconds: 30));
      if ((actual.inMilliseconds / 1000 - duration).abs() >
          max(0.5, duration * 0.02)) {
        throw ImportTemporaryFailure('Получен неполный фрагмент записи.');
      }
      await File(output).copy(target.path);
    } finally {
      await probe.dispose();
      await folder.delete(recursive: true);
    }
  }

  Future<String> _spotify(
    MusicLink link,
    String? destination,
    MusicProcess worker,
    Directory root,
    String tool,
    List<String> args,
    String ffmpeg,
    int limit,
    bool online,
  ) async {
    final List<dynamic> data;
    if (link.url.contains('/playlist/')) {
      data = await spotifyPlaylistLoader(link, worker, limit, _status);
    } else {
      _status('Проверяем компонент Spotify…');
      final spotdl = await _findTool('spotdl');
      _status('Получаем названия и исполнителей Spotify…');
      final file = File(p.join(root.path, 'tracks.spotdl'));
      await worker.run(
        spotdl,
        [
          'save',
          link.url,
          '--save-file',
          file.path,
          '--threads',
          '1',
          '--headless',
          '--max-retries',
          '1',
          '--lyrics',
          '--ffmpeg',
          ffmpeg,
        ],
        root,
        timeout: const Duration(minutes: 2),
      );
      if (await file.length() > 16 * 1024 * 1024) {
        throw StateError('Список Spotify превышает 16 МиБ');
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List || decoded.isEmpty) {
        throw StateError('Spotify не вернул список треков');
      }
      data = decoded;
    }
    final songs = limit == 0 ? data : data.take(limit).toList();
    if (online) {
      final valid = [
        for (final song in songs.whereType<Map<String, dynamic>>())
          if (song['name'] is String &&
              song['song_id'] is String &&
              song['duration'] is num &&
              (song['duration'] as num) > 0)
            song,
      ];
      if (valid.isEmpty) throw StateError('Spotify не вернул список треков');
      final added = await _addOnline(
        valid,
        playlistID: link.playlist ? null : destination,
        importPlaylistID: link.playlist ? 'online:${link.id}' : null,
        name: valid.first['list_name'] as String? ?? 'Spotify',
      );
      return 'Spotify: новых онлайн-треков $added, пропущено ${songs.length - valid.length}.';
    }
    var added = 0, skipped = 0;
    Object? lastError;
    String? playlistID = link.playlist ? null : destination;
    String progress(int i) =>
        'Spotify: трек ${i + 1} из ${songs.length}. '
        'Добавлено: $added. Пропущено: $skipped.';
    for (var i = 0; i < songs.length; i++) {
      worker.check();
      _status('${progress(i)}\nИщем совпадение на SoundCloud…');
      final song = songs[i];
      if (song is! Map<String, dynamic> ||
          song['name'] is! String ||
          song['artist'] is! String ||
          song['song_id'] is! String) {
        skipped++;
        continue;
      }
      final existing = await _savedTrack('spotify:${song['song_id']}');
      if (existing != null) {
        await music.accept(
          [existing],
          playlistID: playlistID,
          newPlaylistName: song['list_name'] as String? ?? 'Spotify',
        );
        playlistID ??= music.repository.library.selectedID;
        added++;
        continue;
      }
      try {
        final candidates = await _candidates(song, worker, root, tool, args);
        var imported = false;
        Object? candidateError;
        for (final match in candidates.take(3)) {
          worker.check();
          _status('${progress(i)}\nЗагружаем и сохраняем аудио…');
          try {
            await _onlineEntries(
              MusicLink(
                provider: ImportProvider.spotify,
                url: link.url,
                id: link.id,
              ),
              [
                {
                  ...match,
                  'spotifyID': song['song_id'],
                  'spotifyTitle': song['name'],
                  'spotifyArtists': metadataArtistNames(song),
                  'spotifyDuration': song['duration'],
                },
              ],
              song['list_name'] as String? ?? 'Spotify',
              playlistID,
              worker,
              root,
              tool,
              args,
              ffmpeg,
            );
            imported = true;
            break;
          } on ImportCancelled {
            rethrow;
          } on ImportRateLimited {
            rethrow;
          } catch (error) {
            worker.check();
            candidateError = error;
          }
        }
        if (!imported) {
          lastError = candidateError ?? lastError;
          skipped++;
          continue;
        }
        playlistID ??= music.repository.library.selectedID;
        added++;
      } on ImportCancelled {
        rethrow;
      } on ImportRateLimited catch (error) {
        throw ImportRateLimited('${error.message}\n${progress(i)}');
      } catch (error) {
        worker.check();
        lastError = error;
        skipped++;
      }
    }
    if (added == 0) {
      throw lastError ??
          StateError(
            'Подходящие полные записи SoundCloud не найдены. Проверьте доступ Spotify и SoundCloud.',
          );
    }
    if (skipped == 0) _completedLinks.add(link.url);
    return 'Spotify: добавлено $added, не найдено или недоступно $skipped.';
  }

  String _vkPlaylistID(
    String owner,
    String id,
    String name,
    List<dynamic> rows,
  ) {
    final library = music.repository.library;
    final key = 'vk:playlist:${owner}_$id';
    if (library.isSavedPlaylist(key)) return key;

    // Старые версии сохраняли только имя и упорядоченный список треков.
    final sources = {for (final t in library.tracks) t.id: t.sourceIDs};
    final saved = sources.values.expand((keys) => keys).toSet();
    final incoming = <String>[];
    for (final row in rows) {
      final source = 'vk:${row['ownerID']}_${row['id']}';
      // В старом списке нет пропущенных записей без адреса аудио.
      if (row['noPlaybackData'] != true || saved.contains(source)) {
        incoming.add(source);
      }
    }
    if (incoming.isEmpty) return key;
    final matches = library.playlists.where(
      (p) =>
          !p.id.startsWith('vk:playlist:') &&
          p.name == name &&
          p.trackIDs.length == incoming.length &&
          p.trackIDs.indexed.every(
            (entry) => sources[entry.$2]!.contains(incoming[entry.$1]),
          ),
    );
    // Если копии уже есть, используем первую, не удаляя остальные.
    return matches.firstOrNull?.id ?? key;
  }

  Future<String> _vk(
    MusicLink link,
    String? destination,
    MusicProcess worker,
    Directory root,
    int limit,
  ) async {
    worker.check();
    if (!link.playlist) {
      final library = music.repository.library;
      final existing = await _savedTrack('vk:${link.owner}_${link.id}');
      if (existing != null) {
        worker.check();
        if (library.playlist(destination)?.trackIDs.contains(existing.id) ==
            true) {
          return 'VK: трек уже в выбранном списке.';
        }
        await music.accept(
          [existing],
          playlistID: destination,
          newPlaylistName: 'VK',
        );
        return 'VK: трек добавлен из медиатеки.';
      }
    }
    final ffmpeg = await _findTool('ffmpeg');
    _status('Проверяем прямое подключение и вход в VK…');
    final catalog = await vk.catalog(link, worker, limit: limit);
    final rows = catalog['tracks'] as List<dynamic>;
    final tracks = limit == 0 ? rows : rows.take(limit).toList();
    final title = (catalog['name'] as String? ?? 'VK').trim();
    final name = title.isEmpty
        ? 'VK'
        : String.fromCharCodes(title.runes.take(80));
    final playlistID = link.playlist
        ? _vkPlaylistID(
            link.owner.isEmpty ? catalog['ownerID'] as String : link.owner,
            link.id,
            name,
            tracks,
          )
        : null;
    final failures = <String>[];
    var reused = 0;
    var added = 0, skipped = 0;
    Object? lastError;
    for (var i = 0; i < tracks.length; i++) {
      worker.check();
      vk.ensureRoute();
      _status('VK: ${i + 1} из ${tracks.length}');
      final row = tracks[i] as Map<String, dynamic>;
      final owner = '${row['ownerID']}', id = '${row['id']}';
      if (!RegExp(r'^-?\d+$').hasMatch(owner) ||
          !RegExp(r'^\d+$').hasMatch(id)) {
        skipped++;
        continue;
      }
      final sourceID = 'vk:${owner}_$id';
      MusicTrack? prepared;
      Directory? folder;
      var downloading = false;
      var failure = 'не удалось загрузить запись';
      try {
        if (link.playlist) {
          prepared = await _savedTrack(sourceID);
        }
        if (prepared == null) {
          folder = await root.createTemp('vk-');
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          worker.check();
          final resolved = await vk.resolve(row, worker);
          if (resolved['reason'] == 'unavailable') {
            failure = 'VK не предоставил аудио';
            throw StateError(failure);
          }
          final uri = Uri.tryParse(resolved['url'] as String? ?? '');
          if (uri == null ||
              uri.scheme != 'https' ||
              uri.host.isEmpty ||
              uri.userInfo.isNotEmpty) {
            throw StateError('Аудио VK недоступно');
          }
          final title = row['title'] as String? ?? '';
          final duration = (row['duration'] as num).toDouble();
          if (!duration.isFinite || duration <= 0 || duration > 86400) {
            throw StateError('Неизвестная длительность VK');
          }
          final section = AudioSection(
            0,
            duration,
            title.isEmpty ? 'Трек VK' : title,
          );
          downloading = true;
          final output = await _render(
            uri.toString(),
            section,
            folder,
            worker,
            ffmpeg,
            0,
            vkProxyPort: vk.proxyPort,
          );
          downloading = false;
          vk.ensureRoute();
          prepared = await _prepared(
            output,
            section,
            sourceID,
            artists: metadataArtistNames(row),
          );
        }
      } on ImportCancelled {
        rethrow;
      } on VkRouteError {
        rethrow;
      } catch (error) {
        worker.check();
        vk.ensureRoute();
        if (downloading) await vk.checkAccess();
        lastError = error;
        if (failures.length < 5) {
          final label = [
            row['artist'],
            row['title'],
          ].whereType<String>().where((s) => s.isNotEmpty).join(' — ');
          failures.add('$label — $failure.');
        }
        skipped++;
        continue;
      } finally {
        await folder?.delete(recursive: true);
      }
      try {
        worker.check();
        if (playlistID != null &&
            music.repository.library
                    .playlist(playlistID)
                    ?.trackIDs
                    .contains(prepared.id) ==
                true) {
          reused++;
          continue;
        }
        await music.accept(
          [prepared],
          playlistID: link.playlist ? null : destination,
          importPlaylistID: playlistID,
          newPlaylistName: name,
        );
        added++;
      } finally {
        await music.repository.discard([prepared]);
      }
    }
    if (playlistID != null &&
        music.repository.library.selectedID != playlistID &&
        reused > 0) {
      await music.select(playlistID);
    }
    if (added + reused == 0) {
      throw lastError ?? StateError('VK не вернул доступных записей');
    }
    final existing = reused == 0 ? '' : ' уже в списке $reused,';
    return [
      'VK: добавлено $added,$existing пропущено $skipped.',
      ...failures,
    ].join('\n');
  }

  @override
  Future<void> close() async {
    _poll?.cancel();
    await cancel();
    await _task;
    vk.dispose();
    return super.close();
  }
}
