import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/audio.dart';
import '../../../core/widgets.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../domain/import.dart';
import '../data/import_tools.dart';
import '../data/import_queue.dart';
import '../data/public_media.dart';
import '../domain/music.dart';
import 'import_cubit.dart';
import 'music_cubit.dart';

Future<void> showMusicImportDialog(BuildContext context) {
  final cubit = context.read<ImportCubit>();
  return showDialog<void>(
    context: context,
    builder: (_) =>
        BlocProvider.value(value: cubit, child: const MusicImportDialog()),
  );
}

class MusicImportBar extends StatelessWidget {
  const MusicImportBar({super.key});

  @override
  Widget build(BuildContext context) => BlocBuilder<ImportCubit, ImportState>(
    builder: (context, state) {
      if (!state.busy && state.status.isEmpty && state.error == null) {
        return const SizedBox.shrink();
      }
      final cubit = context.read<ImportCubit>();
      final theme = Theme.of(context);
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
          child: Material(
            color: theme.colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        state.error != null
                            ? Icons.error_outline
                            : state.busy
                            ? Icons.downloading
                            : Icons.check_circle_outline,
                        color: state.error != null
                            ? theme.colorScheme.error
                            : theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          state.error != null
                              ? 'Импорт остановлен'
                              : state.busy
                              ? 'Импорт музыки'
                              : 'Импорт завершён',
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Развернуть импорт',
                        onPressed: () => showMusicImportDialog(context),
                        icon: const Icon(Icons.open_in_full),
                      ),
                      IconButton(
                        tooltip: state.busy
                            ? 'Отменить импорт'
                            : 'Скрыть импорт',
                        onPressed: state.busy
                            ? cubit.cancel
                            : cubit.clearResult,
                        icon: Icon(state.busy ? Icons.stop : Icons.close),
                      ),
                    ],
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 112),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(right: 16),
                      child: SelectableText(
                        state.error ?? state.status,
                        style: TextStyle(
                          color: state.error != null
                              ? theme.colorScheme.error
                              : null,
                        ),
                      ),
                    ),
                  ),
                  if (state.busy) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class MusicImportDialog extends StatefulWidget {
  const MusicImportDialog({super.key});
  @override
  State<MusicImportDialog> createState() => _MusicImportDialogState();
}

