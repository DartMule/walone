import 'package:flutter/material.dart';

import '../../profile/data/profile_store.dart';
import '../data/paired_devices.dart';
import '../data/statistics_service.dart';
import 'setup_widgets.dart';

enum _Data { music, statistics }

class FirstSync extends StatefulWidget {
  const FirstSync({
    super.key,
    required this.sync,
    required this.peer,
    required this.russian,
  });

  final StatisticsService sync;
  final LocalProfile peer;
  final bool russian;

  @override
  State<FirstSync> createState() => _FirstSyncState();
}

class _FirstSyncState extends State<FirstSync> {
  StatisticsService get sync => widget.sync;
  String get id => widget.peer.deviceId;
  DeviceLink? get link =>
      sync.links.where((l) => l.peer.deviceId == id).firstOrNull;
  String t(String ru, String en) => widget.russian ? ru : en;
  final selected = _Data.values.toSet();
  final results = <_Data, SyncOutcome>{};
  _Data? active;
  bool stopping = false;
  bool exchanging = false;
  bool get running => active != null;
  bool get done =>
      selected.isNotEmpty &&
      selected.every((item) => results[item] == SyncOutcome.complete);

  Future<void> _start() async {
    if (running || sync.busy || selected.isEmpty) return;
    stopping = false;
    for (final item in selected) {
      if (!mounted || stopping) break;
      if (results[item] == SyncOutcome.complete) continue;
      setState(() {
        active = item;
        results.remove(item);
      });
      try {
        final current = link;
        if (current == null) throw StateError('Device unavailable');
        final music = item == _Data.music;
        if (music && !current.music) await sync.permitMusic(id, true);
        if (!music && !sync.allowed(current)) await sync.permit(id, true);
        if (!mounted || stopping) break;
        // Changing permissions reloads the device list.
        final updated = link;
        if (updated == null || sync.busy) throw StateError('Sync unavailable');
        exchanging = true;
        results[item] = await sync.synchronize(updated, library: music);
        if (results[item] == SyncOutcome.cancelled) break;
      } catch (_) {
        results[item] = SyncOutcome.failed;
      } finally {
        exchanging = false;
      }
    }
    if (mounted) setState(() => active = null);
  }

  String _status(SyncOutcome result) => switch (result) {
    SyncOutcome.complete => t('Синхронизировано', 'Synced'),
    SyncOutcome.partial => t(
      'Часть файлов не передана. Проверьте свободное место и доступность файлов.',
      'Some files are missing. Check storage and file availability.',
    ),
    SyncOutcome.cancelled => t('Обмен отменён', 'Sync cancelled'),
    SyncOutcome.uncertain => t(
      'Второе устройство не подтвердило завершение.',
      'The other device did not confirm completion.',
    ),
    SyncOutcome.failed => t(
      'Проверьте Wi-Fi и разрешение на обоих устройствах.',
      'Check Wi-Fi and sharing permissions on both devices.',
    ),
  };

