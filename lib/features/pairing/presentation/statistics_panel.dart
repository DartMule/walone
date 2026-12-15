import 'dart:io';

import 'package:flutter/material.dart';

import '../../profile/data/profile_store.dart';
import '../data/pair_invite.dart';
import '../data/paired_devices.dart';
import '../data/statistics_service.dart';

class StatisticsPanel extends StatelessWidget {
  const StatisticsPanel({
    super.key,
    required this.sync,
    required this.owner,
    required this.russian,
    required this.forget,
  });
  final StatisticsService sync;
  final LocalProfile owner;
  final bool russian;
  final Future<void> Function(LocalProfile peer) forget;

  String t(String ru, String en) => russian ? ru : en;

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
          if (editing && address.isEmpty) {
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
          ? t('Медиатека обновлена', 'Library updated')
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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sync.interfaces.isNotEmpty)
          SelectableText(
            "${t('Мой IPv4', 'My IPv4')} · ${sync.interfaces.join(', ')}",
          ),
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
          if (sync.missing > 0)
            Text(
              t(
                'Недоступно треков: ${sync.missing}. Проверьте копии на другом устройстве и повторите обмен.',
                'Unavailable tracks: ${sync.missing}. Check the files on your other device and sync again.',
              ),
            ),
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
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.devices),
            title: Text(link.peer.name),
            subtitle: Text('${link.peer.deviceId.substring(0, 12)}…'),
            trailing: IconButton(
              onPressed: sync.busy ? null : () => forget(link.peer),
              tooltip: t('Забыть', 'Forget'),
              icon: const Icon(Icons.link_off),
            ),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(t('Обмен статистикой', 'Share statistics')),
            value: sync.allowed(link),
            onChanged: sync.busy ? null : (_) => _configure(context, link),
          ),
          if (sync.music != null)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(t('Обмен музыкой', 'Share music')),
              value: link.music,
              onChanged: sync.busy
                  ? null
                  : (_) => _configure(context, link, library: true),
            ),
          if (sync.allowed(link) || link.music) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                sync.automatic(link)
                    ? "${t('Найдено в сети', 'Discovered')} · ${sync.endpoint(link)}"
                    : sync.endpoint(link) ??
                          t('Поиск… Указать IPv4', 'Searching… Enter IPv4'),
              ),
              subtitle: link.lastSyncMs == null
                  ? null
                  : Text(
                      "${t('Статистика', 'Statistics')} · ${_last(link.lastSyncMs!)}",
                    ),
              trailing: const Icon(Icons.edit_outlined),
              enabled: !sync.busy,
              onTap: () =>
                  _configure(context, link, editing: true, library: link.music),
            ),
            if (link.music) ...[
              if (link.lastMusicMs != null)
                Text("${t('Музыка', 'Music')} · ${_last(link.lastMusicMs!)}"),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.library_music_outlined),
                label: Text(t('Синхронизировать музыку', 'Sync music')),
                onPressed: sync.busy || sync.endpoint(link) == null
                    ? null
                    : () => sync.synchronize(link, library: true),
              ),
            ],
            if (sync.allowed(link))
              FilledButton.tonalIcon(
                icon: const Icon(Icons.sync),
                label: Text(t('Синхронизировать', 'Sync now')),
                onPressed: sync.busy || sync.endpoint(link) == null
                    ? null
                    : () => sync.synchronize(link),
              ),
          ],
          const Divider(),
        ],
      ],
    ),
  );
}
