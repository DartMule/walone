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

/// Обложка во всю ширину, под ней фон в её цвете; без обложки — сцена.
class _NowPlaying extends StatelessWidget {
  const _NowPlaying();
  @override
  Widget build(BuildContext context) {
    final library = context.select((MusicCubit c) => c.state.library);
    final track = library.queued(library.trackID);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Theme(
        data: NowPlaying.theme(),
        child: Scaffold(
          body: CoverBackdrop(
            track: track,
            builder: (context, art, back) => LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 700;
                final content = track == null
                    ? Center(
                        child: Text(
                          context.text('Трек недоступен', 'Track unavailable'),
                        ),
                      )
                    : _controls(context, track, wide);
                return Stack(
                  children: [
                    Positioned.fill(
                      child: Flex(
                        direction: wide ? Axis.horizontal : Axis.vertical,
                        children: [
                          if (wide)
                            Expanded(
                              child: SizedBox(
                                height: box.maxHeight,
                                child: art,
                              ),
                            )
                          else
                            SizedBox(
                              width: box.maxWidth,
                              height: min(box.maxWidth, box.maxHeight * 0.46),
                              child: art,
                            ),
                          Expanded(
                            child: SafeArea(top: wide, child: content),
                          ),
                        ],
                      ),
                    ),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              _chip(
                                back,
                                IconButton(
                                  tooltip: context.text('Свернуть', 'Minimize'),
                                  icon: const Icon(Icons.keyboard_arrow_down),
                                  onPressed: () => Navigator.pop(context),
                                ),
                              ),
                              const Spacer(),
                              if (Platform.isIOS)
                                Flexible(
                                  child: _chip(
                                    back,
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Flexible(
                                          child: Padding(
                                            padding: const EdgeInsets.only(
                                              left: 12,
                                            ),
                                            child: _OutputTitle(
                                              context.text('Звук', 'Output'),
                                            ),
                                          ),
                                        ),
                                        const _AirPlayButton(),
                                      ],
                                    ),
                                  ),
                                ),
                              const SizedBox(width: 8),
                              _chip(
                                back,
                                SleepTimerButton(russian: context.russian),
                              ),
                            ],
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
      ),
    );
  }

  /// Подложка, чтобы кнопка читалась на любой обложке.
  Widget _chip(Color back, Widget child) => Material(
    color: back.withValues(alpha: 0.8),
    borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
    clipBehavior: Clip.antiAlias,
    child: child,
  );

  Widget _controls(BuildContext context, MusicTrack track, bool wide) {
    final theme = Theme.of(context);
    return ListView(
      // На планшете сверху справа стоят кнопки таймера сна и вывода звука.
      padding: EdgeInsets.fromLTRB(20, wide ? 72 : 20, 20, 16),
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    track.title,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (track.artist.isNotEmpty)
                    Text(
                      track.artist,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: context.text('Очередь', 'Queue'),
              onPressed: () => _showQueue(context),
              icon: const Icon(Icons.queue_music),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _Progress(key: ValueKey(track.id), duration: track.duration),
        const SizedBox(height: 8),
        const _Transport(),
        const SizedBox(height: 16),
        const _Mixer(),
      ],
    );
  }
}

/// Громкость музыки и каждого включённого звука.
class _Mixer extends StatelessWidget {
  const _Mixer();
  @override
  Widget build(BuildContext context) {
    final atmosphere = context.watch<AtmosphereCubit>();
    final music = context.read<MusicCubit>();
    final volume = context.select((MusicCubit c) => c.state.library.volume);
    final titles = context.russian ? ambientTitles : ambientTitlesEn;
    Widget row(
      Widget icon,
      String label,
      double value,
      ValueChanged<double> onChanged,
    ) => Row(
      children: [
        SizedBox.square(dimension: 32, child: icon),
        const SizedBox(width: 12),
        SizedBox(
          width: 88,
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        Expanded(
          child: Slider(
            value: value,
            semanticFormatterCallback: (v) => '$label, ${(v * 100).round()}%',
            onChanged: onChanged,
          ),
        ),
      ],
    );
    return Column(
      children: [
        row(
          const Icon(Icons.music_note_rounded),
          context.text('Музыка', 'Music'),
          volume,
          (v) => music.configure(volume: v),
        ),
        for (final MapEntry(key: id, value: title) in titles.entries)
          if (atmosphere.state.mix.layers[id] case final layer?
              when layer.enabled)
            row(
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SoundScene(id: id, size: 32, volume: layer.volume),
              ),
              title,
              layer.volume,
              (v) => atmosphere.setLayer(id, volume: v),
            ),
      ],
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
    final (playing, loading, library, shuffle, repeat) = context.select(
      (MusicCubit c) => (
        c.state.active,
        c.state.loading,
        c.state.library,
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
        if (MusicWave.playing(library))
          WaveLike(music: music, library: library, russian: context.russian)
        else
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
        PlayKey(
          size: 76,
          playing: playing,
          loading: loading,
          tooltip: playing
              ? context.text('Пауза', 'Pause')
              : context.text('Воспроизвести', 'Play'),
          onPressed: playing ? music.pause : music.play,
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
                library.shuffled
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
