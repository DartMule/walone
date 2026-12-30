import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/design_system.dart';
import '../domain/music.dart';
import 'music_cubit.dart';
import 'now_playing.dart' show CoverBackdrop;
import 'wave.dart';

/// «Моя волна»: включает волну, а пока она играет, показывает песню и движется
/// вместе с музыкой. Фон в цвете обложки, до запуска в цвете иконки.
class WaveCard extends StatelessWidget {
  const WaveCard({super.key, required this.music, this.russian = true});
  final MusicCubit music;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final wave = music.wave;
    return ListenableBuilder(
      listenable: Listenable.merge([wave.loading, wave.error]),
      builder: (context, _) =>
          BlocSelector<MusicCubit, MusicState, (MusicTrack?, bool, bool, bool)>(
            bloc: music,
            selector: (s) {
              final library = s.library;
              if (!MusicWave.playing(library)) {
                return (null, false, false, false);
              }
              final track = library.queued(library.trackID);
              return (
                track,
                library.track(library.trackID) != null,
                s.active,
                s.loading,
              );
            },
            builder: (context, value) {
              final (track, own, active, buffering) = value;
              final starting = wave.loading.value && track == null;
              final VoidCallback? press = starting
                  ? null
                  : track == null
                  ? wave.start
                  : active
                  ? music.pause
                  : music.play;
              final error = wave.error.value;
              final note = starting
                  ? (russian ? 'Подбираем песни…' : 'Picking songs…')
                  : track != null
                  ? '${own ? (russian ? 'Из медиатеки' : 'From library') : (russian ? 'Новое' : 'New')}: ${[track.title, if (track.artist.isNotEmpty) track.artist].join(', ')}'
                  : error != null
                  ? (russian ? error.$1 : error.$2)
                  : (russian
                        ? 'Любимое и новое вперемешку'
                        : 'Your favorites mixed with new songs');
              final text = Theme.of(context).textTheme;
              final content = Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Row(
                      children: [
                        PlayKey(
                          size: 48,
                          playing: active,
                          loading: starting || (active && buffering),
                          tooltip: active
                              ? (russian ? 'Остановить волну' : 'Pause wave')
                              : (russian ? 'Включить волну' : 'Play wave'),
                          onPressed: press,
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                russian ? 'Моя волна' : 'My wave',
                                style: text.titleLarge?.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                note,
                                // Название песни не меняет высоту карточки.
                                maxLines: track == null ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: text.bodyMedium?.copyWith(
                                  color: Colors.white.withValues(alpha: 0.8),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  SizedBox(
                    height: 48,
                    width: double.infinity,
                    child: _WaveLines(music: music, running: active),
                  ),
                ],
              );
              return ClipRRect(
                borderRadius: BorderRadius.circular(WaloneDesign.playerRadius),
                child: MouseRegion(
                  cursor: press == null
                      ? MouseCursor.defer
                      : SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    // Для чтения с экрана то же делает кнопка внутри.
                    excludeFromSemantics: true,
                    onTap: press,
                    child: track == null
                        ? ColoredBox(color: WaloneDesign.keyInk, child: content)
                        : CoverBackdrop(
                            track: track,
                            builder: (_, _, _) => content,
                          ),
                  ),
                ),
              );
            },
          ),
    );
  }
}

/// Линии волны: в тишине замирают, под музыку плывут и растут с громкостью.
class _WaveLines extends StatefulWidget {
  const _WaveLines({required this.music, required this.running});
  final MusicCubit music;
  final bool running;

  @override
  State<_WaveLines> createState() => _WaveLinesState();
}

class _WaveLinesState extends State<_WaveLines>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 14),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_WaveLines old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (!widget.running || MediaQuery.disableAnimationsOf(context)) {
      _phase.stop();
    } else if (!_phase.isAnimating) {
      _phase.repeat();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: _WavePainter(_phase, widget.music.visualization),
    ),
  );
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.phase, this.bars) : super(repaint: phase);
  final Animation<double> phase;
  final ValueListenable<List<double>?> bars;
  // Громкость меняется рывками, линии следуют за ней плавно.
  double _level = 0.3;

  @override
  void paint(Canvas canvas, Size size) {
    final now = bars.value;
    final target = now == null || now.isEmpty
        ? 0.3
        : now.reduce((a, b) => a + b) / now.length;
    _level += (target - _level) * 0.06;
    for (var i = 0; i < 5; i++) {
      final path = Path();
      for (var x = 0.0; x <= size.width + 6; x += 6) {
        final t = x / size.width;
        // Целое число оборотов за круг: линия не прыгает в его конце.
        final turn =
            t * (1.2 + i * 0.22) +
            phase.value * (i.isEven ? -1 : -2) +
            i * 0.13;
        final y =
            size.height *
            (0.5 +
                (0.16 + 0.3 * _level) *
                    (1 - i * 0.13) *
                    sin(2 * pi * turn) *
                    (0.6 + 0.4 * sin(pi * t * 2 + i)));
        x == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = i == 0 ? 2.5 : 1.5
          ..color = WaloneDesign.keyFace.withValues(alpha: 0.75 - i * 0.13),
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.phase != phase || old.bars != bars;
}

/// Сердечко на месте «Перемешать»: порядок волны и так всегда новый.
class WaveLike extends StatelessWidget {
  const WaveLike({
    super.key,
    required this.music,
    required this.library,
    this.russian = true,
  });
  final MusicCubit music;
  final MusicLibrary library;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final track = library.queued(library.trackID);
    final liked = library.tracks.any((t) => t.id == track?.id);
    return IconButton(
      tooltip: liked
          ? (russian ? 'Уже в медиатеке' : 'Already in library')
          : (russian
                ? 'Нравится: добавить в медиатеку'
                : 'Like: add to library'),
      isSelected: liked,
      onPressed: liked || track == null ? null : () => music.wave.like(track),
      icon: Icon(liked ? Icons.favorite : Icons.favorite_border),
    );
  }
}
