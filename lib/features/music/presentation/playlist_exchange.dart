import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path/path.dart' as p;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../pairing/data/pair_invite.dart';
import '../../pairing/data/playlist_audio.dart';
import '../../pairing/data/playlist_transfer.dart';
import '../../pairing/presentation/playlist_progress.dart';
import '../../pairing/presentation/scan_invitation.dart';
import '../../shared_playlists/shared_page.dart';
import '../data/playlist_offer.dart';
import '../domain/music.dart';
import 'music_cubit.dart';

Future<void> showPlaylistExchange(
  BuildContext context,
  MusicCubit music, {
  required bool russian,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => _Exchange(music, russian)),
);

class _Exchange extends StatefulWidget {
  const _Exchange(this.music, this.russian);
  final MusicCubit music;
  final bool russian;

  @override
  State<_Exchange> createState() => _ExchangeState();
}

class _ExchangeState extends State<_Exchange> {
  String t(String ru, String en) => widget.russian ? ru : en;
  MusicLibrary get library => widget.music.state.library;
  bool get mobile => Platform.isAndroid || Platform.isIOS;
  late String? selected = library.isSavedPlaylist(library.selectedID)
      ? library.selectedID
      : library.playlists.firstOrNull?.id;
  bool audio = false;
  PlaylistTransfer? session;
  String? qr, status;

  AudioProgress? progress;
  void _progress(AudioProgress value) {
    if (mounted) setState(() => progress = value);
  }

  @override
  void dispose() {
    session?.close();
    super.dispose();
  }

  Future<void> run(Future<String?> Function(PlaylistTransfer) task) async {
    if (session != null) return;
    final active = PlaylistTransfer(widget.music, progress: _progress);
    setState(() {
      session = active;
      status = null;
    });
    String? message;
    try {
      message = await task(active);
    } on PlaylistCancelled {
      message = t('Обмен отменён', 'Cancelled');
    } catch (_) {
      message = progress == null
          ? t(
              'Обмен не завершён. Проверьте файл, свободное место или приглашение и общую сеть.',
              'Could not finish. Check the file, free space or invitation and local network.',
            )
          : t(
              'Передача аудио прервалась. Для докачки повторите передачу того же списка с новым QR-кодом.',
              'Audio transfer interrupted. Send the same playlist with a new QR code to resume.',
            );
    } finally {
      active.close();
      if (mounted) {
        setState(() {
          session = null;
          qr = null;
          progress = null;
          status = message;
        });
      }
    }
  }

