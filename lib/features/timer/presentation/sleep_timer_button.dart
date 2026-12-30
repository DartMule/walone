import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'sleep_timer_cubit.dart';
import 'timer_cubit.dart';

class SleepTimerButton extends StatelessWidget {
  const SleepTimerButton({super.key, required this.russian});
  final bool russian;

  static Future<void> open(
    BuildContext context,
    SleepTimerCubit timer, {
    required bool russian,
  }) => showDialog<void>(
    context: context,
    builder: (_) => _SleepDialog(timer: timer, russian: russian),
  );

  @override
  Widget build(BuildContext context) {
    final timer = context.watch<SleepTimerCubit?>();
    if (timer == null) return const SizedBox.shrink();
    final title = russian ? 'Таймер сна' : 'Sleep timer';
    void show() => open(context, timer, russian: russian);
    final plan = timer.state;
    if (plan == null) {
      return IconButton(
        tooltip: title,
        onPressed: show,
        icon: const Icon(Icons.bedtime_outlined),
      );
    }
    return Tooltip(
      message: title,
      child: TextButton.icon(
        onPressed: show,
        icon: const Icon(Icons.bedtime),
        label: Text(timerTime(Duration(seconds: plan.seconds))),
      ),
    );
  }
}

class _SleepDialog extends StatefulWidget {
  const _SleepDialog({required this.timer, required this.russian});
  final SleepTimerCubit timer;
  final bool russian;

  @override
  State<_SleepDialog> createState() => _SleepDialogState();
}

class _SleepDialogState extends State<_SleepDialog> {
  late final initial = widget.timer.state;
  static const presets = [15, 30, 45, 60];
  late final original =
      initial?.duration?.inMinutes ?? (initial == null ? 30 : 0);
  late int minutes = original == 0 || presets.contains(original)
      ? original
      : -1;
  late SleepTarget target = initial?.target ?? SleepTarget.both;
  late bool fade = initial?.fade ?? true;
  late int? custom =
      minutes == -1 && original > 0 && !presets.contains(original)
      ? original
      : null;

  String t(String ru, String en) => widget.russian ? ru : en;

  @override
  Widget build(BuildContext context) {
    final value = minutes == -1 ? custom : minutes;
    final valid = minutes == 0
        ? widget.timer.canUseTrack
        : value != null && value > 0;
    return AlertDialog(
      scrollable: true,
      title: Text(t('Таймер сна', 'Sleep timer')),
      content: SizedBox(
        width: 340,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Wrap(
              spacing: 8,
              children: [
                for (final choice in [...presets, -1, 0])
                  ChoiceChip(
                    showCheckmark: false,
                    label: Text(switch (choice) {
                      0 => t('До конца трека', 'End of track'),
                      -1 => t('Своё время', 'Custom'),
                      _ => '$choice ${t("мин", "min")}',
                    }),
                    selected: minutes == choice,
                    onSelected: choice == 0 && !widget.timer.canUseTrack
                        ? null
                        : (_) => setState(() => minutes = choice),
                  ),
              ],
            ),
            if (minutes == -1)
              TextFormField(
                initialValue: custom?.toString(),
                autofocus: true,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(4),
                ],
                decoration: InputDecoration(labelText: t('Минуты', 'Minutes')),
                onChanged: (s) => setState(() => custom = int.tryParse(s)),
              ),
            const SizedBox(height: 16),
            DropdownButtonFormField<SleepTarget>(
              initialValue: target,
              isExpanded: true,
              decoration: InputDecoration(labelText: t('Остановить', 'Stop')),
              items: [
                for (final option in SleepTarget.values)
                  DropdownMenuItem(
                    value: option,
                    child: Text(switch (option) {
                      SleepTarget.both => t(
                        'Музыку и фон',
                        'Music and ambience',
                      ),
                      SleepTarget.music => t('Только музыку', 'Music only'),
                      SleepTarget.atmosphere => t(
                        'Только фон',
                        'Ambience only',
                      ),
                    }),
                  ),
              ],
              onChanged: (v) => setState(() => target = v!),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('Затухание за 30 с', 'Fade out over 30 s')),
              value: fade,
              onChanged: (v) => setState(() => fade = v),
            ),
          ],
        ),
      ),
      actions: [
        if (initial != null)
          TextButton(
            onPressed: () {
              widget.timer.cancel();
              Navigator.pop(context);
            },
            child: Text(t('Отключить', 'Turn off')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('Закрыть', 'Close')),
        ),
        FilledButton(
          onPressed: valid
              ? () {
                  widget.timer.start(
                    duration: value == 0 ? null : Duration(minutes: value!),
                    target: target,
                    fade: fade,
                  );
                  Navigator.pop(context);
                }
              : null,
          child: Text(
            initial == null
                ? t('Запустить', 'Start')
                : t('Перезапустить', 'Restart'),
          ),
        ),
      ],
    );
  }
}
