import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audio_session/audio_session.dart' show AVAudioSession;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart' show EagerGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show StandardMessageCodec, SystemUiOverlayStyle;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:path/path.dart' as p;

import 'core/appearance.dart' show WaloneGlassHost;
import 'core/design_system.dart';
import 'features/atmosphere/domain/atmosphere.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/atmosphere/presentation/atmosphere_page.dart'
    show AmbientLayerCard, AtmosphereBar;
import 'features/atmosphere/presentation/sound_scene.dart';
import 'features/music/data/mobile_sources.dart';
import 'features/music/data/online_audio.dart' show OnlineUnavailable;
import 'features/music/data/shared_audio.dart';
import 'features/music/data/public_media.dart';
import 'features/music/domain/music.dart';
import 'features/profile/presentation/profile_page.dart';
import 'features/music/domain/import.dart'
    show ImportProvider, MusicLink, searchTitle;
import 'features/music/presentation/import_messages.dart';
import 'features/music/presentation/import_cubit.dart';
import 'features/music/presentation/library_sync.dart';
import 'features/music/presentation/offline_bar.dart';
import 'features/music/presentation/music_cubit.dart';
import 'features/music/presentation/music_dialogs.dart' show TrackEditDialog;
import 'features/music/presentation/now_playing.dart' show NowPlaying;
import 'features/music/presentation/online_results.dart';
import 'features/music/presentation/online_sources.dart';
import 'features/music/presentation/playlist_exchange.dart';
import 'features/music/presentation/playlist_picker.dart';
import 'features/music/presentation/playlist_shelf.dart';
import 'features/music/presentation/track_cover.dart';
import 'features/music/presentation/wave_controls.dart';
import 'features/statistics/domain/activity.dart';
import 'features/settings/presentation/settings_page.dart'
    show AppearanceSettings;
import 'features/statistics/presentation/statistics_cubit.dart';
import 'features/statistics/presentation/statistics_page.dart'
    show PeriodPicker, PeriodStatistics, TopPlaylists, WeekBars;
import 'features/timer/presentation/android_timer_controls.dart';
import 'features/timer/presentation/sleep_timer_button.dart';
import 'features/timer/presentation/sleep_timer_cubit.dart';
import 'features/timer/presentation/timer_page.dart';

import 'playback_session.dart';
import 'widget_favorites.dart';

part 'mobile_player.dart';
part 'mobile_share.dart';
part 'mobile_stats.dart';
part 'mobile_track_menu.dart';

extension on BuildContext {
  bool get russian => Localizations.localeOf(this).languageCode == 'ru';
  String text(String ru, String en) => russian ? ru : en;
}

class MobileWorkspace extends StatefulWidget {
  const MobileWorkspace({super.key});
  @override
  State<MobileWorkspace> createState() => _MobileWorkspaceState();
}

class _MobileWorkspaceState extends State<MobileWorkspace> {
  int index = 0;
  final _library = GlobalKey<_LibraryState>();
  void select(int value) => setState(() => index = value);

  void _findOther(MusicTrack track) {
    select(1);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _library.currentState?._findOther(track),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabs = [
      (
        Icons.timer_outlined,
        Icons.timer_rounded,
        context.text('Фокус', 'Focus'),
      ),
      (
        Icons.music_note_outlined,
        Icons.music_note_rounded,
        context.text('Музыка', 'Music'),
      ),
      (Icons.air, Icons.air, context.text('Атмосфера', 'Sounds')),
      (
        Icons.bar_chart_outlined,
        Icons.bar_chart_rounded,
        context.text('Статистика', 'Stats'),
      ),
    ];
    final wide = MediaQuery.sizeOf(context).width >= 720;
    // Контекст всего экрана: мини-плеер при повороте создаётся заново.
    void open() => _openPlayer(context, _findOther);
    final scaffold = Scaffold(
      body: SafeArea(
        // Сцена «Фокуса» заходит под строку состояния.
        top: index != 0,
        child: Row(
          children: [
            if (wide)
              NavigationRail(
                selectedIndex: index,
                onDestinationSelected: select,
                labelType: NavigationRailLabelType.all,
                destinations: [
                  for (final (icon, selected, label) in tabs)
                    NavigationRailDestination(
                      icon: Icon(icon),
                      selectedIcon: Icon(selected),
                      label: Text(label),
                    ),
                ],
              ),
            Expanded(
              child: Column(
                children: [
                  Expanded(
                    child: switch (index) {
                      0 => TimerPage(
                        russian: context.russian,
                        header: _Header(title: tabs[0].$3),
                      ),
                      1 => _Library(
                        key: _library,
                        // Внутри Scaffold клавиатуры уже не видно.
                        typing: MediaQuery.viewInsetsOf(context).bottom > 0,
                      ),
                      2 => const _Sounds(),
                      _ => const _Stats(),
                    },
                  ),
                  if (wide) _Player(onOpen: open),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: wide
          ? null
          // Плеер и вкладки — одна панель; открытая вкладка лежит на клавише.
          : Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _Player(docked: true, onOpen: open),
                  NavigationBar(
                    height: 68,
                    backgroundColor: Colors.transparent,
                    indicatorColor: Colors.transparent,
                    selectedIndex: index,
                    onDestinationSelected: select,
                    destinations: [
                      for (final (icon, selected, label) in tabs)
                        NavigationDestination(
                          icon: SizedBox.square(
                            dimension: 36,
                            child: Icon(icon),
                          ),
                          selectedIcon: KeyCap(
                            size: 36,
                            child: Icon(
                              selected,
                              size: 22,
                              color: WaloneDesign.keyInk,
                            ),
                          ),
                          label: label,
                        ),
                    ],
                  ),
                ],
              ),
            ),
    );
    // «Фокус» задаёт свои значки поверх; остальным вкладкам нужен цвет темы,
    // иначе останутся светлые от тёмной сцены.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: Theme.of(context).brightness == Brightness.dark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark,
      child: _ShareReceiver(child: scaffold),
    );
  }
}

/// Название вкладки и общие кнопки: таймер сна и профиль.
class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    this.actions = const [],
    this.output = false,
    this.sleep = true,
  });
  final String title;
  final List<Widget> actions;

  /// Куда выводится звук: только на iPhone.
  final bool output;

  /// Показывать таймер сна и выключенным; в «Музыке» он есть в плеере.
  final bool sleep;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 56,
    child: Row(
      children: [
        Expanded(
          child: DefaultTextStyle.merge(
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
            child: output && Platform.isIOS
                ? _OutputTitle(title)
                : Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ),
        if (output && Platform.isIOS) const _AirPlayButton(),
        ...actions,
        if (sleep || context.watch<SleepTimerCubit>().state != null)
          SleepTimerButton(russian: context.russian),
        IconButton(
          tooltip: context.text('Профиль и устройства', 'Profile and devices'),
          onPressed: () => _openMenu(context),
          icon: const Icon(Icons.account_circle_outlined),
        ),
      ],
    ),
  );
}

