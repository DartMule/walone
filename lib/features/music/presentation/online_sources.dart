import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../data/mobile_sources.dart';
import '../data/online_audio.dart';
import '../domain/import.dart';
import 'library_sync.dart';
import 'music_cubit.dart';

/// Порядок, в котором ищется звук онлайн-треков, и вход в YouTube.
class OnlineSourcesSettings extends StatefulWidget {
  const OnlineSourcesSettings({super.key, this.mobile, this.russian = true});
  final bool russian;

  /// На телефоне: свои источники и вход в VK прямо здесь.
  final MobileSources? mobile;

  @override
  State<OnlineSourcesSettings> createState() => _OnlineSourcesSettingsState();
}

class _OnlineSourcesSettingsState extends State<OnlineSourcesSettings> {
  late final _online =
      widget.mobile?.online ?? context.read<MusicCubit>().repository.online;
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
      _error = _t(
        'Не удалось сохранить источники. Проверьте свободное место.',
        'Could not save sources. Check free space.',
      );
    }
    if (mounted) setState(() {});
  }

  String _t(String ru, String en) => widget.russian ? ru : en;

  List<AudioSource> get _order => [
    for (final source in _online.order)
      if (widget.mobile?.available.contains(source) ?? true) source,
  ];

  void _move(int from, int to) {
    final order = _order;
    order.insert(to, order.removeAt(from));
    _save(order: {...order, ..._online.order}.toList());
  }

  bool _busy = false;

  Future<void> _login(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = error is StateError
          ? error.message
          : _t('Не получилось. Попробуйте ещё раз.', 'Failed. Try again.');
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final mobile = widget.mobile;
    final vk =
        mobile?.connected.value ??
        context.select<VkSync?, bool>((sync) => sync?.state.connected ?? false);
    final order = _order;
    final off = _online.off.where(order.contains).toSet();
    String note(AudioSource source) => switch (source) {
      AudioSource.soundcloud => _t(
        'Без входа. Много ремиксов и редких версий',
        'No sign-in. Many remixes and rare versions',
      ),
      AudioSource.vk =>
        vk
            ? _t('Вход выполнен', 'Signed in')
            : mobile == null
            ? 'Нужен вход: карточка «VK» выше'
            : _t('Нужен вход', 'Sign-in required'),
      AudioSource.youtube =>
        mobile != null
            ? _t(
                'Без входа. Официальные версии песен',
                'No sign-in. Official versions',
              )
            : _online.browser == null
            ? 'Без входа часто отказывает'
            : 'Вход из ${youtubeBrowsers[_online.browser]}',
    };
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _t('Откуда брать звук', 'Audio sources'),
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            _t(
              'Walone ищет трек сверху вниз и берёт первую подходящую запись. Перетащите, чтобы поменять порядок.',
              'Walone tries sources from top to bottom and takes the first match. Drag to reorder.',
            ),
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
                        tooltip: _t(
                          '${source.label}: искать раньше',
                          '${source.label}: search earlier',
                        ),
                        onPressed: index == 0
                            ? null
                            : () => _move(index, index - 1),
                        icon: const Icon(Icons.keyboard_arrow_up_rounded),
                      ),
                      const SizedBox(width: 8),
                      Semantics(
                        label: _t(
                          'Искать в ${source.label}',
                          'Search ${source.label}',
                        ),
                        child: Switch.adaptive(
                          value: on,
                          activeTrackColor: theme.colorScheme.primary,
                          // Последний источник выключить нельзя.
                          onChanged: on && off.length == order.length - 1
                              ? null
                              : (value) => _save(
                                  off: value
                                      ? ({..._online.off}..remove(source))
                                      : {..._online.off, source},
                                ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          if (mobile?.vk != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy
                    ? null
                    : () => _login(vk ? mobile!.disconnect : mobile!.connect),
                child: Text(
                  _busy
                      ? _t('Подождите…', 'Please wait…')
                      : vk
                      ? _t('Выйти из VK', 'Sign out of VK')
                      : _t('Войти в VK', 'Sign in to VK'),
                ),
              ),
            ),
          if (mobile == null && !off.contains(AudioSource.youtube)) ...[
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
