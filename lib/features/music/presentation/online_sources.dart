import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../data/online_audio.dart';
import '../domain/import.dart';
import 'library_sync.dart';
import 'music_cubit.dart';

/// Порядок, в котором ищется звук онлайн-треков, и вход в YouTube.
class OnlineSourcesSettings extends StatefulWidget {
  const OnlineSourcesSettings({super.key});

  @override
  State<OnlineSourcesSettings> createState() => _OnlineSourcesSettingsState();
}

class _OnlineSourcesSettingsState extends State<OnlineSourcesSettings> {
  late final _online = context.read<MusicCubit>().repository.online;
  String? _error;

  Future<void> _save({
    List<AudioSource>? order,
    Set<AudioSource>? off,
    String? Function()? browser,
  }) async {
    _error = null;
    try {
      await _online.setSources(order: order, off: off, browser: browser);
    } catch (_) {
      _error = 'Не удалось сохранить источники. Проверьте свободное место.';
    }
    if (mounted) setState(() {});
  }

  void _move(int from, int to) {
    final order = [..._online.order];
    order.insert(to, order.removeAt(from));
    _save(order: order);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final vk = context.select<VkSync?, bool>(
      (sync) => sync?.state.connected ?? false,
    );
    final order = _online.order;
    final off = _online.off;
    String note(AudioSource source) => switch (source) {
      AudioSource.soundcloud => 'Без входа. Много ремиксов и редких версий',
      AudioSource.vk => vk ? 'Вход выполнен' : 'Нужен вход: карточка «VK» выше',
      AudioSource.youtube =>
        _online.browser == null
            ? 'Без входа часто отказывает'
            : 'Вход из ${youtubeBrowsers[_online.browser]}',
    };
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Откуда брать звук', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Walone ищет трек сверху вниз и берёт первую подходящую запись. Перетащите, чтобы поменять порядок.',
            style: muted,
          ),
          const SizedBox(height: 8),
          Material(
            type: MaterialType.transparency,
            child: ReorderableListView.builder(
              shrinkWrap: true,
              primary: false,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: order.length,
              onReorderItem: _move,
              itemBuilder: (context, index) {
                final source = order[index];
                final on = !off.contains(source);
                final place = order
                    .take(index + 1)
                    .where((s) => !off.contains(s))
                    .length;
                return Padding(
                  key: ValueKey(source),
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      ReorderableDragStartListener(
                        index: index,
                        child: const MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Padding(
                            padding: EdgeInsets.all(8),
                            child: Icon(Icons.drag_indicator, size: 20),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 24,
                        child: Text(
                          on ? '$place' : '–',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: on
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(source.label),
                            Text(note(source), style: muted),
                          ],
                        ),
                      ),
                      // Клавиатуре и экранному диктору перетаскивание недоступно.
                      IconButton(
                        tooltip: '${source.label}: искать раньше',
                        onPressed: index == 0
                            ? null
                            : () => _move(index, index - 1),
                        icon: const Icon(Icons.keyboard_arrow_up_rounded),
                      ),
                      const SizedBox(width: 8),
                      Semantics(
                        label: 'Искать в ${source.label}',
                        child: Switch.adaptive(
                          value: on,
                          activeTrackColor: theme.colorScheme.primary,
                          // Последний источник выключить нельзя.
                          onChanged: on && off.length == order.length - 1
                              ? null
                              : (value) => _save(
                                  off: value
                                      ? ({...off}..remove(source))
                                      : {...off, source},
                                ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          if (!off.contains(AudioSource.youtube)) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: 260,
              child: DesktopSelect<String>(
                label: 'Вход в YouTube',
                hint: 'Выберите браузер',
                value: _online.browser ?? '',
                items: const {'': 'Без входа', ...youtubeBrowsers},
                onChanged: (value) =>
                    _save(browser: () => value.isEmpty ? null : value),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Выберите браузер, где вы уже вошли в YouTube: yt-dlp прочитает его cookies на этом компьютере. macOS может спросить доступ к Связке ключей. YouTube может ограничить аккаунт за скачивание, поэтому лучше взять запасной.',
              style: muted,
            ),
          ],
          if (_error != null)
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
        ],
      ),
    );
  }
}