  Future<String?> send(PlaylistTransfer active, bool nearby) async {
    if (audio &&
        widget.music.repository.library
            .tracksIn(selected)
            .any((track) => track.online)) {
      return t(
        'В плейлисте есть онлайн-треки без файлов. Скачайте их или отправьте плейлист без аудио.',
        'This playlist has online tracks without files. Download them or send it without audio.',
      );
    }
    final offer = await PlaylistOffer.prepare(
      widget.music.repository,
      selected!,
      audio: audio,
    );
    if (!mounted) return null;
    if (await preview(offer, sending: true, nearby: nearby) == null ||
        !mounted) {
      return null;
    }
    if (nearby) {
      final addresses = await lanAddresses();
      if (!mounted) return null;
      if (addresses.isEmpty) throw const SocketException('No LAN');
      final ip = addresses.length == 1
          ? addresses.first
          : await showDialog<InternetAddress>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: Text(t('Выберите адрес сети', 'Choose network address')),
                children: [
                  for (final ip in addresses)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, ip),
                      child: Text(ip.address),
                    ),
                ],
              ),
            );
      if (ip == null) return null;
      await active.host(ip, offer, (code) {
        if (mounted) setState(() => qr = code);
      });
      return t('Плейлист получен другом', 'Playlist received by friend');
    }
    const filename = 'Playlist.walone';
    if (mobile) {
      final dir = await Directory.systemTemp.createTemp('walone-share-');
      try {
        final file = File(p.join(dir.path, filename));
        await active.save(file, offer);
        if (!mounted) return null;
        final box = context.findRenderObject()! as RenderBox;
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile(file.path, mimeType: 'application/octet-stream')],
            sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
          ),
        );
      } finally {
        await dir.delete(recursive: true);
      }
      return null;
    }
    final location = await getSaveLocation(suggestedName: filename);
    if (location == null) return null;
    final file = File(location.path);
    if (await file.exists()) {
      return t('Выберите новое имя файла', 'Choose a new filename');
    }
    await active.save(file, offer);
    return t('Файл сохранён', 'File saved');
  }

  Future<PlaylistChoice?> preview(
    PlaylistOffer offer, {
    bool sending = false,
    bool nearby = false,
  }) async {
    if (!mounted) return null;
    final lists = library.playlists;
    var target =
        lists.where((l) => l.name == offer.name).firstOrNull ??
        lists.firstOrNull;
    var action = PlaylistAction.copy;
    final known = {for (final track in library.tracks) track.id};
    final incoming = offer.tracks.map((track) => track.id).toSet();
    final count = incoming.difference(known).length;
    final available = <String>{};
    if (!sending) {
      for (final track in library.tracks) {
        if (incoming.contains(track.id) &&
            await FileSystemEntity.type(
                  widget.music.repository.pathFor(track),
                  followLinks: false,
                ) ==
                FileSystemEntityType.file) {
          available.add(track.id);
        }
      }
    }
    if (!mounted) return null;
    return showDialog<PlaylistChoice>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final total = action == PlaylistAction.merge
              ? {...target!.trackIDs, ...incoming}.length
              : incoming.length;
          return AlertDialog(
            scrollable: true,
            title: Text(offer.name),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (sending)
                    Text(
                      t(
                        'Треков: ${incoming.length}',
                        'Tracks: ${incoming.length}',
                      ),
                    )
                  else
                    Text(
                      t(
                        'Треков: ${incoming.length} · Новых: $count',
                        'Tracks: ${incoming.length} · New: $count',
                      ),
                    ),
                  Text(
                    offer.sizes.isEmpty
                        ? t(
                            'Без аудио. Недостающие файлы нужно добавить отдельно.',
                            'No audio. Add missing files separately.',
                          )
                        : '${(offer.bytes / 1048576).toStringAsFixed(2)} MiB · ${offer.bytes} B',
                  ),
                  if (sending && !nearby)
                    Text(
                      t(
                        'Файл .walone не зашифрован. Его сможет открыть любой, у кого есть копия.',
                        'The .walone file is unencrypted. Anyone with a copy can open it.',
                      ),
                    ),
                  SizedBox(
                    height: 150,
                    child: ListView.builder(
                      padding: const EdgeInsets.only(right: 16),
                      primary: false,
                      itemCount: offer.tracks.length,
                      itemBuilder: (_, i) {
                        final track = offer.tracks[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(track.title),
                          subtitle: track.artist.isEmpty
                              ? null
                              : Text(track.artist),
                          trailing: sending
                              ? null
                              : available.contains(track.id)
                              ? Icon(
                                  Icons.check,
                                  semanticLabel: t(
                                    'Уже есть',
                                    'Already available',
                                  ),
                                )
                              : offer.sizes.isEmpty
                              ? Tooltip(
                                  message: t('Нет аудиофайла', 'Audio missing'),
                                  child: const Icon(Icons.music_off_outlined),
                                )
                              : null,
                        );
                      },
                    ),
                  ),
                  if (!sending && lists.isNotEmpty) ...[
                    DropdownButton<PlaylistAction>(
                      isExpanded: true,
                      value: action,
                      items: [
                        DropdownMenuItem(
                          value: PlaylistAction.copy,
                          child: Text(t('Создать копию', 'Create copy')),
                        ),
                        DropdownMenuItem(
                          value: PlaylistAction.merge,
                          child: Text(
                            t('Добавить в конец', 'Append new tracks'),
                          ),
                        ),
                        DropdownMenuItem(
                          value: PlaylistAction.replace,
                          child: Text(
                            t('Заменить состав', 'Replace track list'),
                          ),
                        ),
                      ],
                      onChanged: (v) => update(() => action = v!),
                    ),
                    if (action != PlaylistAction.copy)
                      DropdownButton<MusicPlaylist>(
                        isExpanded: true,
                        value: target,
                        items: [
                          for (final list in lists)
                            DropdownMenuItem(
                              value: list,
                              child: Text(
                                list.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) => update(() => target = v),
                      ),
                  ],
                  if (!sending)
                    Text(
                      t(
                        'После импорта в списке: $total',
                        'Tracks after import: $total',
                      ),
                    ),
                  if (action == PlaylistAction.replace)
                    Text(
                      t(
                        'Изменения списка передадутся вашим устройствам. Файлы останутся в медиатеке.',
                        'Your devices will sync the changes. Files stay in your library.',
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('Отмена', 'Cancel')),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(ctx, (action: action, target: target)),
                child: Text(
                  sending
                      ? t('Продолжить', 'Continue')
                      : t('Принять', 'Accept'),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<String?> receive(PlaylistTransfer active, String method) async {
    if (method == 'file') {
      final path = mobile
          ? await FlutterFileDialog.pickFile(
              params: const OpenFileDialogParams(
                allowedUtiTypes: ['public.data'],
              ),
            )
          : (await openFile())?.path;
      if (path == null) return null;
      await active.open(File(path), preview);
    } else {
      var text = '';
      final code = method == 'scan'
          ? await scanInvitation(context, t)
          : await showDialog<String>(
              context: context,
              builder: (ctx) => AlertDialog(
                scrollable: true,
                title: Text(
                  t('Приглашение к плейлисту', 'Playlist invitation'),
                ),
                content: TextField(
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (value) => text = value,
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, text),
                    child: Text(t('Открыть', 'Open')),
                  ),
                ],
              ),
            );
      if (code == null) return null;
      await active.join(code, preview);
    }
    selected = library.selectedID;
    return t('Плейлист добавлен', 'Playlist imported');
  }

  @override
  Widget build(BuildContext context) {
    final list = library.playlists.where((l) => l.id == selected).firstOrNull;
    return Scaffold(
      appBar: AppBar(title: Text(t('Обмен плейлистами', 'Share playlists'))),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (session == null) ...[
                  OutlinedButton.icon(
                    onPressed: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) =>
                            SharedPage(widget.music, widget.russian),
                      ),
                    ),
                    icon: const Icon(Icons.group_outlined),
                    label: Text(t('Совместные плейлисты', 'Shared playlists')),
                  ),
                  const Divider(height: 28),
                  Text(
                    t('Разовая передача', 'Send a copy'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ],
                Text(
                  t(
                    'Друг получит независимую копию одного списка. Доступа к другим плейлистам и статистике не будет.',
                    'Your friend receives a separate copy of one playlist without access to other playlists or statistics.',
                  ),
                ),
                const SizedBox(height: 16),
                if (session != null) ...[
                  if (progress != null)
                    PlaylistProgress(progress!, widget.russian)
                  else if (qr != null) ...[
                    Center(
                      child: QrImageView(
                        data: qr!,
                        size: 248,
                        backgroundColor: Colors.white,
                      ),
                    ),
                    Text(
                      t(
                        'Одно подключение за 2 минуты. Покажите код только другу в этой сети.',
                        'One connection within 2 minutes. Show only to your friend on this network.',
                      ),
                    ),
                    SelectableText(qr!),
                  ] else
                    const LinearProgressIndicator(),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(t('Отменить', 'Cancel')),
                  ),
                ] else ...[
                  if (status != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(status!),
                    ),
                  if (library.playlists.isNotEmpty) ...[
                    DropdownButton<String>(
                      value: list?.id,
                      isExpanded: true,
                      items: [
                        for (final entry in library.playlists)
                          DropdownMenuItem(
                            value: entry.id,
                            child: Text(
                              entry.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) => setState(() {
                        selected = value;
                        audio = false;
                      }),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(t('Включить аудио', 'Include audio')),
                      subtitle: Text(
                        t(
                          'Только если у вас есть право делиться. Передаются файлы целиком, включая встроенные теги.',
                          'Only share audio you have permission to send. Entire files including embedded tags are shared.',
                        ),
                      ),
                      value: audio,
                      onChanged: (value) => setState(() => audio = value),
                    ),
                    FilledButton.icon(
                      icon: const Icon(Icons.qr_code),
                      onPressed: list == null
                          ? null
                          : () => run((a) => send(a, true)),
                      label: Text(t('Показать QR-код', 'Show QR code')),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.ios_share),
                      onPressed: list == null
                          ? null
                          : () => run((a) => send(a, false)),
                      label: Text(
                        mobile
                            ? t('Поделиться файлом', 'Share file')
                            : t('Сохранить .walone', 'Save .walone'),
                      ),
                    ),
                  ],
                  const Divider(height: 32),
                  Text(
                    t('Получить плейлист', 'Receive playlist'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (!Platform.isWindows)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.qr_code_scanner),
                      onPressed: () => run((a) => receive(a, 'scan')),
                      label: Text(t('Сканировать QR-код', 'Scan QR code')),
                    ),
                  TextButton(
                    onPressed: () => run((a) => receive(a, 'paste')),
                    child: Text(t('Вставить приглашение', 'Paste invitation')),
                  ),
                  TextButton(
                    onPressed: () => run((a) => receive(a, 'file')),
                    child: Text(t('Открыть .walone', 'Open .walone')),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
