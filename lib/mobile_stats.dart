part of 'mobile_workspace.dart';

/// Сегодня крупно, ниже месяц: каждый день — клавиша, темнее значит больше.
class _Stats extends StatefulWidget {
  const _Stats();
  @override
  State<_Stats> createState() => _StatsState();
}

class _StatsState extends State<_Stats> {
  var _metric = DailyGoalMetric.focus;

  /// Сколько месяцев назад.
  int _back = 0;

  String _hours(int ms) {
    final minutes = ms ~/ 60000;
    return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final stats = context.watch<StatisticsCubit>().state;
    final preferences = stats.preferences;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final focus = _metric == DailyGoalMetric.focus;
    final goal = focus
        ? preferences?.focusGoalMinutes ?? 60
        : preferences?.goalMinutes ?? 30;
    // У каждого дня своя цель: новая не перекрашивает прошлое.
    double share(String key) {
      final day = stats.daysByKey[key];
      final minutes = focus ? day?.focusGoalMinutes : day?.goalMinutes;
      return _metric.progressMs(day) / ((minutes ?? goal) * 60000);
    }

    final today = _metric.progressMs(stats.daysByKey[dayKey(stats.now)]);
    final streak = currentActivityStreak(stats.now, (key) => share(key) >= 1);
    final month = DateTime(stats.now.year, stats.now.month - _back);
    final count = DateTime(month.year, month.month + 1, 0).day;
    final local = MaterialLocalizations.of(context);
    int spent(int day) => _metric.progressMs(
      stats.daysByKey[dayKey(DateTime(month.year, month.month, day))],
    );
    var total = 0;
    for (var day = 1; day <= count; day++) {
      total += spent(day);
    }
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      children: [
        _Header(title: context.text('Статистика', 'Stats')),
        const SizedBox(height: 8),
        SegmentedButton<DailyGoalMetric>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: DailyGoalMetric.focus,
              label: Text(context.text('Фокус', 'Focus')),
            ),
            ButtonSegment(
              value: DailyGoalMetric.listening,
              label: Text(context.text('Музыка', 'Listening')),
            ),
          ],
          selected: {_metric},
          onSelectionChanged: (v) => setState(() => _metric = v.single),
        ),
        const SizedBox(height: 20),
        InkWell(
          borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
          onTap: preferences == null
              ? null
              : () => _editGoal(context, goal, focus: focus),
          child: Row(
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _hours(today),
                    style: const TextStyle(
                      fontFamily: WaloneDesign.digits,
                      fontSize: 60,
                      height: 1.15,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                context.text(
                  'сегодня\nиз ${_hours(goal * 60000)}',
                  'today\nof ${_hours(goal * 60000)}',
                ),
                style: muted,
              ),
              const SizedBox(width: 8),
              Icon(
                Icons.edit_outlined,
                size: 18,
                color: colors.onSurfaceVariant,
                semanticLabel: context.text('Изменить цель', 'Edit goal'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            minHeight: 8,
            value: (today / (goal * 60000)).clamp(0, 1),
            color: colors.onSurface,
            backgroundColor: colors.surfaceContainerHigh,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          context.text('Дней подряд с целью: $streak', 'Goal streak: $streak'),
          style: muted,
        ),
        if (stats.error case final error?) Text(error),
        const SizedBox(height: 16),
        WeekBars(metric: _metric, goalMinutes: goal, russian: context.russian),
        const SizedBox(height: 20),
        PeriodPicker(russian: context.russian),
        const SizedBox(height: 12),
        PeriodStatistics(russian: context.russian),
        TopPlaylists(russian: context.russian),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: Text(
                local.formatMonthYear(month),
                style: theme.textTheme.titleMedium,
              ),
            ),
            Text(_hours(total), style: muted),
            IconButton(
              tooltip: context.text('Прошлый месяц', 'Previous month'),
              onPressed: () => setState(() => _back++),
              icon: const Icon(Icons.chevron_left),
            ),
            IconButton(
              tooltip: context.text('Следующий месяц', 'Next month'),
              onPressed: _back == 0 ? null : () => setState(() => _back--),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, box) {
            const gap = 6.0;
            // На планшете календарь не растягивается во весь экран.
            final width = min(box.maxWidth, 480.0);
            final size = (width - gap * 6) / 7 - 0.01;
            final first = local.firstDayOfWeekIndex;
            return Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: width,
                child: Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (var i = 0; i < 7; i++)
                      SizedBox(
                        width: size,
                        child: Text(
                          local.narrowWeekdays[(first + i) % 7],
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    for (var i = 0; i < (month.weekday - first) % 7; i++)
                      SizedBox.square(dimension: size),
                    for (var day = 1; day <= count; day++)
                      _DayKey(
                        day: day,
                        size: size,
                        share: share(
                          dayKey(DateTime(month.year, month.month, day)),
                        ),
                        future: _back == 0 && day > stats.now.day,
                        label:
                            '${local.formatMediumDate(DateTime(month.year, month.month, day))}, '
                            '${_hours(spent(day))}',
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _DayKey extends StatelessWidget {
  const _DayKey({
    required this.day,
    required this.size,
    required this.share,
    required this.future,
    required this.label,
  });
  final int day;
  final double size;

  /// Доля дневной цели.
  final double share;
  final bool future;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    // Четыре ступени вместо плавного перехода: их видно с одного взгляда.
    final level = share <= 0
        ? 0.07
        : share < 0.5
        ? 0.24
        : share < 1
        ? 0.5
        : 0.88;
    final face = Color.alphaBlend(
      colors.onSurface.withValues(alpha: level),
      Theme.of(context).scaffoldBackgroundColor,
    );
    return Tooltip(
      message: label,
      triggerMode: TooltipTriggerMode.tap,
      child: Semantics(
        label: label,
        child: ExcludeSemantics(
          child: Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: future ? null : face,
              borderRadius: BorderRadius.circular(8),
              border: future ? Border.all(color: colors.outlineVariant) : null,
              boxShadow: future
                  ? null
                  : [
                      BoxShadow(
                        color: Color.lerp(face, Colors.black, 0.22)!,
                        offset: const Offset(0, 2),
                      ),
                    ],
            ),
            child: Text(
              '$day',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontSize: 13,
                color: future
                    ? colors.onSurfaceVariant
                    : level >= 0.5
                    ? colors.surface
                    : colors.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _editGoal(
  BuildContext context,
  int goal, {
  required bool focus,
}) async {
  final stats = context.read<StatisticsCubit>();
  final form = GlobalKey<FormState>();
  var minutes = goal;
  final value = await showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(
        focus
            ? context.text('Дневная цель концентрации', 'Daily focus goal')
            : context.text('Дневная цель музыки', 'Daily listening goal'),
      ),
      content: Form(
        key: form,
        child: TextFormField(
          initialValue: '$goal',
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: context.text('Минуты', 'Minutes'),
          ),
          validator: (text) {
            minutes = int.tryParse(text?.trim() ?? '') ?? 0;
            return minutes >= 1 && minutes <= 1440
                ? null
                : context.text('От 1 до 1440 минут', 'Enter 1 to 1440 minutes');
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(context.text('Отмена', 'Cancel')),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) Navigator.pop(ctx, minutes);
          },
          child: Text(context.text('Сохранить', 'Save')),
        ),
      ],
    ),
  );
  if (value != null && !stats.isClosed) {
    await (focus
        ? stats.configure(focusGoalMinutes: value)
        : stats.configure(goalMinutes: value));
    if (context.mounted && stats.state.error != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(stats.state.error!)));
    }
  }
}
