part of 'mobile_workspace.dart';

void _openPlayer(BuildContext context) {
  final music = context.read<MusicCubit>();
  final atmosphere = context.read<AtmosphereCubit>();
  final sleep = context.read<SleepTimerCubit>();
  Navigator.push(
    context,
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => MultiBlocProvider(
        providers: [
          BlocProvider.value(value: music),
          BlocProvider.value(value: atmosphere),
          BlocProvider.value(value: sleep),
        ],
        child: const _NowPlaying(),
      ),
    ),
  );
}

class _AirPlayButton extends StatelessWidget {
  const _AirPlayButton();

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SizedBox.square(
      dimension: 48,
      child: UiKitView(
        key: ValueKey(dark),
        viewType: 'dev.soyjanks.walone/airplay',
        gestureRecognizers: const {
          Factory<EagerGestureRecognizer>(EagerGestureRecognizer.new),
        },
        creationParams: dark,
        creationParamsCodec: const StandardMessageCodec(),
      ),
    );
  }
}

class _OutputTitle extends StatefulWidget {
  const _OutputTitle(this.title);
  final String title;

  @override
  State<_OutputTitle> createState() => _OutputTitleState();
}

class _OutputTitleState extends State<_OutputTitle> {
  final session = AVAudioSession();
  late final StreamSubscription<void> changes;
  late final AppLifecycleListener lifecycle;
  late Future<String> output;

  Future<String> currentOutput() async {
    final route = await session.currentRoute;
    return route.outputs.map((port) => port.portName).join(', ');
  }

  void refresh() {
    setState(() {
      output = currentOutput();
    });
  }

  @override
  void initState() {
    super.initState();
    output = currentOutput();
    changes = session.routeChangeStream.listen((_) => refresh());
    lifecycle = AppLifecycleListener(onResume: refresh);
  }

  @override
  void dispose() {
    changes.cancel();
    lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: output,
    builder: (context, snapshot) {
      final name = snapshot.data ?? '';
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (name.isNotEmpty &&
              MediaQuery.textScalerOf(context).scale(20) <= 24)
            Text(
              name,
              key: const ValueKey('audio-output'),
              style: Theme.of(context).textTheme.labelSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      );
    },
  );
}

class _NowPlaying extends StatelessWidget {
  const _NowPlaying();
  @override
  Widget build(BuildContext context) {
    final library = context.select((MusicCubit c) => c.state.library);
    final track = library.track(library.trackID);
    final theme = Theme.of(context);
    final title = context.text('Плеер', 'Now playing');
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: context.text('Свернуть', 'Minimize'),
          icon: const Icon(Icons.keyboard_arrow_down),
          onPressed: () => Navigator.pop(context),
        ),
        title: Platform.isIOS ? _OutputTitle(title) : Text(title),
        actions: [
          if (Platform.isIOS) const _AirPlayButton(),
          SleepTimerButton(russian: context.russian),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: LayoutBuilder(
              builder: (context, box) {
                if (track == null) {
                  return Center(
                    child: Text(
                      context.text('Трек недоступен', 'Track unavailable'),
                    ),
                  );
                }
                final wide = box.maxWidth >= 700;
                final art = Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (box.maxHeight * (wide ? 0.75 : 0.36)).clamp(
                        120,
                        380,
                      ),
                    ),
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: _TrackTile(track: track),
                    ),
                  ),
                );
                final content = ListView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  children: [
                    if (!wide) ...[art, const SizedBox(height: 24)],
                    Text(
                      track.title,
                      style: theme.textTheme.headlineSmall,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (track.artist.isNotEmpty)
                      Text(
                        track.artist,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    _Progress(
                      key: ValueKey(track.id),
                      duration: track.duration,
                    ),
                    const _Transport(),
                    const SizedBox(height: 16),
                    Card(
                      child: ExpansionTile(
                        leading: const Icon(Icons.tune),
                        title: Text(context.text('Микшер', 'Mixer')),
                        childrenPadding: const EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          12,
                        ),
                        children: const [_Mixer()],
                      ),
                    ),
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.queue_music),
                        title: Text(context.text('Очередь', 'Queue')),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _showQueue(context),
                      ),
                    ),
                  ],
                );
                return wide
                    ? Row(
                        children: [
                          Expanded(child: art),
                          Expanded(child: content),
                        ],
                      )
                    : content;
              },
            ),
          ),
        ),
      ),
    );
  }
}

