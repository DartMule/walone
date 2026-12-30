import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsBinding;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../atmosphere/domain/atmosphere.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../atmosphere/presentation/sound_scene.dart';
import '../../timer/presentation/sleep_timer_button.dart';
import '../../timer/presentation/sleep_timer_cubit.dart';
import '../../timer/presentation/timer_cubit.dart';
import '../../timer/presentation/timer_page.dart' show shortTimerTime;
import '../data/music_bands.dart';
import '../domain/music.dart';
import 'liquid_background.dart';
import 'lyrics_view.dart';
import 'music_cubit.dart';
import 'now_playing.dart' show CoverBackdrop;
import 'online_results.dart' show TrackTime;
import 'wave.dart';
import 'wave_controls.dart';

part 'player_effects.dart';

enum _Panel { lyrics, atmosphere, queue }

/// Большой плеер, один для компьютера и телефона: движущийся фон в цветах
/// обложки, обложка, управление и панель с текстом, звуками или очередью.
class PlayerView extends StatefulWidget {
  const PlayerView({
    super.key,
    this.desktop = false,
    this.russian = true,
    this.output,
    this.queue = false,
    this.menu,
  });
  final bool desktop;
  final bool russian;

  /// Кнопка «•••»; у песни волны, которой нет в медиатеке, её нет.
  final Widget Function(MusicTrack track)? menu;

  /// Выбор вывода звука; есть только на iPhone.
  final Widget? output;
  final bool queue;

  @override
  State<PlayerView> createState() => _PlayerViewState();
}

class _PlayerViewState extends State<PlayerView> {
  late _Panel? _panel = widget.queue ? _Panel.queue : null;

