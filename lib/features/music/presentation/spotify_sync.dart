import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/storage.dart';
import '../../../core/widgets.dart';
import '../data/spotify_session.dart';
import 'import_cubit.dart';
import 'playlist_shelf.dart';

/// Плейлист Spotify и то, что о нём уже известно Walone.
class SpotifyList {
  const SpotifyList({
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

  factory SpotifyList.fromJson(Map<String, dynamic> row) => SpotifyList(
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

class SpotifySyncState {
  const SpotifySyncState({
    this.connected = false,
    this.busy = false,
    this.lists = const [],
    this.checked,
    this.status = '',
    this.error,
  });
  final bool connected;
  final bool busy;
  final List<SpotifyList> lists;
  final DateTime? checked;
  final String status;
  final String? error;

  SpotifySyncState copyWith({
    bool? connected,
    bool? busy,
    List<SpotifyList>? lists,
    DateTime? checked,
    String status = '',
    String? error,
  }) => SpotifySyncState(
    connected: connected ?? this.connected,
    busy: busy ?? this.busy,
    lists: lists ?? this.lists,
    checked: checked ?? this.checked,
    status: status,
    error: error,
  );
}

/// Подтягивает новые треки из Spotify. Удалённое в Spotify остаётся в Walone.
class SpotifySync extends Cubit<SpotifySyncState> {
  SpotifySync(this.importer, this.session, this.store)
    : super(const SpotifySyncState());
  final ImportCubit importer;
  final SpotifySession session;
  final JsonStore store;
  static const interval = Duration(hours: 6);
  Timer? _timer;
  Future<void>? _task;

  Future<void> initialize() async {
    try {
      if (await store.read() case final row?) {
        emit(
          SpotifySyncState(
            connected: row['connected'] as bool,
            checked: DateTime.tryParse(row['checked'] as String? ?? ''),
            lists: [
              for (final list in row['lists'] as List<dynamic>)
                SpotifyList.fromJson(jsonMap(list)),
            ],
          ),
        );
      }
    } catch (_) {
      store.protect();
      emit(
        const SpotifySyncState(
          error: 'Настройки Spotify повреждены. Синхронизация выключена.',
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

  void _emit(SpotifySyncState next) {
    if (!isClosed) emit(next);
  }

  Future<void> _sync(bool login) async {
    _emit(
      state.copyWith(
        busy: true,
        status: login ? 'Войдите в открывшемся окне…' : 'Открываем Spotify…',
      ),
    );
    try {
      await session.start(login: login);
      _emit(state.copyWith(connected: true, status: 'Читаем плейлисты…'));
      final rows = await session.library();
      final known = {for (final list in state.lists) list.uri: list};
      _emit(
        state.copyWith(
          status: 'Читаем плейлисты…',
          lists: [
            known[SpotifySession.likedURI] ??
                const SpotifyList(
                  uri: SpotifySession.likedURI,
                  name: 'Любимые треки',
                  enabled: true,
                ),
            for (final row in rows)
              if ((row['uri'], row['name'])
                  case (final String uri, final String name)
                  when uri.startsWith('spotify:playlist:'))
                SpotifyList(
                  uri: uri,
                  name: name,
                  enabled: known[uri]?.enabled ?? false,
                  playlistID: known[uri]?.playlistID,
                  seen: known[uri]?.seen ?? const {},
                ),
          ],
        ),
      );
      await _save();
      var added = 0;
      for (final list in state.lists.where((l) => l.enabled)) {
        _emit(state.copyWith(status: 'Проверяем «${list.name}»…'));
        final (:count, :updated) = await _update(list);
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
          status: added == 0
              ? 'Новых треков нет'
              : 'Добавлено: ${trackCount(added)}',
        ),
      );
      await _save();
    } on SpotifyLoginRequired catch (error) {
      _emit(state.copyWith(busy: false, connected: false, error: '$error'));
      await _save();
    } catch (error) {
      _emit(
        state.copyWith(
          busy: false,
          error: error is StateError ? error.message : '$error',
        ),
      );
    } finally {
      session.stop();
    }
  }

  Future<({int count, SpotifyList updated})> _update(SpotifyList list) async {
    final library = importer.music.repository.library;
    if (list.playlistID != null && library.playlist(list.playlistID) == null) {
      // Плейлист удалён в Walone: сам он не возвращается.
      return (count: 0, updated: SpotifyList(uri: list.uri, name: list.name));
    }
    final tracks = await session.tracks(list.uri);
    final liked = list.uri == SpotifySession.likedURI;
    final target =
        list.playlistID ??
        importer.spotifyPlaylistID(list.name, list.uri.split(':').last);
    final fresh = [
      for (final track in tracks)
        if (!list.seen.contains(track['id']))
          {
            'song_id': track['id'],
            'name': track['name'],
            'artists': track['artists'],
            'duration': track['duration'],
          },
    ];
    final count = fresh.isEmpty
        ? 0
        : await importer.addSpotify(
            fresh,
            playlistID: target,
            name: list.name,
            onTop: liked,
          );
    return (
      count: count,
      updated: SpotifyList(
        uri: list.uri,
        name: list.name,
        enabled: true,
        // Пустой плейлист ещё не создан: запоминать нечего.
        playlistID: fresh.isEmpty ? list.playlistID : target,
        seen: {for (final track in tracks) track['id'] as String},
      ),
    );
  }

  Future<void> setEnabled(String uri, bool enabled) async {
    if (state.busy) return;
    emit(
      state.copyWith(
        status: enabled ? 'Нажмите «Обновить», чтобы добавить треки' : '',
        lists: [
          for (final list in state.lists)
            if (list.uri == uri)
              SpotifyList(
                uri: uri,
                name: list.name,
                enabled: enabled,
                playlistID: list.playlistID,
                seen: list.seen,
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
      await session.forget();
      // Отметки и история остаются: после входа дубли не появятся.
      emit(state.copyWith(connected: false, status: 'Вход удалён'));
      await _save();
    });
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      _emit(state.copyWith(error: 'Не удалось сохранить настройки Spotify.'));
    }
  }

  void cancel() => session.stop();

  @override
  Future<void> close() async {
    _timer?.cancel();
    cancel();
    await _task;
    return super.close();
  }
}

class SpotifySettings extends StatelessWidget {
  const SpotifySettings({super.key});

  @override
  Widget build(
    BuildContext context,
  ) => BlocBuilder<SpotifySync, SpotifySyncState>(
    builder: (context, state) {
      final sync = context.read<SpotifySync>();
      final theme = Theme.of(context);
      final checked = state.checked?.toLocal();
      final time = checked == null
          ? null
          : '${MaterialLocalizations.of(context).formatShortMonthDay(checked)}, ${TimeOfDay.fromDateTime(checked).format(context)}';
      return SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Spotify', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              state.connected
                  ? 'Новые треки из отмеченных плейлистов добавляются сами. Удалённое в Spotify остаётся в Walone.${time == null ? '' : ' Обновлено $time.'}'
                  : 'Войдите, и «Любимые треки» и плейлисты будут появляться в Walone сами. В Spotify ничего не меняется. Это неофициальный способ: он может перестать работать, если Spotify изменит сайт.',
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
                    child: const Text('Войти в Spotify…'),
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
