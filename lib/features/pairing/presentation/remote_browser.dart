part of 'remote_page.dart';

extension _Browser on _RemotePageState {
  String label(String kind) => switch (kind) {
    'queue' => t('Очередь', 'Queue'),
    'playlists' => t('Плейлисты', 'Playlists'),
    'presets' => t('Пресеты', 'Presets'),
    _ => t('Все треки', 'All tracks'),
  };

  Future<void> editPreset(String action, [RemoteItem? item]) async {
    final naming = action == 'rename' || action == 'create';
    final title = switch (action) {
      'rename' => t('Переименовать', 'Rename'),
      'delete' => t('Удалить пресет', 'Delete preset'),
      'update' => t('Заменить фон текущим', 'Replace with current layers'),
      _ => t('Сохранить текущий фон', 'Save current layers'),
    };
    var name = item?.title ?? '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: naming
            ? TextFormField(
                autofocus: true,
                initialValue: name,
                maxLength: 80,
                onChanged: (s) => name = s,
                decoration: InputDecoration(labelText: t('Название', 'Name')),
              )
            : Text(item!.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(t('Отмена', 'Cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (!naming ||
                  name.trim().isNotEmpty && name.trim().runes.length <= 80) {
                Navigator.pop(ctx, true);
              }
            },
            child: Text(
              action == 'delete'
                  ? t('Удалить', 'Delete')
                  : t('Сохранить', 'Save'),
            ),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || section != 'presets') return;
    send(
      item == null
          ? ['savePreset', name.trim()]
          : ['preset', action, item.id, name.trim()],
    );
  }

  Widget browser() {
    final kind = section!;
    final scope = playlist;
    void reload() => browse(kind, list: scope, query: search.text.trim());
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            controller: search,
            textInputAction: TextInputAction.search,
            maxLength: 100,
            onSubmitted: (_) => reload(),
            decoration: InputDecoration(
              counterText: '',
              hintText: kind == 'tracks' || kind == 'queue'
                  ? t('Название или исполнитель', 'Title or artist')
                  : t('Название', 'Name'),
              suffixIcon: IconButton(
                icon: const Icon(Icons.search),
                tooltip: t('Поиск', 'Search'),
                onPressed: reload,
              ),
            ),
          ),
        ),
        if (kind == 'presets')
          TextButton.icon(
            onPressed: () => editPreset('create'),
            icon: const Icon(Icons.add),
            label: Text(t('Сохранить текущий фон', 'Save current layers')),
          ),
        if (sending) const LinearProgressIndicator(),
        Expanded(
          child: ListView(
            key: ValueKey((kind, scope?.id, filter, offsets.last)),
            children: [
              if (rows.isEmpty && !sending)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(t('Список пуст', 'No results')),
                  ),
                ),
              for (final row in rows)
                ListTile(
                  selected: row.selected,
                  title: Text(
                    row.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: row.detail.isEmpty
                      ? null
                      : Text(
                          row.detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  leading: Icon(
                    kind == 'playlists'
                        ? Icons.queue_music
                        : kind == 'presets'
                        ? Icons.graphic_eq
                        : Icons.play_circle_outline,
                  ),
                  onTap: () {
                    if (kind == 'playlists') {
                      browse('tracks', list: row);
                    } else if (kind == 'presets') {
                      send(['preset', 'apply', row.id, '']);
                    } else {
                      send([
                        'pick',
                        kind == 'queue' ? 'queue' : scope?.id ?? allMusicID,
                        row.id,
                      ]);
                    }
                  },
                  trailing: kind != 'presets'
                      ? null
                      : PopupMenuButton<String>(
                          onSelected: (action) => editPreset(action, row),
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'rename',
                              child: Text(t('Переименовать', 'Rename')),
                            ),
                            PopupMenuItem(
                              value: 'update',
                              child: Text(
                                t(
                                  'Заменить фон текущим',
                                  'Replace with current layers',
                                ),
                              ),
                            ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(t('Удалить', 'Delete')),
                            ),
                          ],
                        ),
                ),
            ],
          ),
        ),
        if (offsets.length > 1 || more)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                tooltip: t('Предыдущая страница', 'Previous page'),
                onPressed: offsets.length < 2
                    ? null
                    : () {
                        offsets.removeLast();
                        browse(
                          kind,
                          list: scope,
                          query: filter,
                          resetPage: false,
                        );
                      },
              ),
              Text('${offsets.length}'),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                tooltip: t('Следующая страница', 'Next page'),
                onPressed: !more
                    ? null
                    : () {
                        offsets.add(offsets.last + rows.length);
                        browse(
                          kind,
                          list: scope,
                          query: filter,
                          resetPage: false,
                        );
                      },
              ),
            ],
          ),
      ],
    );
  }
}
