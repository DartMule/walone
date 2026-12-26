import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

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
    this.radius,
  });

  /// Точек по высоте, если размер на экране для чёткости не важен.
  final int? pixels;
  final double? radius;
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
  bool _loading = false;
  bool _checking = false;
  ScrollPosition? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Размер окна меняет видимую область без прокрутки.
    MediaQuery.sizeOf(context);
    _scroll?.removeListener(_loadWhenVisible);
    _scroll = Scrollable.maybeOf(context)?.position
      ?..addListener(_loadWhenVisible);
    _loadWhenVisible();
  }

  /// Список заранее строит строки за краем экрана: их обложки не нужны.
  void _loadWhenVisible() {
    if (_checking || _requested != null) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      if (!mounted || _requested != null) return;
      final box = context.findRenderObject()! as RenderBox;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport is RenderBox) {
        final area = MatrixUtils.transformRect(
          box.getTransformTo(viewport),
          Offset.zero & box.size,
        );
        if (!area.overlaps(Offset.zero & (viewport as RenderBox).size)) return;
      }
      unawaited(_load());
    });
  }

  @override
  void didUpdateWidget(TrackCover old) {
    super.didUpdateWidget(old);
    // После сбоя сети обложка запрашивается снова при обновлении виджета.
    final same = old.track?.id == widget.track?.id;
    if (same && (_file != null || _loading)) return;
    _release();
    if (!same) _file = null;
    _loadWhenVisible();
  }

  @override
  void dispose() {
    _scroll?.removeListener(_loadWhenVisible);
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
    _loading = true;
    void show(File? file) {
      if (mounted && _requested == track && file != null) {
        setState(() => _file = file);
      }
    }

    final file = await widget.covers.request(track);
    if (!mounted || _requested != track) return;
    _loading = false;
    show(file);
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
        borderRadius: BorderRadius.circular(
          widget.radius ?? (widget.size >= 64 ? 8 : 5),
        ),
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
