import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import 'music_cubit.dart';

/// Место под музыку на диске и лимит временного кэша.
class MusicStorageSettings extends StatefulWidget {
  const MusicStorageSettings({super.key});

  @override
  State<MusicStorageSettings> createState() => _MusicStorageSettingsState();
}

class _MusicStorageSettingsState extends State<MusicStorageSettings> {
  static const _gigabyte = 1024 * 1024 * 1024;
  late final _repository = context.read<MusicCubit>().repository;
  ({int cache, int saved})? _usage;
  String? _error;
  bool _measuring = false;
  bool _again = false;

  @override
  void initState() {
    super.initState();
    _repository.online.cached.addListener(_measure);
    _measure();
  }

  @override
  void dispose() {
    _repository.online.cached.removeListener(_measure);
    super.dispose();
  }

  // Замер обходит все файлы: одновременные запросы сливаются в один повтор.
  Future<void> _measure() async {
    _again = true;
    if (_measuring) return;
    _measuring = true;
    while (_again && mounted) {
      _again = false;
      try {
        final usage = await _repository.usage();
        if (mounted) setState(() => _usage = usage);
      } catch (_) {
        if (mounted) setState(() => _error = 'Не удалось посчитать место.');
      }
    }
    _measuring = false;
  }

  Future<void> _setLimit(int value) async {
    setState(() => _error = null);
    try {
      await _repository.online.setLimit(value);
    } catch (_) {
      _error = 'Не удалось сохранить лимит. Проверьте свободное место.';
    }
    if (mounted) setState(() {});
    await _measure();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final usage = _usage;
    final limit = _repository.online.limit;
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(value),
        ],
      ),
    );
    return BlocListener<MusicCubit, MusicState>(
      listenWhen: (previous, next) =>
          !listEquals(previous.library.tracks, next.library.tracks),
      listener: (_, _) => _measure(),
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Музыка на диске', style: theme.textTheme.titleMedium),
            if (usage != null) ...[
              row('Занято', sizeLabel(usage.saved + usage.cache)),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: SizedBox(
                  height: 6,
                  child: Row(
                    children: [
                      // Полоса показывает занятое и место, оставшееся в кэше.
                      for (final (size, color) in [
                        (usage.saved, scheme.primary),
                        (usage.cache, scheme.primary.withValues(alpha: 0.5)),
                        (
                          max(0, limit - usage.cache),
                          scheme.surfaceContainerHighest,
                        ),
                      ])
                        if (size > 0)
                          Expanded(
                            flex: max(1, size ~/ 1024),
                            child: ColoredBox(
                              color: color,
                              child: const SizedBox.expand(),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
              row('Скачанные, не удаляются', sizeLabel(usage.saved)),
              row(
                'Недавние, удаляются сами',
                '${sizeLabel(usage.cache)} из ${sizeLabel(limit)}',
              ),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: 220,
              child: DesktopSelect<int>(
                label: 'Место для недавних',
                hint: 'Выберите лимит',
                value: limit,
                items: {
                  for (final size in {1, 2, 5, 10})
                    size * _gigabyte: '$size ГБ',
                },
                onChanged: _setLimit,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Недавно звучавшие онлайн-треки хранятся, чтобы играть сразу. Когда место кончается, удаляются самые давние. Чтобы трек остался навсегда, нажмите «Скачать» в его меню.',
              style: theme.textTheme.bodySmall,
            ),
            if (_error != null)
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
        ),
      ),
    );
  }
}
