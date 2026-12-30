part of 'import_cubit.dart';

extension ImportJobs on ImportCubit {
  Future<void> removeJob(ImportJob job) => _run((_, _) async {
    final list = queue.pending.contains(job)
        ? queue.pending
        : queue.subscriptions;
    final index = list.indexOf(job);
    if (index < 0) return '';
    list.removeAt(index);
    try {
      await queue.save();
    } catch (_) {
      list.insert(index, job);
      throw StateError('Не удалось сохранить очередь');
    }
    return 'Задание удалено. Треки сохранены.';
  });

  Future<void> refreshSubscriptions({bool force = false}) async {
    if (isClosed ||
        music.offline.value ||
        state.busy ||
        music.state.importing) {
      return;
    }
    final jobs = queue.subscriptions.where((j) => force || j.due).toList();
    if (jobs.isEmpty) return;
    final previous = state;
    // Во время сетевых запросов библиотека доступна. MusicCubit.accept ставит записи в очередь транзакций.
    await _run((worker, root) async {
      _chooseArtist = (name, matches) async =>
          matches.length == 1 ? matches.first : name;
      _artistChoices.clear();
      var failed = 0;
      for (final job in jobs) {
        worker.check();
        if (music.offline.value) break;
        job.checked = DateTime.now();
        if (!music.repository.library.isSavedPlaylist(job.target)) {
          queue.subscriptions.remove(job);
          await queue.save();
          continue;
        }
        try {
          await _execute(job, worker, root, background: true);
        } on ImportCancelled {
          rethrow;
        } on ImportRateLimited {
          rethrow;
        } catch (_) {
          if (music.repository.library.isSavedPlaylist(job.target)) failed++;
        } finally {
          if (!music.repository.library.isSavedPlaylist(job.target)) {
            queue.subscriptions.remove(job);
          }
          await queue.save();
        }
      }
      if (failed > 0) {
        return 'Не удалось обновить подписки: $failed. Повторим позже.';
      }
      return force ? 'Подписки обновлены' : '';
    }, lockLibrary: false);
    if (!force && state.error == null && state.status.isEmpty && !isClosed) {
      _restoreResult(previous);
    }
  }

  Future<String> _execute(
    ImportJob job,
    MusicProcess worker,
    Directory root, {
    bool background = false,
  }) async {
    final folder = await root.createTemp('job-');
    try {
      final link = job.link;
      return await _importLink(
        link.provider,
        link.url,
        worker,
        folder,
        job.target,
        job.limit,
        job.online,
        job.browser,
        playlistKey:
            ImportJob.canSave(link) &&
                (link.playlist || link.provider == ImportProvider.youtube)
            ? job.target
            : null,
        seen: job.follow ? job.seen : null,
        background: background,
      );
    } finally {
      await folder.delete(recursive: true);
    }
  }