class _MusicImportDialogState extends State<MusicImportDialog> {
  final _link = TextEditingController();
  final _limit = TextEditingController(text: '500');
  String? _limitError;
  ImportProvider _provider = ImportProvider.youtube;
  String _youtubeBrowser = '';
  Map<String, bool> _tools = {};
  final _versions = <String, String>{};
  final _updates = <String, Future<String?>>{};
  bool _checking = false;
  bool _forceCheck = false;
  bool _spotifyPlaylist = false;
  bool _online = false;
  String? _linkError;
  String? _checkError;
  List<MusicLink> _links = [];
  bool _follow = false;
  bool _has(ImportProvider provider) => _links.isEmpty
      ? _provider == provider
      : _links.any((link) => link.provider == provider);
  bool get _canFollow =>
      _youtubeBrowser.isEmpty &&
      _links.any((link) => link.playlist && ImportJob.canSave(link));
  List<String> get _needed => _links.isEmpty
      ? requiredImportTools(_provider, spotifyPlaylist: _spotifyPlaylist)
      : {
          for (final link in _links)
            if (link.provider != ImportProvider.web ||
                !directAudio(Uri.parse(link.url)))
              ...requiredImportTools(
                link.provider,
                spotifyPlaylist: link.url.contains('/playlist/'),
              ),
        }.toList();
  Future<String?> _choose(String name, List<String> matches) {
    if (!mounted) return Future.value(name);
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ArtistMatchDialog(name: name, matches: matches),
    );
  }

  @override
  void initState() {
    super.initState();
    final cubit = context.read<ImportCubit>();
    final request = cubit.lastRequest;
    _limit.text =
        '${request?.limit ?? cubit.music.repository.library.importLimit}';
    if (request != null) {
      _link.text = request.link;
      _provider = request.provider;
      try {
        _links = parseBatch(
          request.link,
          other: _provider == ImportProvider.web,
        );
      } on FormatException catch (error) {
        _linkError = error.message;
      }
      _youtubeBrowser = request.youtubeBrowser ?? '';
      _spotifyPlaylist =
          request.provider == ImportProvider.spotify &&
          request.link.contains('/playlist/');
    }
    if (cubit.state.busy) {
      _checking = false;
    } else {
      unawaited(_checkTools());
    }
  }

  Future<void> _checkTools({bool force = false}) async {
    _forceCheck |= force;
    if (_checking) return;
    setState(() {
      _checking = true;
      _checkError = null;
    });
    try {
      while (mounted) {
        final provider = _provider;
        final needed = _needed;
        final spotifyPlaylist = _spotifyPlaylist;
        final forceCheck = _forceCheck;
        _forceCheck = false;
        final cubit = context.read<ImportCubit>();
        final versions = <String, String>{};
        final tools = await cubit.checkTools(
          onVersion: (name, version) => versions[name] = version,
          provider: provider,
          requiredTools: needed,
          spotifyPlaylist: spotifyPlaylist,
          force: forceCheck,
        );
        if (!mounted) return;
        if (needed.join() != _needed.join() ||
            provider != _provider ||
            spotifyPlaylist != _spotifyPlaylist ||
            _forceCheck) {
          continue;
        }
        setState(() {
          _tools = tools;
          _versions
            ..clear()
            ..addAll(versions);
          _updates.clear();
          for (final entry in versions.entries) {
            _updates[entry.key] = cubit.checkUpdate(
              entry.key,
              entry.value,
              force: forceCheck,
            );
          }
        });
        break;
      }
    } catch (_) {
      if (mounted) {
        setState(() => _checkError = 'Не удалось проверить компоненты');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Widget _toolRow(String name, bool busy) {
    final theme = Theme.of(context);
    final ready = _tools[name] == true;
    final tool = name == 'javascript'
        ? (_versions.containsKey('node') ? 'node' : 'deno')
        : name;
    final version = _versions[tool];
    final label = switch (tool) {
      'ffmpeg' => 'FFmpeg',
      'node' => 'Node.js',
      'deno' =>
        version == null ? 'JavaScript runtime · Deno / Node.js' : 'Deno',
      _ => tool,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              ready ? Icons.check_circle_outline : Icons.download_outlined,
              size: 18,
              color: ready
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label)),
            Text(
              version ?? (ready ? 'Готов' : 'Нужен'),
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
        if (version != null)
          FutureBuilder<String?>(
            future: _updates[tool],
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const SizedBox.shrink();
              }
              final latest = snapshot.data;
              if (latest == null) {
                return Text(
                  'Не удалось проверить обновления',
                  style: theme.textTheme.bodySmall,
                );
              }
              if (!ImportTools.isNewer(version, latest)) {
                return const SizedBox.shrink();
              }
              if (tool == 'node') {
                return Text(
                  'Доступна версия $latest. Обновите Node.js через менеджер версий или установщик Node.js.',
                  style: theme.textTheme.bodySmall,
                );
              }
              return TextButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        await context.read<ImportCubit>().updateTool(
                          tool,
                          latest,
                        );
                        if (mounted) await _checkTools();
                      },
                icon: const Icon(Icons.system_update_alt),
                label: Text('Обновить $label до $latest'),
              );
            },
          ),
      ],
    );
  }

  void _changed(String text) {
    final before = _needed.join();
    context.read<ImportCubit>().clearResult();
    setState(() {
      _linkError = null;
      _spotifyPlaylist = false;
      _links = [];
      if (text.trim().isEmpty) return;
      try {
        _links = parseBatch(text, other: _provider == ImportProvider.web);
        _provider = _links.first.provider;
        _spotifyPlaylist =
            _provider == ImportProvider.spotify &&
            _links.first.url.contains('/playlist/');
        if (!_has(ImportProvider.youtube)) _youtubeBrowser = '';
      } on FormatException catch (error) {
        _linkError = error.message;
      }
    });
    if (before != _needed.join()) unawaited(_checkTools());
  }

  @override
  void dispose() {
    _link.dispose();
    _limit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocConsumer<ImportCubit, ImportState>(
    listenWhen: (previous, current) => previous.busy && !current.busy,
    listener: (_, _) {
      if (_tools.isEmpty) unawaited(_checkTools());
    },
    builder: (context, state) {
      final cubit = context.read<ImportCubit>();
      final imported = cubit.hasImported(_provider, _link.text);
      final theme = Theme.of(context);
      final needed = _needed;
      final queue = cubit.queue;
      final ready = !_checking && needed.every((name) => _tools[name] == true);
      return PopScope(
        canPop: true,
        child: WaloneDialog(
          title: const Text('Импорт музыки'),
          content: SizedBox(
            width: 540,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Вставьте ссылки по одной на строку. Повторы пропускаются.',
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _link,
                  enabled: !state.busy,
                  maxLines: 4,
                  minLines: 1,
                  keyboardType: TextInputType.multiline,
                  autocorrect: false,
                  onChanged: _changed,
                  decoration: InputDecoration(
                    labelText: 'HTTPS-ссылка',
                    hintText: 'https://…',
                    prefixIcon: const Icon(Icons.link),
                    errorText: _linkError,
                    errorMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (provider, label, icon) in const [
                      (
                        ImportProvider.youtube,
                        'YouTube',
                        Icons.smart_display_outlined,
                      ),
                      (
                        ImportProvider.soundcloud,
                        'SoundCloud',
                        Icons.cloud_outlined,
                      ),
                      (ImportProvider.web, 'Другая ссылка', Icons.public),
                      (ImportProvider.vk, 'VK', Icons.music_note_outlined),
                      (
                        ImportProvider.spotify,
                        'Spotify',
                        Icons.library_music_outlined,
                      ),
                    ])
                      ChoiceChip(
                        avatar: Icon(icon, size: 18),
                        label: Text(label),
                        selected: _has(provider),
                        onSelected: state.busy
                            ? null
                            : (_) {
                                if (_link.text.trim().isEmpty ||
                                    provider == ImportProvider.web ||
                                    _provider == ImportProvider.web) {
                                  cubit.clearResult();
                                  setState(() => _provider = provider);
                                  _changed(_link.text);
                                  unawaited(_checkTools());
                                } else {
                                  _changed(_link.text);
                                }
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Источник определяется автоматически по ссылке',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                if (_links.length > 1)
                  Text(
                    'Источники: ${_links.map((link) => Uri.parse(link.url).host).toSet().join(', ')}',
                  )
                else
                  Text(switch (_provider) {
                    ImportProvider.youtube => 'Плейлист сохранится отдельным списком. В одиночном видео главы и таймкоды станут треками.',
                    ImportProvider.soundcloud => 'Трек добавится в открытый плейлист. Альбом, плейлист или треки исполнителя сохранятся отдельным списком. Для всех доступных загрузок профиля укажите лимит 0; репосты не включаются.',
                    ImportProvider.spotify => 'Записи из Spotify будут найдены на SoundCloud. Проверяются название, исполнители, версия и длительность; приоритет получают совпадающие профили, затем популярность. Неподходящие записи и превью пропускаются.',
                    ImportProvider.web => 'Прямая HTTPS-ссылка на аудио или одна публичная запись с сайта, который поддерживает yt-dlp. Без входа и cookies.',
                    ImportProvider.vk => 'Войдите в VK и вставьте ссылку на трек, плейлист или «Мою музыку» (https://vk.com/music). Для входа и загрузки Walone проверяет прямой выход через Wi-Fi или Ethernet в обход VPN на компьютере. VK и DNS-сервис Cloudflare могут видеть ваш IP. Если проверка не пройдёт, импорт остановится.',
                  }),
                if (_has(ImportProvider.youtube)) ...[
                  const SizedBox(height: 12),
                  DesktopSelect<String>(
                    value: _youtubeBrowser,
                    hint: 'Браузер для входа в YouTube',
                    items: const {
                      '': 'Без cookies браузера',
                      ...youtubeBrowsers,
                    },
                    onChanged: state.busy
                        ? null
                        : (value) {
                            cubit.clearResult();
                            setState(() => _youtubeBrowser = value);
                          },
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Если YouTube просит проверку «не бот», откройте видео в браузере, войдите и пройдите проверку. Выберите этот браузер и повторите импорт. Его cookies будут использованы только для этого импорта. macOS может запросить доступ к Связке ключей или данным браузера.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (_has(ImportProvider.spotify))
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _online,
                    onChanged: state.busy
                        ? null
                        : (value) => setState(() => _online = value ?? false),
                    title: const Text('Слушать онлайн, не сохранять файлы'),
                    subtitle: const Text(
                      'Запись ищется при запуске трека: сначала на SoundCloud, затем на YouTube. Нужен интернет. Недавние треки хранятся в кэше, его размер задаётся в настройках.',
                    ),
                  ),
                if (_has(ImportProvider.vk))
                  Wrap(
                    spacing: 8,
                    children: [
                      TextButton.icon(
                        onPressed: state.busy ? null : cubit.login,
                        icon: const Icon(Icons.login),
                        label: const Text('Войти в VK'),
                      ),
                      TextButton(
                        onPressed: state.busy ? null : cubit.forget,
                        child: const Text('Удалить вход VK'),
                      ),
                    ],
                  ),
                const SizedBox(height: 16),
                TextField(
                  key: const ValueKey('importLimit'),
                  controller: _limit,
                  enabled: !state.busy,
                  keyboardType: TextInputType.number,
                  onChanged: (_) => setState(() => _limitError = null),
                  decoration: InputDecoration(
                    labelText: 'Максимум треков',
                    helperText:
                        'Первые N треков из списка. 0 — импортировать всё.',
                    errorText: _limitError,
                  ),
                ),
                const SizedBox(height: 20),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Компоненты для импорта',
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: 10),
                      if (_checking)
                        const Text('Проверяем компоненты…')
                      else ...[
                        for (final name in needed)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: _toolRow(name, state.busy),
                          ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (!ready)
                              FilledButton.tonalIcon(
                                onPressed: state.busy
                                    ? null
                                    : () async {
                                        await cubit.installTools(
                                          _provider,
                                          requiredTools: needed,
                                          spotifyPlaylist: _spotifyPlaylist,
                                        );
                                        if (mounted) await _checkTools();
                                      },
                                icon: const Icon(Icons.download),
                                label: const Text('Скачать недостающее'),
                              ),
                            TextButton.icon(
                              onPressed: state.busy || _checking
                                  ? null
                                  : () => _checkTools(force: true),
                              icon: const Icon(Icons.refresh),
                              label: const Text('Проверить снова'),
                            ),
                          ],
                        ),
                        Text(
                          'Компоненты сохраняются в папке Walone на этом компьютере.',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (Platform.isMacOS && _tools['ffmpeg'] != true)
                          Text(
                            'FFmpeg: нативная сборка для вашего Mac от ffmpeg.martin-riedl.de.',
                            style: theme.textTheme.bodySmall,
                          ),
                      ],
                      if (_checkError != null)
                        Text(
                          _checkError!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                    ],
                  ),
                ),
                if (_links.isNotEmpty) ...[
                  Text('Уникальных ссылок: ${_links.length}'),
                  if (_links.any(ImportJob.canSave))
                    const Text(
                      'Публичные задания YouTube и SoundCloud без cookies сохраняются в профиле до завершения или удаления.',
                    ),
                  if (_links.any((link) => !ImportJob.canSave(link)) ||
                      _youtubeBrowser.isNotEmpty)
                    const Text(
                      'VK, Spotify, другие сайты и задания с cookies остаются в очереди только до выхода.',
                    ),
                  if (_links.length == 1 &&
                      !_has(ImportProvider.vk) &&
                      !_has(ImportProvider.spotify))
                    TextButton.icon(
                      icon: const Icon(Icons.visibility_outlined),
                      label: const Text('Предпросмотр'),
                      onPressed: state.busy || !ready
                          ? null
                          : () => cubit.preview(
                              _links.single,
                              browser: _youtubeBrowser.isEmpty
                                  ? null
                                  : _youtubeBrowser,
                            ),
                    ),
                  if (_canFollow)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Добавлять новые треки каждые 6 часов'),
                      subtitle: const Text(
                        'Пока приложение открыто и есть сеть, проверяются только первые N треков. Новинки в конце списка за пределами лимита не попадут в подписку. Укажите 0, чтобы проверять весь список.',
                      ),
                      value: _follow,
                      onChanged: state.busy
                          ? null
                          : (value) => setState(() => _follow = value == true),
                    ),
                ],
                if (queue.pending.isNotEmpty || queue.subscriptions.isNotEmpty)
                  for (final list in [queue.pending, queue.subscriptions])
                    if (list.isNotEmpty)
                      ExpansionTile(
                        key: ValueKey(list == queue.pending),
                        initiallyExpanded: list == queue.pending,
                        title: Text(
                          list == queue.pending
                              ? 'Очередь · ${list.length}'
                              : 'Подписки · ${list.length}',
                        ),
                        children: [
                          for (final job in list)
                            ListTile(
                              title: Text(
                                job.persistent
                                    ? job.link.url
                                    : Uri.parse(job.link.url).host,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: IconButton(
                                tooltip: 'Убрать',
                                icon: const Icon(Icons.close),
                                onPressed: state.busy
                                    ? null
                                    : () => cubit.removeJob(job),
                              ),
                            ),
                          TextButton(
                            onPressed:
                                state.busy ||
                                    (list == queue.subscriptions &&
                                        cubit.music.offline.value)
                                ? null
                                : () => list == queue.pending
                                      ? cubit.runQueue(chooseArtist: _choose)
                                      : cubit.refreshSubscriptions(force: true),
                            child: Text(
                              list == queue.pending
                                  ? 'Продолжить очередь'
                                  : 'Обновить подписки',
                            ),
                          ),
                        ],
                      ),
                if (imported) ...[
                  const SizedBox(height: 12),
                  const Text('Эта ссылка уже импортирована.'),
                ],
                if (state.busy) ...[
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                ],
                if (state.error != null || state.status.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  SelectableText(
                    state.error ?? state.status,
                    style: TextStyle(
                      color: state.error == null
                          ? null
                          : theme.colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            if (state.busy)
              TextButton(
                onPressed: cubit.cancel,
                child: const Text('Отменить'),
              ),
            OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: Text(state.busy ? 'Свернуть' : 'Закрыть'),
            ),
            FilledButton.icon(
              onPressed:
                  state.busy ||
                      imported ||
                      !ready ||
                      _links.isEmpty ||
                      _linkError != null
                  ? null
                  : () {
                      if (_links.isEmpty || _linkError != null) return;
                      final limit = int.tryParse(_limit.text.trim());
                      if (limit == null || limit < 0 || limit > 100000) {
                        setState(
                          () => _limitError = 'Введите число от 0 до 100000',
                        );
                        return;
                      }
                      final browser = _youtubeBrowser.isEmpty
                          ? null
                          : _youtubeBrowser;
                      if (_links.length == 1 &&
                          queue.pending.isEmpty &&
                          (_provider == ImportProvider.spotify ||
                              _provider == ImportProvider.vk)) {
                        cubit.remote(
                          _provider,
                          _link.text,
                          limit: limit,
                          online:
                              _online && _provider == ImportProvider.spotify,
                          youtubeBrowser: browser,
                          chooseArtist: _choose,
                        );
                      } else {
                        cubit.runQueue(
                          links: _links,
                          limit: limit,
                          online: _online,
                          browser: browser,
                          follow: _canFollow && _follow,
                          chooseArtist: _choose,
                        );
                      }
                    },
              icon: const Icon(Icons.playlist_add),
              label: const Text('Импортировать'),
            ),
          ],
        ),
      );
    },
  );
}

class MusicSplitDialog extends StatefulWidget {
  const MusicSplitDialog({
    super.key,
    required this.track,
    required this.playlistID,
  });
  final MusicTrack track;
  final String playlistID;
  @override
  State<MusicSplitDialog> createState() => _MusicSplitDialogState();
}

class _MusicSplitDialogState extends State<MusicSplitDialog> {
  final _marks = TextEditingController();
  late final AudioHandle _audio;
  StreamSubscription<Duration>? _subscription;
  StreamSubscription<void>? _completion;
  StreamSubscription<String>? _errors;
  double _position = 0;
  bool _playing = false;
  bool _ready = false;
  String? _error;
  double? _previewEnd;

  @override
  void initState() {
    super.initState();
    final repository = context.read<MusicCubit>().repository;
    _audio = repository.audioFactory();
    _subscription = _audio.positions.listen((value) {
      if (!mounted) return;
      setState(() => _position = value.inMicroseconds / 1000000);
      if (_previewEnd != null && _position >= _previewEnd!) {
        _previewEnd = null;
        _pause();
      }
    });
    _completion = _audio.completions.listen((_) {
      if (mounted) setState(() => _playing = false);
    });
    _errors = _audio.errors.listen((message) {
      if (mounted) {
        setState(() {
          _error = message;
          _playing = false;
        });
      }
    });
    _load(repository.pathFor(widget.track));
  }

  Future<void> _load(String path) async {
    try {
      await _audio.load(path);
      if (!mounted) return;
      await _audio.setVolume(
        context.read<AtmosphereCubit>().state.master *
            context.read<MusicCubit>().state.library.volume,
      );
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось открыть исходный трек');
    }
  }

  Future<void> _pause() async {
    await _audio.pause();
    if (mounted) setState(() => _playing = false);
  }

  Future<void> _play({AudioSection? section}) async {
    try {
      final atmosphere = context.read<AtmosphereCubit>();
      if (atmosphere.state.paused) await atmosphere.resume();
      if (section != null) {
        await _audio.seek(
          Duration(microseconds: (section.start * 1000000).round()),
        );
        _previewEnd = section.end;
      } else {
        _previewEnd = null;
      }
      await _audio.play();
      if (mounted) setState(() => _playing = true);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'Не удалось запустить прослушивание');
      }
    }
  }

  @override
  void dispose() {
    _marks.dispose();
    _subscription?.cancel();
    _completion?.cancel();
    _errors?.cancel();
    unawaited(_audio.dispose());
    super.dispose();
  }

  @override
  Widget build(
    BuildContext context,
  ) => BlocListener<AtmosphereCubit, AtmosphereState>(
    listener: (_, state) {
      if (state.paused) _pause();
      _audio.setVolume(
        state.master * context.read<MusicCubit>().state.library.volume,
      );
    },
    child: BlocBuilder<ImportCubit, ImportState>(
      builder: (context, importing) {
        List<AudioSection> sections = [];
        String? parseError;
        try {
          if (_marks.text.trim().isNotEmpty) {
            sections = AudioSection.parse(_marks.text, widget.track.duration);
          }
        } catch (error) {
          parseError = '$error';
        }
        final cubit = context.read<ImportCubit>();
        return PopScope(
          canPop: !importing.busy,
          child: WaloneDialog(
            title: const Text('Разделить на треки'),
            content: SizedBox(
              width: 640,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.track.title),
                  Text(
                    '${timeLabel(_position)} / ${timeLabel(widget.track.duration)}',
                  ),
                  GainSlider(
                    value: _position,
                    max: widget.track.duration,
                    label: 'Позиция записи',
                    live: false,
                    onChanged: _ready && !importing.busy
                        ? (value) => _audio.seek(
                            Duration(microseconds: (value * 1000000).round()),
                          )
                        : null,
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: _ready && !importing.busy
                            ? () => _playing ? _pause() : _play()
                            : null,
                        child: Text(_playing ? 'Пауза' : 'Послушать запись'),
                      ),
                      TextButton(
                        onPressed: importing.busy || !_ready
                            ? null
                            : () => setState(() {
                                _marks.text +=
                                    '${_marks.text.isEmpty ? '' : '\n'}${timeLabel(_position)} Трек ${sections.length + 1}';
                              }),
                        child: const Text('Поставить границу'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _marks,
                    enabled: !importing.busy,
                    minLines: 5,
                    maxLines: 10,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Таймкоды и названия',
                      hintText: '0:00 Первый трек\n3:20 Второй трек',
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Все фрагменты готовятся до сохранения. Исходник заменится только в выбранном плейлисте.',
                  ),
                  if (parseError != null) Text(parseError),
                  for (final section in sections.take(30))
                    TextButton(
                      onPressed: _ready && !importing.busy
                          ? () => _play(section: section)
                          : null,
                      child: Text(
                        '${timeLabel(section.start)} — ${section.title}',
                      ),
                    ),
                  if (_error != null) Text(_error!),
                  if (importing.busy) const LinearProgressIndicator(),
                  SelectableText(importing.error ?? importing.status),
                ],
              ),
            ),
            actions: [
              if (importing.busy)
                TextButton(
                  onPressed: cubit.cancel,
                  child: const Text('Отменить нарезку'),
                ),
              OutlinedButton(
                onPressed: importing.busy ? null : () => Navigator.pop(context),
                child: const Text('Закрыть'),
              ),
              FilledButton(
                onPressed: importing.busy || sections.isEmpty
                    ? null
                    : () async {
                        await _pause();
                        await cubit.split(
                          widget.track,
                          widget.playlistID,
                          _marks.text,
                        );
                        if (context.mounted && cubit.state.error == null) {
                          Navigator.pop(context);
                        }
                      },
                child: const Text('Сохранить нарезку'),
              ),
            ],
          ),
        );
      },
    ),
  );
}

