part of 'player_view.dart';

/// Настольный режим. Панель текста, атмосферы или очереди остаётся доступной
/// без движения мыши. На телефоне сохраняется обычный плеер.
class _PlayerEffects extends StatefulWidget {
  const _PlayerEffects({
    required this.art,
    required this.colors,
    required this.playing,
    required this.canHide,
    required this.builder,
  });

  final Widget art;
  final List<Color> colors;
  final bool playing, canHide;
  final Widget Function(Widget cover, Widget effects) builder;

  @override
  State<_PlayerEffects> createState() => _PlayerEffectsState();
}

class _PlayerEffectsState extends State<_PlayerEffects> {
  Timer? _timer;
  bool _visible = true;
  double? _background;
  bool? _artwork;

  @override
  void initState() {
    super.initState();
    SemanticsBinding.instance.addSemanticsEnabledListener(_wake);
    _wake();
  }

  @override
  void didUpdateWidget(_PlayerEffects old) {
    super.didUpdateWidget(old);
    if (widget.canHide != old.canHide || widget.playing != old.playing) _wake();
  }

  void _wake({bool held = false}) {
    _timer?.cancel();
    if (!_visible) setState(() => _visible = true);
    if (!held &&
        widget.canHide &&
        widget.playing &&
        !SemanticsBinding.instance.semanticsEnabled) {
      _timer = Timer(const Duration(seconds: 3), () {
        if (ModalRoute.isCurrentOf(context) != false) {
          setState(() => _visible = false);
        } else {
          _wake();
        }
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    SemanticsBinding.instance.removeSemanticsEnabledListener(_wake);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Уходящий слой сохраняет палитру предыдущей обложки.
    final colors = widget.colors;
    final appearance = WaloneGlassHost.maybeOf(context);
    final background = _background ?? appearance?.backgroundPulse ?? 1.0;
    final artwork = _artwork ?? appearance?.pulseArtwork ?? false;
    final still = MediaQuery.disableAnimationsOf(context);
    final moving = widget.playing && !still;
    final music = context.read<MusicCubit>();
    void change(double strength, bool pulse) {
      setState(() {
        _background = strength;
        _artwork = pulse;
      });
      appearance?.setPlayerEffects(background: strength, artwork: pulse);
    }

    return Focus(
      autofocus: true,
      skipTraversal: true,
      onKeyEvent: (_, _) {
        _wake();
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor: _visible ? MouseCursor.defer : SystemMouseCursors.none,
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerHover: (_) => _wake(),
          onPointerDown: (_) => _wake(held: true),
          onPointerUp: (_) => _wake(),
          onPointerCancel: (_) => _wake(),
          onPointerSignal: (_) => _wake(),
          child: Looping(
            duration: const Duration(seconds: 48),
            running: moving,
            builder: (context, cycle) {
              final art = AnimatedBuilder(
                animation: artwork && moving ? cycle : kAlwaysCompleteAnimation,
                builder: (_, child) => Transform.scale(
                  key: const ValueKey('cover-pulse'),
                  scale: 1 + (artwork && moving ? .045 * music.coverPulse : 0),
                  child: child,
                ),
                child: RepaintBoundary(child: widget.art),
              );
              return Stack(
                fit: StackFit.expand,
                children: [
                  RepaintBoundary(
                    child: AnimatedSwitcher(
                      duration: still
                          ? Duration.zero
                          : const Duration(milliseconds: 650),
                      layoutBuilder: (current, previous) => Stack(
                        fit: StackFit.expand,
                        children: [...previous, ?current],
                      ),
                      child: AnimatedBuilder(
                        key: ValueKey(Object.hashAll(colors)),
                        animation: cycle,
                        builder: (_, _) {
                          final bands = moving && background > 0
                              ? music.coverBands
                              : silentBands;
                          final bass = bands.bass * background;
                          return Transform.scale(
                            scale: 1 + .18 * bass,
                            child: CustomPaint(
                              painter: LiquidPainter(
                                colors: colors,
                                phase: cycle.value * 2 * pi,
                                bass: bass,
                                mid: bands.mid * background,
                                high: bands.high * background,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xB8000000),
                          Color(0xAD000000),
                          Colors.black87,
                        ],
                      ),
                    ),
                  ),
                  AnimatedSwitcher(
                    duration: still
                        ? Duration.zero
                        : const Duration(milliseconds: 260),
                    layoutBuilder: (current, previous) => Stack(
                      fit: StackFit.expand,
                      children: [...previous, ?current],
                    ),
                    child: _visible
                        ? KeyedSubtree(
                            key: const ValueKey('controls'),
                            child: widget.builder(
                              art,
                              _RhythmControls(
                                background: background,
                                artwork: artwork,
                                onBackground: (value) => change(value, artwork),
                                onArtwork: (value) => change(background, value),
                              ),
                            ),
                          )
                        : IgnorePointer(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Center(
                                child: _Cover(art: art, playing: true),
                              ),
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _RhythmControls extends StatelessWidget {
  const _RhythmControls({
    required this.background,
    required this.artwork,
    required this.onBackground,
    required this.onArtwork,
  });

  final double background;
  final bool artwork;
  final ValueChanged<double> onBackground;
  final ValueChanged<bool> onArtwork;

  @override
  Widget build(BuildContext context) {
    final enabled = !MediaQuery.disableAnimationsOf(context);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Material(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Ритм фона'),
              SizedBox(
                width: 180,
                child: GainSlider(
                  label: 'Сила реакции фона на ритм',
                  value: background,
                  onChanged: enabled ? onBackground : null,
                ),
              ),
              const SizedBox(width: 16),
              MergeSemantics(
                child: Row(
                  children: [
                    const Text('Обложка в ритм'),
                    const SizedBox(width: 6),
                    Switch(
                      value: artwork,
                      activeThumbColor: Colors.white,
                      activeTrackColor: Colors.pinkAccent,
                      onChanged: enabled ? onArtwork : null,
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
