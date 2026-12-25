import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/storage.dart';
import '../../../core/widgets.dart';
import '../data/web_library.dart';
import 'import_cubit.dart';
import 'playlist_shelf.dart';

/// Плейлист сервиса и то, что о нём уже известно Walone.
class SyncList {
  const SyncList({
    required this.uri,
    required this.name,
    this.enabled = false,
    this.playlistID,
    this.seen = const {},
  });
  final String uri;
  final String name;
  final bool enabled;

  /// Плейлист Walone, в который добавляются треки.
  final String? playlistID;

  /// Треки, которые уже были предложены: удалённое в Walone не возвращается.
  final Set<String> seen;

  factory SyncList.fromJson(Map<String, dynamic> row) => SyncList(
    uri: row['uri'] as String,
    name: row['name'] as String,
    enabled: row['enabled'] as bool,
    playlistID: row['playlistID'] as String?,
    seen: (row['seen'] as List<dynamic>).cast<String>().toSet(),
  );
  Map<String, dynamic> toJson() => {
    'uri': uri,
    'name': name,
    'enabled': enabled,
    if (playlistID != null) 'playlistID': playlistID,
    'seen': seen.toList(),
  };
}

class LibrarySyncState {
  const LibrarySyncState({
    this.connected = false,
    this.busy = false,
    this.lists = const [],
    this.checked,
    this.status = '',
    this.error,
  });
  final bool connected;
  final bool busy;
  final List<SyncList> lists;
  final DateTime? checked;
  final String status;
  final String? error;

  LibrarySyncState copyWith({
    bool? connected,
    bool? busy,
    List<SyncList>? lists,
    DateTime? checked,
    String status = '',
    String? error,
  }) => LibrarySyncState(
    connected: connected ?? this.connected,
    busy: busy ?? this.busy,
    lists: lists ?? this.lists,
    checked: checked ?? this.checked,
    status: status,
    error: error,
  );
}

/// Подтягивает новые треки из сервиса. Удалённое в нём остаётся в Walone.
abstract class LibrarySync extends Cubit<LibrarySyncState> {
  LibrarySync(this.importer, this.session, this.store)
    : super(const LibrarySyncState());
  final ImportCubit importer;
  final WebLibrary session;
  final JsonStore store;
  static const interval = Duration(hours: 6);
  Timer? _timer;
  Future<void>? _task;

  Future<void> initialize() async {
    try {
      if (await store.read() case final row?) {
        emit(
          LibrarySyncState(
            connected: row['connected'] as bool,
            checked: DateTime.tryParse(row['checked'] as String? ?? ''),
            lists: [
              for (final list in row['lists'] as List<dynamic>)
                SyncList.fromJson(jsonMap(list)),
            ],
          ),
        );
      }
    } catch (_) {
      store.protect();
      emit(
        LibrarySyncState(
          error:
              'Настройки ${session.service} повреждены. Синхронизация выключена.',
        ),
      );
      return;
    }
    // Walone неделями живёт в трее, поэтому одного запуска мало.
    _timer = Timer.periodic(const Duration(hours: 1), (_) => _syncIfDue());
    _syncIfDue();
  }

  void _syncIfDue() {
    final checked = state.checked;
    if (state.connected &&
        (checked == null || DateTime.now().difference(checked) >= interval)) {
      unawaited(sync());
    }
  }

  Future<void> _save() => store.write({
    'connected': state.connected,
    if (state.checked != null) 'checked': state.checked!.toIso8601String(),
    'lists': [for (final list in state.lists) list.toJson()],
  });

  Future<void> connect() => sync(login: true);

  Future<void> sync({bool login = false}) {
    if (state.busy || isClosed) return _task ?? Future.value();
    return _task = _sync(login);
  }

  void _emit(LibrarySyncState next) {
    if (!isClosed) emit(next);
  }

  bool _cancelled = false;

