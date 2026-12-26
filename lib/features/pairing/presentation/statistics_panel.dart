import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/widgets.dart' show SectionCard, timeLabel;
import '../../music/domain/music.dart';
import '../../profile/data/profile_store.dart';
import '../data/pair_invite.dart';
import '../data/paired_devices.dart';
import '../data/statistics_service.dart';
import 'auto_sync_dialog.dart';
import 'remote_page.dart';

class StatisticsPanel extends StatelessWidget {
  const StatisticsPanel({
    super.key,
    required this.sync,
    required this.owner,
    required this.russian,
    required this.remove,
  });
  final StatisticsService sync;
  final LocalProfile owner;
  final bool russian;
  final Future<void> Function(LocalProfile peer, bool revoke) remove;

  String t(String ru, String en) => russian ? ru : en;

  Widget _remote(BuildContext context, DeviceLink link) {
    final host = sync.player != null;
    final title = host
        ? t('Разрешить управление', 'Allow remote control')
        : t('Пульт компьютера', 'Computer remote');
    return SwitchListTile.adaptive(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      value: link.remote,
      onChanged: (value) async {
        if (value && host) {
          final allow = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(link.peer.name),
              content: Text(
                t(
                  'Это устройство сможет видеть текущий трек, управлять музыкой, громкостью, атмосферой и таймерами на этом компьютере.',
                  'This device will see the current track and control music, volume, ambience and timers on this computer.',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t('Отмена', 'Cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t('Разрешить', 'Allow')),
                ),
              ],
            ),
          );
          if (allow != true) return;
        }
        try {
          await sync.permitRemote(link, value);
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  t('Не удалось изменить доступ', 'Could not update access'),
                ),
              ),
            );
          }
        }
      },
    );
  }

  Widget _auto(BuildContext context, DeviceLink link) {
    final stats = sync.allowed(link);
    final music = sync.music != null && link.music;
    final modes = [
      if (stats && link.auto.statistics) t('Статистика', 'Statistics'),
      if (music && link.auto.music) t('Медиатека', 'Library'),
    ];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(t('Автосинхронизация', 'Automatic sync')),
      subtitle: Text(
        modes.isEmpty
            ? t('Вручную', 'Manual')
            : [
                ...modes,
                if (link.auto.networks.isNotEmpty)
                  t('Выбранные сети Wi-Fi', 'Selected Wi-Fi'),
              ].join(' · '),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: sync.busy
          ? null
          : () async {
              final settings = await showAutoSyncDialog(
                context,
                link.auto,
                statistics: stats,
                music: music,
                russian: russian,
              );
              if (settings == null || !context.mounted) return;
              try {
                await sync.setAuto(link, settings);
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        t(
                          'Не удалось сохранить настройки.',
                          'Could not save settings.',
                        ),
                      ),
                    ),
                  );
                }
              }
            },
    );
  }

  Future<void> _positionAction(
    BuildContext context,
    DeviceLink link, {
    bool? share,
  }) async {
    try {
      if (share != null) {
        await sync.permitMusic(link.peer.deviceId, true, sharePosition: share);
      } else {
        await sync.continuePlayback(link);
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              share == null
                  ? t(
                      'Позиция или файл недоступны. Повторите обмен музыкой.',
                      'Position or audio unavailable. Sync music again.',
                    )
                  : t('Не удалось изменить доступ', 'Could not update access'),
            ),
          ),
        );
      }
    }
  }

  Widget _playback(BuildContext context, DeviceLink link) {
    final point = link.remotePosition;
    final track = sync.music?.state.library.track(point?.trackId);
    if (point == null || track == null || !point.fits(track)) {
      return const SizedBox.shrink();
    }
    final time = timeLabel(point.seconds);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.play_circle_outline),
      title: Text(track.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        "${link.peer.name} · ${t('Продолжить с $time', 'Resume at $time')}",
      ),
      enabled: !sync.busy,
      onTap: () => _positionAction(context, link),
    );
  }

  Future<void> _configure(
    BuildContext context,
    DeviceLink link, {
    bool editing = false,
    bool library = false,
  }) async {
    final id = link.peer.deviceId;
    try {
      if (editing || !(library ? link.music : sync.allowed(link))) {
        final form = GlobalKey<FormState>();
        var address = sync.endpoint(link) ?? '';
        final yes = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text(
              editing
                  ? t('Адрес устройства', 'Device address')
                  : library
                  ? t('Обмен музыкой', 'Share music')
                  : t('Обмен статистикой', 'Share statistics'),
            ),
            content: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${owner.name} ↔ ${link.peer.name}'),
                  Text('${id.substring(0, 12)}…'),
                  if (!editing && library) ...[
                    const SizedBox(height: 12),
                    Text(
                      t(
                        'Оба устройства получат копии треков и плейлистов. Удаления тоже передаются. Удалённые аудиофайлы хранятся в местной корзине 30 дней. Разрешайте доступ только своим устройствам.',
                        'Both devices will receive tracks and playlists. Deletions also sync. Removed audio stays in local trash for 30 days. Only allow your own devices.',
                      ),
                    ),
                    if (link.sharePosition)
                      Text(
                        t(
                          'Также будет отправлена позиция текущего трека. Это можно отключить отдельно.',
                          'Your current track position will also be shared. You can turn this off separately.',
                        ),
                      ),
                    Text(
                      t(
                        'Перед первым обменом сохраните зашифрованные копии обеих медиатек.',
                        'Before the first sync, save encrypted backups of both libraries.',
                      ),
                    ),
                  ],
                  if (!editing && !library) ...[
                    const SizedBox(height: 12),
                    Text(
                      t(
                        'Разрешайте обмен только со своим устройством. Включите его на обоих экранах. После этого любая сторона сможет запустить обмен всей историей, включая данные других устройств, названия источников и число нажатий.',
                        'Only allow your own device. Enable on both screens. Either side can then sync all history, including data from other devices, source names and key counts.',
                      ),
                    ),
                    if (owner.id != link.peer.id)
                      Text(
                        t(
                          'Профили разные. Объединится только статистика.',
                          'Different profiles. Only statistics will be combined.',
                        ),
                      ),
                    Text(
                      t(
                        'Старые дневные суммы могут пересекаться. История с другого устройства может вернуться после локальной очистки.',
                        'Older daily totals may overlap. Remote history may return after a local reset.',
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: address,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: InputDecoration(
                      labelText: t(
                        'IPv4 второго устройства',
                        'Other device IPv4',
                      ),
                      hintText: '192.168.1.10',
                      helperText: t(
                        'Оставьте пустым для автопоиска',
                        'Leave blank for discovery',
                      ),
                    ),
                    onChanged: (v) => address = v.trim(),
                    validator: (value) {
                      if (address.isEmpty) return null;
                      final ip = InternetAddress.tryParse(address);
                      return ip != null && isPrivateLan(ip)
                          ? null
                          : t(
                              'Введите частный IPv4-адрес',
                              'Enter a private IPv4 address',
                            );
                    },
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
                onPressed: () {
                  if (form.currentState!.validate()) Navigator.pop(ctx, true);
                },
                child: Text(
                  editing ? t('Сохранить', 'Save') : t('Разрешить', 'Allow'),
                ),
              ),
            ],
          ),
        );
        if (yes == true && context.mounted) {
          if (editing &&
              (address.isEmpty || !link.music && !sync.allowed(link))) {
            sync.overrideAddress(id, address);
            return;
          }
          if (library) {
            await sync.permitMusic(
              id,
              true,
              address: address.isEmpty ? null : address,
            );
          } else {
            await sync.permit(
              id,
              true,
              address: address.isEmpty ? null : address,
            );
          }
          if (editing && context.mounted) sync.overrideAddress(id, address);
        }
      } else {
        if (library) {
          await sync.permitMusic(id, false);
        } else {
          await sync.permit(id, false);
        }
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              t('Не удалось изменить доступ', 'Could not update access'),
            ),
          ),
        );
      }
    }
  }

  String _last(int timestamp) {
    final date = DateTime.fromMillisecondsSinceEpoch(timestamp);
    return date.toString().substring(0, 16);
  }

  String _size(int bytes) {
    final units = russian
        ? ['Б', 'КиБ', 'МиБ', 'ГиБ']
        : ['B', 'KiB', 'MiB', 'GiB'];
    var amount = bytes.toDouble();
    var unit = 0;
    while (amount >= 1024 && unit < units.length - 1) {
      amount /= 1024;
      unit++;
    }
    return '${(amount * 10).ceil() / 10} ${units[unit]}';
  }

  Widget _pendingTracks(List<String> ids) {
    final pending = ids.toSet();
    final tracks = sync.music!.state.library.tracks
        .where((track) => pending.contains(track.id))
        .toList();
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(t('Ожидают загрузки', 'Pending downloads')),
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView.builder(
            primary: false,
            shrinkWrap: true,
            itemCount: tracks.length,
            itemBuilder: (_, i) {
              final track = tracks[i];
              return ListTile(
                title: Text(track.title),
                subtitle: track.artist.isEmpty ? null : Text(track.artist),
              );
            },
          ),
        ),
      ],
    );
  }

  List<Widget> _storageStatus() {
    final space = sync.space;
    if (space == null) return [];
    final deferred = space.deferred.length;
    final missing = sync.missing - deferred;
    final shortage = sync.busy ? space.initialShortage : space.shortage;
    return [
      if (space.requiredBytes > 0)
        Text(
          t(
            'К загрузке · ${_size(space.requiredBytes)}',
            'Planned download · ${_size(space.requiredBytes)}',
          ),
        ),
      if (sync.busy && shortage != null && shortage > 0)
        Text(
          t(
            'Для полной загрузки не хватает ${_size(shortage)}. Сначала загрузим файлы с меньшим остатком.',
            'Full download needs ${_size(shortage)} more. Smaller downloads go first.',
          ),
        ),
      if (!sync.busy && deferred > 0 && shortage != null) ...[
        Text(
          t(
            'Отложено треков из-за нехватки места — $deferred. Освободите ещё ${_size(shortage)} и повторите обмен музыкой.',
            '$deferred tracks deferred. Free up ${_size(shortage)} more and sync music again.',
          ),
        ),
        if (sync.state == ExchangeState.done) _pendingTracks(space.deferred),
      ],
      if (sync.peerDeferred > 0)
        Text(
          t(
            'Другое устройство отложило загрузку треков — ${sync.peerDeferred}.',
            'The other device deferred ${sync.peerDeferred} downloads.',
          ),
        ),
      if (missing > 0)
        Text(
          t(
            'Недоступно треков: $missing. Проверьте копии на другом устройстве и повторите обмен.',
            'Unavailable tracks: $missing. Check the files on your other device and sync again.',
          ),
        ),
    ];
  }

  String _status() => switch (sync.state) {
    ExchangeState.idle => '',
    ExchangeState.connecting => t(
      'Проверяем соединение…',
      'Verifying connection…',
    ),
    ExchangeState.transferring =>
      sync.libraryMode
          ? t('Синхронизация медиатеки…', 'Syncing library…')
          : t('Обмениваемся статистикой…', 'Exchanging statistics…'),
    ExchangeState.done =>
      sync.libraryMode
          ? sync.missing > 0 || sync.peerDeferred > 0
                ? t('Медиатека обновлена частично', 'Library partially synced')
                : t('Медиатека обновлена', 'Library updated')
          : t('Статистика обновлена', 'Statistics updated'),
    ExchangeState.unchanged => t(
      'История уже совпадает',
      'History is up to date',
    ),
    ExchangeState.cancelled => t('Обмен отменён', 'Sync cancelled'),
    ExchangeState.failed => t(
      'Обмен не состоялся. Проверьте адрес, общую сеть и разрешения на обоих устройствах.',
      'Sync failed. Check the address, network and permissions on both devices.',
    ),
    ExchangeState.uncertain => t(
      'Нет подтверждения от второго устройства. Повторите обмен.',
      'No confirmation from the other device. Sync again.',
    ),
  };

  Widget _heading(BuildContext context, String title) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 4),
    child: Text(title, style: Theme.of(context).textTheme.titleMedium),
  );

  /// Карточка устройства: обмен сверху, адреса и ID спрятаны вниз.
  Widget _device(BuildContext context, DeviceLink link) {
    final theme = Theme.of(context);
    final stats = sync.allowed(link);
    final host = sync.player != null;
    final searching = stats || link.music || link.remote && !host;
    final endpoint = sync.endpoint(link);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final ready = !sync.busy && endpoint != null;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.devices, size: 32),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(link.peer.name, style: theme.textTheme.titleLarge),
                    Text(
                      endpoint != null
                          ? sync.automatic(link)
                                ? t('В сети', 'Online')
                                : t('Адрес задан вручную', 'Manual address')
                          : searching
                          ? t(
                              'Ищем устройство в сети Wi-Fi…',
                              'Searching for the device on Wi-Fi…',
                            )
                          : t('Обмен выключен', 'Sharing is off'),
                      style: muted,
                    ),
                  ],
                ),
              ),
              PopupMenuButton<bool>(
                enabled: !sync.busy,
                tooltip: t('Управление доступом', 'Manage access'),
                onSelected: (revoke) => remove(link.peer, revoke),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: false,
                    child: Text(
                      t('Забыть на этом устройстве', 'Forget locally'),
                    ),
                  ),
                  PopupMenuItem(
                    value: true,
                    child: Text(t('Отозвать доступ', 'Revoke access')),
                  ),
                ],
              ),
            ],
          ),
          if (link.music || stats) ...[
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (link.music)
                  FilledButton.icon(
                    icon: const Icon(Icons.library_music_outlined),
                    label: Text(t('Синхронизировать музыку', 'Sync music')),
                    onPressed: ready
                        ? () => sync.synchronize(link, library: true)
                        : null,
                  ),
                if (stats)
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.sync),
                    label: Text(
                      t('Синхронизировать статистику', 'Sync statistics'),
                    ),
                    onPressed: ready ? () => sync.synchronize(link) : null,
                  ),
              ],
            ),
          ],
          if (link.music) _playback(context, link),
          _heading(context, t('Обмен', 'Sharing')),
          if (!link.music && !stats)
            Text(
              t(
                'Включите нужные данные на обоих устройствах. Запустите синхронизацию на одном из них.',
                'Enable the same data on both devices, then start sync on either one.',
              ),
              style: muted,
            ),
          if (sync.music != null)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(t('Обмен музыкой', 'Share music')),
              subtitle: link.lastMusicMs == null
                  ? null
                  : Text(_last(link.lastMusicMs!)),
              value: link.music,
              onChanged: sync.busy
                  ? null
                  : (_) => _configure(context, link, library: true),
            ),
          if (link.music)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(
                t('Отправлять позицию трека', 'Share playback position'),
              ),
              value: link.sharePosition,
              onChanged: sync.busy
                  ? null
                  : (value) => _positionAction(context, link, share: value),
            ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(t('Обмен статистикой', 'Share statistics')),
            subtitle: link.lastSyncMs == null
                ? null
                : Text(_last(link.lastSyncMs!)),
            value: stats,
            onChanged: sync.busy ? null : (_) => _configure(context, link),
          ),
          if (stats || link.music) _auto(context, link),
          _heading(context, t('Пульт', 'Remote')),
          _remote(context, link),
          if (link.remote && host) _catalog(context, link),
          if (link.remote && !host)
            FilledButton.tonalIcon(
              icon: const Icon(Icons.settings_remote),
              label: Text(t('Открыть пульт', 'Open remote')),
              onPressed: endpoint == null
                  ? null
                  : () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => RemotePage(
                          sync: sync,
                          link: link,
                          russian: russian,
                        ),
                      ),
                    ),
            ),
          const SizedBox(height: 8),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            childrenPadding: EdgeInsets.zero,
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            shape: const Border(),
            title: Text(t('Подключение', 'Connection')),
            children: [
              if (searching)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    endpoint ??
                        t('Указать адрес вручную', 'Enter address manually'),
                  ),
                  subtitle: endpoint == null
                      ? Text(
                          t(
                            'Откройте Walone на втором устройстве или введите его IPv4.',
                            'Open Walone on the other device or enter its IPv4 address.',
                          ),
                        )
                      : null,
                  trailing: const Icon(Icons.edit_outlined),
                  enabled: !sync.busy,
                  onTap: () => _configure(
                    context,
                    link,
                    editing: true,
                    library: link.music,
                  ),
                ),
              Text(
                "ID ${link.peer.deviceId.substring(0, 12)}… · ${owner.id == link.peer.id ? t('Мой профиль', 'My profile') : t('Другой профиль', 'Different profile')}",
                style: muted,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _catalog(BuildContext context, DeviceLink link) =>
      SwitchListTile.adaptive(
        contentPadding: EdgeInsets.zero,
        title: Text(
          t('Каталог и пресеты на пульте', 'Remote catalog and presets'),
        ),
        subtitle: Text(
          t(
            'Просмотр очереди и медиатеки, выбор музыки, создание, изменение и удаление пресетов атмосферы.',
            'Browse the queue and library, play tracks, create, edit and delete atmosphere presets.',
          ),
        ),
        value: link.catalog,
        onChanged: (enabled) async {
          try {
            await sync.permitCatalog(link, enabled);
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    t('Не удалось изменить доступ', 'Could not update access'),
                  ),
                ),
              );
            }
          }
        },
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sync.unavailable)
          Text(
            t(
              'Приём недоступен. Проверьте сеть и доступ к ней.',
              'Cannot receive. Check network and permissions.',
            ),
          ),
        if (sync.state != ExchangeState.idle) ...[
          const SizedBox(height: 12),
          Text(_status()),
          if (sync.state == ExchangeState.done ||
              sync.state == ExchangeState.unchanged)
            Text(
              "${t('Записи', 'Records')} · ↑ ${sync.recordsSent}   ↓ ${sync.recordsReceived}",
            ),
          if (sync.newRevocations > 0)
            Text(
              t(
                'Получено отзывов доступа — ${sync.newRevocations}',
                'New device revocations · ${sync.newRevocations}',
              ),
            ),
          if (sync.busy)
            LinearProgressIndicator(
              value: sync.total == 0
                  ? null
                  : (sync.sent + sync.received) / sync.total,
            ),
          if (sync.resumed > 0)
            Text(
              t(
                'Докачка · пропущено ${sync.resumed} байт',
                'Resumed · skipped ${sync.resumed} bytes',
              ),
            ),
          if (sync.total > 0)
            Text("↑ ${sync.sent}   ↓ ${sync.received} ${t('байт', 'bytes')}"),
          if (sync.busy && sync.total > 0)
            Text(
              "${t('Осталось байт', 'Bytes left')} · ${sync.total - sync.sent - sync.received}  ·  ${sync.rate.toStringAsFixed(1)} ${t('КиБ/с', 'KiB/s')}",
            ),
          ..._storageStatus(),
          if (sync.missingBytes > 0)
            Text(
              t(
                'Не записано ${sync.missingBytes} байт. Проверьте свободное место.',
                'Could not save ${sync.missingBytes} bytes. Check free space.',
              ),
            ),
          if (sync.legacyDays > 0)
            Text(
              t(
                'Включены старые дневные суммы. Возможны пересечения.',
                'Includes older daily totals that may overlap.',
              ),
            ),
          if (sync.busy)
            TextButton(
              onPressed: sync.cancel,
              child: Text(t('Отменить обмен', 'Cancel sync')),
            ),
        ],
        for (final link in sync.links) ...[
          const SizedBox(height: 16),
          _device(context, link),
        ],
        const SizedBox(height: 16),
        if (sync.interfaces.isNotEmpty)
          SelectableText(
            "${t('Мой IPv4', 'My IPv4')} · ${sync.interfaces.join(', ')}",
          ),
      ],
    ),
  );
}