// У локальных треков пока нет встроенной обложки в модели медиатеки.
class _TrackTile extends StatelessWidget {
  const _TrackTile({required this.track});
  final MusicTrack track;
  @override
  Widget build(BuildContext context) {
    final hue = track.id.codeUnits
        .fold<int>(0, (n, c) => (n * 31 + c) % 360)
        .toDouble();
    Color tint(double offset, double light) =>
        HSLColor.fromAHSL(1, (hue + offset) % 360, 0.54, light).toColor();
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tint(48, 0.68), tint(0, 0.39), tint(-26, 0.18)],
        ),
      ),
      child: Center(
        child: FractionallySizedBox(
          widthFactor: 0.54,
          heightFactor: 0.48,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (final height in [0.33, 0.67, 1.0, 0.67, 0.33])
                Flexible(
                  child: FractionallySizedBox(
                    widthFactor: 0.6,
                    heightFactor: height,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(50),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Progress extends StatefulWidget {
  const _Progress({super.key, required this.duration});
  final double duration;
  @override
  State<_Progress> createState() => _ProgressState();
}

class _ProgressState extends State<_Progress> {
  double? drag;
  String label(double seconds) {
    final time = timerTime(Duration(seconds: seconds.floor()));
    return widget.duration >= 3600 ? time : time.substring(3);
  }

  @override
  Widget build(BuildContext context) {
    final seconds = context.select((MusicCubit c) => c.state.position);
    final position = (drag ?? seconds).clamp(0.0, widget.duration);
    return Column(
      children: [
        Slider(
          value: position,
          max: widget.duration,
          semanticFormatterCallback: label,
          onChanged: (v) => setState(() => drag = v),
          onChangeEnd: (v) async {
            await context.read<MusicCubit>().seek(v);
            if (mounted) setState(() => drag = null);
          },
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Text(label(position)), Text(label(widget.duration))],
        ),
      ],
    );
  }
}

class _Transport extends StatelessWidget {
  const _Transport();
  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit>();
    final (playing, shuffle, repeat) = context.select(
      (MusicCubit c) => (
        c.state.playing,
        c.state.library.shuffle,
        c.state.library.repeatMode,
      ),
    );
    final color = Theme.of(context).colorScheme.primary;
    final nextRepeat = switch (repeat) {
      MusicRepeat.off => MusicRepeat.playlist,
      MusicRepeat.playlist => MusicRepeat.track,
      MusicRepeat.track => MusicRepeat.off,
    };
    return Wrap(
      alignment: WrapAlignment.spaceEvenly,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        IconButton(
          tooltip: context.text('Перемешать', 'Shuffle'),
          isSelected: shuffle,
          icon: Icon(Icons.shuffle, color: shuffle ? color : null),
          onPressed: () => music.configure(shuffle: !shuffle),
        ),
        IconButton(
          tooltip: context.text('Назад', 'Previous'),
          iconSize: 32,
          onPressed: music.previous,
          icon: const Icon(Icons.skip_previous_rounded),
        ),
        IconButton.filled(
          tooltip: playing
              ? context.text('Пауза', 'Pause')
              : context.text('Воспроизвести', 'Play'),
          style: IconButton.styleFrom(
            shape: const CircleBorder(),
            minimumSize: const Size.square(64),
          ),
          iconSize: 36,
          onPressed: playing ? music.pause : music.play,
          icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        ),
        IconButton(
          tooltip: context.text('Далее', 'Next'),
          iconSize: 32,
          onPressed: music.next,
          icon: const Icon(Icons.skip_next_rounded),
        ),
        IconButton(
          tooltip: switch (repeat) {
            MusicRepeat.off => context.text('Повтор выключен', 'Repeat off'),
            MusicRepeat.playlist => context.text(
              'Повтор очереди',
              'Repeat queue',
            ),
            MusicRepeat.track => context.text('Повтор трека', 'Repeat track'),
          },
          isSelected: repeat != MusicRepeat.off,
          icon: Icon(
            repeat == MusicRepeat.track ? Icons.repeat_one : Icons.repeat,
            color: repeat == MusicRepeat.off ? null : color,
          ),
          onPressed: () => music.configure(repeatMode: nextRepeat),
        ),
      ],
    );
  }
}

void _showQueue(BuildContext context) {
  final music = context.read<MusicCubit>();
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (context) => BlocSelector<MusicCubit, MusicState, MusicLibrary>(
      bloc: music,
      selector: (s) => s.library,
      builder: (context, library) {
        final tracks = library.tracksIn(library.playingID);
        return SafeArea(
          child: Column(
            children: [
              Text(
                library.shuffle
                    ? context.text('Случайный порядок', 'Shuffle enabled')
                    : context.text('Очередь', 'Queue'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Expanded(
                child: ListView.builder(
                  itemCount: tracks.length,
                  itemBuilder: (context, i) {
                    final track = tracks[i];
                    final selected = library.trackID == track.id;
                    return ListTile(
                      selected: selected,
                      leading: selected
                          ? const Icon(Icons.graphic_eq)
                          : Text('${i + 1}'),
                      title: Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: track.artist.isEmpty
                          ? null
                          : Text(track.artist),
                      onTap: () {
                        music.play(
                          trackID: track.id,
                          playlistID: library.playingID,
                        );
                        Navigator.pop(context);
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    ),
  );
}