  Future<void> _sync(bool login) async {
    _cancelled = false;
    _emit(
      state.copyWith(
        busy: true,
        status: login
            ? 'Войдите в открывшемся окне…'
            : 'Открываем ${session.service}…',
      ),
    );
    try {
      // Без медиатеки все плейлисты выглядели бы удалёнными.
      if (importer.music.storageError case final error?) {
        throw StateError(error);
      }
      await session.start(login: login);
      _emit(state.copyWith(connected: true, status: 'Читаем плейлисты…'));
      final rows = await session.library();
      final known = {
        for (final list in state.lists) session.identity(list.uri): list,
      };
      final present = {
        for (final row in rows) session.identity('${row['uri']}'),
      };
      _emit(
        state.copyWith(
          status: 'Читаем плейлисты…',
          lists: [
            known[session.likedURI] ??
                SyncList(
                  uri: session.likedURI,
                  name: session.likedName,
                  enabled: true,
                ),
            for (final row in rows)
              if ((row['uri'], row['name'])
                  case (final String uri, final String name)
                  when session.isPlaylist(uri))
                SyncList(
                  uri: uri,
                  name: name,
                  enabled: known[session.identity(uri)]?.enabled ?? false,
                  playlistID: known[session.identity(uri)]?.playlistID,
                  seen: known[session.identity(uri)]?.seen ?? const {},
                ),
            // Сервис мог не показать плейлист: отметка и история остаются.
            for (final MapEntry(:key, value: list) in known.entries)
              if (key != session.likedURI &&
                  !present.contains(key) &&
                  (list.enabled || list.seen.isNotEmpty))
                list,
          ],
        ),
      );
      await _save();
      var added = 0;
      final skipped = <String>[];
      for (final list in state.lists.where((l) => l.enabled)) {
        _emit(state.copyWith(status: 'Проверяем «${list.name}»…'));
        final int count;
        final SyncList updated;
        try {
          (:count, :updated) = await _update(list);
        } on ListUnavailable {
          skipped.add('«${list.name}»');
          continue;
        }
        added += count;
        _emit(
          state.copyWith(
            lists: [
              for (final l in state.lists)
                if (l.uri == list.uri) updated else l,
            ],
          ),
        );
        await _save();
      }
      _emit(
        state.copyWith(
          busy: false,
          checked: DateTime.now(),
          status: [
            if (added == 0)
              'Новых треков нет.'
            else
              'Добавлено: ${trackCount(added)}.',
            if (skipped.isNotEmpty)
              '${session.service} не отдал: ${skipped.join(', ')}.',
          ].join(' '),
        ),
      );
      await _save();
    } on LoginRequired catch (error) {
      _emit(state.copyWith(busy: false, connected: false, error: '$error'));
      await _save();
    } catch (error) {
      _emit(
        _cancelled
            ? state.copyWith(busy: false, status: 'Отменено')
            : state.copyWith(
                busy: false,
                error: error is StateError ? error.message : '$error',
              ),
      );
    } finally {
      session.stop();
    }
  }

  Future<({int count, SyncList updated})> _update(SyncList list) async {
    final library = importer.music.repository.library;
    if (list.playlistID != null && library.playlist(list.playlistID) == null) {
      // Плейлист удалён в Walone: сам он не возвращается.
      return (count: 0, updated: SyncList(uri: list.uri, name: list.name));
    }
    final tracks = await session.tracks(list.uri);
    final liked = list.uri == session.likedURI;
    var target =
        list.playlistID ??
        importer.syncPlaylistID(
          session.service,
          list.name,
          list.uri.split(':').last,
        );
    // Два плейлиста с одним именем не должны слиться в один.
    if (list.playlistID == null &&
        state.lists.any((l) => l.playlistID == target)) {
      target = importer.syncPlaylistID(
        session.service,
        list.uri,
        list.uri.split(':').last,
      );
    }
    final fresh = [
      for (final track in tracks)
        if (!list.seen.contains(track['id']))
          {
            'song_id': track['id'],
            'name': track['name'],
            'artists': track['artists'],
            'artist': track['artist'],
            'duration': track['duration'],
          },
    ];
    final count = fresh.isEmpty
        ? 0
        : await importer.addSynced(
            fresh,
            service: session.service,
            playlistID: target,
            name: list.name,
            onTop: liked,
          );
    return (
      count: count,
      updated: SyncList(
        uri: list.uri,
        name: list.name,
        enabled: true,
        // Пустой плейлист ещё не создан: запоминать нечего.
        playlistID: fresh.isEmpty ? list.playlistID : target,
        // Трек мог лишь на время пропасть из сервиса.
        seen: {...list.seen, for (final track in tracks) track['id'] as String},
      ),
    );
  }

  Future<void> setEnabled(String uri, bool enabled) async {
    if (state.busy) return;
    final library = importer.music.repository.library;
    emit(
      state.copyWith(
        status: enabled ? 'Нажмите «Обновить», чтобы добавить треки' : '',
        lists: [
          for (final list in state.lists)
            if (list.uri == uri)
              SyncList(
                uri: uri,
                name: list.name,
                enabled: enabled,
                // Плейлист удалён в Walone и отмечен снова: он нужен целиком.
                playlistID: library.playlist(list.playlistID)?.id,
                seen:
                    list.playlistID != null &&
                        library.playlist(list.playlistID) == null
                    ? const {}
                    : list.seen,
              )
            else
              list,
        ],
      ),
    );
    await _guard(_save);
  }

  Future<void> disconnect() async {
    if (state.busy) return;
    await _guard(() async {
      // Windows при выходе закрывает все встроенные окна разом.
      if (Platform.isWindows) importer.vk.dispose();
      await session.forget();
      // Отметки и история остаются: после входа дубли не появятся.
      emit(state.copyWith(connected: false, status: 'Вход удалён'));
      await _save();
    });
  }

  /// Онлайн-треки сервиса в медиатеке. Скачанные файлы сюда не входят.
  Set<String> get tracks {
    final prefix = 'online:${session.service.toLowerCase()}:';
    return {
      for (final track in importer.music.repository.library.tracks)
        if (track.sourceID?.startsWith(prefix) ?? false) track.id,
    };
  }

  /// Плейлисты Walone, связанные с сервисом.
  Set<String> get playlists => {
    for (final list in state.lists)
      ?importer.music.repository.library.playlist(list.playlistID)?.id,
  };