void _openMenu(BuildContext context) {
  final access = context.read<ProfileAccess?>();
  final favorites = context.read<PlaybackSession?>() != null;
  final sources = context.read<MobileSources?>();
  final themed = WaloneGlassHost.maybeOf(context) != null;
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      // Лист закрывается до перехода: «Назад» вернёт на вкладку.
      void Function() go(void Function() action) => () {
        Navigator.pop(sheet);
        action();
      };
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (themed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.palette_outlined),
                  title: Text(context.text('Вид', 'Appearance')),
                  subtitle: Text(
                    context.text('Тема и цвет', 'Theme and accent colour'),
                  ),
                  onTap: go(() => _openAppearance(context)),
                ),
              if (sources != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.library_music_outlined),
                  title: Text(
                    context.text('Источники музыки', 'Music sources'),
                  ),
                  onTap: go(() => _openSources(context, sources)),
                ),
              if (access != null) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.devices_rounded),
                  title: Text(
                    context.text('Подключить устройство', 'Connect a device'),
                  ),
                  subtitle: Text(
                    context.text(
                      'Музыка и статистика по Wi-Fi',
                      'Music and statistics over Wi-Fi',
                    ),
                  ),
                  onTap: go(
                    () => openDeviceSetup(
                      context,
                      access.backups,
                      context.russian,
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.account_circle_outlined),
                  title: Text(
                    context.text('Профиль и копии', 'Profile and backups'),
                  ),
                  onTap: go(
                    () => openProfile(context, access, context.russian),
                  ),
                ),
              ],
              if (favorites)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.widgets_outlined),
                  title: Text(
                    context.text('Избранное для виджета', 'Widget favorites'),
                  ),
                  subtitle: Text(
                    context.text(
                      'Плейлисты и наборы звуков',
                      'Playlists and sound presets',
                    ),
                  ),
                  onTap: go(() => _chooseFavorites(context)),
                ),
              if (Platform.isAndroid)
                AndroidTimerControls(russian: context.russian),
            ],
          ),
        ),
      );
    },
  );
}

Future<String?> _askName(BuildContext context, String title, String name) =>
    showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: TextFormField(
          initialValue: name,
          maxLength: 80,
          autofocus: true,
          onChanged: (v) => name = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name.trim()),
            child: Text(context.text('Сохранить', 'Save')),
          ),
        ],
      ),
    );

Future<void> _chooseFavorites(BuildContext context) async {
  final favorites = context.read<PlaybackSession>().favorites;
  final items = favorites.available;
  final keys = favorites.selected.map((item) => item.key).toSet();
  final save = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(context.text('Избранное для виджета', 'Widget favorites')),
        content: SizedBox(
          width: 360,
          child: items.isEmpty
              ? Text(
                  context.text(
                    'Добавьте треки в плейлист или сохраните набор на вкладке «Атмосфера».',
                    'Add tracks to a playlist or save a preset in Sounds.',
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      context.text(
                        'Выберите до четырёх кнопок в нужном порядке.',
                        'Select up to four buttons in order.',
                      ),
                    ),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: items.length,
                        itemBuilder: (_, index) {
                          final item = items[index];
                          final checked = keys.contains(item.key);
                          return CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            secondary: Icon(
                              item.key.startsWith('playlist:')
                                  ? Icons.queue_music
                                  : Icons.graphic_eq,
                            ),
                            title: Text(
                              checked
                                  ? '${keys.toList().indexOf(item.key) + 1}. ${item.name}'
                                  : item.name,
                            ),
                            value: checked,
                            onChanged:
                                !checked && keys.length >= WidgetFavorites.limit
                                ? null
                                : (_) => update(() {
                                    if (!keys.remove(item.key)) {
                                      keys.add(item.key);
                                    }
                                  }),
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          if (items.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.text('Сохранить', 'Save')),
            ),
        ],
      ),
    ),
  );
  if (save != true || favorites.isClosed) return;
  try {
    await favorites.save(keys);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.text(
              'Не удалось сохранить избранное',
              'Could not save favorites',
            ),
          ),
        ),
      );
    }
  }
}

