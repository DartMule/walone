import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../keyboard/presentation/keyboard_page.dart';
import '../domain/atmosphere.dart';
import 'atmosphere_cubit.dart';
import 'sound_scene.dart';

class AtmospherePage extends StatelessWidget {
  const AtmospherePage({super.key});

  Future<void> _save(BuildContext context) async {
    final cubit = context.read<AtmosphereCubit>();
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const NameDialog(title: 'Сохранить набор'),
    );
    if (name != null) await cubit.savePreset(name);
  }

  Future<void> _manage(
    BuildContext context,
    String action,
    AtmospherePreset preset,
  ) async {
    final cubit = context.read<AtmosphereCubit>();
    if (action == 'rename') {
      final name = await showDialog<String>(
        context: context,
        builder: (_) =>
            NameDialog(title: 'Переименовать набор', initial: preset.name),
      );
      if (name != null) await cubit.savePreset(name, id: preset.id);
    } else {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (_) => ConfirmDialog(
          title: 'Удалить «${preset.name}»?',
          message: 'Текущий микс останется доступен.',
        ),
      );
      if (confirmed == true) await cubit.deletePreset(preset.id);
    }
  }

  @override
  Widget build(BuildContext context) =>
      BlocBuilder<AtmosphereCubit, AtmosphereState>(
        builder: (context, state) {
          final theme = Theme.of(context);
          final muted = theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          );
          final chosen = state.mix.layers.values.where((l) => l.enabled).length;
          return Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(title: const Text('Атмосфера')),
            body: ListView(
              padding: EdgeInsets.fromLTRB(
                WaloneDesign.pagePadding,
                0,
                WaloneDesign.pagePadding,
                WaloneDesign.pagePadding + MediaQuery.paddingOf(context).bottom,
              ),
              children: [
                AtmosphereBar(onSave: () => _save(context)),
                if (state.presets.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text('Мои наборы', style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 16,
                    runSpacing: 16,
                    children: [
                      for (final preset in state.presets)
                        _PresetTile(
                          preset: preset,
                          selected: state.selectedID == preset.id,
                          modified: state.modified,
                          onManage: (action) =>
                              _manage(context, action, preset),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Звуки окружения', style: theme.textTheme.titleMedium),
                    Text(
                      chosen == 0
                          ? 'Нажмите на звук, чтобы включить его'
                          : state.paused
                          ? 'Выбрано: $chosen, все звуки на паузе'
                          : state.running
                          ? 'Звучит: $chosen'
                          : 'Выбрано: $chosen, фон выключен',
                      style: muted,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, box) {
                    const gap = 16.0;
                    final columns = max(
                      2,
                      ((box.maxWidth + gap) / (144 + gap)).floor(),
                    );
                    final width =
                        (box.maxWidth - gap * (columns - 1)) / columns;
                    return Wrap(
                      spacing: gap,
                      runSpacing: gap,
                      children: [
                        for (final MapEntry(key: id, value: title)
                            in ambientTitles.entries)
                          AmbientLayerCard(
                            id: id,
                            title: title,
                            // Округление ширины не должно переносить последнюю.
                            size: width - 0.01,
                            layer: state.mix.layers[id] ?? const SoundLayer(),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Звуки работают без интернета. Набор запоминает и клавиатуру с её громкостью.',
                      style: muted,
                    ),
                    TextButton(
                      onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => const KeyboardLicensesDialog(),
                      ),
                      child: const Text('Источники звуков'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
}

/// Что звучит, пауза, громкость и сохранение: одна полоса на компьютере и
/// телефоне, в цвете самого громкого звука.
class AtmosphereBar extends StatelessWidget {
  const AtmosphereBar({super.key, required this.onSave, this.russian = true});
  final VoidCallback onSave;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final cubit = context.watch<AtmosphereCubit>();
    final state = cubit.state;
    final theme = Theme.of(context);
    String t(String ru, String en) => russian ? ru : en;
    final titles = russian ? ambientTitles : ambientTitlesEn;
    final on = [
      for (final id in titles.keys)
        if (state.mix.layers[id] case final layer? when layer.enabled)
          (id, layer.volume),
    ];
    final scene = on.isEmpty
        ? null
        : on.reduce((a, b) => b.$2 > a.$2 ? b : a).$1;
    final ink = scene == null
        ? theme.colorScheme.onSurface
        : ScenePanorama.ink(scene);
    final sounding = state.running && !state.paused && on.isNotEmpty;
    final preset = state.selected;
    final changed = preset != null && state.modified;
    final button = TextButton.styleFrom(
      foregroundColor: ink,
      backgroundColor: ink.withValues(alpha: 0.14),
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 14),
    );
    final name = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          on.isEmpty
              ? t('Тишина', 'Silence')
              : state.paused
              ? t('На паузе', 'Paused')
              : !sounding
              ? t('Фон выключен', 'Ambience is off')
              : preset != null && !changed
              ? preset.name
              : t('Свой микс', 'Your mix'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(color: ink),
        ),
        Text(
          on.isEmpty
              ? t('Выберите звук или набор', 'Choose a sound or a preset')
              : [for (final (id, _) in on) titles[id]!].join(', '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: ink),
        ),
      ],
    );
    final volume = Row(
      children: [
        Icon(Icons.volume_up_rounded, size: 18, color: ink),
        const SizedBox(width: 8),
        Expanded(
          child: GainSlider(
            value: state.backgroundVolume,
            label: t('Громкость атмосферы', 'Ambience volume'),
            compact: true,
            showValue: false,
            onChanged: cubit.setBackgroundVolume,
          ),
        ),
      ],
    );
    final actions = [
      if (changed)
        TextButton(
          style: button,
          onPressed: () =>
              cubit.savePreset(preset.name, id: preset.id, update: true),
          child: Text(
            t('Обновить «${preset.name}»', 'Update “${preset.name}”'),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      if (on.isNotEmpty && (preset == null || changed))
        TextButton(
          style: button,
          onPressed: onSave,
          child: Text(t('Сохранить набор', 'Save preset')),
        ),
      if (state.canUndo)
        TextButton(
          style: TextButton.styleFrom(foregroundColor: ink),
          onPressed: cubit.undo,
          child: Text(t('Вернуть прежний микс', 'Restore the previous mix')),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 300),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: scene == null
                ? theme.colorScheme.surfaceContainerHigh
                : ScenePanorama.sky(scene),
            borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
          ),
          child: SliderTheme(
            data: theme.sliderTheme.copyWith(
              activeTrackColor: ink,
              thumbColor: ink,
              inactiveTrackColor: ink.withValues(alpha: 0.25),
            ),
            child: LayoutBuilder(
              builder: (context, box) {
                final wide = box.maxWidth >= 520;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        PlayKey(
                          size: 48,
                          playing: sounding,
                          tooltip: sounding
                              ? t('Выключить фон', 'Stop ambience')
                              : t('Включить фон', 'Play ambience'),
                          onPressed: on.isEmpty
                              ? null
                              : state.paused
                              ? cubit.resume
                              : cubit.toggleBackground,
                        ),
                        const SizedBox(width: 14),
                        Expanded(child: name),
                        if (wide) ...[
                          const SizedBox(width: 16),
                          Expanded(child: volume),
                        ],
                      ],
                    ),
                    if (!wide) ...[const SizedBox(height: 8), volume],
                    if (actions.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(spacing: 8, runSpacing: 8, children: actions),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
        if (state.error case final error?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SelectableText(
              error,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
  }
}

class _PresetTile extends StatelessWidget {
  const _PresetTile({
    required this.preset,
    required this.selected,
    required this.modified,
    required this.onManage,
  });
  final AtmospherePreset preset;
  final bool selected;
  final bool modified;
  final ValueChanged<String> onManage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: 128,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Pressable(
            label: preset.name,
            on: selected,
            onTap: () =>
                context.read<AtmosphereCubit>().selectPreset(preset.id),
            child: MixCover(mix: preset.mix, size: 128),
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  preset.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: selected ? theme.colorScheme.primary : null,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Действия с набором «${preset.name}»',
                icon: const Icon(Icons.more_horiz_rounded, size: 16),
                padding: EdgeInsets.zero,
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(28),
                  maximumSize: const Size.square(28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onSelected: onManage,
                itemBuilder: (_) => [
                  DesktopMenuItem(
                    value: 'rename',
                    label: 'Переименовать',
                    icon: Icons.edit_outlined,
                  ),
                  DesktopMenuItem(
                    value: 'delete',
                    label: 'Удалить набор',
                    icon: Icons.delete_outline_rounded,
                    destructive: true,
                  ),
                ],
              ),
            ],
          ),
          if (selected && modified)
            Text(
              'Изменён',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

/// Звук: сцена включает и выключает его, ползунок есть у включённого.
class AmbientLayerCard extends StatelessWidget {
  const AmbientLayerCard({
    super.key,
    required this.id,
    required this.title,
    required this.size,
    required this.layer,
  });
  final String id;
  final String title;
  final double size;
  final SoundLayer layer;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<AtmosphereCubit>();
    final theme = Theme.of(context);
    return SizedBox(
      width: size,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Pressable(
            label: title,
            on: layer.enabled,
            onTap: () => cubit.setLayer(
              id,
              enabled: !layer.enabled,
              start: !layer.enabled,
            ),
            child: SoundScene(
              id: id,
              size: size,
              volume: layer.volume,
              lit: layer.enabled,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: layer.enabled ? null : theme.colorScheme.onSurfaceVariant,
            ),
          ),
          // Место под ползунок есть всегда, чтобы сетка не прыгала.
          SizedBox(
            height: 32,
            child: layer.enabled
                ? GainSlider(
                    value: layer.volume,
                    label: title,
                    compact: true,
                    showValue: false,
                    onChanged: (value) => cubit.setLayer(id, volume: value),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// Картинка-переключатель с акцентной рамкой включённого состояния.
class _Pressable extends StatelessWidget {
  const _Pressable({
    required this.label,
    required this.on,
    required this.onTap,
    required this.child,
  });
  final String label;
  final bool on;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(WaloneDesign.cardRadius);
    return Semantics(
      button: true,
      toggled: on,
      label: label,
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          children: [
            child,
            Positioned.fill(
              child: Material(
                type: MaterialType.transparency,
                shape: RoundedRectangleBorder(
                  borderRadius: radius,
                  side: on
                      ? BorderSide(
                          color: Theme.of(context).colorScheme.primary,
                          width: 2,
                        )
                      : BorderSide.none,
                ),
                child: InkWell(onTap: onTap, borderRadius: radius),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
