import 'dart:async';
import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:g1455/g1455.dart';
import 'package:path/path.dart' as p;

import 'core/sidebar_icon.dart';
import 'core/storage.dart';
import 'mobile_workspace.dart';
import 'mobile_audio_handler.dart';
import 'playback_session.dart';
import 'features/profile/data/profile_backups.dart';
import 'features/profile/presentation/profile_page.dart';
import 'core/widgets.dart';
import 'features/atmosphere/domain/atmosphere.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/atmosphere/presentation/atmosphere_page.dart';
import 'features/atmosphere/presentation/sound_scene.dart';
import 'features/keyboard/presentation/keyboard_cubit.dart';
import 'features/keyboard/presentation/keyboard_page.dart';
import 'features/music/domain/music.dart';
import 'features/music/data/mobile_sources.dart';
import 'features/music/data/vk_session.dart';
import 'features/music/data/web_library.dart';
import 'features/music/presentation/import_cubit.dart';
import 'features/music/presentation/library_sync.dart';
import 'features/music/presentation/music_dialogs.dart';
import 'features/music/presentation/music_cubit.dart';
import 'features/music/presentation/music_logo.dart';
import 'features/music/presentation/music_page.dart';
import 'features/music/presentation/playlist_shelf.dart' show PlaylistCover;
import 'features/settings/presentation/settings_cubit.dart';
import 'features/settings/presentation/settings_page.dart';
import 'features/settings/data/windows_updates.dart';
import 'features/settings/presentation/windows_update_panel.dart';
import 'features/timer/presentation/timer_cubit.dart';
import 'features/timer/presentation/timer_colors.dart';
import 'features/timer/presentation/timer_readout.dart';
import 'features/timer/presentation/sleep_timer_button.dart';
import 'features/timer/presentation/timer_page.dart';
import 'features/statistics/presentation/statistics_page.dart';

class WorkspaceHost extends StatefulWidget {
  const WorkspaceHost({super.key, this.mobile = false});
  final bool mobile;
  @override
  State<WorkspaceHost> createState() => _WorkspaceHostState();
}

class _WorkspaceHostState extends State<WorkspaceHost> {
  PlaybackSession? _session;
  late ProfileBackups _backups;
  MobileAudioHandler? _controls;
  ImportCubit? _import;
  SpotifySync? _spotify;
  VkSync? _vk;
  MobileSources? _sources;
  SettingsCubit? _settings;
  WindowsUpdates? _updates;
  String? _error;
  bool _ready = false;
  Future<void>? _closing;
  bool _windowVisible = true;
  static const _lifecycle = MethodChannel('dev.soyjanks.walone/workspace');
  Future<void> _attachMediaKeys(PlaybackSession session) async {
    try {
      final controls = await MobileAudioHandler.instance;
      if (!mounted || _closing != null || _session != session) return;
      controls.attach(session);
      _controls = controls;
    } catch (error) {
      debugPrint('Медиаклавиши недоступны: $error');
    }
  }

