import 'dart:async';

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
  int _request = 0;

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

  Future<void> _measure() async {
    final request = ++_request;
    try {
      final usage = await _repository.usage();
      if (mounted && request == _request) setState(() => _usage = usage);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось посчитать место.');
    }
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
          previous.library.tracks != next.library.tracks,
      listener: (_, _) => _measure(),
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Музыка на диске', style: theme.textTheme.titleMedium),
            if (usage != null) ...[
              row('Скачанные и добавленные файлы', sizeLabel(usage.saved)),
              row(
                'Кэш онлайн-треков',
                '${sizeLabel(usage.cache)} из ${sizeLabel(limit)}',
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(
                value: (usage.cache / limit).clamp(0, 1),
                borderRadius: BorderRadius.circular(2),
                semanticsLabel: 'Заполнение кэша',
              ),
              row('Всего', sizeLabel(usage.cache + usage.saved)),
            ],
            const SizedBox(height: 16),
            SizedBox(
              width: 220,
              child: DesktopSelect<int>(
                label: 'Лимит кэша',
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
              'Когда место в кэше кончается, удаляются записи, которые давно не звучали. Скачанные треки лимит не затрагивает.',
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
