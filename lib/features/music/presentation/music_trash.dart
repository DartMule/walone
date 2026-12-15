import 'package:flutter/material.dart';

import '../domain/music.dart';
import 'music_cubit.dart';

class MusicTrash extends StatefulWidget {
  const MusicTrash({super.key, required this.music, required this.russian});
  final MusicCubit music;
  final bool russian;

  @override
  State<MusicTrash> createState() => _MusicTrashState();
}

class _MusicTrashState extends State<MusicTrash> {
  String t(String ru, String en) => widget.russian ? ru : en;
  List<MusicTrack> tracks = [];
  bool busy = true;
  bool failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({MusicTrack? restore, bool empty = false}) async {
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      if (restore != null) await widget.music.restoreDeleted(restore.id);
      if (empty) await widget.music.emptyTrash();
      final repo = widget.music.repository;
      await repo.initialize();
      final result = <MusicTrack>[];
      for (final id in repo.versions.deleted) {
        final track = repo.versions.track(id);
        if (await repo.trashed(track).exists()) result.add(track);
      }
      tracks = result;
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _clear() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('Очистить корзину?', 'Empty trash?')),
        content: Text(
          t(
            'Удалённые файлы на этом устройстве будут стёрты без возможности восстановления.',
            'This permanently erases trashed files on this device.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('Очистить', 'Empty')),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await _load(empty: true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(t('Корзина медиатеки', 'Music trash'))),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            t(
              'Файлы хранятся здесь 30 дней. Восстановление вернёт трек в сохранившиеся плейлисты и передаст изменение при следующем обмене.',
              'Files stay here for 30 days. Restoring a track returns it to existing playlists and syncs the change on the next exchange.',
            ),
          ),
          if (busy) const LinearProgressIndicator(),
          if (failed)
            Text(
              t(
                'Не удалось открыть или изменить корзину.',
                'Could not read or update trash.',
              ),
            ),
          if (!busy && !failed && tracks.isEmpty)
            ListTile(title: Text(t('Корзина пуста', 'Trash is empty'))),
          if (tracks.isNotEmpty)
            TextButton(
              onPressed: busy ? null : _clear,
              child: Text(t('Очистить корзину', 'Empty trash')),
            ),
          for (final track in tracks)
            ListTile(
              title: Text(track.title),
              subtitle: Text(track.artist),
              trailing: IconButton(
                icon: const Icon(Icons.restore_from_trash),
                tooltip: t('Восстановить', 'Restore'),
                onPressed: busy ? null : () => _load(restore: track),
              ),
            ),
        ],
      ),
    ),
  );
}