  @override
  void initState() {
    super.initState();
    if (!widget.mobile) {
      _lifecycle.setMethodCallHandler((call) async {
        if (call.method == 'shutdown') {
          await _close();
          return true;
        }
        throw MissingPluginException();
      });
    }
    _initialize();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.mobile) return;
    _windowVisible = WaloneGlassHost.maybeOf(context)?.windowVisible ?? true;
    _session?.music.setVisualizationVisible(_windowVisible);
  }

  Future<void> _initialize() async {
    try {
      final keyboard = widget.mobile ? null : context.read<KeyboardCubit>();
      if (keyboard != null && keyboard.state.loading) {
        await keyboard.stream.firstWhere((s) => !s.loading);
      }
      if (!mounted || _closing != null) return;
      final directory = await JsonStore.applicationDirectory();
      if (!mounted || _closing != null) return;
      final active = await ProfileBackups.active(directory);
      if (!mounted || _closing != null) return;
      final session = _session = PlaybackSession(active, keyboard: keyboard);
      if (widget.mobile) {
        final repository = session.music.repository;
        final sources = _sources = MobileSources(
          repository.online,
          // Вход общий для всех профилей, как и cookies страницы.
          JsonStore(File(p.join(directory.path, 'mobile-sources.json'))),
          audio: repository.audioFactory,
          vk: Platform.isAndroid ? VkLibrary(directory, player: true) : null,
        );
        await sources.initialize();
      }
      _backups = ProfileBackups(directory, session);
      if (!widget.mobile) session.music.setVisualizationVisible(_windowVisible);
      await session.initialize();
      if (!mounted || _closing != null) return;
      if (widget.mobile) {
        final controls = await MobileAudioHandler.instance;
        if (!mounted || _closing != null) return;
        controls.attach(session);
        _controls = controls;
      } else {
        final importer = _import = ImportCubit(
          session.music,
          VkSession(directory),
        );
        final spotify = _spotify = SpotifySync(
          importer,
          SpotifySession(directory),
          JsonStore(File(p.join(active.path, 'spotify.json'))),
        );
        await spotify.initialize();
        final vk = _vk = VkSync(
          importer,
          VkLibrary(directory),
          JsonStore(File(p.join(active.path, 'vk.json'))),
          VkLibrary(directory, player: true),
        );
        await vk.initialize();
        final settings = _settings = SettingsCubit(
          session.atmosphere,
          timer: session.timer,
        );
        await settings.initialize();
        if (!mounted || _closing != null) return;
        // ponytail: на Windows audio_service не работает, нужен отдельный модуль.
        if (Platform.isMacOS) unawaited(_attachMediaKeys(session));
      }
      if (!widget.mobile && Platform.isWindows && _updates == null) {
        _updates = WindowsUpdates(Directory(p.join(directory.path, 'Updates')));
        unawaited(_updates!.check());
      }
      setState(() => _ready = true);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    }
  }

  Future<void>? _releasing;

  Future<void> _reload() async {
    if (!mounted || _closing != null) return;
    setState(() => _ready = false);
    await WidgetsBinding.instance.endOfFrame;
    try {
      await _release();
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
      return;
    }
    if (!mounted || _closing != null) return;
    _session = null;
    _controls = null;
    _settings = null;
    _import = null;
    _spotify = null;
    _vk = null;
    _sources = null;
    _releasing = null;
    await _initialize();
  }

  Future<void> _release() => _releasing ??= () async {
    await _settings?.close();
    // Синхронизация может ждать конца импорта.
    await _import?.cancel();
    await _spotify?.close();
    await _vk?.close();
    await _import?.close();
    _sources?.close();
    await _controls?.detach();
    await _session?.close();
  }();

  Future<void> _close() => _closing ??= () async {
    await _release();
    await _updates?.installOnExit();
    _updates?.dispose();
  }();
  @override
  void dispose() {
    if (!widget.mobile) _lifecycle.setMethodCallHandler(null);
    unawaited(_close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SelectableText(_error!),
          ),
        ),
      );
    }
    if (!_ready) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final session = _session!;
    return MultiBlocProvider(
      providers: [
        RepositoryProvider<ProfileAccess>.value(
          value: (backups: _backups, reload: _reload),
        ),
        BlocProvider.value(value: session.music),
        BlocProvider.value(value: session.atmosphere),
        if (_import case final value?) BlocProvider.value(value: value),
        if (_spotify case final value?) BlocProvider.value(value: value),
        if (_vk case final value?) BlocProvider.value(value: value),
        if (_settings case final value?) BlocProvider.value(value: value),
        BlocProvider.value(value: session.timer),
        BlocProvider.value(value: session.sleep),
        BlocProvider.value(value: session.statistics),
      ],
      child: widget.mobile
          ? MultiRepositoryProvider(
              providers: [
                RepositoryProvider.value(value: session),
                RepositoryProvider.value(value: _sources!),
              ],
              child: const MobileWorkspace(),
            )
          : _updates == null
          ? const WorkspacePage()
          : WindowsUpdateScope(
              updates: _updates!,
              child: const WorkspacePage(),
            ),
    );
  }
}

class WorkspacePage extends StatefulWidget {
  const WorkspacePage({super.key});
  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage>
    with WidgetsBindingObserver {
  int _section = 0;
  final _musicPageKey = GlobalKey<MusicPageState>();
  bool _soundOpen = false;
  final _soundFocus = FocusScopeNode();
  WaloneGlassHostState? _appearance;

  late final SettingsCubit _settings;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings = context.read<SettingsCubit>();
    _settings.onNavigate = _selectSection;
  }