  Widget _option(_Data item) {
    final music = item == _Data.music;
    final result = results[item];
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final checked = selected.contains(item);
    final failed = result != null && result != SyncOutcome.complete;
    final color = failed
        ? colors.error
        : checked
        ? colors.primary
        : colors.onSurfaceVariant;
    final locked = running || results.isNotEmpty;
    final title = music
        ? t('Музыка и плейлисты', 'Music and playlists')
        : t('Статистика', 'Statistics');
    final description = music
        ? t(
            'Удаления тоже передаются. Сначала сохраните резервные копии.',
            'Deletions sync too. Back up both libraries first.',
          )
        : t(
            'Вся история, включая источники и число нажатий. Старые суммы могут пересекаться.',
            'All history, including sources and keystroke counts. Older totals may overlap.',
          );
    final caption = active == item
        ? t('Синхронизация…', 'Syncing…')
        : result != null
        ? _status(result)
        : description;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: colors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: checked
                ? color.withValues(alpha: .55)
                : colors.outlineVariant,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: CheckboxListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 8,
          ),
          title: Row(
            children: [
              Icon(
                music ? Icons.library_music_outlined : Icons.bar_chart_rounded,
                color: color,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              caption,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: result != null || active == item
                    ? color
                    : colors.onSurfaceVariant,
              ),
            ),
          ),
          value: checked,
          checkboxShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5),
          ),
          onChanged: locked
              ? null
              : (value) => setState(() {
                  if (value == true) {
                    selected.add(item);
                  } else {
                    selected.remove(item);
                  }
                }),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (running) ...[
        ListenableBuilder(
          listenable: sync,
          builder: (_, _) => LinearProgressIndicator(
            value: sync.total > 0 && sync.busy
                ? ((sync.sent + sync.received) / sync.total).clamp(0, 1)
                : null,
          ),
        ),
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: stopping
              ? null
              : () {
                  setState(() => stopping = true);
                  if (exchanging && sync.busy) sync.cancel();
                },
          child: Text(t('Остановить', 'Stop')),
        ),
      ] else ...[
        if (!done)
          ListenableBuilder(
            listenable: sync,
            builder: (_, _) => FilledButton(
              style: setupButtonStyle(context),
              onPressed: selected.isEmpty || sync.busy ? null : _start,
              child: Text(
                sync.busy
                    ? t('Идёт другой обмен…', 'Another sync is running…')
                    : results.isEmpty
                    ? t('Разрешить и синхронизировать', 'Allow and sync')
                    : t('Повторить', 'Retry'),
              ),
            ),
          ),
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
          onPressed: () => Navigator.pop(context),
          child: Text(done ? t('Готово', 'Done') : t('Позже', 'Later')),
        ),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return PopScope(
      canPop: !running,
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: running ? 20 : 8,
          title: Text(t('Подключение', 'Device setup')),
          automaticallyImplyLeading: !running,
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxHeight < 420 ||
                      MediaQuery.textScalerOf(context).scale(16) > 24;
                  final list = ListView(
                    key: ValueKey(!running && results.isNotEmpty),
                    padding: const EdgeInsets.all(20),
                    children: [
                      SetupHeader(
                        step: 3,
                        title: done
                            ? t('Всё готово', 'All done')
                            : t('3 из 3 · Синхронизация', '3 of 3 · Sync'),
                        icon: done
                            ? Icons.check_circle_outline
                            : Icons.sync_rounded,
                      ),
                      Row(
                        children: [
                          Icon(
                            Icons.devices_rounded,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              widget.peer.name,
                              style: theme.textTheme.titleMedium,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            fit: FlexFit.tight,
                            child: Text(
                              '${id.substring(0, 12)}…',
                              textAlign: TextAlign.end,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      if (!done && !running) ...[
                        Text(
                          t(
                            'На втором устройстве откройте «Мои устройства» и разрешите обмен выбранными данными.',
                            'On the other device, open My devices and allow sharing for your selection.',
                          ),
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 16),
                      ],
                      for (final item in _Data.values)
                        if (!running && results.isEmpty ||
                            selected.contains(item))
                          _option(item),
                      if (!done) ...[
                        const SizedBox(height: 4),
                        SetupNote(
                          running
                              ? t(
                                  'Оставьте Walone открытым на обоих устройствах.',
                                  'Keep Walone open on both devices.',
                                )
                              : t(
                                  'Доступ двусторонний и сохраняется до отключения в «Моих устройствах».',
                                  'Sharing works both ways until disabled in My devices.',
                                ),
                          icon: running
                              ? Icons.wifi_rounded
                              : Icons.lock_outline,
                        ),
                        if (link?.sharePosition == true &&
                            selected.contains(_Data.music)) ...[
                          const SizedBox(height: 12),
                          SetupNote(
                            t(
                              'Передаётся и позиция текущего трека.',
                              'Includes the current playback position.',
                            ),
                            icon: Icons.play_circle_outline,
                          ),
                        ],
                      ],
                      if (compact) ...[
                        const SizedBox(height: 20),
                        _actions(context),
                      ],
                    ],
                  );
                  if (compact) return list;
                  return Column(
                    children: [
                      Expanded(child: list),
                      Divider(height: 1, color: colors.outlineVariant),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                        child: _actions(context),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
