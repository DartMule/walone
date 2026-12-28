import 'dart:io';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../music/data/playlist_offer.dart';
import '../music/domain/music.dart';
import '../music/presentation/music_cubit.dart';
import '../pairing/data/pair_invite.dart';
import '../pairing/data/playlist_audio.dart';
import '../pairing/data/playlist_channel.dart';
import '../pairing/presentation/playlist_progress.dart';
import '../pairing/presentation/scan_invitation.dart';
import '../profile/data/profile_store.dart';
import 'shared_playlist.dart';
import 'shared_session.dart';
import 'shared_store.dart';

class SharedPage extends StatefulWidget {
  const SharedPage(this.music, this.russian, {super.key});
  final MusicCubit music;
  final bool russian;

  @override
  State<SharedPage> createState() => _SharedPageState();
}

class _SharedPageState extends State<SharedPage> {
  String t(String ru, String en) => widget.russian ? ru : en;
  MusicLibrary get library => widget.music.state.library;
  late SharedStore store;
  List<SharedPlaylist> groups = [];
  SharedPlaylist? group;
  PlaylistKey? key;
  bool busy = true, available = false;
  String? message, code;
  SharedSession? session;

  @override
  void initState() {
    super.initState();
    _run(() async {
      final profiles = ProfileStore(widget.music.repository.directory.parent);
      final user = await profiles.read();
      if (user == null) {
        message = t(
          'Сначала создайте профиль в разделе «Профиль и копии». Имя профиля будет видно участникам.',
          'Create a profile first. Members will see your profile name.',
        );
        return;
      }
      store = SharedStore(profiles, user);
      available = true;
      await _load();
    });
  }

  AudioProgress? progress;
  void _progress(AudioProgress value) {
    if (mounted) setState(() => progress = value);
  }

  @override
  void dispose() {
    session?.close();
    super.dispose();
  }

  Future<void> _load([String? selected]) async {
    groups = await store.read();
    group =
        groups
            .where((item) => item.id == (selected ?? group?.id))
            .firstOrNull ??
        groups.firstOrNull;
    key = group == null ? null : await store.key(group!.id);
  }

