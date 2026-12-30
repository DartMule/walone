import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../sensor/presentation/sensor_panel.dart';
import '../../keyboard/presentation/keyboard_cubit.dart';
import '../../keyboard/presentation/keyboard_page.dart';
import '../../music/presentation/music_storage.dart';
import '../../music/presentation/online_sources.dart';
import '../../music/presentation/library_sync.dart';
import '../../profile/presentation/profile_page.dart';
import 'settings_cubit.dart';
import 'theme_colors.dart';
import 'windows_update_panel.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late int _section =
      PageStorage.maybeOf(context)?.readState(context, identifier: _storageKey)
          as int? ??
      0;
  static const _storageKey = 'settings-section';

  /// В узком окне: открыт раздел, а не список.
  bool _inside = false;

  void _open(int section) {
    setState(() {
      _section = section;
      _inside = true;
    });
    PageStorage.maybeOf(context)
        ?.writeState(context, section, identifier: _storageKey);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    appBar: AppBar(
      title: const Text('Настройки'),
      shape: Border(
        bottom: BorderSide(
          color: Theme.of(context).colorScheme.outlineVariant,
          width: 0.5,
        ),
      ),
      actions: const [ProfileButton(russian: true)],
    ),
    body: BlocBuilder<SettingsCubit, SettingsState>(
      builder: (context, state) {
        final settings = context.read<SettingsCubit>();
        final access = context.read<ProfileAccess?>();
        final sections = <(String, IconData, List<Widget>)>[
          ('Вид', Icons.contrast_rounded, const [AppearanceSettings()]),
          (
            'Источники музыки',
            Icons.library_music_outlined,
            [
              if (context.read<SpotifySync?>() != null) ...const [
                LibrarySyncSettings<SpotifySync>(),
                LibrarySyncSettings<VkSync>(),
              ],
              const OnlineSourcesSettings(),
              const MusicStorageSettings(),
            ],
          ),
          if (access != null)
            (
              'Мои устройства',
              Icons.devices_rounded,
              [
                SectionCard(
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.devices_rounded),
                    title: const Text('Мои устройства'),
                    subtitle: const Text(
                      'Синхронизация музыки и статистики по Wi-Fi',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => openDeviceSetup(
                      context,
                      access.backups,
                      true,
                      manage: true,
                    ),
                  ),
                ),
              ],
            ),
          (
            'Запуск и фон',
            Icons.launch_rounded,
            [
              SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Запуск приложения',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    SwitchListTile.adaptive(
                      activeTrackColor: Theme.of(context).colorScheme.primary,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.all(Radius.circular(20)),
                      ),
                      title: const Text('Запускать при входе в систему'),
                      value: state.launchAtLogin,
                      onChanged: state.busy ? null : settings.setLaunchAtLogin,
                    ),
                    const Text(
                      'При входе Walone появится только в трее, без окна. Звук запускается вручную.',
                    ),
                    if (Platform.isWindows)
                      const Text(
                        'Переключатель показывает регистрацию автозапуска. Windows может отдельно отключить её в настройках приложений.',
                      ),
                    if (state.login == LoginStatus.requiresApproval)
                      const Text(
                        'Автозапуск ожидает разрешения в настройках системы.',
                      ),
                    if (state.login == LoginStatus.notFound)
                      const Text(
                        'Система не нашла установленное приложение для автозапуска.',
                      ),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () =>
                              settings.command('openLoginSettings'),
                          child: const Text('Настройки автозапуска ОС…'),
                        ),
                        TextButton(
                          onPressed: state.busy ? null : settings.refresh,
                          child: const Text('Обновить статус'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              SectionCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Platform.isMacOS ? 'Строка меню' : 'Системный трей',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Закрытие окна оставляет Walone работать в фоне. Значок позволяет вернуть окно, поставить все звуки на паузу, выбрать набор или завершить приложение.',
                    ),
                    if (!state.trayAvailable)
                      const Text(
                        'Значок недоступен. Окно останется доступным; попробуйте восстановить значок.',
                      ),
                    Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () => settings.command('restoreTray'),
                          child: const Text('Восстановить значок'),
                        ),
                        TextButton(
                          onPressed: state.trayAvailable
                              ? () => settings.command('hide')
                              : null,
                          child: const Text('Скрыть в трей'),
                        ),
                        TextButton(
                          onPressed: () => settings.command('quit'),
                          child: const Text('Завершить Walone'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (Platform.isMacOS)
            (
              'Обновления',
              Icons.update_rounded,
              [
                SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Обновления Walone',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        state.updateReady
                            ? 'Версия ${state.updateVersion} загружена и готова к установке.'
                            : 'Walone загружает обновления в фоне и устанавливает их при выходе. Готовую версию можно установить и перезапустить одной кнопкой.',
                      ),
                      TextButton(
                        onPressed: () => settings.command('checkForUpdates'),
                        child: Text(
                          state.updateReady
                              ? 'Обновить и перезапустить'
                              : 'Проверить обновления…',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            )
          else if (Platform.isWindows)
            ('Обновления', Icons.update_rounded, const [WindowsUpdatePanel()]),
          (
            'Диагностика',
            Icons.monitor_heart_outlined,
            const [KeyboardDiagnostics(), SensorPanel()],
          ),
        ];
        final theme = Theme.of(context);
        final padding = EdgeInsets.fromLTRB(
          WaloneDesign.pagePadding,
          WaloneDesign.cardPadding,
          WaloneDesign.pagePadding,
          WaloneDesign.pagePadding + MediaQuery.paddingOf(context).bottom,
        );
        final error = state.error == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: SelectableText(
                  state.error!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              );
        List<Widget> cards(List<Widget> items) => [
          for (final item in items)
            Padding(padding: const EdgeInsets.only(bottom: 16), child: item),
        ];
        return LayoutBuilder(
          builder: (context, box) {
            final current = _section.clamp(0, sections.length - 1);
            // В узком окне сначала список, потом сам раздел.
            if (box.maxWidth < 720) {
              return ListView(
                key: PageStorageKey(
                  _inside ? 'settings-$current' : 'settings-list',
                ),
                padding: padding,
                children: _inside
                    ? [
                        Row(
                          children: [
                            IconButton(
                              tooltip: 'Все настройки',
                              onPressed: () => setState(() => _inside = false),
                              icon: const Icon(Icons.arrow_back_rounded),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                sections[current].$1,
                                style: theme.textTheme.titleLarge,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        ?error,
                        ...cards(sections[current].$3),
                      ]
                    : [
                        ?error,
                        SectionCard(
                          child: Column(
                            children: [
                              for (final (i, (title, icon, _))
                                  in sections.indexed)
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(icon, size: 19),
                                  title: Text(title),
                                  trailing: const Icon(
                                    Icons.chevron_right_rounded,
                                  ),
                                  onTap: () => _open(i),
                                ),
                            ],
                          ),
                        ),
                      ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 200,
                  child: ListView(
                    key: const PageStorageKey('settings-sections'),
                    padding: EdgeInsets.fromLTRB(
                      12,
                      16,
                      0,
                      16 + MediaQuery.paddingOf(context).bottom,
                    ),
                    children: [
                      for (final (i, (title, icon, _)) in sections.indexed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Material(
                            type: MaterialType.transparency,
                            child: ListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              minLeadingWidth: 20,
                              horizontalTitleGap: 10,
                              leading: Icon(icon, size: 19),
                              title: Text(title),
                              selected: i == current,
                              selectedColor: theme.colorScheme.onSurface,
                              selectedTileColor:
                                  theme.colorScheme.surfaceContainerHigh,
                              shape: const RoundedRectangleBorder(
                                borderRadius: BorderRadius.all(
                                  Radius.circular(10),
                                ),
                              ),
                              onTap: () => _open(i),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const VerticalDivider(
                  width: 24,
                  thickness: 0.5,
                  indent: 16,
                  endIndent: 16,
                ),
                Expanded(
                  child: ListView(
                    key: PageStorageKey(sections[current].$1),
                    padding: padding,
                    children: [
                      for (final child in [
                        ?error,
                        ...cards(sections[current].$3),
                      ])
                        Align(
                          alignment: Alignment.topLeft,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 720),
                            child: child,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    ),
  );
}

class AppearanceSettings extends StatelessWidget {
  const AppearanceSettings({super.key, this.russian = true, this.depth = true});
  final bool russian;

  /// Глубина панелей и системный цвет: только на компьютере.
  final bool depth;

  @override
  Widget build(BuildContext context) {
    final appearance = WaloneGlassHost.maybeOf(context);
    if (appearance == null) return const SizedBox.shrink();
    final highContrast =
        appearance.increaseContrast || MediaQuery.highContrastOf(context);
    final enabled =
        !highContrast &&
        appearance.ready &&
        !appearance.followsSystem &&
        !appearance.reduceTransparency;
    final value = highContrast ? 0.0 : appearance.transparency(context);
    Widget group({required Widget child}) =>
        depth ? child : SectionCard(child: child);
    return group(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            russian ? 'Тема приложения' : 'App theme',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: GlassPanel(
              radius: WaloneDesign.controlRadius,
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: SizedBox(
                  width: double.infinity,
                  height:
                      MediaQuery.textScalerOf(context).scale(14) * 1.5 + 104,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      const modes = [
                        ThemeMode.system,
                        ThemeMode.light,
                        ThemeMode.dark,
                      ];
                      final labels = russian
                          ? const ['Системная', 'Светлая', 'Тёмная']
                          : const ['System', 'Light', 'Dark'];
                      final width = constraints.maxWidth / modes.length;
                      return Stack(
                        children: [
                          AnimatedPositioned(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : WaloneDesign.motion,
                            curve: Curves.easeOutCubic,
                            left: modes.indexOf(appearance.themeMode) * width,
                            top: 0,
                            bottom: 0,
                            width: width,
                            child: const IgnorePointer(
                              child: GlassPanel(
                                key: ValueKey('theme-selection-bubble'),
                                radius: WaloneDesign.controlRadius,
                                child: SizedBox.expand(),
                              ),
                            ),
                          ),
                          Row(
                            children: [
                              for (var index = 0; index < modes.length; index++)
                                Expanded(
                                  child: Semantics(
                                    selected:
                                        appearance.themeMode == modes[index],
                                    child: TextButton(
                                      style: TextButton.styleFrom(
                                        minimumSize: const Size(
                                          0,
                                          double.infinity,
                                        ),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                        ),
                                        foregroundColor:
                                            appearance.themeMode == modes[index]
                                            ? Theme.of(context)
                                                  .colorScheme
                                                  .primary
                                            : Theme.of(context)
                                                  .colorScheme
                                                  .onSurface,
                                      ),
                                      onPressed: appearance.ready
                                          ? () => appearance.setThemeMode(
                                              modes[index],
                                            )
                                          : null,
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          _ThemePreview(
                                            modes[index],
                                            selected:
                                                appearance.themeMode ==
                                                modes[index],
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            labels[index],
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
          if (depth) const Divider(height: 32) else const SizedBox(height: 20),
          ThemeColors(russian: russian, system: depth),
          if (depth) ...[
            const Divider(height: 32),
            Text(
              'Материал интерфейса',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            const Text(
              'Глубина меняет материал, кромку и тени панелей. В тёмной теме объёмные поверхности светлее.',
            ),
            if (appearance.systemAvailable)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: const Text('Автоматически по материалу macOS'),
                value: appearance.followsSystem,
                onChanged: appearance.ready
                    ? (value) => appearance.followSystem(value!)
                    : null,
              ),
            const SizedBox(height: 12),
            const Text('Глубина интерфейса'),
            GainSlider(
              label: 'Глубина интерфейса',
              value: value,
              live: true,
              onChanged: enabled ? appearance.setTransparency : null,
            ),
            const Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [Text('Плоско'), Text('Объёмно')],
            ),
            const SizedBox(height: 8),
            Text(
              appearance.reduceTransparency
                  ? 'В системе отключена прозрачность. Эффекты объёма отключены; ваше значение сохранено.'
                  : highContrast
                  ? 'В системе включён повышенный контраст. Эффекты объёма отключены; ваше значение сохранено.'
                  : appearance.followsSystem
                  ? 'Управляется macOS'
                  : 'Изменения применяются сразу и сохраняются автоматически.',
            ),
          ],
          if (depth && Platform.isMacOS) ...[
            const Divider(height: 32),
            Text(
              'Плеер в строке меню',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            DesktopSelect<TrayLayout>(
              value: appearance.trayLayout,
              hint: 'Вид плеера',
              items: const {
                TrayLayout.queue: 'Плеер и очередь',
                TrayLayout.mixer: 'Плеер и микшер',
                TrayLayout.compact: 'Компактный',
              },
              onChanged: appearance.ready ? appearance.setTrayLayout : null,
            ),
            const SizedBox(height: 8),
            const Text(
              'Левый клик открывает плеер, правый — обычное меню Walone.',
            ),
          ],
          if (appearance.error != null)
            Text(
              appearance.error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    );
  }
}

/// Окно Walone в миниатюре; у системной темы — обе половины.
class _ThemePreview extends StatelessWidget {
  const _ThemePreview(this.mode, {required this.selected});
  final ThemeMode mode;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final accent = WaloneGlassHost.maybeOf(context)!.accentColor;
    Widget half(Brightness brightness) {
      final theme = WaloneDesign.theme(brightness, accentColor: accent);
      final colors = theme.colorScheme;
      Widget line(double share, Color color) => FractionallySizedBox(
        widthFactor: share,
        child: Container(
          height: 5,
          margin: const EdgeInsets.only(bottom: 5),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      );
      return Expanded(
        child: ColoredBox(
          color: WaloneDesign.workspaceBackground(brightness),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Spacer(),
              Expanded(
                flex: 3,
                child: Container(
                  margin: const EdgeInsets.fromLTRB(0, 5, 5, 5),
                  decoration: BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  padding: const EdgeInsets.all(6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      line(0.6, colors.primary),
                      line(0.9, colors.outlineVariant),
                      line(0.75, colors.outlineVariant),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      height: 72,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(10)),
      foregroundDecoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          width: selected ? 2 : 1,
          color: selected
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.outlineVariant,
        ),
      ),
      child: Row(
        children: [
          if (mode != ThemeMode.dark) half(Brightness.light),
          if (mode != ThemeMode.light) half(Brightness.dark),
        ],
      ),
    );
  }
}

class KeyboardDiagnostics extends StatelessWidget {
  const KeyboardDiagnostics({super.key});
  @override
  Widget build(BuildContext context) =>
      BlocBuilder<KeyboardCubit, KeyboardState>(
        builder: (context, state) {
          final status = state.status;
          return SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Подключение и диагностика',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  status.hasPermission
                      ? 'Разрешение на глобальный ввод выдано'
                      : 'Нет разрешения на глобальный ввод',
                ),
                Text(
                  status.listening
                      ? 'Глобальная клавиатура подключена'
                      : 'Глобальная клавиатура не подключена',
                ),
                if (status.secureInput)
                  const Text(
                    'Защищённый ввод: обработка клавиш временно приостановлена',
                  ),
                Text('Получено нажатий: ${status.receivedKeys}'),
                if (status.error != null) SelectableText(status.error!),
                if (state.error != null) SelectableText(state.error!),
                Wrap(
                  spacing: 8,
                  children: [
                    if (Platform.isMacOS)
                      TextButton(
                        onPressed: state.busy
                            ? null
                            : context.read<KeyboardCubit>().requestPermission,
                        child: const Text('Мониторинг ввода…'),
                      ),
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const KeyboardLicensesDialog(),
                      ),
                      child: const Text('Источники и лицензии звуков'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
}
