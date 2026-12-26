import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/storage.dart';
import '../../../core/widgets.dart';
import '../data/web_library.dart';
import '../domain/music.dart';
import 'import_cubit.dart';
import 'playlist_shelf.dart';

/// Плейлист сервиса и то, что о нём уже известно Walone.
class SyncList {
  const SyncList({
    required this.uri,
    required this.name,
    this.enabled = false,
    this.playlistID,
    this.owner,
    this.seen = const {},
    this.shared = const {},
    this.variants = const {},
  });
  final String uri;
  final String name;
  final bool enabled;

  /// Плейлист Walone, в который добавляются треки.
  final String? playlistID;

  /// Чья это «Моя музыка» VK: у списка нет плейлиста, пока он пуст.
  final String? owner;

  /// Треки, которые уже были предложены: удалённое в Walone не возвращается.
  final Set<String> seen;

  /// Песни, которые в медиатеке уже есть из другого сервиса:
  /// ID в этом сервисе и ID трека Walone.
  final Map<String, String> shared;

  /// Копии, слитые с другим треком: ID в этом сервисе, ID трека Walone
  /// и исходное написание. По нему «from B» не сольётся с прежней «from A».
  final Map<String, Map<String, dynamic>> variants;

  factory SyncList.fromJson(Map<String, dynamic> row) => SyncList(
    uri: row['uri'] as String,
    name: row['name'] as String,
    enabled: row['enabled'] as bool,
    playlistID: row['playlistID'] as String?,
    owner: row['owner'] as String?,
    seen: (row['seen'] as List<dynamic>).cast<String>().toSet(),
    shared: (row['shared'] as Map<String, dynamic>? ?? const {}).cast(),
    variants: (row['variants'] as Map<String, dynamic>? ?? const {}).cast(),
  );
  SyncList copyWith({
    String? uri,
    String? name,
    bool? enabled,
    String? playlistID,
    String? owner,
    Set<String>? seen,
    Map<String, String>? shared,
    Map<String, Map<String, dynamic>>? variants,
  }) => SyncList(
    uri: uri ?? this.uri,
    name: name ?? this.name,
    enabled: enabled ?? this.enabled,
    playlistID: playlistID ?? this.playlistID,
    owner: owner ?? this.owner,
    seen: seen ?? this.seen,
    shared: shared ?? this.shared,
    variants: variants ?? this.variants,
  );
  Map<String, dynamic> toJson() => {
    'uri': uri,
    'name': name,
    'enabled': enabled,
    if (playlistID != null) 'playlistID': playlistID,
    if (owner != null) 'owner': owner,
    'seen': seen.toList(),
    if (shared.isNotEmpty) 'shared': shared,
    if (variants.isNotEmpty) 'variants': variants,
  };
}

class LibrarySyncState {
  const LibrarySyncState({
    this.connected = false,
    this.busy = false,
    this.removing = false,
    this.lists = const [],
    this.checked,
    this.status = '',
    this.error,
  });
  final bool connected;
  final bool busy;

  /// Идёт удаление: прервать его уже нельзя.
  final bool removing;
  final List<SyncList> lists;
  final DateTime? checked;
  final String status;
  final String? error;

  LibrarySyncState copyWith({
    bool? connected,
    bool? busy,
    bool removing = false,
    List<SyncList>? lists,
    DateTime? checked,
    String status = '',
    String? error,
  }) => LibrarySyncState(
    connected: connected ?? this.connected,
    busy: busy ?? this.busy,
    removing: removing,
    lists: lists ?? this.lists,
    checked: checked ?? this.checked,
    status: status,
    error: error,
  );
}

