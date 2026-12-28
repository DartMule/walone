import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_md/flutter_md.dart';

import '../../../core/widgets.dart';
import '../domain/keyboard.dart';
import 'keyboard_art.dart';
import 'keyboard_cubit.dart';

class KeyboardPage extends StatefulWidget {
  const KeyboardPage({super.key});

  @override
  State<KeyboardPage> createState() => _KeyboardPageState();
}

class _KeyboardPageState extends State<KeyboardPage>
    with WidgetsBindingObserver {
  String _query = '';
  bool _history = false;
  late final TextEditingController _search;
  PageStorageBucket? _storage;
  late final KeyboardCubit _cubit;

  @override
  void initState() {
    super.initState();
    _search = TextEditingController();
    _cubit = context.read<KeyboardCubit>();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_storage != null) return;
    _storage = PageStorage.maybeOf(context);
    final saved = _storage?.readState(context, identifier: 'keyboard-filter');
    if (saved is (String, bool)) {
      _query = saved.$1;
      _history = saved.$2;
      _search.text = _query;
    }
  }

  void _saveFilter() => _storage?.writeState(context, (
    _query,
    _history,
  ), identifier: 'keyboard-filter');

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _search.dispose();
    unawaited(_cubit.stopPreview());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _cubit.refresh();
    } else if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      unawaited(_cubit.stopPreview());
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    appBar: AppBar(
      title: const Text('Клавиатура'),
      actions: [
        TextButton.icon(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => const KeyboardLicensesDialog(),
          ),
          icon: const Icon(Icons.info_outline),
          label: const Text('Источники'),
        ),
        const SizedBox(width: 16),
      ],
    ),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1160),
        child: Padding(
          padding: const EdgeInsets.only(
            top: 16,
            bottom: WaloneDesign.pagePadding,
          ),
          child: BlocBuilder<KeyboardCubit, KeyboardState>(
            builder: (context, state) {
              if (state.loading) {
                return const Center(child: CircularProgressIndicator());
              }
              final query = _query.toLowerCase().trim();
              final byID = {for (final pack in state.packs) pack.id: pack};
              final history = {
                for (final entry in state.history) entry.packID: entry.lastUsed,
              };
              final packs =
                  (_history
                          ? state.history
                                .map((entry) => byID[entry.packID])
                                .whereType<KeyboardPack>()
                          : (state.packs.toList()
                              ..sort((a, b) => a.title.compareTo(b.title))))
                      .where(
                        (pack) => '${pack.title} ${pack.detail}'
                            .toLowerCase()
                            .contains(query),
                      )
                      .toList();
              final content = SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        KeyboardControls(state: state),
                        const SizedBox(height: 16),
                        SegmentedButton<bool>(
                          showSelectedIcon: false,
                          segments: const [
                            ButtonSegment(
                              value: false,
                              label: Text('Каталог'),
                              icon: Icon(Icons.keyboard_outlined),
                            ),
                            ButtonSegment(
                              value: true,
                              label: Text('История'),
                              icon: Icon(Icons.history),
                            ),
                          ],
                          selected: {_history},
                          onSelectionChanged: (values) {
                            setState(() => _history = values.single);
                            _saveFilter();
                          },
                        ),
                        if (_history) ...[
                          const SizedBox(height: 8),
                          const Text(
                            'Последний выбор каждой клавиатуры · Новые сверху. Прослушивание не меняет историю.',
                          ),
                        ],
                        if (state.historyError != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: SelectableText(
                              state.historyError!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _search,
                          onChanged: (value) {
                            setState(() => _query = value);
                            _saveFilter();
                          },
                          decoration: const InputDecoration(
                            labelText: 'Поиск клавиатуры',
                            prefixIcon: Icon(Icons.search),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _history
                              ? 'В истории: ${packs.length}'
                              : 'Наборов: ${packs.length} · Все записи встроены',
                        ),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                  if (packs.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Center(
                          child: Text(
                            _history && state.history.isEmpty
                                ? 'История пока пуста. Выберите клавиатуру в каталоге.'
                                : 'Клавиатуры не найдены',
                          ),
                        ),
                      ),
                    )
                  else
                    SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 230,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 16,
                        // Рисунок и три строки подписи; в истории ещё дата.
                        mainAxisExtent:
                            104 +
                            MediaQuery.textScalerOf(context)
                                .scale(_history ? 76 : 58),
                      ),
                      itemCount: packs.length,
                      itemBuilder: (_, index) => KeyboardPackTile(
                        pack: packs[index],
                        selected: state.selected?.id == packs[index].id,
                        busy: state.busy,
                        previewing: state.previewID == packs[index].id,
                        lastUsed: _history ? history[packs[index].id] : null,
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: MediaQuery.paddingOf(context).bottom,
                    ),
                  ),
                ],
              );
              return CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: WaloneDesign.pagePadding,
                    ),
                    sliver: content,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