  Future<void> _run(Future<void> Function() task) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await task();
    } on PlaylistCancelled {
      message = t('Обмен отменён', 'Cancelled');
    } catch (_) {
      message = progress == null
          ? t(
              'Не удалось завершить действие. Проверьте права, сеть и наличие аудио. Повторите обмен.',
              'Could not finish. Check permissions, network and local audio. Try syncing again.',
            )
          : t(
              'Передача аудио прервалась. Для докачки выберите те же файлы и повторите обмен с новым QR-кодом.',
              'Audio transfer interrupted. Select the same files and use a new QR code to resume.',
            );
      if (available) {
        try {
          await _load();
        } catch (_) {
          available = false;
        }
      }
    } finally {
      session?.close();
      session = null;
      code = null;
      progress = null;
      if (mounted) setState(() => busy = false);
    }
  }

  String role(MemberRole r) => switch (r) {
    MemberRole.owner => t('Владелец', 'Owner'),
    MemberRole.editor => t('Редактор', 'Editor'),
    MemberRole.listener => t('Слушатель', 'Listener'),
  };

  Future<bool> _ask(String title, String details) async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text(details),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t('Отмена', 'Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t('Подтвердить', 'Confirm')),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<String?> _input(String title, {String initial = ''}) async {
    var value = initial;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: TextFormField(
          initialValue: initial,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (v) => value = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value.trim()),
            child: Text(t('Продолжить', 'Continue')),
          ),
        ],
      ),
    );
  }

  Future<void> _create() async {
    final source = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(t('Создать общий список', 'Create shared playlist')),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, ''),
            child: Text(t('Пустой список', 'Empty playlist')),
          ),
          for (final list in library.playlists)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, list.id),
              child: Text('${list.name} · ${list.trackIDs.length}'),
            ),
        ],
      ),
    );
    if (!mounted || source == null) return;
    final name = await _input(
      t('Название общего списка', 'Shared playlist name'),
      initial: library.playlist(source)?.name ?? '',
    );
    if (name == null || name.isEmpty) return;
    await _save(
      await store.create(name, source.isEmpty ? [] : library.tracksIn(source)),
    );
  }

  Future<void> _save(SharedPlaylist updated) async {
    final saved = await store.save(updated);
    await store.materialize(widget.music, saved);
    await _load(saved.id);
  }

  Future<void> _add(SharedPlaylist g) async {
    final known = g.tracks.map((t) => t.id).toSet();
    final tracks = library.tracks.where((t) => !known.contains(t.id)).toList();
    final chosen = <MusicTrack>{};
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(t('Добавить треки', 'Add tracks')),
          content: SizedBox(
            width: 420,
            height: 340,
            child: tracks.isEmpty
                ? Text(
                    t(
                      'Нет других треков в медиатеке',
                      'No other tracks in your library',
                    ),
                  )
                : ListView.builder(
                    itemCount: tracks.length,
                    itemBuilder: (_, i) {
                      final track = tracks[i];
                      return CheckboxListTile(
                        value: chosen.contains(track),
                        title: Text(track.title),
                        subtitle: Text(track.artist),
                        onChanged: (v) => update(() {
                          if (v == true) {
                            chosen.add(track);
                          } else {
                            chosen.remove(track);
                          }
                        }),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed: chosen.isEmpty ? null : () => Navigator.pop(ctx, true),
              child: Text(t('Добавить', 'Add')),
            ),
          ],
        ),
      ),
    );
    if (accepted == true) await _save(await g.add(key!, chosen.toList()));
  }

  Future<void> _host(SharedPlaylist g, {MemberRole? invite}) async {
    final addresses = await lanAddresses();
    if (!mounted) return;
    if (addresses.isEmpty) throw const SocketException('No LAN');
    final ip = addresses.length == 1
        ? addresses.first
        : await showDialog<InternetAddress>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: Text(t('Локальный адрес', 'Local address')),
              children: [
                for (final ip in addresses)
                  SimpleDialogOption(
                    onPressed: () => Navigator.pop(ctx, ip),
                    child: Text(ip.address),
                  ),
              ],
            ),
          );
    if (ip == null || !mounted) return;
    PlaylistOffer? files;
    if (!g.closed && g.tracks.isNotEmpty) {
      final local = {for (final t in library.tracks) t.id: t};
      final available = <MusicTrack>[];
      for (final track in g.tracks) {
        final copy = local[track.id];
        if (copy != null &&
            await FileSystemEntity.type(
                  widget.music.repository.pathFor(copy),
                  followLinks: false,
                ) ==
                FileSystemEntityType.file) {
          available.add(track);
        }
      }
      if (!mounted) return;
      if (available.isNotEmpty) {
        final selected = <MusicTrack>{};
        final ok = await showDialog<bool>(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
              scrollable: true,
              title: Text(t('Что отправить?', 'What to send?')),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      t(
                        'Список и история передаются всегда. Выберите разрешённые для отправки аудиофайлы. Встроенные теги сохраняются.',
                        'Playlist and history are always included. Select audio you have permission to share. Embedded tags are included.',
                      ),
                    ),
                    SizedBox(
                      height: 200,
                      child: ListView.builder(
                        padding: const EdgeInsets.only(right: 16),
                        primary: false,
                        itemCount: available.length,
                        itemBuilder: (_, i) {
                          final track = available[i];
                          final own = local[track.id]!;
                          return CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(own.title),
                            subtitle: Text(own.artist),
                            value: selected.contains(track),
                            onChanged: (v) => update(() {
                              if (v == true) {
                                selected.add(track);
                              } else {
                                selected.remove(track);
                              }
                            }),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t('Отмена', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(
                    selected.isEmpty
                        ? t('Без аудио', 'Without audio')
                        : t(
                            'С аудио · ${selected.length}',
                            'With audio · ${selected.length}',
                          ),
                  ),
                ),
              ],
            ),
          ),
        );
        if (ok != true) return;
        if (selected.isNotEmpty) {
          files = await PlaylistOffer.sharedAudio(
            widget.music.repository,
            g.name,
            selected.toList(),
          );
        }
      }
    }
    if (!mounted) return;
    final transfer = session = SharedSession(
      store,
      widget.music,
      progress: _progress,
    );
    await transfer.host(
      ip,
      g,
      (text) {
        if (mounted) setState(() => code = text);
      },
      invite: invite,
      audio: files,
      confirm: (name, id, r) => _ask(
        t('Дать доступ?', 'Grant access?'),
        '$name · ${id.substring(0, 12)}…\n${role(r)}',
      ),
    );
    await _load(g.id);
    message = t('Обмен завершён', 'Exchange complete');
  }

  Future<void> _join(bool scan) async {
    final text = scan
        ? await scanInvitation(context, t)
        : await _input(t('Код общего списка', 'Shared playlist code'));
    if (!mounted || text == null) return;
    final transfer = session = SharedSession(
      store,
      widget.music,
      progress: _progress,
    );
    await transfer.join(
      text,
      confirm: (name, id, r) => _ask(
        t('Присоединиться?', 'Join playlist?'),
        '$name · ${id.substring(0, 12)}…\n${role(r)}\n${t("Другие участники увидят имя вашего профиля и ваши изменения.", "Other members will see your profile name and edits.")}',
      ),
      acceptAudio: (offer) => _ask(
        t('Загрузить аудио?', 'Download audio?'),
        '${offer.name} · ${offer.tracks.length} · ${(offer.bytes / 1048576).toStringAsFixed(2)} MiB',
      ),
    );
    await _load(transfer.result!.id);
    message = t('Обмен завершён', 'Exchange complete');
  }

  String _describe(SharedPlaylist g, PlaylistEvent e) {
    final args = e.args;
    return switch (e.action) {
      'create' => t('Создан список', 'Created playlist'),
      'role' =>
        '${g.resolves(e) ? t("Конфликт решён · ", "Conflict resolved · ") : ""}${args[1]} · ${args[2] == null ? t("Доступ отозван", "Access revoked") : role(MemberRole.values.byName(args[2] as String))}',
      'close' => t('Список распущен', 'Playlist dissolved'),
      'add' =>
        '${t("Добавлено", "Added")} · ${args.map((row) => row["title"]).join(", ")}',
      'remove' =>
        '${t("Удалено", "Removed")} · ${g.titleFor(args.single as String)}',
      'order' => t('Изменён порядок', 'Reordered tracks'),
      'approve' => t('Одобрена офлайн-правка', 'Approved offline edit'),
      _ => e.action,
    };
  }

  Future<void> _role(SharedPlaylist g, String peer, String value) async {
    final next = value == 'remove' ? null : MemberRole.values.byName(value);
    if (await _ask(
      next == null ? t('Отозвать доступ?', 'Revoke access?') : role(next),
      '${g.by(peer)} · ${peer.substring(0, 12)}…\n${t("Решение действует по мере обмена. Ранее полученные файлы останутся у участника.", "Changes apply as devices sync. Files already received stay with the member.")}',
    )) {
      await _save(await g.setRole(key!, peer, g.by(peer), next));
    }
  }

  Future<void> _resolve(
    SharedPlaylist g,
    String peer,
    List<PlaylistEvent> changes,
  ) async {
    final revoked = t('Доступ отозван', 'Access revoked');
    final effective = g.members[peer]?.role;
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(t('Выберите права', 'Choose access')),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${g.by(peer)} · ${peer.substring(0, 12)}…'),
                for (final e in changes)
                  Text(
                    '${e.date.toString().substring(0, 16)} · ${e.args[2] == null ? revoked : role(MemberRole.values.byName(e.args[2] as String))}',
                  ),
                const Divider(),
                Text(
                  t(
                    'Сейчас действует самое строгое ограничение. Решение передастся при обмене.',
                    'The most restrictive choice applies until you decide. Sync to share your decision.',
                  ),
                ),
              ],
            ),
          ),
          for (final choice in <MemberRole?>[
            null,
            MemberRole.listener,
            MemberRole.editor,
          ])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, choice?.name ?? 'remove'),
              child: Row(
                children: [
                  Icon(
                    effective == choice
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      choice == null
                          ? t('Отозвать доступ', 'Revoke access')
                          : role(choice),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (value != null && mounted) await _role(g, peer, value);
  }

  List<Widget> _details(SharedPlaylist g) {
    final me = key!.id;
    final owner = g.owner == me;
    final current = g.members[me];
    final edit = g.canEdit(me);
    final tracks = g.tracks;
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          g.closed
              ? t('Список распущен', 'Playlist dissolved')
              : current == null
              ? t('Доступ отозван', 'Access revoked')
              : role(current.role),
        ),
        subtitle: SelectableText(
          '${t("Мой ключ", "My key")} · ${me.substring(0, 12)}…',
        ),
      ),
      if (owner)
        for (final conflict in g.conflicts.entries)
          Card(
            child: ListTile(
              leading: const Icon(Icons.rule),
              title: Text(
                t(
                  'Конфликт прав · ${g.by(conflict.key)}',
                  'Access conflict · ${g.by(conflict.key)}',
                ),
              ),
              subtitle: Text(
                g.members.containsKey(conflict.key)
                    ? t(
                        'Пока доступно только прослушивание',
                        'Listener access for now',
                      )
                    : t('Доступ приостановлен', 'Access suspended'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () =>
                  _run(() => _resolve(g, conflict.key, conflict.value)),
            ),
          ),
      if (current != null || g.closed)
        FilledButton.icon(
          onPressed: () => _run(() => _host(g)),
          icon: const Icon(Icons.sync),
          label: Text(
            g.closed
                ? t('Передать роспуск по QR', 'Send closure by QR')
                : t('Обменяться по QR', 'Sync by QR'),
          ),
        ),
      if (current != null) ...[
        if (owner)
          Wrap(
            spacing: 8,
            children: [
              for (final r in [MemberRole.editor, MemberRole.listener])
                OutlinedButton(
                  onPressed: () => _run(() => _host(g, invite: r)),
                  child: Text(
                    t('Пригласить: ${role(r)}', 'Invite: ${role(r)}'),
                  ),
                ),
            ],
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(
            t(
              'Участники · ${g.members.length}',
              'Members · ${g.members.length}',
            ),
          ),
          children: [
            for (final entry in g.members.entries)
              ListTile(
                title: Text(entry.value.name),
                subtitle: Text(
                  '${role(entry.value.role)} · ${entry.key.substring(0, 12)}…',
                ),
                trailing:
                    owner &&
                        entry.key != me &&
                        !g.conflicts.containsKey(entry.key)
                    ? PopupMenuButton<String>(
                        onSelected: (value) =>
                            _run(() => _role(g, entry.key, value)),
                        itemBuilder: (_) => [
                          for (final r in [
                            MemberRole.editor,
                            MemberRole.listener,
                          ])
                            if (entry.value.role != r)
                              PopupMenuItem(
                                value: r.name,
                                child: Text(role(r)),
                              ),
                          PopupMenuItem(
                            value: 'remove',
                            child: Text(t('Отозвать доступ', 'Revoke access')),
                          ),
                        ],
                      )
                    : null,
              ),
          ],
        ),
        if (edit)
          TextButton.icon(
            onPressed: () => _run(() => _add(g)),
            icon: const Icon(Icons.playlist_add),
            label: Text(t('Добавить треки', 'Add tracks')),
          ),
        for (var i = 0; i < tracks.length; i++)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tracks[i].title),
            subtitle: Text(
              '${tracks[i].artist} · ${t("Добавил", "Added by")} ${g.addedBy(tracks[i].id)}',
            ),
            leading: IconButton(
              icon: const Icon(Icons.play_arrow),
              onPressed: () => _run(() async {
                await store.materialize(widget.music, g);
                await widget.music.play(
                  trackID: tracks[i].id,
                  playlistID: g.localId,
                );
                message = widget.music.state.error;
              }),
            ),
            trailing: edit
                ? PopupMenuButton<String>(
                    onSelected: (action) => _run(() async {
                      if (action == 'remove') {
                        await _save(await g.remove(key!, tracks[i].id));
                      } else {
                        final ids = tracks.map((t) => t.id).toList();
                        ids.insert(
                          action == 'up' ? i - 1 : i + 1,
                          ids.removeAt(i),
                        );
                        await _save(await g.order(key!, ids));
                      }
                    }),
                    itemBuilder: (_) => [
                      if (i > 0)
                        PopupMenuItem(
                          value: 'up',
                          child: Text(t('Выше', 'Move up')),
                        ),
                      if (i < tracks.length - 1)
                        PopupMenuItem(
                          value: 'down',
                          child: Text(t('Ниже', 'Move down')),
                        ),
                      PopupMenuItem(
                        value: 'remove',
                        child: Text(
                          t('Убрать из списка', 'Remove from playlist'),
                        ),
                      ),
                    ],
                  )
                : null,
          ),
        if (owner)
          TextButton(
            onPressed: () => _run(() async {
              if (await _ask(
                t('Распустить список?', 'Dissolve playlist?'),
                t(
                  'После доставки решения участники потеряют доступ к обновлениям. Личные файлы останутся.',
                  'Members will lose access to updates when they receive this change. Local files stay.',
                ),
              )) {
                await _save(await g.dissolve(key!));
              }
            }),
            child: Text(t('Распустить список', 'Dissolve playlist')),
          ),
      ],
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(t('История изменений', 'Change history')),
        children: [
          for (final e in g.history.reversed)
            ListTile(
              title: Text(_describe(g, e)),
              subtitle: Text(
                '${g.by(e.author)} · ${e.date.toString().substring(0, 16)}${g.blocked(e) ? t(" · Изолировано", " · Quarantined") : ""}',
              ),
              trailing: owner && !g.closed && g.blocked(e)
                  ? TextButton(
                      onPressed: () => _run(() async {
                        if (await _ask(
                          t('Одобрить правку?', 'Approve edit?'),
                          _describe(g, e),
                        )) {
                          await _save(await g.approve(key!, e));
                        }
                      }),
                      child: Text(t('Одобрить', 'Approve')),
                    )
                  : null,
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(t('Совместные плейлисты', 'Shared playlists'))),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (message != null) Text(message!),
              if (busy) ...[
                if (progress != null)
                  PlaylistProgress(progress!, widget.russian)
                else if (code != null) ...[
                  Center(
                    child: QrImageView(
                      data: code!,
                      size: 248,
                      backgroundColor: Colors.white,
                    ),
                  ),
                  Text(
                    t(
                      'Покажите код одному участнику в общей сети. Срок действия — две минуты.',
                      'Show one member on the same network. Expires in two minutes.',
                    ),
                  ),
                  SelectableText(code!),
                ] else
                  const LinearProgressIndicator(),
                if (session != null)
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(t('Отмена', 'Cancel')),
                  ),
              ] else if (available) ...[
                Text(
                  t(
                    'Правки публикуются только с этого экрана. Локальная копия в медиатеке обновляется при обмене.',
                    'Only edits here are shared. Sync refreshes your library copy.',
                  ),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => _run(_create),
                      child: Text(t('Создать', 'Create')),
                    ),
                    if (!Platform.isWindows)
                      TextButton(
                        onPressed: () => _run(() => _join(true)),
                        child: Text(t('Сканировать QR-код', 'Scan QR code')),
                      ),
                    TextButton(
                      onPressed: () => _run(() => _join(false)),
                      child: Text(
                        t('Вставить приглашение', 'Paste invitation'),
                      ),
                    ),
                  ],
                ),
                if (groups.isNotEmpty)
                  DropdownButton<String>(
                    isExpanded: true,
                    value: group?.id,
                    items: [
                      for (final g in groups)
                        DropdownMenuItem(
                          value: g.id,
                          child: Text(g.name, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (value) => _run(() => _load(value)),
                  ),
                if (group != null && key != null) ..._details(group!),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}