  String _t(String ru, String en) => widget.russian ? ru : en;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<MusicCubit, MusicState, (MusicLibrary, bool, bool, String?)>(
        selector: (s) => (s.library, s.active, s.loading, s.error),
        builder: (context, state) {
          final (library, active, loading, error) = state;
          final track = library.queued(library.trackID);
          return CoverBackdrop(
            track: track,
            desktop: widget.desktop,
            builder: (context, art, colors) {
              Widget controls(Widget cover, Widget? effects) => SafeArea(
                child: Column(
                  children: [
                    Builder(
                      builder: (context) =>
                          _bar(context, library.track(track?.id), effects),
                    ),
                    Expanded(
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.3,
                        child: _body(
                          context,
                          library,
                          track,
                          cover,
                          active: active,
                          loading: loading,
                          error: error,
                        ),
                      ),
                    ),
                  ],
                ),
              );
              if (widget.desktop) {
                return _PlayerEffects(
                  art: art,
                  colors: colors,
                  playing: active && !loading,
                  canHide:
                      _panel == null &&
                      error == null &&
                      !MediaQuery.accessibleNavigationOf(context),
                  builder: controls,
                );
              }
              return Stack(
                fit: StackFit.expand,
                children: [
                  LivingBackdrop(colors: colors, running: active),
                  controls(art, null),
                ],
              );
            },
          );
        },
      );

  Widget _bar(BuildContext context, MusicTrack? track, Widget? effects) {
    // Таймер тикает пять раз в секунду, цифры меняются раз.
    final timer = context.select(
      (TimerCubit? c) => switch (c?.state) {
        final timer? when timer.current.running =>
          '${timer.label} · ${shortTimerTime(timer.time)}',
        _ => null,
      },
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: _t('Свернуть', 'Minimize'),
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 28),
          ),
          if (effects != null) Expanded(child: Center(child: effects)),
          if (effects == null || timer != null)
            Expanded(
              child: Text(
                timer ?? '',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (widget.output case final output?) Flexible(child: output),
          if (track != null && widget.menu != null)
            // Меню и окна из него в обычной тёмной теме, а не в белой плеера.
            Theme(
              data: WaloneDesign.theme(Brightness.dark),
              child: widget.menu!(track),
            )
          else if (widget.output == null)
            const SizedBox(width: 40),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    MusicLibrary library,
    MusicTrack? track,
    Widget art, {
    required bool active,
    required bool loading,
    required String? error,
  }) => LayoutBuilder(
    builder: (context, box) {
      final low = box.maxHeight < 520 && box.maxWidth >= 560;
      final wide = !low && box.maxWidth >= 760;
      final cover = _Cover(art: art, playing: active);
      final content = switch (_panel) {
        null => null,
        _Panel.lyrics when track != null => LyricsView(
          key: ValueKey((track.id, track.title, track.artist, track.duration)),
          track: track,
          inactiveAlpha: widget.desktop ? .7 : .5,
          russian: widget.russian,
        ),
        _Panel.lyrics => const SizedBox.shrink(),
        _Panel.atmosphere => _Atmosphere(russian: widget.russian),
        _Panel.queue => _Queue(library: library, russian: widget.russian),
      };
      // Ограничен только размер кнопок: в прокручиваемом места хватает всегда.
      final panel = content == null
          ? null
          : MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: MediaQuery.textScalerOf(this.context)),
              child: content,
            );
      final small = panel != null && !wide && !low;
      final controls = _controls(
        context,
        library,
        track,
        active: active,
        loading: loading,
        error: error,
        cover: small ? SizedBox.square(dimension: 52, child: cover) : null,
        panel: small ? panel : null,
        // В половине узкого экрана пять кнопок иначе не помещаются.
        playSize: low && box.maxWidth < 608 ? 48 : 68,
      );
      if (low) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
          child: Row(
            children: [
              Expanded(child: panel ?? cover),
              const SizedBox(width: 24),
              Expanded(child: SingleChildScrollView(child: controls)),
            ],
          ),
        );
      }
      if (small) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: controls,
        );
      }
      final column = ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: cover,
              ),
            ),
            controls,
          ],
        ),
      );
      return Padding(
        padding: EdgeInsets.fromLTRB(wide ? 48 : 24, 8, wide ? 48 : 24, 20),
        child: panel == null
            ? Center(child: column)
            : Row(
                children: [
                  Expanded(flex: 5, child: Center(child: column)),
                  const SizedBox(width: 48),
                  Expanded(flex: 6, child: panel),
                ],
              ),
      );
    },
  );

  Widget _controls(
    BuildContext context,
    MusicLibrary library,
    MusicTrack? track, {
    required bool active,
    required bool loading,
    required String? error,
    required double playSize,
    Widget? cover,
    Widget? panel,
  }) {
    final music = context.read<MusicCubit>();
    final theme = Theme.of(context);
    final wave = MusicWave.playing(library);
    final repeat = library.repeatMode;
    return Column(
      mainAxisSize: panel == null ? MainAxisSize.min : MainAxisSize.max,
      children: [
        Row(
          children: [
            if (cover != null) ...[cover, const SizedBox(width: 12)],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track?.title ??
                        _t('Выберите трек в медиатеке', 'Choose a track'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (error ?? track?.artist case final line?
                      when line.isNotEmpty)
                    Text(
                      line,
                      maxLines: error == null ? 1 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: Colors.white70,
                      ),
                    ),
                ],
              ),
            ),
            if (track != null)
              wave
                  ? WaveLike(
                      music: music,
                      library: library,
                      russian: widget.russian,
                    )
                  : LikeButton(
                      library: library,
                      track: track,
                      russian: widget.russian,
                    ),
          ],
        ),
        if (panel != null)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: panel,
            ),
          )
        else
          const SizedBox(height: 8),
        _Seek(track: track, russian: widget.russian),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            IconButton(
              tooltip: _t('Случайный порядок', 'Shuffle'),
              isSelected: !wave && library.shuffle,
              // В волне порядок и так подобран.
              onPressed: wave
                  ? null
                  : () => music.configure(shuffle: !library.shuffle),
              icon: const Icon(Icons.shuffle_rounded),
            ),
            IconButton(
              tooltip: _t('Предыдущий трек', 'Previous'),
              iconSize: 36,
              onPressed: track == null ? null : music.previous,
              icon: const Icon(Icons.fast_rewind_rounded),
            ),
            PlayKey(
              size: playSize,
              playing: active,
              loading: loading,
              tooltip: active
                  ? _t('Пауза', 'Pause')
                  : _t('Воспроизвести', 'Play'),
              onPressed: library.tracks.isEmpty && track == null
                  ? null
                  : active
                  ? music.pause
                  : music.play,
            ),
            IconButton(
              tooltip: _t('Следующий трек', 'Next'),
              iconSize: 36,
              onPressed: track == null ? null : music.next,
              icon: const Icon(Icons.fast_forward_rounded),
            ),
            IconButton(
              tooltip: switch (repeat) {
                MusicRepeat.off => _t('Повтор выключен', 'Repeat off'),
                MusicRepeat.playlist => _t('Повтор очереди', 'Repeat queue'),
                MusicRepeat.track => _t('Повтор трека', 'Repeat track'),
              },
              isSelected: repeat != MusicRepeat.off,
              onPressed: () => music.configure(repeatMode: repeat.next),
              icon: Icon(
                repeat == MusicRepeat.track
                    ? Icons.repeat_one_rounded
                    : Icons.repeat_rounded,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            const Icon(
              Icons.volume_up_rounded,
              size: 18,
              color: Colors.white70,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GainSlider(
                value: library.volume,
                label: _t('Громкость музыки', 'Music volume'),
                compact: true,
                showValue: false,
                onChanged: (v) => music.configure(volume: v),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _action(
              _Panel.lyrics,
              Icons.lyrics_outlined,
              _t('Текст', 'Lyrics'),
            ),
            if (context.read<AtmosphereCubit?>() != null)
              _action(
                _Panel.atmosphere,
                Icons.air_rounded,
                _t('Атмосфера', 'Ambience'),
              ),
            if (context.watch<SleepTimerCubit?>() case final sleep?)
              Expanded(
                child: _Action(
                  icon: Icons.bedtime_outlined,
                  tooltip: _t('Таймер сна', 'Sleep timer'),
                  label: switch (sleep.state) {
                    final plan? => timerTime(Duration(seconds: plan.seconds)),
                    null => _t('Таймер сна', 'Sleep timer'),
                  },
                  selected: sleep.state != null,
                  onPressed: () => SleepTimerButton.open(
                    context,
                    sleep,
                    russian: widget.russian,
                  ),
                ),
              ),
            _action(
              _Panel.queue,
              Icons.queue_music_rounded,
              _t('Очередь', 'Queue'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _action(_Panel panel, IconData icon, String label) => Expanded(
    child: _Action(
      icon: icon,
      label: label,
      tooltip: label,
      selected: _panel == panel,
      onPressed: () => setState(() => _panel = _panel == panel ? null : panel),
    ),
  );
}

/// Кнопка с подписью; у включённой светлая подложка.
class _Action extends StatelessWidget {
  const _Action({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onPressed,
  });
  final IconData icon;
  final String label;
  final String tooltip;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    excludeFromSemantics: true,
    child: Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(WaloneDesign.controlRadius),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              Container(
                width: 52,
                height: 32,
                decoration: BoxDecoration(
                  color: selected ? Colors.white : null,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: selected ? Colors.black87 : Colors.white,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Обложка с тенью; на паузе отступает назад. Смахивание вниз закрывает плеер.
class _Cover extends StatelessWidget {
  const _Cover({required this.art, required this.playing});
  final Widget art;
  final bool playing;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onVerticalDragEnd: (drag) {
      if ((drag.primaryVelocity ?? 0) > 500) Navigator.maybePop(context);
    },
    child: AnimatedScale(
      scale: playing ? 1 : 0.82,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 450),
      curve: Curves.easeOutBack,
      child: Center(
        child: AspectRatio(
          aspectRatio: 1,
          child: LayoutBuilder(
            builder: (context, box) {
              final radius = BorderRadius.circular(
                box.maxWidth < 80 ? 8 : WaloneDesign.cardRadius,
              );
              return DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black38,
                      blurRadius: 32,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                child: ClipRRect(borderRadius: radius, child: art),
              );
            },
          ),
        ),
      ),
    ),
  );
}

class _Seek extends StatelessWidget {
  const _Seek({required this.track, required this.russian});
  final MusicTrack? track;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final duration = track?.duration ?? 0;
    final position = track == null
        ? 0.0
        : context.select((MusicCubit c) => c.state.position);
    return Column(
      children: [
        GainSlider(
          key: ValueKey(track?.id),
          value: position,
          max: duration > 0 ? duration : 1,
          label: russian ? 'Позиция' : 'Position',
          live: false,
          compact: true,
          showValue: false,
          onChanged: duration <= 0 ? null : context.read<MusicCubit>().seek,
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [TrackTime(position), TrackTime(duration)],
        ),
      ],
    );
  }
}

/// Сердечко складывает песню в плейлист «Любимые треки».
class LikeButton extends StatelessWidget {
  const LikeButton({
    super.key,
    required this.library,
    required this.track,
    this.russian = true,
  });
  final MusicLibrary library;
  final MusicTrack track;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final liked = library.liked?.trackIDs.contains(track.id) ?? false;
    return IconButton(
      tooltip: liked
          ? (russian ? 'Убрать из любимых' : 'Remove from liked')
          : (russian ? 'В любимые' : 'Like'),
      onPressed: () => context.read<MusicCubit>().toggleLike(
        track.id,
        name: russian ? likedPlaylistName : likedPlaylistNameEn,
      ),
      icon: Icon(
        liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        color: liked ? const Color(0xFFFF6B5E) : null,
      ),
    );
  }
}

/// Все фоновые звуки: ползунок включает звук, ноль выключает.
class _Atmosphere extends StatelessWidget {
  const _Atmosphere({required this.russian});
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<AtmosphereCubit>();
    final titles = russian ? ambientTitles : ambientTitlesEn;
    return ListView(
      children: [
        for (final MapEntry(key: id, value: title) in titles.entries)
          if (cubit.state.mix.layers[id] ?? const SoundLayer() case final layer)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SoundScene(
                      id: id,
                      size: 36,
                      volume: layer.volume,
                      lit: layer.enabled,
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: 96,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Expanded(
                    child: GainSlider(
                      value: layer.enabled ? layer.volume : 0,
                      label: title,
                      compact: true,
                      onChanged: (v) => cubit.setLayer(
                        id,
                        enabled: v > 0,
                        volume: v > 0 ? v : null,
                        start: v > 0,
                      ),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

/// Что сыграет дальше, в настоящем порядке.
class _Queue extends StatelessWidget {
  const _Queue({required this.library, required this.russian});
  final MusicLibrary library;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final byID = {
      for (final t in [...library.wave, ...library.tracks]) t.id: t,
    };
    final tracks = music.playbackQueue.map((id) => byID[id]).nonNulls.toList();
    if (tracks.isEmpty) {
      return Center(child: Text(russian ? 'Очередь пуста' : 'Queue is empty'));
    }
    return Material(
      type: MaterialType.transparency,
      child: ListView.builder(
        itemCount: tracks.length,
        itemBuilder: (context, i) {
          final track = tracks[i];
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
            leading: SizedBox(
              width: 32,
              child: Center(
                child: i == 0
                    ? const Icon(Icons.graphic_eq_rounded)
                    : Text('$i'),
              ),
            ),
            title: Text(
              track.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: track.artist.isEmpty
                ? null
                : Text(
                    track.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            onTap: i == 0
                ? null
                : () => music.play(
                    trackID: track.id,
                    playlistID: library.playingID,
                  ),
          );
        },
      ),
    );
  }
}

/// Мягкие пятна в цветах обложки плывут под музыку и замирают на паузе.
class LivingBackdrop extends StatelessWidget {
  const LivingBackdrop({
    super.key,
    required this.colors,
    required this.running,
  });
  final List<Color> colors;
  final bool running;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: Looping(
      duration: const Duration(seconds: 48),
      running: running,
      builder: (context, phase) => AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 1200),
        layoutBuilder: (child, previous) =>
            Stack(fit: StackFit.expand, children: [...previous, ?child]),
        child: CustomPaint(
          key: ValueKey(Object.hashAll(colors)),
          painter: _BlobPainter(phase, colors),
        ),
      ),
    ),
  );
}

class _BlobPainter extends CustomPainter {
  _BlobPainter(this.phase, this.colors) : super(repaint: phase);
  final Animation<double> phase;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = colors.first);
    final radius = size.longestSide * 0.6;
    for (final (i, (x, y)) in const [
      (0.1, 0.05),
      (0.95, 0.3),
      (0.75, 1.0),
    ].indexed) {
      // Целое число оборотов за круг: пятно не прыгает в его конце.
      final turn = 2 * pi * (phase.value * (i.isEven ? 1 : -2) + i / 3);
      final center = Offset(
        size.width * (x + 0.18 * cos(turn)),
        size.height * (y + 0.16 * sin(turn)),
      );
      final color = colors[1 + i % (colors.length - 1)];
      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)])
              .createShader(Rect.fromCircle(center: center, radius: radius)),
      );
    }
  }

  @override
  bool shouldRepaint(_BlobPainter old) => old.colors != colors;
}