  void _toggleSound() {
    setState(() => _soundOpen = !_soundOpen);
    // Передаём фокус с кнопки на панель, чтобы Escape закрывал её.
    if (_soundOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _soundOpen) _soundFocus.requestFocus();
      });
    }
  }

  void _selectSection(int section) {
    if (!mounted) return;
    if (_section == 2 && section != 2) {
      unawaited(context.read<KeyboardCubit>().stopPreview());
    }
    setState(() => _section = section);
  }

  Future<void> _openMusicLibrary() async {
    _selectSection(1);
    final music = context.read<MusicCubit>();
    final library = music.state.library;
    if (library.playingID != null && library.selectedID != library.playingID) {
      await music.select(library.playingID!);
    }
    if (!mounted || _section != 1) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _section == 1) {
        unawaited(_musicPageKey.currentState?.revealCurrentTrack());
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _findOther(MusicTrack track) {
    _selectSection(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _musicPageKey.currentState?.findOther(track);
    });
  }

  @override
  void dispose() {
    _soundFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _settings.onNavigate = null;
    _appearance?.setLiveBackdropNeeded(true);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _settings.refresh();
    }
    // Потеря фокуса не останавливает глобальную работу; фоновые события приходят из ОС.
    if (state == AppLifecycleState.detached) {
      context.read<AtmosphereCubit>().interrupt();
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final wide = constraints.maxWidth >= 760;
      final appearance = _appearance = WaloneGlassHost.maybeOf(context);
      final compact = wide && (appearance?.compactPlayer ?? false);
      // Стекло плеера размывает только свой прямоугольник.
      appearance?.setLiveBackdropNeeded(false);
      final inset = wide ? 12.0 : 8.0;
      final side = wide ? 24.0 : 12.0;
      const playerHeight = 96.0;
      final overlap = compact ? 0.0 : 56.0;
      void togglePlayer() {
        setState(() => _soundOpen = false);
        appearance?.setCompactPlayer(!compact);
      }

      final page = KeyedSubtree(
        key: PageStorageKey(_section),
        child: switch (_section) {
          0 => const AtmospherePage(),
          1 => MusicPage(key: _musicPageKey),
          2 => const KeyboardPage(),
          3 => const SettingsPage(),
          4 => const TimerPage(),
          5 => const StatisticsPage(),
          _ => const SizedBox.shrink(),
        },
      );
      final sidebar = WorkspaceSidebar(
        selected: _section,
        onSelected: _selectSection,
        timer: context.read<TimerCubit>(),
        music: context.read<MusicCubit>(),
        settings: _settings,
        // Узкому списку рядом с широким меню не хватало места.
        rail: !compact && constraints.maxWidth < 1100,
        player: compact
            ? CompactPlayer(
                onExpand: togglePlayer,
                onFindOther: _findOther,
                onOpenLibrary: _openMusicLibrary,
                onSectionSelected: _selectSection,
              )
            : null,
      );
      final theme = Theme.of(context);
      final background = WaloneDesign.workspaceBackground(theme.brightness);
      return Scaffold(
        backgroundColor: background,
        body: Row(
          children: [
            if (wide) GlassBackdrop.color(background, child: sidebar),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: compact ? 0 : playerHeight - overlap,
                    ),
                    child: _WorkspaceSheet(
                      wide: wide,
                      inset: inset,
                      overlap: overlap,
                      child: RepaintBoundary(
                        key: const ValueKey('workspace-content'),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: _section == 4 ? double.infinity : 1320,
                            ),
                            child: GlassBackdrop.color(
                              theme.colorScheme.surface,
                              child: page,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (!compact)
                    Positioned(
                      left: (wide ? 0 : inset) + side,
                      right: inset + side,
                      bottom: inset,
                      height: playerHeight,
                      child: _PlayerGlass(
                        child: MusicPlayerBar(
                          onOpenLibrary: _openMusicLibrary,
                          onFindOther: _findOther,
                          trailing: TapRegion(
                            groupId: _SoundPanel,
                            child: _SoundButton(
                              open: _soundOpen,
                              onPressed: _toggleSound,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (_soundOpen && !compact)
                    Positioned(
                      right: inset + side,
                      bottom: inset + playerHeight + 8,
                      width: 360,
                      child: _SoundPanel(
                        focus: _soundFocus,
                        onClose: () => setState(() => _soundOpen = false),
                        onSectionSelected: _selectSection,
                        onCompact: wide && appearance?.ready == true
                            ? togglePlayer
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const MusicImportBar(),
            if (!compact) const GlobalPauseNotice(),
            if (!wide)
              FrostedPanel(
                radius: 0,
                sidebar: true,
                child: NavigationBar(
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                  selectedIndex: _destinations.indexWhere(
                    (item) => item.id == _section,
                  ),
                  onDestinationSelected: (index) =>
                      _selectSection(_destinations[index].id),
                  destinations: [
                    for (final item in _destinations)
                      NavigationDestination(
                        icon: Icon(item.icon),
                        label: item.title,
                      ),
                  ],
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// Размытие ограничено плеером. Обложка и кнопки рисуются поверх фильтра.
class _PlayerGlass extends StatelessWidget {
  const _PlayerGlass({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final glass = GlassTheme.of(context);
    final depth = glass.highContrast || glass.tier.tier == GlassTier.opaque
        ? 0.0
        : 1 - glass.finish.tint.a;
    final radius = BorderRadius.circular(WaloneDesign.workspaceRadius);
    return DecoratedBox(
      key: const ValueKey('floating-player'),
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          if (depth > 0)
            BoxShadow(
              color: colors.shadow.withValues(alpha: 0.28 * depth),
              blurRadius: 22,
              offset: const Offset(0, 5),
            ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          enabled: depth > 0,
          filter: ImageFilter.blur(sigmaX: 20 * depth, sigmaY: 20 * depth),
          child: Material(
            color: colors.surface.withValues(alpha: 1 - 0.32 * depth),
            shape: RoundedRectangleBorder(
              borderRadius: radius,
              side: BorderSide(
                color: glass.highContrast
                    ? colors.outline
                    : Colors.white.withValues(
                        alpha: colors.brightness == Brightness.dark
                            ? 0.20
                            : 0.8,
                      ),
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Одна поверхность для всех разделов, включая панораму «Фокуса».
class _WorkspaceSheet extends StatelessWidget {
  const _WorkspaceSheet({
    required this.wide,
    required this.inset,
    required this.overlap,
    required this.child,
  });

  final double inset;
  final double overlap;
  final bool wide;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final glass = GlassTheme.of(context);
    final contrast = glass.highContrast || MediaQuery.highContrastOf(context);
    final depth = contrast || glass.tier.tier == GlassTier.opaque
        ? 0.0
        : 1 - glass.finish.tint.a;
    final radius = BorderRadius.circular(WaloneDesign.workspaceRadius);
    return Padding(
      padding: EdgeInsets.fromLTRB(wide ? 0 : inset, inset, inset, inset),
      child: DecoratedBox(
        key: const ValueKey('workspace-sheet'),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: radius,
          boxShadow: [
            if (depth > 0) ...[
              BoxShadow(
                color: colors.shadow.withValues(alpha: 0.22 * depth),
                blurRadius: 18,
                offset: const Offset(0, 5),
              ),
              BoxShadow(
                color: colors.shadow.withValues(alpha: 0.12 * depth),
                blurRadius: 3,
                offset: const Offset(0, 1),
              ),
            ],
          ],
        ),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: contrast
                  ? colors.outline
                  : colors.onSurface.withValues(alpha: 0.09),
              width: contrast ? 1 : 0.5,
            ),
          ),
          child: ClipRRect(
            borderRadius: radius,
            // В широком окне системные кнопки целиком над боковым меню.
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .removePadding(removeTop: wide)
                  .copyWith(
                    padding: MediaQuery.paddingOf(context)
                        .copyWith(top: wide ? 0 : null, bottom: overlap),
                  ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

BoxDecoration _sidebarSelection(BuildContext context) {
  final colors = Theme.of(context).colorScheme;
  final appearance = WaloneGlassHost.maybeOf(context);
  final contrast =
      MediaQuery.highContrastOf(context) ||
      (appearance?.increaseContrast ?? false);
  final depth = contrast ? 0.0 : appearance?.transparency(context) ?? 1.0;
  return BoxDecoration(
    color: colors.surface,
    borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
    border: contrast ? Border.all(color: colors.outline) : null,
    boxShadow: [
      if (depth > 0)
        BoxShadow(
          color: colors.shadow.withValues(alpha: 0.16 * depth),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
    ],
  );
}

// Идентификаторы разделов сохраняют маршруты нативного меню и плеера.
const _destinations = [
  (id: 4, title: 'Фокус', icon: Icons.timer_outlined),
  (id: 5, title: 'Статистика', icon: Icons.bar_chart_rounded),
  (id: 0, title: 'Атмосфера', icon: Icons.air_rounded),
  (id: 1, title: 'Моя музыка', icon: Icons.music_note_outlined),
  (id: 2, title: 'Клавиатура', icon: Icons.keyboard_outlined),
  (id: 3, title: 'Настройки', icon: Icons.settings_outlined),
];

class WorkspaceSidebar extends StatelessWidget {
  const WorkspaceSidebar({
    super.key,
    required this.selected,
    required this.onSelected,
    this.player,
    this.timer,
    this.music,
    this.settings,
    this.rail = false,
  });

  /// Только значки с подсказками.
  final bool rail;
  final SettingsCubit? settings;
  final MusicCubit? music;
  final TimerCubit? timer;
  final int selected;
  final ValueChanged<int> onSelected;
  final Widget? player;

  List<Widget> _updates(BuildContext context) => [
    if (Platform.isWindows) const WindowsUpdateButton(),
    if (Platform.isMacOS)
      BlocBuilder<SettingsCubit, SettingsState>(
        bloc: settings,
        builder: (context, state) => state.updateVersion == null
            ? const SizedBox.shrink()
            : IconButton(
                tooltip: state.updateReady
                    ? 'Обновить и перезапустить'
                    : 'Обновить до ${state.updateVersion}',
                onPressed: () => settings!.command('checkForUpdates'),
                color: Theme.of(context).colorScheme.onSurfaceVariant,
                style: IconButton.styleFrom(
                  shape: const CircleBorder(),
                  minimumSize: const Size.square(36),
                  padding: const EdgeInsets.all(8),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                iconSize: 18,
                icon: const Icon(Icons.arrow_circle_up_rounded),
              ),
      ),
  ];

  Widget _rail(BuildContext context) {
    final theme = Theme.of(context);
    Widget destination(int index) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: _SidebarDestination(
        id: _destinations[index].id,
        title: _destinations[index].title,
        active: selected == _destinations[index].id,
        onSelected: onSelected,
        rail: true,
      ),
    );
    return SizedBox(
      // Центр значков совпадает с серединой группы кнопок окна macOS.
      width: theme.platform == TargetPlatform.macOS ? 78 : 64,
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              0,
              12 + MediaQuery.paddingOf(context).top,
              0,
              12,
            ),
            child: music == null
                ? const Icon(Icons.graphic_eq_rounded, size: 27)
                : MusicLogo(music: music!),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  destination(0),
                  // Идущий таймер виден и в узком меню.
                  if (timer != null && selected != 4)
                    BlocSelector<TimerCubit, TimerState, String?>(
                      bloc: timer,
                      selector: (state) => state.current.running
                          ? shortTimerTime(state.time)
                          : null,
                      builder: (context, time) => time == null
                          ? const SizedBox.shrink()
                          : Text(time, style: theme.textTheme.labelSmall),
                    ),
                  for (var i = 1; i < 5; i++) destination(i),
                ],
              ),
            ),
          ),
          if (settings != null) ..._updates(context),
          destination(5),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (rail) return _rail(context);
    final theme = Theme.of(context);
    final tileHeight = (MediaQuery.textScalerOf(context).scale(14) * 1.5 + 16)
        .clamp(48.0, double.infinity);
    Widget destination(int index) {
      final item = _destinations[index];
      final active = selected == item.id;
      final tile = _SidebarDestination(
        id: item.id,
        title: item.title,
        active: active,
        onSelected: onSelected,
      );
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
        child: SizedBox(
          height: tileHeight,
          child: index == 5 && settings != null
              ? Row(
                  children: [
                    Expanded(child: tile),
                    ..._updates(context),
                  ],
                )
              : tile,
        ),
      );
    }

    return SizedBox(
      width: 224,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                22,
                12 + MediaQuery.paddingOf(context).top,
                16,
                16,
              ),
              child: Row(
                children: [
                  if (music != null)
                    MusicLogo(music: music!)
                  else
                    Icon(
                      Icons.graphic_eq_rounded,
                      color: theme.colorScheme.primary,
                      size: 27,
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: timer == null
                        ? const _SidebarBrand()
                        : _SidebarTimerTitle(
                            timer: timer!,
                            showTimers: selected != 4,
                            onOpen: () => onSelected(4),
                          ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final row = tileHeight + 4;
                  const headingHeight = 28.0;
                  final minimumHeight = row * 6 + headingHeight * 2 + 16;
                  final height = constraints.maxHeight.clamp(
                    minimumHeight,
                    double.infinity,
                  );
                  final index = _destinations.indexWhere(
                    (item) => item.id == selected,
                  );
                  final top = index == 5
                      ? height - row - 8
                      : headingHeight +
                            index * row +
                            (index >= 2 ? headingHeight : 0);
                  Widget heading(String label) => SizedBox(
                    height: headingHeight,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 22, top: 6),
                      child: Text(label, style: theme.textTheme.labelMedium),
                    ),
                  );
                  return SingleChildScrollView(
                    child: SizedBox(
                      height: height,
                      child: Stack(
                        children: [
                          AnimatedPositioned(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : WaloneDesign.motion,
                            curve: Curves.easeOutCubic,
                            left: 10,
                            right: 10,
                            top: top + 2,
                            height: tileHeight,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                key: const ValueKey('sidebar-selection-bubble'),
                                decoration: _sidebarSelection(context),
                              ),
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              heading('Работа'),
                              destination(0),
                              destination(1),
                              heading('Звук'),
                              for (var index = 2; index < 5; index++)
                                destination(index),
                              Expanded(
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: player == null
                                      ? music == null
                                            ? const SizedBox.shrink()
                                            : _SidebarPlaylists(
                                                music: music!,
                                                active: selected == 1,
                                                onOpen: () => onSelected(1),
                                              )
                                      : Padding(
                                          padding: const EdgeInsets.all(10),
                                          child: FrostedPanel(
                                            key: const ValueKey(
                                              'sidebar-player-card',
                                            ),
                                            // Прокрутка внутри: края карточки
                                            // целы и в низком окне.
                                            child: ScrollConfiguration(
                                              behavior: ScrollConfiguration.of(
                                                context,
                                              ).copyWith(scrollbars: false),
                                              child: SingleChildScrollView(
                                                child: RepaintBoundary(
                                                  child: player!,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                              const Padding(
                                padding: EdgeInsets.symmetric(horizontal: 16),
                                child: Divider(height: 8),
                              ),
                              destination(5),
                              const SizedBox(height: 8),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SidebarDestination extends StatefulWidget {
  const _SidebarDestination({
    required this.id,
    required this.active,
    required this.onSelected,
    required this.title,
    this.rail = false,
  });

  final bool rail;
  final int id;
  final bool active;
  final String title;
  final ValueChanged<int> onSelected;

  @override
  State<_SidebarDestination> createState() => _SidebarDestinationState();
}

class _SidebarDestinationState extends State<_SidebarDestination>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );

  void _animate() {
    if (!MediaQuery.disableAnimationsOf(context)) _motion.forward(from: 0);
  }

  @override
  void didUpdateWidget(_SidebarDestination oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _animate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _motion.reset();
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    void open() {
      _animate();
      widget.onSelected(widget.id);
    }

    final icon = AnimatedBuilder(
      animation: _motion,
      builder: (context, child) => CustomPaint(
        size: const Size.square(22),
        painter: SidebarIconPainter(
          destination: widget.id,
          progress: _motion.value,
          color: widget.active ? colors.primary : colors.onSurfaceVariant,
        ),
      ),
    );
    if (widget.rail) {
      return DecoratedBox(
        decoration: widget.active
            ? _sidebarSelection(context)
            : const BoxDecoration(),
        child: Material(
          type: MaterialType.transparency,
          child: IconButton(
            tooltip: widget.title,
            isSelected: widget.active,
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              backgroundColor: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
              ),
            ),
            onPressed: open,
            icon: icon,
          ),
        ),
      );
    }
    return ListTile(
      selected: widget.active,
      selectedTileColor: Colors.transparent,
      selectedColor: colors.primary,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(WaloneDesign.controlRadius),
      ),
      minLeadingWidth: 24,
      horizontalTitleGap: 10,
      title: Text(
        widget.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14,
          fontWeight: widget.active ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      onTap: open,
      leading: icon,
    );
  }
}

/// Плейлисты под разделами: открываются одним нажатием.
class _SidebarPlaylists extends StatelessWidget {
  const _SidebarPlaylists({
    required this.music,
    required this.active,
    required this.onOpen,
  });
  final MusicCubit music;
  final bool active;
  final VoidCallback onOpen;

  @override
  Widget build(
    BuildContext context,
  ) => BlocSelector<MusicCubit, MusicState, MusicLibrary>(
    bloc: music,
    selector: (state) => state.library,
    builder: (context, library) {
      if (library.playlists.isEmpty) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final byID = {for (final t in library.tracks) t.id: t};
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 10, 16, 4),
            child: Text('Плейлисты', style: theme.textTheme.labelMedium),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemExtent: 44,
              itemCount: library.playlists.length,
              itemBuilder: (context, i) {
                final playlist = library.playlists[i];
                return Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    horizontalTitleGap: 10,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        WaloneDesign.controlRadius,
                      ),
                    ),
                    selected: active && library.selectedID == playlist.id,
                    selectedTileColor: theme.colorScheme.primaryContainer,
                    leading: PlaylistCover(
                      covers: music.repository.covers,
                      tracks: playlist.trackIDs.map((id) => byID[id]).nonNulls,
                      size: 28,
                    ),
                    title: Text(
                      playlist.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                    onTap: () {
                      music.select(playlist.id);
                      onOpen();
                    },
                  ),
                );
              },
            ),
          ),
        ],
      );
    },
  );
}

class _SidebarBrand extends StatelessWidget {
  const _SidebarBrand({super.key});
  @override
  Widget build(BuildContext context) => const Text(
    'Walone',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: 23,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.7,
    ),
  );
}

class _SidebarTimerTitle extends StatelessWidget {
  const _SidebarTimerTitle({
    required this.timer,
    required this.showTimers,
    required this.onOpen,
  });
  final TimerCubit timer;
  final bool showTimers;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<
        TimerCubit,
        TimerState,
        ({String? focus, String? watch, bool resting})
      >(
        bloc: timer,
        selector: (state) => (
          focus: state.pomodoro.running
              ? state.copyWith(mode: TimerMode.pomodoro).time
              : null,
          watch: state.stopwatch.running
              ? timerTime(state.stopwatch.elapsed)
              : null,
          resting: state.resting,
        ),
        builder: (context, value) {
          final focus = showTimers ? value.focus : null;
          final watch = showTimers ? value.watch : null;
          final both = focus != null && watch != null;
          final active = focus != null || watch != null;
          final reduced = MediaQuery.disableAnimationsOf(context);
          final scheme = Theme.of(context).colorScheme;
          Widget clock(
            TimerMode mode,
            String time,
            IconData icon,
            String label, {
            Color? color,
          }) => TimerColorTransition(
            key: ValueKey(mode),
            color: color ?? scheme.onSurface,
            builder: (context, animatedColor) => Tooltip(
              message: 'Открыть: $label',
              child: Semantics(
                label: '$label · $time',
                button: true,
                child: InkWell(
                  key: ValueKey(('sidebar-timer', mode)),
                  onTap: () {
                    timer.selectMode(mode);
                    onOpen();
                  },
                  borderRadius: BorderRadius.circular(6),
                  child: ExcludeSemantics(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon,
                            size: both ? 13 : 16,
                            color: mode == TimerMode.pomodoro
                                ? animatedColor
                                : scheme.primary,
                          ),
                          const SizedBox(width: 5),
                          TimerReadout(
                            value: time,
                            style: TextStyle(
                              color: animatedColor,
                              fontSize: both ? 15 : 22,
                              height: 1.1,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          return SizedBox(
            height: MediaQuery.textScalerOf(context).scale(36),
            child: ClipRect(
              child: AnimatedSwitcher(
                duration: reduced
                    ? Duration.zero
                    : const Duration(milliseconds: 320),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                layoutBuilder: (child, previous) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [...previous, ?child],
                ),
                transitionBuilder: (child, animation) => FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0, 0.3),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                ),
                child: !active
                    ? const _SidebarBrand(key: ValueKey('sidebar-brand'))
                    : KeyedSubtree(
                        key: ValueKey((focus != null, watch != null)),
                        child: Column(
                          key: const ValueKey('sidebar-timer-preview'),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (focus != null)
                              clock(
                                TimerMode.pomodoro,
                                focus,
                                value.resting
                                    ? Icons.local_cafe_outlined
                                    : Icons.work_outline_rounded,
                                value.resting
                                    ? 'Помодоро · Отдых'
                                    : 'Помодоро · Работа',
                                color: pomodoroColor(
                                  scheme,
                                  resting: value.resting,
                                ),
                              ),
                            if (watch != null)
                              clock(
                                TimerMode.stopwatch,
                                watch,
                                Icons.timer_outlined,
                                'Секундомер',
                              ),
                          ],
                        ),
                      ),
              ),
            ),
          );
        },
      );
}

class GlobalPauseNotice extends StatelessWidget {
  const GlobalPauseNotice({super.key, this.compact = false});
  final bool compact;

  @override
  Widget build(
    BuildContext context,
  ) => BlocBuilder<AtmosphereCubit, AtmosphereState>(
    builder: (context, state) {
      if (!state.paused) return const SizedBox.shrink();
      final theme = Theme.of(context);
      final until = state.pausedUntil;
      final message = until == null
          ? 'Все звуки на паузе'
          : 'Все звуки на паузе\nДо ${until.hour.toString().padLeft(2, '0')}:${until.minute.toString().padLeft(2, '0')}';
      final status = Semantics(
        liveRegion: true,
        child: Row(
          children: [
            Icon(
              Icons.pause_circle_filled_rounded,
              size: compact ? 18 : 24,
              color: theme.colorScheme.onPrimaryContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      );
      final resume = TextButton(
        onPressed: context.read<AtmosphereCubit>().resume,
        style: TextButton.styleFrom(
          foregroundColor: theme.colorScheme.onPrimaryContainer,
        ),
        child: Text(compact ? 'Возобновить' : 'Возобновить все звуки'),
      );
      return Container(
        margin: compact
            ? const EdgeInsets.symmetric(vertical: 6)
            : const EdgeInsets.fromLTRB(12, 12, 12, 0),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: theme.colorScheme.primaryContainer,
          borderRadius: BorderRadius.circular(10),
        ),
        child: compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [status, resume],
              )
            : Row(
                children: [
                  Expanded(child: status),
                  const SizedBox(width: 8),
                  resume,
                ],
              ),
      );
    },
  );
}

class GlobalMixerBar extends StatelessWidget {
  const GlobalMixerBar({super.key, this.onCompact});
  final VoidCallback? onCompact;
  @override
  Widget build(BuildContext context) =>
      BlocBuilder<AtmosphereCubit, AtmosphereState>(
        builder: (context, state) {
          final cubit = context.read<AtmosphereCubit>();
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: state.paused
                            ? const SizedBox.shrink()
                            : TextButton.icon(
                                onPressed: cubit.pause,
                                icon: const Icon(Icons.pause_rounded, size: 18),
                                label: const Text('Пауза всех звуков'),
                              ),
                      ),
                    ),
                    if (onCompact != null)
                      IconButton(
                        tooltip: 'Убрать плеер в левое меню',
                        onPressed: onCompact,
                        icon: const Icon(
                          Icons.vertical_split_outlined,
                          size: 20,
                        ),
                      ),
                    PopupMenuButton<int>(
                      tooltip: 'Приостановить все звуки на время',
                      icon: const Icon(Icons.timer_outlined, size: 20),
                      itemBuilder: (_) => [
                        DesktopMenuItem(
                          value: 15,
                          label: 'Пауза на 15 минут',
                          icon: Icons.pause_rounded,
                        ),
                        DesktopMenuItem(
                          value: 30,
                          label: 'Пауза на 30 минут',
                          icon: Icons.pause_rounded,
                        ),
                        DesktopMenuItem(
                          value: 60,
                          label: 'Пауза на час',
                          icon: Icons.pause_rounded,
                        ),
                      ],
                      onSelected: (minutes) =>
                          cubit.pause(duration: Duration(minutes: minutes)),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      );
}

/// Открывает громкости; показывает, какие звуки атмосферы включены.
class _SoundButton extends StatelessWidget {
  const _SoundButton({required this.open, required this.onPressed});
  final bool open;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<AtmosphereCubit, AtmosphereState, AtmosphereMix?>(
        selector: (state) =>
            state.running && state.mix.layers.values.any((l) => l.enabled)
            ? state.mix
            : null,
        builder: (context, mix) {
          return Tooltip(
            message: 'Громкость звуков',
            child: IconButton(
              onPressed: onPressed,
              isSelected: open,
              icon: mix == null
                  ? const Icon(Icons.tune_rounded)
                  : MixCover(mix: mix, size: 28),
            ),
          );
        },
      );
}

/// Громкости всех источников и общая пауза.
class _SoundPanel extends StatelessWidget {
  const _SoundPanel({
    required this.focus,
    required this.onClose,
    required this.onSectionSelected,
    required this.onCompact,
  });
  final FocusScopeNode focus;
  final VoidCallback onClose;
  final ValueChanged<int> onSectionSelected;
  final VoidCallback? onCompact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: FocusScope(
        node: focus,
        child: TapRegion(
          groupId: _SoundPanel,
          onTapOutside: (_) {
            // Нажатие в меню паузы — ещё не уход с панели.
            if (ModalRoute.of(context)?.isCurrent ?? true) onClose();
          },
          child: Material(
            key: const ValueKey('sound-panel'),
            color: scheme.surface,
            elevation: 12,
            shadowColor: Colors.black.withValues(alpha: 0.35),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(WaloneDesign.playerRadius),
              side: BorderSide(color: scheme.outlineVariant, width: 0.5),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final section in const [1, 0, 2, null]) ...[
                    _PlayerChannel(
                      section: section,
                      onSectionSelected: onSectionSelected,
                    ),
                    const SizedBox(height: 4),
                  ],
                  GlobalMixerBar(onCompact: onCompact),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlayerChannel extends StatelessWidget {
  const _PlayerChannel({
    required this.section,
    required this.onSectionSelected,
    this.compact = false,
  });

  /// Раздел источника звука или null для общей громкости.
  final int? section;
  final ValueChanged<int> onSectionSelected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    Widget channel({
      required String title,
      required IconData icon,
      String? action,
      IconData? actionIcon,
      required double value,
      required ValueChanged<double>? onChanged,
      VoidCallback? onPressed,
      required String label,
      VoidCallback? onOpen,
    }) {
      final toggle = action == null
          ? null
          : IconButton(
              tooltip: action,
              onPressed: onPressed,
              style: compact
                  ? null
                  : IconButton.styleFrom(
                      minimumSize: const Size.square(30),
                      maximumSize: const Size.square(30),
                      padding: EdgeInsets.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
              icon: Icon(actionIcon, size: compact ? 14 : 16),
            );
      final slider = GainSlider(
        value: value,
        label: label,
        compact: true,
        showValue: !compact,
        onChanged: onChanged,
      );
      // В меню мало высоты: название уходит в подсказку, строка остаётся одна.
      if (compact) {
        return Row(
          children: [
            IconButton(
              tooltip: title,
              onPressed: onOpen,
              icon: Icon(icon, size: 14),
            ),
            Expanded(child: slider),
            toggle ?? const SizedBox(width: 26),
          ],
        );
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 30,
            child: Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: onOpen,
                    style: TextButton.styleFrom(
                      foregroundColor: muted,
                      disabledForegroundColor: muted,
                      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      alignment: Alignment.centerLeft,
                    ),
                    child: Row(
                      children: [
                        Icon(icon, size: 16),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                ?toggle,
              ],
            ),
          ),
          slider,
        ],
      );
    }

    if (section == null) {
      return BlocBuilder<AtmosphereCubit, AtmosphereState>(
        builder: (context, state) {
          final cubit = context.read<AtmosphereCubit>();
          return channel(
            title: 'Все звуки',
            icon: Icons.tune_rounded,
            // В широком плеере общая пауза стоит отдельной кнопкой.
            action: !compact
                ? null
                : state.paused
                ? 'Возобновить все звуки'
                : 'Пауза всех звуков',
            actionIcon: state.paused
                ? Icons.play_arrow_rounded
                : Icons.pause_rounded,
            onPressed: state.paused ? cubit.resume : cubit.pause,
            value: state.master,
            label: 'Общая громкость',
            onChanged: cubit.setMaster,
          );
        },
      );
    }
    if (section == 1) {
      return BlocSelector<MusicCubit, MusicState, double>(
        selector: (state) => state.library.volume,
        builder: (context, volume) => channel(
          title: 'Музыка',
          icon: Icons.music_note_rounded,
          onOpen: () => onSectionSelected(1),
          value: volume,
          label: 'Громкость музыки',
          onChanged: (value) =>
              context.read<MusicCubit>().configure(volume: value),
        ),
      );
    }
    return section == 0
        ? BlocBuilder<AtmosphereCubit, AtmosphereState>(
            builder: (context, state) {
              final cubit = context.read<AtmosphereCubit>();
              return channel(
                title: 'Атмосфера',
                onOpen: () => onSectionSelected(0),
                icon: Icons.waves_rounded,
                action: state.running ? 'Выключить фон' : 'Включить фон',
                actionIcon: state.running
                    ? Icons.pause_rounded
                    : Icons.play_arrow_rounded,
                onPressed:
                    state.running ||
                        state.mix.layers.values.any((layer) => layer.enabled)
                    ? cubit.toggleBackground
                    : null,
                value: state.backgroundVolume,
                label: 'Громкость атмосферы',
                onChanged: cubit.setBackgroundVolume,
              );
            },
          )
        : BlocBuilder<KeyboardCubit, KeyboardState>(
            builder: (context, state) {
              final cubit = context.read<KeyboardCubit>();
              return channel(
                title: 'Клавиатура',
                onOpen: () => onSectionSelected(2),
                icon: Icons.keyboard_outlined,
                action: state.status.enabled
                    ? 'Выключить клавиатуру'
                    : 'Включить клавиатуру',
                actionIcon: state.status.enabled
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                onPressed: state.busy
                    ? null
                    : () => cubit.configure(enabled: !state.status.enabled),
                value: state.volume,
                label: 'Громкость клавиатуры',
                onChanged: state.busy
                    ? null
                    : (value) => cubit.configure(volume: value),
              );
            },
          );
  }
}

class CompactPlayer extends StatelessWidget {
  const CompactPlayer({
    super.key,
    required this.onExpand,
    this.onOpenLibrary,
    this.onFindOther,
    required this.onSectionSelected,
  });
  final VoidCallback onExpand;
  final VoidCallback? onOpenLibrary;
  final ValueChanged<MusicTrack>? onFindOther;
  final ValueChanged<int> onSectionSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
      child: IconButtonTheme(
        data: IconButtonThemeData(
          style: IconButton.styleFrom(
            foregroundColor: muted,
            minimumSize: const Size(26, 26),
            maximumSize: const Size(26, 26),
            iconSize: 14,
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'ЗВУК',
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.2,
                      color: muted.withValues(alpha: 0.7),
                    ),
                  ),
                ),
                const SleepTimerButton(russian: true),
                IconButton(
                  tooltip: 'Развернуть плеер',
                  onPressed: onExpand,
                  icon: const Icon(Icons.open_in_full_rounded, size: 13),
                ),
              ],
            ),
            const GlobalPauseNotice(compact: true),
            MusicPlayerBar(
              compact: true,
              onOpenLibrary: onOpenLibrary ?? () => onSectionSelected(1),
              onFindOther: onFindOther,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Divider(
                height: 1,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.10),
              ),
            ),
            for (final section in const [1, 0, 2, null])
              _PlayerChannel(
                section: section,
                compact: true,
                onSectionSelected: onSectionSelected,
              ),
          ],
        ),
      ),
    );
  }
}
