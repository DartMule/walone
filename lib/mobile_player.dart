part of 'mobile_workspace.dart';

void _openPlayer(BuildContext context, ValueChanged<MusicTrack> onFindOther) =>
    unawaited(
      NowPlaying.open(
        context,
        russian: context.russian,
        menu: (track) => Builder(
          builder: (button) => IconButton(
            tooltip: context.text('Действия с треком', 'Track actions'),
            // Во время импорта медиатека не меняется, как и в списке.
            onPressed: button.select((MusicCubit c) => c.state.importing)
                ? null
                : () => _trackMenu(
                    context,
                    track,
                    context.read<MusicCubit>().state.library.playingID ??
                        allMusicID,
                    onFindOther: (track) {
                      Navigator.pop(context);
                      onFindOther(track);
                    },
                  ),
            icon: const Icon(Icons.more_horiz_rounded),
          ),
        ),
        output: Platform.isIOS
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: _OutputTitle(context.text('Звук', 'Output'))),
                  const _AirPlayButton(),
                ],
              )
            : null,
      ),
    );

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
