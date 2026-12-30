import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../atmosphere/presentation/sound_scene.dart';
import '../../timer/presentation/sleep_timer_cubit.dart';
import '../../timer/presentation/timer_cubit.dart';
import '../data/music_cover.dart';
import '../domain/music.dart';
import 'cover_color.dart';
import 'import_cubit.dart';
import 'music_cubit.dart';
import 'player_view.dart';

/// Плеер на весь экран. Без обложки её место занимает сцена из «Атмосферы».
class NowPlaying extends StatelessWidget {
  const NowPlaying({
    super.key,
    this.desktop = false,
    this.russian = true,
    this.output,
    this.queue = false,
    this.menu,
  });
  final bool desktop;
  final bool russian;
  final Widget? output;

  /// Открыть сразу с очередью.
  final bool queue;

  /// Кнопка «•••» для трека из медиатеки.
  final Widget Function(MusicTrack track)? menu;

  static Future<void> open(
    BuildContext context, {
    bool desktop = false,
    bool russian = true,
    Widget? output,
    bool queue = false,
    Widget Function(MusicTrack track)? menu,
  }) {
    final music = context.read<MusicCubit>();
    final atmosphere = context.read<AtmosphereCubit?>();
    final timer = context.read<TimerCubit?>();
    final sleep = context.read<SleepTimerCubit?>();
    final importer = context.read<ImportCubit?>();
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
            if (sleep != null) BlocProvider.value(value: sleep),
            if (importer != null) BlocProvider.value(value: importer),
          ],
          child: NowPlaying(
            desktop: desktop,
            russian: russian,
            output: output,
            queue: queue,
            menu: menu,
          ),
        ),
        transitionsBuilder: (_, animation, _, child) => SlideTransition(
          position: animation.drive(
            Tween(
              begin: const Offset(0, 1),
              end: Offset.zero,
            ).chain(CurveTween(curve: Curves.easeOutCubic)),
          ),
          child: child,
        ),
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
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Theme(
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
              body: PlayerView(
                desktop: desktop,
                russian: russian,
                output: output,
                queue: queue,
                menu: menu,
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
  const CoverBackdrop({
    super.key,
    required this.track,
    required this.builder,
    this.desktop = false,
  });
  final bool desktop;
  final MusicTrack? track;

  /// [art] заполняет отведённое место: обложка или сцена.
  final Widget Function(BuildContext context, Widget art, List<Color> colors)
  builder;

  @override
  State<CoverBackdrop> createState() => _CoverBackdropState();
}

class _CoverBackdropState extends State<CoverBackdrop> {
  ImageProvider? _cover;
  List<Color>? _colors;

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
    final repository = context.read<MusicCubit>().repository;
    final covers = repository.covers;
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
          final colors = await coverColorsOf(
            await file.readAsBytes(),
            liquid: widget.desktop,
          );
          if (!current()) return;
          shown = true;
          setState(() {
            _cover = FileImage(file);
            _colors = colors;
          });
        } on Exception {
          // Битый файл — то же, что его отсутствие.
        }
      }
    }
    if (shown || !current()) return;
    if (widget.desktop && track != null && !track.online) {
      final bytes = await readMusicCover(repository.audioPath(track));
      if (!current()) return;
      if (bytes != null) {
        try {
          final colors = await coverColorsOf(bytes, liquid: true);
          if (!current()) return;
          setState(() {
            _cover = MemoryImage(bytes);
            _colors = colors;
          });
          return;
        } on Exception {
          // Если декодирование не удалось, показываем сцену атмосферы.
        }
      }
    }
    if (current()) setState(() => _cover = null);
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
        : _colors!.first;
    final art = AnimatedSwitcher(
      duration: fade,
      layoutBuilder: (child, previous) =>
          Stack(fit: StackFit.expand, children: [...previous, ?child]),
      child: _cover == null
          ? ScenePanorama(key: ValueKey(scene), id: scene)
          : ExcludeSemantics(
              key: ValueKey(_cover),
              // У картинок с YouTube бывает светлая кромка в пару точек:
              // увеличение уводит её за край.
              child: ClipRect(
                child: Transform.scale(
                  scale: 1.03,
                  child: Image(
                    image: _cover!,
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
      child: widget.builder(
        context,
        art,
        _cover == null
            ? [
                back,
                Color.lerp(back, Colors.white, widget.desktop ? .28 : .1)!,
                widget.desktop ? ScenePanorama.sky(scene) : back,
              ]
            : _colors!,
      ),
    );
  }
}