class ArtistMatchDialog extends StatelessWidget {
  const ArtistMatchDialog({
    super.key,
    required this.name,
    required this.matches,
  });
  final String name;
  final List<String> matches;
  @override
  Widget build(BuildContext context) => WaloneDialog(
    title: const Text('Совпадение исполнителя'),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '«$name» отличается от сохранённого имени только регистром. Выбор применяется ко всем трекам с таким именем в этом импорте.',
          ),
          for (final match in matches)
            ListTile(
              title: Text(match),
              subtitle: const Text('Привязать к сохранённому исполнителю'),
              onTap: () => Navigator.pop(context, match),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отменить импорт'),
      ),
      OutlinedButton(
        onPressed: () => Navigator.pop(context, name),
        child: Text('Создать «$name»'),
      ),
    ],
  );
}

class TrackEditDialog extends StatefulWidget {
  const TrackEditDialog({
    super.key,
    required this.artists,
    this.track,
    this.russian = true,
  });
  final bool russian;
  final List<String> artists;
  final MusicTrack? track;
  @override
  State<TrackEditDialog> createState() => _TrackEditDialogState();
}

class _TrackEditDialogState extends State<TrackEditDialog> {
  late final _title = TextEditingController(text: widget.track?.title ?? '');
  final _artist = TextEditingController();
  late final _artists = [...?widget.track?.artists];