  /// Убирает всё, что добавил сервис. Вход остаётся, отметки снимаются,
  /// иначе следующее обновление вернуло бы треки.
  Future<void> removeAll() async {
    if (state.busy) return;
    final music = importer.music;
    final count = tracks.length;
    _emit(state.copyWith(busy: true, status: 'Удаляем треки…'));
    await music.removeTracks(tracks);
    for (final id in playlists) {
      await music.deletePlaylist(id);
    }
    if (tracks.isNotEmpty || playlists.isNotEmpty) {
      _emit(
        state.copyWith(
          busy: false,
          error:
              music.state.error ?? 'Дождитесь окончания импорта и повторите.',
        ),
      );
      return;
    }
    _emit(
      state.copyWith(
        busy: false,
        status: 'Удалено: ${trackCount(count)}.',
        // Без истории отмеченный снова плейлист придёт целиком.
        lists: [
          for (final list in state.lists)
            SyncList(uri: list.uri, name: list.name),
        ],
      ),
    );
    await _guard(_save);
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      _emit(
        state.copyWith(
          error: 'Не удалось сохранить настройки ${session.service}.',
        ),
      );
    }
  }

  void cancel() {
    _cancelled = true;
    session.stop();
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    cancel();
    await _task;
    return super.close();
  }
}

class SpotifySync extends LibrarySync {
  SpotifySync(super.importer, SpotifySession super.session, super.store);
}

class VkSync extends LibrarySync {
  VkSync(super.importer, VkLibrary super.session, super.store, this.player) {
    importer.vkAudio = _audio;
  }
  final VkLibrary player;

  Future<Uri?> _audio(String id, void Function() check) async {
    if (!state.connected) return null;
    final lists = state.lists.where((l) => l.seen.contains(id));
    return lists.isEmpty
        ? null
        : player.audio(id, lists.map((l) => l.uri), check: check);
  }

  @override
  Future<void> disconnect() async {
    player.shut();
    await super.disconnect();
  }

  @override
  Future<void> close() {
    player.shut();
    return super.close();
  }
}

class LibrarySyncSettings<T extends LibrarySync> extends StatelessWidget {
  const LibrarySyncSettings({super.key});

  Future<void> _removeAll(BuildContext context, T sync) async {
    final service = sync.session.service;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => ConfirmDialog(
        title: 'Удалить треки $service?',
        message:
            'Из медиатеки уйдёт ${trackCount(sync.tracks.length)}, '
            'плейлистов: ${sync.playlists.length}. '
            'Скачанные файлы и песни из других источников останутся. '
            'Вход сохранится, галочки у плейлистов снимутся. В самом $service '
            'ничего не изменится. Чтобы вернуть треки, отметьте плейлист снова.',
      ),
    );
    if (confirmed == true) await sync.removeAll();
  }

  @override
  Widget build(BuildContext context) => BlocBuilder<T, LibrarySyncState>(
    builder: (context, state) {
      final sync = context.read<T>();
      final service = sync.session.service;
      final theme = Theme.of(context);
      final checked = state.checked?.toLocal();
      final time = checked == null
          ? null
          : '${MaterialLocalizations.of(context).formatShortMonthDay(checked)}, ${TimeOfDay.fromDateTime(checked).format(context)}';
      return SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(service, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              state.connected
                  ? 'Новые треки из отмеченных плейлистов добавляются сами. Удалённое в $service остаётся в Walone.${time == null ? '' : ' Обновлено $time.'}'
                  : 'Войдите, и «${sync.session.likedName}» и плейлисты будут появляться в Walone сами. В $service ничего не меняется. Это неофициальный способ: он может перестать работать, если $service изменит сайт.',
            ),
            if (state.connected && state.lists.isNotEmpty) ...[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: Material(
                  type: MaterialType.transparency,
                  child: ListView(
                    shrinkWrap: true,
                    primary: false,
                    children: [
                      for (final list in state.lists)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(
                            list.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          value: list.enabled,
                          onChanged: state.busy
                              ? null
                              : (value) => sync.setEnabled(list.uri, value!),
                        ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (state.busy)
                  TextButton(
                    onPressed: sync.cancel,
                    child: const Text('Отменить'),
                  )
                else if (state.connected) ...[
                  TextButton(
                    onPressed: sync.sync,
                    child: const Text('Обновить'),
                  ),
                  TextButton(
                    onPressed: sync.disconnect,
                    child: const Text('Выйти'),
                  ),
                ] else
                  TextButton(
                    onPressed: sync.connect,
                    child: Text('Войти в $service…'),
                  ),
                if (!state.busy &&
                    (sync.tracks.isNotEmpty || sync.playlists.isNotEmpty))
                  TextButton(
                    onPressed: () => _removeAll(context, sync),
                    child: Text('Удалить треки $service…'),
                  ),
              ],
            ),
            if (state.busy) const LinearProgressIndicator(),
            if (state.status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(state.status, style: theme.textTheme.bodySmall),
              ),
            if (state.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(
                  state.error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
          ],
        ),
      );
    },
  );
}