class KeyboardControls extends StatelessWidget {
  const KeyboardControls({super.key, required this.state});
  final KeyboardState state;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<KeyboardCubit>();
    final status = state.status;
    final error = state.error ?? status.error;
    final message = status.secureInput
        ? 'Защищённый ввод: озвучивание временно приостановлено'
        : !status.hasPermission
        ? 'Разрешите «Мониторинг ввода» для Walone и перезапустите приложение.'
        : status.listening
        ? 'Глобальные нажатия подключены'
        : 'Глобальные нажатия не подключены';
    final theme = Theme.of(context);
    final selected = state.selected;
    final ready = !state.busy && selected != null;
    final board = KeyboardBoard(
      look: keyboardLook(selected?.id),
      onKey: ready ? (group) => cubit.preview(group: group) : null,
    );
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          selected?.title ?? 'Набор не выбран',
          style: theme.textTheme.headlineSmall,
        ),
        if (selected != null) ...[
          const SizedBox(height: 4),
          Text(selected.detail),
          Text('Запись: ${selected.author}', style: theme.textTheme.bodySmall),
        ] else
          OutlinedButton(
            onPressed: state.busy ? null : cubit.initialize,
            child: const Text('Повторить загрузку'),
          ),
        const SizedBox(height: 12),
        SwitchListTile.adaptive(
          activeTrackColor: theme.colorScheme.primary,
          contentPadding: EdgeInsets.zero,
          title: const Text('Озвучивать нажатия'),
          subtitle: Text(message),
          value: status.enabled,
          onChanged: ready ? (value) => cubit.configure(enabled: value) : null,
        ),
        if (!status.hasPermission)
          TextButton(
            onPressed: state.busy ? null : cubit.requestPermission,
            child: const Text('Разрешить…'),
          ),
        KeyboardVolume(value: state.volume, busy: state.busy),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('preview-selected'),
          onPressed: ready ? cubit.preview : null,
          icon: Icon(
            state.previewID == selected?.id ? Icons.stop : Icons.play_arrow,
          ),
          label: Text(
            state.previewID == selected?.id ? 'Остановить' : 'Послушать',
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, box) => box.maxWidth < 760
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [board, const SizedBox(height: 16), controls],
                )
              : Row(
                  children: [
                    Expanded(flex: 5, child: board),
                    const SizedBox(width: 32),
                    Expanded(flex: 3, child: controls),
                  ],
                ),
        ),
        const SizedBox(height: 8),
        ExpansionTile(
          key: const PageStorageKey('keyboard-tryout'),
          maintainState: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          childrenPadding: const EdgeInsets.only(bottom: 12),
          shape: const Border(),
          collapsedShape: const Border(),
          title: const Text('Проверить звучание'),
          leading: const Icon(Icons.keyboard_outlined, size: 20),
          children: [
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final entry in [
                  'Буква',
                  'Пробел',
                  'Enter',
                  '⌫',
                ].asMap().entries)
                  OutlinedButton(
                    onPressed: state.busy || state.selected == null
                        ? null
                        : () => cubit.preview(group: entry.key),
                    child: Text(entry.value),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const TextField(
              key: ValueKey('keyboard-typing'),
              decoration: InputDecoration(
                labelText: 'Попробуйте печатать',
                hintText: 'Напишите здесь пару слов…',
              ),
            ),
            const Text(
              'Символы и текст не сохраняются. Удержание клавиши не повторяет звук.',
            ),
          ],
        ),
        if (error != null) ...[
          const SizedBox(height: 8),
          Text(
            error,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    );
  }
}