  void _addArtist(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return;
    setState(() {
      if (!_artists.contains(clean)) _artists.add(clean);
      _artist.clear();
    });
  }

  String _t(String ru, String en) => widget.russian ? ru : en;

  String? _error;
  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WaloneDialog(
    title: Text(
      widget.track == null
          ? _t('Назначить исполнителей', 'Set artists')
          : _t('Изменить трек', 'Edit track'),
    ),
    content: SizedBox(
      width: 420,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.track != null) ...[
            TextField(
              controller: _title,
              decoration: InputDecoration(
                labelText: _t('Название трека', 'Track title'),
                errorText: _error,
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (_artists.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final name in _artists)
                    InputChip(
                      label: Text(name),
                      deleteButtonTooltipMessage: _t(
                        'Убрать исполнителя $name',
                        'Remove artist $name',
                      ),
                      onDeleted: () => setState(() => _artists.remove(name)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _artist,
            onSubmitted: _addArtist,
            decoration: InputDecoration(
              labelText: _t('Добавить исполнителя', 'Add artist'),
              helperText: _t(
                'Одно имя за раз. Enter или кнопка + добавляет в список.',
                'One name at a time. Enter or + adds it to the list.',
              ),
              helperMaxLines: 2,
              suffixIcon: IconButton(
                tooltip: _t('Добавить исполнителя', 'Add artist'),
                onPressed: () => _addArtist(_artist.text),
                icon: const Icon(Icons.add),
              ),
            ),
          ),
          if (widget.artists.isNotEmpty) ...[
            const SizedBox(height: 12),
            DesktopSelect<String>(
              value: null,
              hint: _t('Сохранённые исполнители', 'Saved artists'),
              items: {for (final a in widget.artists) a: a},
              onChanged: _addArtist,
            ),
          ],
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(_t('Отмена', 'Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (widget.track != null &&
              (_title.text.trim().isEmpty || _title.text.trim().length > 80)) {
            setState(
              () => _error = _t(
                'Название должно содержать от 1 до 80 символов',
                'Title must be 1 to 80 characters',
              ),
            );
            return;
          }
          Navigator.pop(context, (
            title: _title.text.trim(),
            artists: cleanArtistNames([..._artists, _artist.text]),
          ));
        },
        child: Text(_t('Сохранить', 'Save')),
      ),
    ],
  );
}

class DuplicatesDialog extends StatelessWidget {
  const DuplicatesDialog({super.key, required this.pairs});
  final List<({MusicTrack keep, MusicTrack drop})> pairs;

  static String _line(MusicTrack track) {
    final from = !track.online
        ? 'файл'
        : track.sourceID!.startsWith('online:vk:')
        ? 'VK'
        : track.sourceID!.startsWith('online:spotify:')
        ? 'Spotify'
        : 'онлайн';
    return '${track.artist} — ${track.title} · $from';
  }

  @override
  Widget build(BuildContext context) => WaloneDialog(
    title: const Text('Объединить дубли'),
    content: pairs.isEmpty
        ? const Text('Дублей не найдено.')
        : SizedBox(
            width: 480,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Лишних копий: ${pairs.length}. В плейлистах их заменят '
                  'оставшиеся треки, скачанные файлы не удаляются.',
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: pairs.length,
                      itemBuilder: (_, i) => ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          _line(mergedTrack(pairs[i].keep, pairs[i].drop)),
                        ),
                        subtitle: Text('убрать: ${_line(pairs[i].drop)}'),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
    actions: [
      OutlinedButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(pairs.isEmpty ? 'Закрыть' : 'Отмена'),
      ),
      if (pairs.isNotEmpty)
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Объединить'),
        ),
    ],
  );
}
