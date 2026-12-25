import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../data/track_covers.dart';
import '../domain/music.dart';

/// Квадратная обложка трека или нота, пока её нет.
class TrackCover extends StatefulWidget {
  const TrackCover({
    super.key,
    required this.covers,
    required this.track,
    required this.size,
    this.overlay,
    this.pixels,
  });

  /// Точек по высоте, если размер на экране для чёткости не важен.
  final int? pixels;
  final TrackCovers covers;
  final MusicTrack? track;
  final double size;

  /// Рисуется поверх; получает true, когда под ним есть картинка.
  final Widget Function(bool covered)? overlay;

  @override
  State<TrackCover> createState() => _TrackCoverState();
}

class _TrackCoverState extends State<TrackCover> {
  MusicTrack? _requested;
  File? _file;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(TrackCover old) {
    super.didUpdateWidget(old);
    if (old.track?.id == widget.track?.id) return;
    _release();
    _file = null;
    unawaited(_load());
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  void _release() {
    if (_requested case final track?) widget.covers.release(track);
    _requested = null;
  }

  Future<void> _load() async {
    final track = widget.track;
    if (track == null || TrackCovers.source(track) == null) return;
    _requested = track;
    void show(File? file) {
      if (mounted && _requested == track && file != null) {
        setState(() => _file = file);
      }
    }

    show(await widget.covers.request(track));
    if (!mounted || _requested != track) return;
    if (widget.pixels == null && widget.size > 100) {
      show(await widget.covers.request(track, large: true));
      widget.covers.release(track);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final overlay = widget.overlay;
    final file = _file;
    Widget empty() => overlay == null
        ? Icon(
            Icons.music_note_rounded,
            size: widget.size * 0.45,
            color: scheme.onSurfaceVariant,
          )
        : const SizedBox.shrink();
    return SizedBox.square(
      dimension: widget.size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.size >= 64 ? 8 : 5),
        child: ColoredBox(
          color: scheme.onSurface.withValues(alpha: 0.08),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (file == null)
                empty()
              else
                // Название и исполнитель написаны рядом.
                ExcludeSemantics(
                  child: Image.file(
                    file,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    cacheHeight:
                        widget.pixels ??
                        (widget.size * MediaQuery.devicePixelRatioOf(context))
                            .ceil(),
                    errorBuilder: (_, _, _) => empty(),
                  ),
                ),
              ?overlay?.call(file != null),
            ],
          ),
        ),
      ),
    );
  }
}

/// Кнопка поверх обложки: значок виден при наведении, фокусе или [active].
class CoverButton extends StatelessWidget {
  const CoverButton({
    super.key,
    required this.covers,
    required this.track,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
  });
  final TrackCovers covers;
  final MusicTrack track;
  final String tooltip;
  final Widget icon;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) => TrackCover(
    covers: covers,
    track: track,
    size: 40,
    overlay: (covered) {
      bool shown(Set<WidgetState> states) =>
          active ||
          states.contains(WidgetState.hovered) ||
          states.contains(WidgetState.focused);
      return IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        style: ButtonStyle(
          shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
          backgroundColor: !covered
              ? null
              : WidgetStateProperty.resolveWith(
                  (states) => shown(states)
                      ? Colors.black.withValues(alpha: 0.5)
                      : Colors.transparent,
                ),
          foregroundColor: !covered
              ? null
              : WidgetStateProperty.resolveWith(
                  (states) => shown(states) ? Colors.white : Colors.transparent,
                ),
        ),
        icon: icon,
      );
    },
  );
}