/// Подтягивает новые треки из сервиса. Удалённое в нём остаётся в Walone.
abstract class LibrarySync extends Cubit<LibrarySyncState> {
  LibrarySync(this.importer, this.session, this.store)
    : super(const LibrarySyncState()) {
    importer.claims[session.service] = _claims;
    importer.variants[session.service.toLowerCase()] = () => [
      for (final list in state.lists) ...list.variants.entries,
    ];
    importer.music.onMerged.add(_merged);
  }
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
  void _check() {
    if (_cancelled) throw StateError('Отменено');
  }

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
      // После входа может найтись то, чего раньше не было.
      if (login) importer.music.repository.online.missing.value = const {};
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
                known[session.identity(uri)]?.copyWith(uri: uri, name: name) ??
                    SyncList(uri: uri, name: name),
            // Сервис мог не показать плейлист: отметка и история остаются.
            for (final MapEntry(:key, value: list) in known.entries)
              if (key != session.likedURI &&
                  !present.contains(key) &&
                  (list.enabled || list.seen.isNotEmpty || isArchived(list)))
                list,
          ],
        ),
      );
      // Отметка «Моей музыки» тоже своя у каждого аккаунта: сначала владелец.
      _forAccount(
        state.lists.firstWhere((l) => l.uri == session.likedURI),
        session.playlistKey(session.likedURI),
      );
      await _save();
      var added = 0;
      final skipped = <String>[];
      for (final list in state.lists.where(
        (l) => l.enabled && !isArchived(l),
      )) {
        _check();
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
      _check();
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
    // Плейлист удалён в Walone: сам он не возвращается.
    ({int count, SyncList updated})? deleted() =>
        list.playlistID != null &&
            importer.music.repository.library.playlist(list.playlistID) == null
        ? (
            count: 0,
            updated: SyncList(
              uri: list.uri,
              name: list.name,
              owner: list.owner,
            ),
          )
        : null;
    // Чья «Моя музыка», известно только после её чтения.
    if (list.uri != session.likedURI) {
      if (deleted() case final result?) return result;
    }
    final service = session.service;
    final songs = {
      for (final track in await session.tracks(list.uri))
        track['id'] as String: {
          'song_id': track['id'],
          'name': track['name'],
          'artists': track['artists'],
          'artist': track['artist'],
          'duration': track['duration'],
        },
    };
    _check();
    final key = session.playlistKey(list.uri);
    list = _forAccount(list, key);
    if (deleted() case final result?) return result;
    var target =
        list.playlistID ?? importer.syncPlaylistID(service, list.name, key);
    // Два плейлиста с одним именем не должны слиться в один.
    if (list.playlistID == null &&
        state.lists.any((l) => l.playlistID == target)) {
      target = importer.syncPlaylistID(service, list.uri, key);
    }
    final elsewhere = {
      for (final other in state.lists)
        if (other.uri != list.uri) ...other.seen,
    };
    final source = service.toLowerCase();
    var find = await importer.songFinder(source);
    Map<String, Map<String, dynamic>> variants(Set<String> seen) => {
      ...list.variants,
      for (final MapEntry(key: id, value: song) in songs.entries)
        if (seen.contains(id))
          if (find(song) case final track?
              when !track.sourceIDs.contains('$source:$id') &&
                  !track.sourceIDs.contains('online:$source:$id'))
            id: {...song, 'track': track.id},
    };
    // История прошлых версий вариантов не хранит: берём их из сервиса.
    list = list.copyWith(variants: variants(list.seen));
    _emit(
      state.copyWith(
        status: state.status,
        lists: [
          for (final other in state.lists)
            if (other.uri == list.uri) list else other,
        ],
      ),
    );
    final fresh = [
      for (final MapEntry(key: id, value: song) in songs.entries)
        // Трек из другого списка, которого нет в медиатеке, удалён совсем.
        if (!list.seen.contains(id) &&
            (!elsewhere.contains(id) || find(song) != null))
          song,
    ];
    final count = fresh.isEmpty
        ? 0
        : await importer.addSynced(
            fresh,
            service: service,
            playlistID: target,
            name: list.name,
            onTop: list.uri == session.likedURI,
            check: _check,
          );
    if (fresh.isNotEmpty) find = await importer.songFinder(source);
    final members = {...?_tracksIn(target)};
    return (
      count: count,
      updated: list.copyWith(
        // Пустой плейлист ещё не создан: запоминать нечего.
        playlistID: fresh.isEmpty ? null : target,
        // Трек мог лишь на время пропасть из сервиса.
        seen: {...list.seen, ...songs.keys},
        variants: variants(songs.keys.toSet()),
        shared: {
          ...list.shared,
          for (final MapEntry(key: id, value: song) in songs.entries)
            if (find(song) case final track?
                when track.online &&
                    members.contains(track.id) &&
                    track.sourceID != 'online:$source:$id')
              id: track.id,
        },
      ),
    );
  }

  static final _account = RegExp(r'^vk:playlist:(-?\d+_all)$');

  /// «Моя музыка» аккаунта, в который сейчас не вошли.
  static bool isArchived(SyncList list) => _account.hasMatch(list.uri);

  /// У «Моей музыки» VK общий адрес на все аккаунты, а история и плейлист
  /// свои у каждого: прежний список откладывается до возвращения владельца.
  SyncList _forAccount(SyncList list, String key) {
    final uri = 'vk:playlist:$key';
    // Не VK, или страница не сообщила, чья это музыка.
    if (list.uri != session.likedURI || !_account.hasMatch(uri)) return list;
    final saved = list.owner ?? _account.firstMatch(list.playlistID ?? '')?[1];
    if (saved == key) return list;
    final archived = state.lists.where((l) => l.uri == uri).firstOrNull;
    // Владелец ещё не записан, истории у списка нет.
    if (saved == null && archived == null) return list.copyWith(owner: key);
    final current =
        archived?.copyWith(uri: list.uri, owner: key) ??
        SyncList(uri: list.uri, name: list.name, enabled: true, owner: key);
    _emit(
      state.copyWith(
        status: state.status,
        lists: [
          for (final other in state.lists)
            if (other.uri == list.uri) ...[
              current,
              if (saved != null) list.copyWith(uri: 'vk:playlist:$saved'),
            ] else if (other.uri != uri)
              other,
        ],
      ),
    );
    return current;
  }

  List<String>? _tracksIn(String? playlistID) =>
      importer.music.repository.library.playlist(playlistID)?.trackIDs;

  Map<String, String> _claims() => {
    for (final list in state.lists)
      if (list.shared.isNotEmpty)
        if ({...?_tracksIn(list.playlistID)} case final members)
          for (final MapEntry(key: id, value: track) in list.shared.entries)
            if (members.contains(track))
              track: '${session.service.toLowerCase()}:$id',
  };

  /// Копию сервиса заменил другой трек: список держит теперь его, иначе
  /// «Удалить треки» второго сервиса забрало бы песню у обоих.
  Future<void> _merged(List<({MusicTrack keep, MusicTrack drop})> pairs) async {
    if (isClosed) return;
    final prefix = 'online:${session.service.toLowerCase()}:';
    final keep = {for (final pair in pairs) pair.drop.id: pair.keep.id};
    final own = {
      for (final pair in pairs)
        if (pair.keep.online &&
            !pair.keep.sourceID!.startsWith(prefix) &&
            pair.drop.sourceID!.startsWith(prefix))
          pair.drop.sourceID!.substring(prefix.length): pair.keep.id,
    };
    // У оставшегося трека название тоже могло смениться на более короткое.
    final variants = {
      for (final pair in pairs)
        for (final track in [pair.keep, pair.drop])
          if (track.sourceID?.startsWith(prefix) ?? false)
            track.sourceID!.substring(prefix.length): {
              'name': track.title,
              'artists': track.artists,
              'duration': track.duration,
              'track': pair.keep.id,
            },
    };
    emit(
      state.copyWith(
        status: state.status,
        error: state.error,
        lists: [
          for (final list in state.lists)
            list.copyWith(
              shared: {
                for (final MapEntry(:key, :value) in list.shared.entries)
                  key: keep[value] ?? value,
                for (final MapEntry(:key, :value) in own.entries)
                  if (list.seen.contains(key)) key: value,
              },
              variants: {
                for (final MapEntry(:key, :value) in list.variants.entries)
                  key: {
                    ...value,
                    'track': keep[value['track']] ?? value['track'],
                  },
                for (final MapEntry(:key, :value) in variants.entries)
                  // Самое первое написание точнее нынешнего названия.
                  if (list.seen.contains(key) &&
                      !list.variants.containsKey(key))
                    key: value,
              },
            ),
        ],
      ),
    );
    await _guard(_save);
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
              // Плейлист удалён в Walone и отмечен снова: он нужен целиком.
              list.playlistID != null &&
                      library.playlist(list.playlistID) == null
                  ? SyncList(
                      uri: uri,
                      name: list.name,
                      enabled: enabled,
                      owner: list.owner,
                    )
                  : list.copyWith(enabled: enabled)
            else
              list,
        ],
      ),
    );
    await _guard(_save);
  }

  Future<void> disconnect() async {
    if (state.busy) return;
    await _guard(signOut);
  }

  /// Прерывает обновление и удаляет вход.
  Future<void> signOut() async {
    cancel();
    await _task;
    await _clearLogin();
    // Отметки и история остаются: после входа дубли не появятся.
    _emit(state.copyWith(connected: false, status: 'Вход удалён'));
    await _save();
  }

  Future<void> _clearLogin() {
    // Windows при выходе закрывает все встроенные окна разом.
    if (Platform.isWindows) importer.vk.dispose();
    return session.forget();
  }

  Set<String> get _own {
    final prefix = 'online:${session.service.toLowerCase()}:';
    return {
      for (final track in importer.music.repository.library.tracks)
        if (track.sourceID?.startsWith(prefix) ?? false) track.id,
    };
  }

  /// Песни сервиса, которые нужны и другому: ID трека и ключ у другого.
  Map<String, String> get _wanted => {
    for (final MapEntry(:key, :value) in importer.claims.entries)
      if (key != session.service) ...value(),
  };

  /// Онлайн-треки сервиса в медиатеке. Скачанные файлы и песни, которые есть
  /// в другом сервисе, сюда не входят.
  Set<String> get tracks => _own.difference(_wanted.keys.toSet());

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
    _emit(state.copyWith(busy: true, removing: true, status: 'Удаляем треки…'));
    final own = _own;
    await music.rekeyOnline({
      for (final MapEntry(key: id, value: key) in _wanted.entries)
        if (own.contains(id))
          if (music.repository.library.track(id) case final track?)
            id: MusicTrack.online(
              key: key,
              title: track.title,
              artists: track.artists,
              duration: track.duration,
            ),
    });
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
            SyncList(uri: list.uri, name: list.name, owner: list.owner),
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
    importer.variants.remove(session.service.toLowerCase());
    importer.music.onMerged.remove(_merged);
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
    importer.vkSignOut = signOut;
    importer.vkSearch = _search;
  }
  final VkLibrary player;

  Future<Uri?> _audio(String id, void Function() check) async {
    if (!state.connected) return null;
    final lists = state.lists.where((l) => l.seen.contains(id));
    return lists.isEmpty
        ? null
        : player.audio(id, lists.map((l) => l.uri), check: check);
  }

  Future<List<Map<String, dynamic>>> _search(
    String query,
    void Function() check,
  ) => state.connected
      ? player.search(query, check: check)
      : throw const LoginRequired('VK');

  /// Вход общий с импортом по ссылке: окно импорта закрывается тоже.
  @override
  Future<void> _clearLogin() {
    player.shut();
    return importer.vk.forget();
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
                        if (!LibrarySync.isArchived(list))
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
                if (state.busy) ...[
                  if (!state.removing)
                    TextButton(
                      onPressed: sync.cancel,
                      child: const Text('Отменить'),
                    ),
                ] else if (state.connected) ...[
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
