import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../atmosphere/presentation/sound_scene.dart';
import '../../timer/presentation/timer_cubit.dart';
import '../../timer/presentation/timer_page.dart' show shortTimerTime;
import '../../timer/presentation/timer_readout.dart';
import '../domain/music.dart';
import 'cover_color.dart';
import 'music_cubit.dart';
import 'music_page.dart';

/// Плеер на всё окно: обложка во всю высоту, рядом фон в её цвете.
/// Без обложки её место занимает сцена из «Атмосферы».
class NowPlaying extends StatelessWidget {
  const NowPlaying({super.key});

  static Future<void> open(BuildContext context) {
    final music = context.read<MusicCubit>();
    final atmosphere = context.read<AtmosphereCubit?>();
    final timer = context.read<TimerCubit?>();
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 300);
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: motion,
        reverseTransitionDuration: motion,
        pageBuilder: (_, _, _) => MultiBlocProvider(
          providers: [
            BlocProvider.value(value: music),
            if (atmosphere != null) BlocProvider.value(value: atmosphere),
            if (timer != null) BlocProvider.value(value: timer),
          ],
          child: const NowPlaying(),
        ),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  /// Поверх цветов обложки читается только светлый текст в обеих темах.
  static ThemeData theme() {
    final dark = WaloneDesign.theme(Brightness.dark);
    return dark.copyWith(
      colorScheme: dark.colorScheme.copyWith(
        primary: Colors.white,
        surface: Colors.black,
        onSurface: Colors.white,
        onSurfaceVariant: Colors.white70,
      ),
      sliderTheme: dark.sliderTheme.copyWith(
        inactiveTrackColor: Colors.white24,
      ),
      // Готовые стили темы не следуют за изменённой схемой цветов.
      textTheme: dark.textTheme.apply(
        bodyColor: Colors.white,
        displayColor: Colors.white,
      ),
      iconButtonTheme: IconButtonThemeData(
        style: dark.iconButtonTheme.style?.copyWith(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? Colors.white38
                : states.contains(WidgetState.selected)
                ? Colors.white
                : Colors.white70,
          ),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? Colors.white24 : null,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: theme(),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.maybePop(context),
        },
        // Область, а не узел: Escape работает и после нажатия на ползунок.
        child: FocusScope(
          autofocus: true,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: BlocBuilder<MusicCubit, MusicState>(
              buildWhen: (a, b) =>
                  a.library != b.library ||
                  a.playing != b.playing ||
                  a.loading != b.loading ||
                  a.error != b.error,
              builder: (context, state) => _Player(
                track: state.library.queued(state.library.trackID),
                error: state.error,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Обложка трека и фон в её цвете. Пока обложки нет, [cover] пуст, а цвет
/// берётся у сцены звучащего фона.
class CoverBackdrop extends StatefulWidget {
  const CoverBackdrop({super.key, required this.track, required this.builder});
  final MusicTrack? track;

  /// [art] заполняет отведённое место: обложка или сцена.
  final Widget Function(BuildContext context, Widget art, Color back) builder;

  @override
  State<CoverBackdrop> createState() => _CoverBackdropState();
}

class _CoverBackdropState extends State<CoverBackdrop> {
  File? _cover;
  Color? _color;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(CoverBackdrop old) {
    super.didUpdateWidget(old);
    if (old.track?.id != widget.track?.id) unawaited(_load());
  }

  /// Картинка и цвет меняются вместе, прежние остаются до готовности новых.
  Future<void> _load() async {
    final track = widget.track;
    final covers = context.read<MusicCubit>().repository.covers;
    bool current() => mounted && widget.track?.id == track?.id;
    var shown = false;
    if (track != null) {
      // Обложка из списка уже на диске, крупная может ещё скачиваться.
      for (final large in [false, true]) {
        final file = await covers.request(track, large: large);
        covers.release(track);
        if (!current()) return;
        if (file == null) continue;
        try {
          final color = await coverColorOf(file);
          if (!current()) return;
          shown = true;
          setState(() {
            _cover = file;
            _color = color;
          });
        } on Exception {
          // Битый файл — то же, что его отсутствие.
        }
      }
    }
    if (shown || !current()) return;
    setState(() => _cover = null);
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final fade = still ? Duration.zero : const Duration(milliseconds: 500);
    final layers = context
        .watch<AtmosphereCubit?>()
        ?.state
        .mix
        .layers
        .entries
        .where((layer) => layer.value.enabled);
    final scene = layers?.firstOrNull?.key ?? 'ocean';
    final back = _cover == null
        // Светлое небо затемняем: текст плеера всегда белый.
        ? Color.lerp(
            ScenePanorama.sky(scene),
            Colors.black,
            ScenePanorama.sky(scene).computeLuminance() > 0.2 ? 0.65 : 0.25,
          )!
        : _color!;
    final art = AnimatedSwitcher(
      duration: fade,
      layoutBuilder: (child, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?child]),
      child: _cover == null
          ? ScenePanorama(key: ValueKey(scene), id: scene)
          : ExcludeSemantics(
              key: ValueKey(_cover!.path),
              // У картинок с YouTube бывает светлая кромка в пару точек:
              // увеличение уводит её за край.
              child: ClipRect(
                child: Transform.scale(
                  scale: 1.03,
                  child: Image.file(
                    _cover!,
                    fit: BoxFit.cover,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
            ),
    );
    return AnimatedContainer(
      duration: fade,
      color: back,
      child: widget.builder(context, art, back),
    );
  }
}

class _Player extends StatelessWidget {
  const _Player({required this.track, required this.error});
  final MusicTrack? track;
  final String? error;

  @override
  Widget build(BuildContext context) => CoverBackdrop(
    track: track,
    builder: (context, art, back) {
      final theme = Theme.of(context);
      return LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth >= 760;
          final artWidth = min(box.maxHeight, box.maxWidth - 380);
          final info = SafeArea(
            top: wide,
            child: _info(context, track, theme, wide),
          );
          return Stack(
            children: [
              Positioned.fill(
                child: wide
                    ? Row(
                        children: [
                          Expanded(child: info),
                          SizedBox(
                            width: artWidth,
                            height: box.maxHeight,
                            child: art,
                          ),
                        ],
                      )
                    : Column(
                        children: [
                          SizedBox(
                            height: box.maxHeight * 0.42,
                            width: box.maxWidth,
                            child: art,
                          ),
                          Expanded(child: info),
                        ],
                      ),
              ),
              Positioned(
                top: 16 + MediaQuery.paddingOf(context).top,
                right: 16,
                child: IconButton(
                  tooltip: 'Свернуть плеер',
                  style: IconButton.styleFrom(
                    backgroundColor: back.withValues(alpha: 0.8),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.square(40),
                  ),
                  onPressed: () => Navigator.maybePop(context),
                  icon: const Icon(Icons.close_fullscreen_rounded, size: 20),
                ),
              ),
            ],
          );
        },
      );
    },
  );

  Widget _info(
    BuildContext context,
    MusicTrack? track,
    ThemeData theme,
    bool wide,
  ) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: box.maxHeight,
          minWidth: box.maxWidth,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: wide ? 36 : 24,
            vertical: wide ? 36 : 20,
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Таймер тикает пять раз в секунду, цифры меняются раз.
              if (context.select(
                    (TimerCubit? c) => switch (c?.state) {
                      final timer? when timer.current.running => (
                        timer.label,
                        shortTimerTime(timer.time),
                      ),
                      _ => null,
                    },
                  )
                  case (final label, final time)?) ...[
                Text(
                  label,
                  style: theme.textTheme.titleMedium?.copyWith(fontSize: 16),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: TimerReadout(
                    value: time,
                    style: TextStyle(
                      fontFamily: WaloneDesign.digits,
                      fontSize: wide ? 88 : 56,
                      height: 1.15,
                    ),
                  ),
                ),
                SizedBox(height: wide ? 56 : 16),
              ],
              Text(
                track?.title ?? 'Выберите трек в медиатеке',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontSize: wide ? 32 : 24,
                  height: 1.15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                error ?? track?.artist ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge?.copyWith(
                  fontSize: 16,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
              ),
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: const MusicTransport(),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
