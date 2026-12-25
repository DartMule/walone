import 'dart:math';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../domain/music.dart';
import 'music_cubit.dart';
import 'music_page.dart';
import 'track_cover.dart';

/// Плеер на всё окно: обложка и её размытые цвета, медленно плывущие фоном.
class NowPlaying extends StatelessWidget {
  const NowPlaying({super.key});

  static Future<void> open(BuildContext context) {
    final music = context.read<MusicCubit>();
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 300);
    return Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: motion,
        reverseTransitionDuration: motion,
        pageBuilder: (_, _, _) =>
            BlocProvider.value(value: music, child: const NowPlaying()),
        transitionsBuilder: (_, animation, _, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Поверх цветов обложки читается только светлый текст в обеих темах.
    final dark = WaloneDesign.theme(Brightness.dark);
    return Theme(
      data: dark.copyWith(
        colorScheme: dark.colorScheme.copyWith(
          primary: Colors.white,
          surface: Colors.black,
          onSurface: Colors.white,
          onSurfaceVariant: Colors.white70,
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
      ),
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
              builder: _content,
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, MusicState state) {
    final cubit = context.read<MusicCubit>();
    final track = state.library.track(state.library.trackID);
    final theme = Theme.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    final fade = still ? Duration.zero : const Duration(milliseconds: 700);
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedSwitcher(
          duration: fade,
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          child: _Backdrop(
            key: ValueKey(track?.id),
            track: track,
            moving:
                state.playing &&
                !still &&
                (WaloneGlassHost.maybeOf(context)?.windowVisible ?? true),
          ),
        ),
        const ColoredBox(color: Color(0x99000000)),
        SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final cover = min(
                400.0,
                min(constraints.maxWidth - 96, constraints.maxHeight - 300),
              ).clamp(120.0, 400.0);
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: SizedBox(
                    width: max(cover, 320),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // На паузе обложка отступает, при игре выходит вперёд.
                        AnimatedScale(
                          scale: state.active ? 1 : 0.84,
                          duration: still
                              ? Duration.zero
                              : const Duration(milliseconds: 450),
                          curve: Curves.easeOutCubic,
                          child: DecoratedBox(
                            decoration: const BoxDecoration(
                              boxShadow: [
                                BoxShadow(
                                  color: Color(0x80000000),
                                  blurRadius: 48,
                                  offset: Offset(0, 20),
                                ),
                              ],
                            ),
                            child: AnimatedSwitcher(
                              duration: fade,
                              child: TrackCover(
                                key: ValueKey(track?.id),
                                covers: cubit.repository.covers,
                                track: track,
                                size: cover,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),
                        Text(
                          track?.title ?? 'Выберите трек в медиатеке',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: 24,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          state.error ?? track?.artist ?? '',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 15,
                            color: Colors.white.withValues(alpha: 0.85),
                          ),
                        ),
                        const SizedBox(height: 12),
                        const MusicTransport(),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        Positioned(
          top: 36,
          right: 16,
          child: IconButton(
            tooltip: 'Свернуть плеер',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.close_fullscreen_rounded, size: 20),
          ),
        ),
      ],
    );
  }
}

/// Три копии обложки вращаются с разной скоростью под общим размытием.
class _Backdrop extends StatefulWidget {
  const _Backdrop({super.key, required this.track, required this.moving});
  final MusicTrack? track;
  final bool moving;

  @override
  State<_Backdrop> createState() => _BackdropState();
}

class _BackdropState extends State<_Backdrop>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 90),
  );

  @override
  void initState() {
    super.initState();
    if (widget.moving) _turn.repeat();
  }

  @override
  void didUpdateWidget(_Backdrop old) {
    super.didUpdateWidget(old);
    if (old.moving != widget.moving) {
      // На паузе и в скрытом окне кадры не нужны.
      widget.moving ? _turn.repeat() : _turn.stop();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: RepaintBoundary(
      child: ClipRect(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final side = constraints.biggest.longestSide;
            Widget layer(Alignment at, double size, int turns) => Align(
              alignment: at,
              child: AnimatedBuilder(
                animation: _turn,
                builder: (_, child) => Transform.rotate(
                  angle: _turn.value * 2 * pi * turns,
                  child: child,
                ),
                child: OverflowBox(
                  maxWidth: side * size,
                  maxHeight: side * size,
                  child: TrackCover(
                    covers: context.read<MusicCubit>().repository.covers,
                    track: widget.track,
                    size: side * size,
                    // Под размытием хватает нескольких десятков точек.
                    pixels: 64,
                    overlay: (_) => const SizedBox.shrink(),
                  ),
                ),
              ),
            );
            return ColorFiltered(
              // Размытие гасит цвета, насыщенность возвращает их.
              colorFilter: const ColorFilter.matrix([
                1.55, -0.50, -0.05, 0, 0, //
                -0.15, 1.20, -0.05, 0, 0, //
                -0.15, -0.50, 1.65, 0, 0, //
                0, 0, 0, 1, 0,
              ]),
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(
                  sigmaX: 60,
                  sigmaY: 60,
                  tileMode: TileMode.clamp,
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    layer(Alignment.center, 1.5, 1),
                    layer(Alignment.topLeft, 0.7, -2),
                    layer(Alignment.bottomRight, 0.6, 3),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