  Future<void> runQueue({
    List<MusicLink> links = const [],
    int limit = 500,
    bool follow = false,
    bool online = false,
    String? browser,
    Future<String?> Function(String, List<String>)? chooseArtist,
  }) => _run((worker, root) async {
    if (limit < 0 || limit > 100000) {
      throw const FormatException('Лимит должен быть от 0 до 100000');
    }
    final destination = music.repository.library.selectedID;
    final known = queue.pending.map((j) => j.link.url).toSet();
    final additions = [
      for (final link in links)
        if (known.add(link.url) && !hasImported(link.provider, link.url))
          ImportJob.create(
            link,
            limit,
            destination,
            follow: follow,
            browser: browser,
            online: online,
          ),
    ];
    if (queue.pending.length + additions.length > 100) {
      throw StateError('В очереди может быть до 100 ссылок');
    }
    if (links.isNotEmpty) await music.configure(importLimit: limit);
    queue.pending.addAll(additions);
    await queue.save();
    _chooseArtist = chooseArtist;
    _artistChoices.clear();
    // Добавление ссылок не возобновляет ранее остановленные задания.
    final jobs = links.isEmpty ? queue.pending.toList() : additions;
    if (jobs.isEmpty) {
      return 'Ссылки уже добавлены. Для повтора откройте очередь.';
    }
    final errors = <String>[];
    final limited = <String>{};
    var result = '';
    try {
      for (final (i, job) in jobs.indexed) {
        worker.check();
        final host = Uri.parse(job.link.url).host;
        if (limited.contains(host)) continue;
        _prefix = jobs.length > 1 ? '${i + 1}/${jobs.length} · $host · ' : '';
        _status('Подготовка…');
        try {
          result = await _execute(job, worker, root);
          worker.check();
        } on ImportCancelled {
          rethrow;
        } catch (error) {
          worker.check();
          if (error is ImportRateLimited) limited.add(host);
          errors.add(
            '$host: ${error is StateError
                ? error.message
                : error is FormatException
                ? error.message
                : "Ошибка импорта"}',
          );
          continue;
        }
        queue.pending.remove(job);
        if (job.follow) {
          queue.subscriptions.removeWhere((j) => j.link.url == job.link.url);
          queue.subscriptions.add(job..checked = DateTime.now());
        }
        await queue.save();
      }
    } finally {
      _prefix = '';
    }
    if (errors.isNotEmpty) {
      throw StateError(
        'Осталось в очереди: ${queue.pending.length}.\n${errors.take(3).join('\n')}',
      );
    }
    return jobs.length == 1 ? result : 'Обработано ссылок: ${jobs.length}';
  });

  Future<void> preview(MusicLink link, {String? browser}) => _run((
    worker,
    root,
  ) async {
    if (link.provider == ImportProvider.web &&
        directAudio(Uri.parse(link.url))) {
      return Uri.parse(link.url).pathSegments.last;
    }
    final tunnel = link.provider == ImportProvider.web
        ? await MediaTunnel.open()
        : null;
    try {
      final args = await _arguments(link.provider, browser);
      if (tunnel != null) args.addAll(['--proxy', tunnel.proxy]);
      final row = await _metadata(
        link.url,
        worker,
        root,
        await _findTool('yt-dlp'),
        args,
        flat: link.playlist,
        limit: 5,
      );
      final seconds = row['duration'];
      return [
        row['title'] ?? 'Без названия',
        if (row['uploader'] != null) row['uploader'],
        if (seconds is num && seconds.isFinite)
          '${seconds ~/ 60}:${(seconds % 60).floor().toString().padLeft(2, '0')}',
        if (row['entries'] is List)
          for (final entry
              in (row['entries'] as List)
                  .whereType<Map<String, dynamic>>()
                  .take(5))
            '• ${entry['title'] ?? 'Без названия'}',
      ].join('\n');
    } finally {
      await tunnel?.close();
    }
  });

  Future<String> _web(
    Uri uri,
    MusicProcess worker,
    Directory root,
    String? destination,
  ) async {
    final key = 'web:${sha256.convert(utf8.encode(uri.toString()))}';
    MusicTrack? track;
    try {
      if (directAudio(uri)) {
        final audio = DirectAudio();
        worker.onCancel = audio.close;
        try {
          _status('Загружаем аудио…');
          var last = -1;
          final file = await audio.download(
            uri,
            root,
            progress: (count, size) {
              final percent = size > 0 ? 100 * count ~/ size : -1;
              if (percent != last) _status('Загружаем аудио · $percent%');
              last = percent;
            },
          );
          worker.check();
          track = await music.repository.prepareFile(
            file.path,
            title: p.basenameWithoutExtension(uri.pathSegments.last),
            sourceID: key,
          );
        } finally {
          worker.onCancel = null;
          audio.close();
        }
      } else {
        final tool = await _findTool('yt-dlp');
        final ffmpeg = await _findTool('ffmpeg');
        final tunnel = await MediaTunnel.open();
        try {
          final args = (await _arguments(ImportProvider.web, null))
            ..addAll(['--proxy', tunnel.proxy]);
          final row = await _metadata(uri.toString(), worker, root, tool, args);
          final details = trackDetails(row);
          final section = AudioSection(0, _duration(row), details.title);
          final input = await _download(
            row,
            worker,
            root,
            tool,
            args,
            web: true,
          );
          track = await _prepared(
            await _render(input, section, root, worker, ffmpeg, 0),
            section,
            key,
            artists: details.artists,
          );
        } finally {
          await tunnel.close();
        }
      }
      worker.check();
      await music.accept([track], playlistID: destination);
      return 'Добавлено: ${track.title}';
    } on ImportCancelled {
      rethrow;
    } catch (_) {
      worker.check();
      throw StateError(
        'Не удалось импортировать запись. Проверьте доступность и формат ссылки.',
      );
    } finally {
      if (track != null) await music.repository.discard([track]);
    }
  }
}