class _Library extends StatefulWidget {
  const _Library({super.key, this.typing = false});

  /// Открыта клавиатура: места хватает только поиску и списку.
  final bool typing;
  @override
  State<_Library> createState() => _LibraryState();
}

class _LibraryState extends State<_Library> {
  final _search = TextEditingController();
  Map<String, Future<List<MusicTrack>>>? _found;

  /// Онлайн-трек, которому ищут другую запись.
  MusicTrack? _replacing;

  /// Открытая полка: 1 — плейлисты, 2 — исполнители, 0 — список треков.
  int _shelf = 0;

  /// Отмеченные долгим нажатием; пока они есть, нажатие отмечает следующие.
  final _picked = <String>{};
  bool _allMatches = false;

  /// Шапка переезжает между списками вместе с полем поиска и его фокусом.
  final _header = GlobalKey();

  late final _online = context.read<MusicCubit>().repository.online;
  late final _availability = Listenable.merge([
    _online.offline,
    _online.cached,
    context.read<MusicCubit>().downloads,
  ]);

  @override
  void initState() {
    super.initState();
    _availability.addListener(_changed);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _downloadAll(List<MusicTrack> tracks) async {
    final messenger = ScaffoldMessenger.of(context);
    final russian = context.russian;
    final result = await context.read<MusicCubit>().downloadAll(tracks);
    if (result == null || !messenger.mounted) return;
    final (:saved, :failed, :error) = result;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          [
            russian ? 'Скачано: $saved.' : 'Downloaded: $saved.',
            if (failed > 0)
              russian ? 'Не удалось: $failed.' : 'Failed: $failed.',
            ?error,
          ].join(' '),
        ),
      ),
    );
  }

  void _openShelf(int shelf) {
    setState(() {
      _picked.clear();
      _search.clear();
      _found = null;
      _replacing = null;
      _shelf = shelf;
    });
    _closeHidden();
  }

  /// Пока видна полка, плейлист не выбран: иначе поиск, меню и новые файлы
  /// попадали бы в скрытый. Выбрать его мог и закончившийся импорт.
  void _closeHidden() {
    final music = context.read<MusicCubit>();
    if (_shelf > 0 && music.state.library.selectedID != allMusicID) {
      music.select(allMusicID);
    }
  }

  @override
  void dispose() {
    _download?.close();
    _availability.removeListener(_changed);
    _search.dispose();
    super.dispose();
  }

  // Запрос уходит в сеть только по явному действию, а не с каждой буквой.
  void _searchOnline() {
    final sources = context.read<MobileSources?>();
    final query = _search.text.trim();
    if (sources == null || query.isEmpty) return;
    FocusScope.of(context).unfocus();
    final found = sources.search(query);
    for (final results in found.values) {
      results.ignore();
    }
    setState(() {
      _found = found;
      _allMatches = false;
    });
  }

  void _clearSearch() => setState(() {
    _search.clear();
    _found = null;
    _replacing = null;
  });

  void _findOther(MusicTrack track) {
    _picked.clear();
    _shelf = 0;
    _replacing = track;
    _search.text = [
      ?track.artists.firstOrNull,
      searchTitle(track.title),
    ].join(' ');
    _searchOnline();
  }

  Widget _pickedBar(
    MusicCubit music,
    MusicLibrary library,
    List<MusicTrack> tracks, {
    required bool busy,
  }) => Row(
    children: [
      IconButton(
        tooltip: context.text('Закончить выделение', 'Cancel selection'),
        onPressed: () => setState(_picked.clear),
        icon: const Icon(Icons.close),
      ),
      Expanded(
        child: Text(
          context.text(
            'Выбрано: ${_picked.length}',
            'Selected: ${_picked.length}',
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      IconButton(
        tooltip: context.text('Выделить все', 'Select all'),
        onPressed: () =>
            setState(() => _picked.addAll(tracks.map((t) => t.id))),
        icon: const Icon(Icons.select_all),
      ),
      IconButton(
        tooltip: context.text('Добавить в плейлист', 'Add to playlist'),
        onPressed: busy || library.playlists.isEmpty
            ? null
            : () async {
                final id = await showDialog<String>(
                  context: context,
                  builder: (dialog) => SimpleDialog(
                    title: Text(
                      context.text('Добавить в плейлист', 'Add to playlist'),
                    ),
                    children: [
                      for (final p in library.playlists)
                        SimpleDialogOption(
                          onPressed: () => Navigator.pop(dialog, p.id),
                          child: Text(p.name),
                        ),
                    ],
                  ),
                );
                if (id == null) return;
                await music.addToPlaylist({..._picked}, id);
                if (mounted) setState(_picked.clear);
              },
        icon: const Icon(Icons.playlist_add),
      ),
      IconButton(
        tooltip: context.text('Удалить из медиатеки', 'Delete from library'),
        onPressed: busy
            ? null
            : () async {
                if (!await _confirm(
                  context,
                  context.text(
                    'Удалить выбранные треки (${_picked.length}) из медиатеки и всех плейлистов? Удаление передастся при обмене.',
                    'Delete ${_picked.length} selected tracks from the library and all playlists? Deletion will sync.',
                  ),
                )) {
                  return;
                }
                await music.removeTracks({..._picked});
                if (mounted) setState(_picked.clear);
              },
        icon: const Icon(Icons.delete_outline),
      ),
    ],
  );

  DirectAudio? _download;

  Future<void> _addLink(BuildContext context) async {
    final music = context.read<MusicCubit>();
    var input = '';
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(context.text('Ссылка на аудиофайл', 'Audio file link')),
        content: TextField(
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: const InputDecoration(hintText: 'https://…/track.mp3'),
          onChanged: (value) => input = value,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.text('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, input),
            child: Text(context.text('Скачать', 'Download')),
          ),
        ],
      ),
    );
    if (url == null ||
        !context.mounted ||
        music.state.importing ||
        music.offline.value) {
      return;
    }
    final library = music.state.library;
    final target = library.isSavedPlaylist(library.selectedID)
        ? library.selectedID
        : allMusicID;
    final download = _download = DirectAudio();
    music.setImporting(true);
    Directory? root;
    try {
      final uri = mediaUri(url);
      root = await Directory.systemTemp.createTemp('walone-audio-');
      final file = await download.download(uri, root);
      if (!mounted || music.isClosed || _download == null) return;
      final track = await music.repository.prepareFile(
        file.path,
        title: p.basenameWithoutExtension(uri.pathSegments.last),
      );
      try {
        if (mounted && !music.isClosed && _download != null) {
          await music.accept([track], playlistID: target);
        }
      } finally {
        await music.repository.discard([track]);
      }
    } catch (_) {
      if (context.mounted && _download != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              context.text(
                'Не удалось скачать аудио. Нужна прямая HTTPS-ссылка на файл до 2 ГиБ.',
                'Could not download audio. Use a direct HTTPS file link up to 2 GiB.',
              ),
            ),
          ),
        );
      }
    } finally {
      download.close();
      _download = null;
      if (!music.isClosed) music.setImporting(false);
      if (root != null) {
        try {
          await root.delete(recursive: true);
        } on FileSystemException {
          // Временные файлы также очищает система.
        }
      }
    }
  }

  /// Плейлист Spotify по ссылке или CSV из Exportify: треки играют онлайн.
  Future<void> _importSpotify({required bool csv}) async {
    final importer = context.read<ImportCubit>();
    final messenger = ScaffoldMessenger.of(context);
    void say(String text) {
      if (!messenger.mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }

    // Пока выбирали файл или вводили ссылку, мог начаться другой импорт.
    final wait = context.text(
      'Дождитесь окончания импорта',
      'Wait for the current import to finish',
    );
    final started = context.text(
      'Импортируем… Звук трека ищется при запуске: название и исполнители уходят в SoundCloud, YouTube и VK, если вы вошли.',
      'Importing… Audio is found on play: title and artists are sent to SoundCloud, YouTube, and VK if signed in.',
    );
    final russian = context.russian;
    bool busy() => importer.state.busy || importer.music.state.importing;
    // Спрашивать о написании каждого исполнителя на телефоне незачем.
    Future<String?> artist(String _, List<String> matches) async =>
        matches.first;
    if (csv) {
      final file = await openFile(
        acceptedTypeGroups: const [
          // Android не всегда знает тип CSV, поэтому подходит любой файл.
          XTypeGroup(
            label: 'CSV',
            mimeTypes: ['*/*'],
            uniformTypeIdentifiers: ['public.data'],
          ),
        ],
      );
      if (file == null) return;
      if (busy()) return say(wait);
      say(started);
      await importer.importTrackList(file.path, chooseArtist: artist);
    } else {
      final link = await _askSpotifyLink(context);
      if (link == null) return;
      if (busy()) return say(wait);
      say(started);
      await importer.remote(
        ImportProvider.spotify,
        link,
        limit: 0,
        online: true,
        chooseArtist: artist,
      );
    }
    final result = importer.state;
    say(importMessage(result.error ?? result.status, russian: russian));
  }

  Future<void> _add(BuildContext context) async {
    final music = context.read<MusicCubit>();
    if (music.state.importing) return;
    // Плейлист могут закрыть, пока файлы выбираются и читаются.
    final library = music.state.library;
    final target = library.isSavedPlaylist(library.selectedID)
        ? library.selectedID
        : allMusicID;
    music.setImporting(true);
    try {
      final files = await openFiles(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Audio',
            mimeTypes: ['audio/*'],
            uniformTypeIdentifiers: ['public.audio'],
          ),
        ],
      );
      for (final file in files) {
        if (music.isClosed) return;
        final track = await music.repository.prepareFile(file.path);
        try {
          await music.accept([track], playlistID: target);
        } catch (_) {
          await music.repository.discard([track]);
          rethrow;
        }
      }
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (!music.isClosed) music.setImporting(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final (library, busy, error) = context.select(
      (MusicCubit c) => (c.state.library, c.state.importing, c.state.error),
    );
    if (music.storageError case final message?) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: SelectableText(message),
      );
    }
    final selected = library.trackID;
    final saved = library.isSavedPlaylist(library.selectedID);
    final opened = library.playlist(library.selectedID);
    final playlist = opened?.id ?? allMusicID;
    // Вкладка следует из открытого: все треки, плейлист или исполнитель.
    final kind = playlist == allMusicID
        ? 0
        : saved
        ? 1
        : 2;
    final shelf = _shelf > 0;
    final query = _search.text.trim().toLowerCase();
    final whole = kind > 0 ? library.tracksIn(playlist) : library.tracks;
    final offline = music.offline.value;
    final all = music.visible(whole);
    final matches = query.isEmpty
        ? all
        : all
              .where(
                (t) => '${t.title} ${t.artist}'.toLowerCase().contains(query),
              )
              .toList();
    // Своё сверху, но длинный список увёл бы выдачу из интернета за экран.
    final tracks = _replacing != null
        ? const <MusicTrack>[]
        : _found != null && !_allMatches
        ? matches.take(5).toList()
        : matches;
    // Убранное из открытого списка не остаётся отмеченным.
    _picked.retainAll(all.map((t) => t.id));
    final sources = context.read<MobileSources?>();
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final covers = music.repository.covers;
    final shuffle = library.shuffle;
    final playing = context.select(
      (MusicCubit c) => c.state.active && library.playingID == playlist,
    );
    final loading = context.select((MusicCubit c) => c.state.loading);
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _Header(
          title: context.text('Музыка', 'Music'),
          sleep: false,
          actions: [
            OfflineButton(music: music, russian: context.russian),
            PopupMenuButton<String>(
              enabled: !busy,
              icon: const Icon(Icons.add),
              tooltip: context.text('Плейлисты и файлы', 'Playlists and files'),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'files',
                  child: Text(context.text('Добавить файлы', 'Add files')),
                ),
                if (!offline)
                  PopupMenuItem(
                    value: 'audioLink',
                    child: Text(
                      context.text('Ссылка на аудиофайл', 'Audio file link'),
                    ),
                  ),
                if (context.read<ImportCubit?>() != null) ...[
                  PopupMenuItem(
                    value: 'spotify',
                    child: Text(
                      context.text(
                        'Плейлист Spotify по ссылке',
                        'Spotify playlist by link',
                      ),
                    ),
                  ),
                  PopupMenuItem(
                    value: 'csv',
                    child: Text(
                      context.text(
                        'Импорт CSV из Spotify',
                        'Import Spotify CSV',
                      ),
                    ),
                  ),
                ],
                if (context.read<SpotifySync?>() != null)
                  PopupMenuItem(
                    value: 'account',
                    child: Text(
                      context.text('Войти в Spotify', 'Spotify account'),
                    ),
                  ),
                PopupMenuItem(
                  value: 'create',
                  child: Text(
                    context.text('Создать плейлист', 'Create playlist'),
                  ),
                ),
                PopupMenuItem(
                  value: 'exchange',
                  child: Text(
                    context.text('Обмен плейлистами', 'Share playlists'),
                  ),
                ),
                if (saved && !shelf)
                  PopupMenuItem(
                    value: 'rename',
                    child: Text(context.text('Переименовать', 'Rename')),
                  ),
                if (saved && !shelf)
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      context.text('Удалить плейлист', 'Delete playlist'),
                    ),
                  ),
              ],
              onSelected: (action) async {
                if (action == 'files') {
                  await _add(context);
                } else if (action == 'audioLink') {
                  await _addLink(context);
                } else if (action == 'spotify' || action == 'csv') {
                  await _importSpotify(csv: action == 'csv');
                } else if (action == 'account') {
                  _openSources(context, context.read<MobileSources>());
                } else if (action == 'exchange') {
                  await showPlaylistExchange(
                    context,
                    music,
                    russian: context.russian,
                  );
                } else if (action == 'delete') {
                  if (await _confirm(
                    context,
                    context.text(
                      'Удалить плейлист? Треки останутся в медиатеке. Удаление передастся при обмене.',
                      'Delete playlist? Tracks stay in the library. Deletion will sync.',
                    ),
                  )) {
                    await music.deletePlaylist(playlist);
                  }
                } else {
                  final id = action == 'rename' ? playlist : null;
                  final name = id == null ? '' : library.playlist(id)!.name;
                  final result = await _askName(
                    context,
                    context.text('Название плейлиста', 'Playlist name'),
                    name,
                  );
                  if (result != null && result.isNotEmpty) {
                    // Новый плейлист сразу открывается.
                    if (id == null && mounted) {
                      setState(() {
                        _search.clear();
                        _found = null;
                        _shelf = 0;
                      });
                    }
                    await music.savePlaylist(result, id: id);
                  }
                }
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            // Поиск идёт по трекам, поэтому закрывает полку.
            onChanged: (value) => setState(() {
              _found = null;
              if (value.trim().isEmpty) _replacing = null;
              _shelf = 0;
            }),
            onSubmitted: (_) => _searchOnline(),
            decoration: InputDecoration(
              hintText: context.text('Найти трек', 'Find a track'),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: query.isEmpty
                  ? sources == null
                        ? null
                        : IconButton(
                            tooltip: context.text(
                              'Откуда брать звук',
                              'Audio sources',
                            ),
                            onPressed: () => _openSources(context, sources),
                            icon: const Icon(Icons.tune),
                          )
                  : IconButton(
                      tooltip: context.text('Очистить поиск', 'Clear search'),
                      onPressed: _clearSearch,
                      icon: const Icon(Icons.close),
                    ),
            ),
          ),
        ),
        if (query.isEmpty && _picked.isEmpty)
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                for (final (i, label) in [
                  context.text('Треки', 'Tracks'),
                  context.text('Плейлисты', 'Playlists'),
                  context.text('Исполнители', 'Artists'),
                ].indexed)
                  ButtonSegment(
                    value: i,
                    label: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              selected: {shelf ? _shelf : kind},
              // Повторное нажатие возвращает из плейлиста к полке.
              emptySelectionAllowed: true,
              onSelectionChanged: (value) {
                final tab = value.firstOrNull ?? kind;
                if (tab > 0) return _openShelf(tab);
                setState(() => _shelf = 0);
                if (kind > 0) music.select(allMusicID);
              },
            ),
          ),
        const SizedBox(height: 8),
        if (_replacing case final old?)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              context.text(
                'Выберите запись вместо «${old.title}». Она займёт его место во всех плейлистах.',
                'Choose a version to replace “${old.title}” in all playlists.',
              ),
              style: text.bodyMedium?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
        if (!shelf &&
            _found == null &&
            kind == 0 &&
            query.isEmpty &&
            !widget.typing &&
            !offline &&
            tracks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: WaveCard(music: music, russian: context.russian),
          ),
        if (_picked.isNotEmpty)
          _pickedBar(music, library, tracks, busy: busy)
        else if (!shelf && _replacing == null)
          Row(
            children: [
              if (kind > 0 && query.isEmpty)
                IconButton(
                  tooltip: context.text('Назад', 'Back'),
                  onPressed: () => _openShelf(kind),
                  icon: const Icon(Icons.arrow_back),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (kind > 0)
                      Text(
                        opened!.name,
                        style: text.titleLarge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    Text(
                      context.text(
                        query.isEmpty
                            ? trackCount(matches.length)
                            : 'В медиатеке: ${matches.length}',
                        query.isEmpty
                            ? 'Tracks: ${matches.length}'
                            : 'In library: ${matches.length}',
                      ),
                      style: text.bodyMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (kind > 0 &&
                  query.isEmpty &&
                  !offline &&
                  music.downloads.value == null &&
                  whole.any((t) => t.online))
                IconButton(
                  tooltip: context.text('Скачать всё', 'Download all'),
                  onPressed: busy ? null : () => _downloadAll(whole),
                  icon: const Icon(Icons.download_outlined),
                ),
              if (tracks.isNotEmpty && query.isEmpty)
                OutlinedButton.icon(
                  icon: Icon(
                    playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 20,
                  ),
                  label: Text(
                    playing
                        ? context.text('Пауза', 'Pause')
                        : context.text('Слушать', 'Play'),
                  ),
                  onPressed: () => playing
                      ? music.pause()
                      : library.playingID == playlist &&
                            tracks.any((t) => t.id == selected)
                      ? music.play()
                      : music.play(
                          trackID:
                              tracks[shuffle
                                      ? Random().nextInt(tracks.length)
                                      : 0]
                                  .id,
                          playlistID: playlist,
                        ),
                ),
            ],
          ),
        if (library.tracks.isEmpty && query.isEmpty && !shelf) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              context.text(
                'Здесь появится ваша музыка. Найдите песню через поиск сверху, добавьте файлы или заберите медиатеку с компьютера.',
                'Your music will appear here. Search for a song, add files or bring your library from a computer.',
              ),
              textAlign: TextAlign.center,
            ),
          ),
          if (context.read<ProfileAccess?>() case final access?)
            OutlinedButton.icon(
              onPressed: () =>
                  openDeviceSetup(context, access.backups, context.russian),
              icon: const Icon(Icons.devices_rounded),
              label: Text(
                context.text('Подключить компьютер', 'Connect a computer'),
              ),
            ),
          const SizedBox(height: 8),
        ],
        if (library.tracks.isEmpty && query.isEmpty && !shelf)
          FilledButton.icon(
            onPressed: busy ? null : () => _add(context),
            icon: const Icon(Icons.add),
            label: Text(context.text('Добавить файлы', 'Add files')),
          ),
        OfflineBar(
          music: music,
          shown: all.length,
          total: whole.length,
          russian: context.russian,
        ),
        if (busy) const LinearProgressIndicator(),
        if (busy && _download != null)
          TextButton(
            onPressed: () {
              _download?.close();
              _download = null;
            },
            child: Text(context.text('Отменить загрузку', 'Cancel download')),
          ),
        if (error != null)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
            ),
            child: Text(error),
          ),
      ],
    );
    final more = _replacing == null && tracks.length < matches.length;
    final list = SliverList.builder(
      itemCount:
          tracks.length +
          (more || query.isNotEmpty && sources != null && _found == null
              ? 1
              : 0),
      itemBuilder: (context, i) {
        if (i == tracks.length && more) {
          return TextButton(
            onPressed: () => setState(() => _allMatches = true),
            child: Text(
              context.text(
                'Показать все: ${matches.length}',
                'Show all: ${matches.length}',
              ),
            ),
          );
        }
        if (i == tracks.length) {
          return ListTile(
            leading: const Icon(Icons.travel_explore),
            title: Text(context.text('Искать в интернете', 'Search online')),
            onTap: _searchOnline,
          );
        }
        final track = tracks[i];
        final current = selected == track.id;
        final picked = _picked.contains(track.id);
        void pick() => setState(
          () => picked ? _picked.remove(track.id) : _picked.add(track.id),
        );
        void menu() => _trackMenu(
          context,
          track,
          playlist,
          onFindOther: _findOther,
          sortable: saved && query.isEmpty && !offline,
        );
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: ListTile(
            selected: current || picked,
            selectedTileColor: colors.primaryContainer,
            selectedColor: colors.onPrimaryContainer,
            contentPadding: const EdgeInsets.only(left: 8),
            horizontalTitleGap: 12,
            leading: TrackCover(
              covers: covers,
              track: track,
              size: 48,
              radius: 8,
              overlay: (covered) => current
                  ? ColoredBox(
                      color: covered ? Colors.black54 : Colors.transparent,
                      child: Icon(
                        Icons.graphic_eq,
                        color: covered ? Colors.white : colors.primary,
                      ),
                    )
                  : covered
                  ? const SizedBox.shrink()
                  : const Icon(Icons.music_note_rounded),
            ),
            title: Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                letterSpacing: 0,
              ),
            ),
            subtitle: track.artist.isEmpty
                ? null
                : Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      letterSpacing: 0,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
            onTap: _picked.isEmpty
                ? () => music.play(trackID: track.id, playlistID: playlist)
                : pick,
            onLongPress: busy ? null : pick,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TrackBadge(
                  track: track,
                  repository: music.repository,
                  loading: current && loading,
                  russian: context.russian,
                ),
                if (_picked.isNotEmpty)
                  Checkbox(value: picked, onChanged: (_) => pick())
                else
                  IconButton(
                    tooltip: context.text('Действия с треком', 'Track actions'),
                    onPressed: busy ? null : menu,
                    icon: const Icon(Icons.more_vert),
                  ),
              ],
            ),
          ),
        );
      },
    );
    final header = Padding(
      key: _header,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: actions,
    );
    // Телефон боком: закреплённая шапка не оставила бы места списку. Смотрим
    // на экран, а не на остаток над клавиатурой: переезд поля сбил бы ввод.
    // Крупный шрифт растягивает шапку так же.
    final low =
        MediaQuery.sizeOf(context).height <
        MediaQuery.textScalerOf(context).scale(14) / 14 * 500;
    final head = low ? SliverToBoxAdapter(child: header) : null;
    final page = Column(
      children: [
        if (!low) header,
        Expanded(
          // Подсветка трека рисуется на своём Material и обрезается вместе со
          // списком: на общем она вылезала бы под закреплённую шапку.
          child: Material(
            type: MaterialType.transparency,
            child: shelf && query.isEmpty
                ? CustomScrollView(
                    key: ValueKey(_shelf),
                    slivers: [
                      ?head,
                      // Подписка своя и без позиции трека: иначе вся вкладка
                      // строилась бы заново несколько раз в секунду.
                      Builder(
                        builder: (context) {
                          context.select(
                            (MusicCubit c) => (c.state.library, c.state.active),
                          );
                          return PlaylistShelf(
                            russian: context.russian,
                            music: music,
                            state: music.state,
                            artists: _shelf == 2,
                            query: '',
                            onOpen: (id) {
                              if (busy) return;
                              music.select(id);
                              setState(() => _shelf = 0);
                            },
                          );
                        },
                      ),
                    ],
                  )
                : _found == null
                ? CustomScrollView(
                    key: ValueKey(playlist),
                    slivers: [?head, list],
                  )
                : CustomScrollView(
                    slivers: [
                      ?head,
                      list,
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                        sliver: SliverToBoxAdapter(
                          child: Text(
                            context.text('В интернете', 'Online'),
                            style: text.titleSmall,
                          ),
                        ),
                      ),
                      OnlineResults(
                        russian: context.russian,
                        results: _found!,
                        music: music,
                        library: library,
                        playlist: library.playlist(playlist)!,
                        replacing: _replacing,
                        onReplaced: _clearSearch,
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
    // «Назад» закрывает поиск, потом плейлист, а не приложение.
    return PopScope(
      canPop: query.isEmpty && _picked.isEmpty && (shelf || kind == 0),
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (_picked.isNotEmpty) {
          setState(_picked.clear);
        } else if (query.isNotEmpty) {
          _clearSearch();
        } else {
          _openShelf(kind);
        }
      },
      child: BlocListener<MusicCubit, MusicState>(
        listenWhen: (a, b) => a.library.selectedID != b.library.selectedID,
        listener: (_, _) {
          _closeHidden();
          // Отмеченное относилось к прежнему списку: в новом его не видно.
          if (_picked.isNotEmpty) setState(_picked.clear);
        },
        child: page,
      ),
    );
  }
}

void _openAppearance(BuildContext context) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (context) => Scaffold(
      appBar: AppBar(title: Text(context.text('Вид', 'Appearance'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(12),
          children: [
            AppearanceSettings(russian: context.russian, depth: false),
          ],
        ),
      ),
    ),
  ),
);

void _openSources(BuildContext context, MobileSources sources) {
  // Новый экран лежит выше провайдеров профиля.
  final spotify = context.read<SpotifySync?>();
  Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (context) => Scaffold(
        appBar: AppBar(title: Text(context.text('Источники', 'Audio sources'))),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              if (spotify != null) ...[
                BlocProvider.value(
                  value: spotify,
                  child: LibrarySyncSettings<SpotifySync>(
                    russian: context.russian,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              OnlineSourcesSettings(mobile: sources, russian: context.russian),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Ссылка на публичный плейлист Spotify; null, если передумали.
Future<String?> _askSpotifyLink(BuildContext context) {
  var text = '';
  String? error;
  return showDialog<String>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, update) {
        void submit() {
          try {
            final link = MusicLink.parse(ImportProvider.spotify, text);
            if (link.url.contains('/playlist/')) {
              return Navigator.pop(context, link.url);
            }
          } on FormatException {
            // Та же подсказка, что и для трека или альбома.
          }
          update(
            () => error = context.text(
              'Нужна ссылка на плейлист open.spotify.com',
              'Paste an open.spotify.com playlist link',
            ),
          );
        }

        return AlertDialog(
          scrollable: true,
          title: Text(context.text('Плейлист Spotify', 'Spotify playlist')),
          content: TextField(
            autofocus: true,
            keyboardType: TextInputType.url,
            autocorrect: false,
            onChanged: (value) => text = value,
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(
              labelText: context.text(
                'Ссылка на публичный плейлист',
                'Public playlist link',
              ),
              errorText: error,
              errorMaxLines: 2,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(context.text('Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed: submit,
              child: Text(context.text('Импортировать', 'Import')),
            ),
          ],
        );
      },
    ),
  );
}

class _Player extends StatelessWidget {
  const _Player({required this.onOpen, this.docked = false});
  final VoidCallback onOpen;

  /// Часть нижней панели, а не отдельная карточка.
  final bool docked;

  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final (track, playing, loading) = context.select(
      (MusicCubit c) => (
        c.state.library.queued(c.state.library.trackID),
        c.state.active,
        c.state.loading,
      ),
    );
    if (track == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: docked ? EdgeInsets.zero : const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Material(
        color: docked ? Colors.transparent : colors.surfaceContainerHigh,
        borderRadius: docked
            ? null
            : BorderRadius.circular(WaloneDesign.playerRadius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Верхний край панели показывает, сколько трека прошло.
              ExcludeSemantics(
                child: BlocSelector<MusicCubit, MusicState, double>(
                  selector: (s) =>
                      (s.position / track.duration).clamp(0, 1).toDouble(),
                  builder: (context, value) => LinearProgressIndicator(
                    value: value,
                    minHeight: 2,
                    color: colors.primary,
                    backgroundColor: colors.outlineVariant,
                  ),
                ),
              ),
              Padding(
                padding: docked
                    ? const EdgeInsets.fromLTRB(16, 10, 8, 4)
                    : const EdgeInsets.all(8),
                child: Row(
                  children: [
                    TrackCover(
                      key: ValueKey(track.id),
                      covers: music.repository.covers,
                      track: track,
                      size: 48,
                      radius: 10,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (track.artist.isNotEmpty)
                            Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    PlayKey(
                      size: 48,
                      playing: playing,
                      loading: loading,
                      tooltip: playing
                          ? context.text('Пауза', 'Pause')
                          : context.text('Воспроизвести', 'Play'),
                      onPressed: playing ? music.pause : music.play,
                    ),
                    IconButton(
                      onPressed: music.next,
                      icon: const Icon(Icons.skip_next_rounded, size: 28),
                      constraints: const BoxConstraints(
                        minWidth: 48,
                        minHeight: 48,
                      ),
                      tooltip: context.text('Далее', 'Next'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Sounds extends StatelessWidget {
  const _Sounds();

  Future<void> _save(BuildContext context) async {
    final sounds = context.read<AtmosphereCubit>();
    final name = await _askName(
      context,
      context.text('Название набора', 'Preset name'),
      '',
    );
    if (name != null && name.isNotEmpty && !sounds.isClosed) {
      await sounds.savePreset(name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<AtmosphereCubit>();
    final state = cubit.state;
    final theme = Theme.of(context);
    final titles = context.russian ? ambientTitles : ambientTitlesEn;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        _Header(title: context.text('Атмосфера', 'Sounds'), output: true),
        const SizedBox(height: 8),
        AtmosphereBar(russian: context.russian, onSave: () => _save(context)),
        if (state.presets.isNotEmpty) ...[
          const SizedBox(height: 16),
          SizedBox(
            height: 60,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: state.presets.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final preset = state.presets[i];
                final selected = preset.id == state.selectedID;
                return Semantics(
                  selected: selected,
                  button: true,
                  child: Material(
                    color: selected
                        ? theme.colorScheme.primaryContainer
                        : theme.colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(
                      WaloneDesign.cardRadius,
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => cubit.selectPreset(preset.id),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(8, 8, 14, 8),
                        child: Row(
                          children: [
                            MixCover(mix: preset.mix, size: 44),
                            const SizedBox(width: 10),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 160),
                              child: Text(
                                preset.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, box) {
            const gap = 16.0;
            final columns = max(2, (box.maxWidth / 190).floor());
            final width = (box.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final MapEntry(key: id, value: title) in titles.entries)
                  AmbientLayerCard(
                    id: id,
                    title: title,
                    size: width - 0.01,
                    layer: state.mix.layers[id] ?? const SoundLayer(),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