class KeyboardVolume extends StatelessWidget {
  const KeyboardVolume({super.key, required this.value, required this.busy});
  final double value;
  final bool busy;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      const Icon(Icons.volume_up_outlined),
      Expanded(
        child: GainSlider(
          label: 'Громкость клавиатуры',
          value: value,
          onChanged: busy
              ? null
              : (value) =>
                    context.read<KeyboardCubit>().configure(volume: value),
        ),
      ),
    ],
  );
}

class KeyboardPackTile extends StatelessWidget {
  const KeyboardPackTile({
    super.key,
    required this.pack,
    required this.selected,
    required this.busy,
    required this.previewing,
    this.lastUsed,
  });
  final KeyboardPack pack;
  final bool selected;
  final bool busy;
  final bool previewing;
  final DateTime? lastUsed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final local = MaterialLocalizations.of(context);
    final used = lastUsed?.toLocal();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          selected: selected,
          label: '${selected ? 'Выбрано' : 'Выбрать'} ${pack.title}',
          child: InkWell(
            key: ValueKey('choose-${pack.id}'),
            borderRadius: BorderRadius.circular(15),
            onTap: busy || selected
                ? null
                : () => context.read<KeyboardCubit>().choose(pack),
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(15),
                border: Border.all(
                  width: 2,
                  color: selected
                      ? theme.colorScheme.primary
                      : Colors.transparent,
                ),
              ),
              child: KeyboardSample(look: keyboardLook(pack.id)),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Tooltip(
                message:
                    '${pack.title}\n${pack.detail}\nЗапись: ${pack.author}',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pack.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      pack.detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    if (used != null)
                      Text(
                        '${local.formatShortMonthDay(used)}, ${local.formatTimeOfDay(TimeOfDay.fromDateTime(used), alwaysUse24HourFormat: true)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              key: ValueKey('preview-${pack.id}'),
              tooltip:
                  '${previewing ? 'Остановить' : 'Послушать'} ${pack.title}',
              onPressed: busy
                  ? null
                  : () => context.read<KeyboardCubit>().preview(pack: pack),
              icon: Icon(previewing ? Icons.stop : Icons.play_arrow),
            ),
          ],
        ),
      ],
    );
  }
}

class KeyboardLicensesDialog extends StatefulWidget {
  const KeyboardLicensesDialog({super.key});

  @override
  State<KeyboardLicensesDialog> createState() => _KeyboardLicensesDialogState();
}

class _KeyboardLicensesDialogState extends State<KeyboardLicensesDialog> {
  final _selection = MarkdownSelectionController();
  late final Future<Markdown> _markdown = _loadMarkdown();

  Future<Markdown> _loadMarkdown() async {
    final source = await rootBundle.loadString('assets/licenses/SOURCES.md');
    final markdown = Markdown.fromString(source);
    if (mounted) {
      _selection.setDocuments([
        MarkdownDocumentRef(id: 'licenses', model: markdown, order: 0),
      ]);
    }
    return markdown;
  }

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WaloneDialog(
    title: const Text('Источники и лицензии'),
    content: SizedBox(
      width: 680,
      child: FutureBuilder<Markdown>(
        future: _markdown,
        builder: (_, snapshot) => snapshot.hasError
            ? Text('Не удалось загрузить источники: ${snapshot.error}')
            : !snapshot.hasData
            ? const Text('Загрузка…')
            : MarkdownSelectionScope(
                controller: _selection,
                child: MarkdownWidget(
                  documentId: 'licenses',
                  markdown: snapshot.data!,
                  theme: MarkdownThemeData.mergeTheme(Theme.of(context)),
                ),
              ),
      ),
    ),
    actions: [
      FilledButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
    ],
  );
}
