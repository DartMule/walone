part of 'mobile_workspace.dart';

class _ShareReceiver extends StatefulWidget {
  const _ShareReceiver({required this.child});
  final Widget child;

  @override
  State<_ShareReceiver> createState() => _ShareReceiverState();
}

class _ShareReceiverState extends State<_ShareReceiver> {
  AppLifecycleListener? lifecycle;
  bool checking = false;
  bool again = false;

  @override
  void initState() {
    super.initState();
    if (!Platform.isIOS && !Platform.isAndroid) return;
    lifecycle = AppLifecycleListener(onResume: check);
    SharedAudio.channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      if (call.method == 'changed') check();
      if (call.method == 'failed') {
        message(
          context.text(
            'Не удалось скопировать аудио. Максимум 50 файлов и 2 ГиБ за раз.',
            'Could not copy audio. Share up to 50 files and 2 GiB at a time.',
          ),
        );
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => check());
  }

  @override
  void dispose() {
    if (lifecycle != null) SharedAudio.channel.setMethodCallHandler(null);
    lifecycle?.dispose();
    super.dispose();
  }

  void message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> check() async {
    if (!mounted || lifecycle == null) return;
    final music = context.read<MusicCubit>();
    if (checking || music.state.importing) {
      again = true;
      return;
    }
    checking = true;
    again = false;
    try {
      for (final batch in await SharedAudio.pending()) {
        if (!mounted) return;
        if (music.state.importing) {
          again = true;
          return;
        }
        final destination = await choose(batch, music.state.library);
        if (!mounted) return;
        if (destination != null) {
          final count = await music.importSharedAudio(batch.files, destination);
          if (!mounted) return;
          message(
            context.text(
              'Новых треков в медиатеке — $count',
              'New tracks in library — $count',
            ),
          );
        }
        await batch.remove();
      }
    } catch (_) {
      again = false;
      if (mounted) {
        message(
          context.text(
            'Импорт не завершён. Откройте Walone снова для повтора.',
            'Import incomplete. Reopen Walone to retry.',
          ),
        );
      }
    } finally {
      checking = false;
      if (again && !music.state.importing) check();
    }
  }

  Future<String?> choose(SharedAudio batch, MusicLibrary library) {
    var destination = library.isSavedPlaylist(library.selectedID)
        ? library.selectedID!
        : allMusicID;
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          scrollable: true,
          title: Text(context.text('Импорт аудио', 'Import audio')),
          content: SizedBox(
            width: 360,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DropdownButton<String>(
                  isExpanded: true,
                  value: destination,
                  items: [
                    DropdownMenuItem(
                      value: allMusicID,
                      child: Text(context.text('Все треки', 'All tracks')),
                    ),
                    for (final list in library.playlists)
                      DropdownMenuItem(
                        value: list.id,
                        child: Text(list.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (id) {
                    if (id != null) update(() => destination = id);
                  },
                ),
                for (final file in batch.files)
                  Text(
                    p.basename(file.path),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(context.text('Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, destination),
              child: Text(context.text('Импортировать', 'Import')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => BlocListener<MusicCubit, MusicState>(
    listenWhen: (before, after) => before.importing && !after.importing,
    listener: (_, _) {
      if (again && !checking) check();
    },
    child: widget.child,
  );
}
