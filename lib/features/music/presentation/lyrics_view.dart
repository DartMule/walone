import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_bloc/flutter_bloc.dart';

import '../data/track_lyrics.dart';
import '../domain/music.dart';
import 'music_cubit.dart';

/// Текст песни: строка, которую поют, ярче остальных и держится на месте.
/// Нажатие на строку перематывает к ней.
class LyricsView extends StatefulWidget {
  const LyricsView({
    super.key,
    required this.track,
    required this.russian,
    this.inactiveAlpha = .5,
  });
  final double inactiveAlpha;
  final MusicTrack track;
  final bool russian;

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  List<LyricsLine>? _lines;
  bool _failed = false;
  List<GlobalKey> _keys = const [];
  int _shown = -2;

  /// Пока человек листает сам, текст за песней не едет.
  DateTime? _heldUntil;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final lyrics = context.read<MusicCubit>().repository.lyrics;
    try {
      final lines = await lyrics.request(widget.track);
      if (!mounted) return;
      setState(() {
        _lines = lines;
        _keys = [for (final _ in lines) GlobalKey()];
      });
    } on Exception {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _follow(int index) {
    if (_shown == index) return;
    _shown = index;
    if (_heldUntil?.isAfter(DateTime.now()) ?? false) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final line = _keys[index < 0 ? 0 : index].currentContext;
      if (line == null) return;
      unawaited(
        Scrollable.ensureVisible(
          line,
          alignment: 0.3,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 600),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = _lines;
    if (_failed) {
      return _message(
        widget.russian
            ? 'Не удалось загрузить текст'
            : 'Could not load the lyrics',
        action: TextButton(
          onPressed: () {
            setState(() => _failed = false);
            unawaited(_load());
          },
          child: Text(widget.russian ? 'Повторить' : 'Retry'),
        ),
      );
    }
    if (lines == null) {
      return _message(widget.russian ? 'Ищем текст…' : 'Looking for lyrics…');
    }
    if (lines.isEmpty) {
      return _message(
        widget.russian
            ? 'Для этой песни текста нет'
            : 'No lyrics for this song',
      );
    }
    final timed = lines.first.at != null;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (box) => const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Colors.transparent,
          Colors.black,
          Colors.black,
          Colors.transparent,
        ],
        stops: [0, 0.12, 0.8, 1],
      ).createShader(box),
      child: LayoutBuilder(
        builder: (context, box) => NotificationListener<UserScrollNotification>(
          onNotification: (scroll) {
            if (scroll.direction != ScrollDirection.idle) {
              _heldUntil = DateTime.now().add(const Duration(seconds: 4));
            }
            return false;
          },
          child: SingleChildScrollView(
            padding: EdgeInsets.only(
              top: box.maxHeight * (timed ? 0.3 : 0.14),
              bottom: box.maxHeight * (timed ? 0.6 : 0.2),
            ),
            child: BlocSelector<MusicCubit, MusicState, int>(
              selector: (state) => state.library.trackID == widget.track.id
                  ? TrackLyrics.current(lines, state.position)
                  : -1,
              builder: (context, current) {
                if (timed) _follow(current);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (i, line) in lines.indexed)
                      _line(i, line, current, box.maxWidth),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _line(int i, LyricsLine line, int current, double width) {
    final large = width >= 420;
    final at = line.at;
    final text = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      child: AnimatedDefaultTextStyle(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 350),
        style: DefaultTextStyle.of(context).style.copyWith(
          fontSize: at == null ? (large ? 20 : 17) : (large ? 28 : 22),
          height: 1.25,
          fontWeight: at == null ? FontWeight.w500 : FontWeight.w700,
          color: Colors.white.withValues(
            alpha: at == null || i == current ? 1 : widget.inactiveAlpha,
          ),
        ),
        // Пустая строка с отметкой — проигрыш.
        child: Text(line.text.isEmpty && at != null ? '♪' : line.text),
      ),
    );
    if (at == null) return KeyedSubtree(key: _keys[i], child: text);
    return InkWell(
      key: _keys[i],
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        _heldUntil = null;
        unawaited(context.read<MusicCubit>().seek(at));
      },
      child: text,
    );
  }

  Widget _message(String text, {Widget? action}) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(text, textAlign: TextAlign.center),
        ?action,
      ],
    ),
  );
}
