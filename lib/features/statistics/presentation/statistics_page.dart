import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../music/domain/music.dart';
import '../../../core/widgets.dart';
import '../../atmosphere/domain/atmosphere.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../atmosphere/presentation/sound_scene.dart';
import '../../music/presentation/music_cubit.dart';
import '../../music/presentation/playlist_shelf.dart';
import '../data/statistics_database.dart';
import '../domain/activity.dart';
import 'statistics_cubit.dart';

String listeningTime(int milliseconds, {bool russian = true}) {
  final (h, m, s) = russian ? ('ч', 'мин', 'с') : ('h', 'min', 's');
  final seconds = milliseconds ~/ 1000;
  if (seconds < 60) return '$seconds $s';
  final minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes $m';
  return '${minutes ~/ 60} $h ${minutes % 60} $m';
}

String _clock(int milliseconds) {
  final minutes = milliseconds ~/ 60000;
  return '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}';
}

/// Четыре ступени вместо плавного перехода: их видно с одного взгляда.
Color _shade(BuildContext context, int level) => Color.alphaBlend(
  Theme.of(context).colorScheme.onSurface
      .withValues(alpha: const [0.07, 0.22, 0.4, 0.62, 0.88][level]),
  Theme.of(context).scaffoldBackgroundColor,
);

/// День выглядит как клавиша: грань и нижняя кромка.
BoxDecoration _keyDecoration(Color face, double radius, {BoxBorder? border}) =>
    BoxDecoration(
      color: face,
      borderRadius: BorderRadius.circular(radius),
      border: border,
      boxShadow: [
        BoxShadow(
          color: Color.lerp(face, Colors.black, 0.2)!,
          offset: const Offset(0, 1.5),
        ),
      ],
    );

String _dateLabel(DateTime date) =>
    '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year}';

class StatisticsPage extends StatelessWidget {
  const StatisticsPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.transparent,
    appBar: AppBar(
      title: const Text('Статистика'),
      actionsPadding: const EdgeInsets.only(right: WaloneDesign.pagePadding),
      actions: [
        IconButton(
          tooltip: 'Настроить статистику',
          icon: const Icon(Icons.tune_rounded),
          onPressed: () {
            final cubit = context.read<StatisticsCubit>();
            if (cubit.state.preferences == null) return;
            showDialog<void>(
              context: context,
              builder: (_) => BlocProvider.value(
                value: cubit,
                child: const _PreferencesDialog(),
              ),
            );
          },
        ),
      ],
    ),
    body: BlocSelector<StatisticsCubit, StatisticsState, (bool, bool, String?)>(
      selector: (s) => (
        s.loading,
        s.preferences != null,
        s.preferences == null ? s.error : null,
      ),
      builder: (context, value) {
        if (value.$1) return const Center(child: CircularProgressIndicator());
        if (value.$2) return const _StatisticsContent();
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(value.$3 ?? 'Статистика недоступна'),
                TextButton(
                  onPressed: context.read<StatisticsCubit>().initialize,
                  child: const Text('Повторить'),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _StatisticsContent extends StatelessWidget {
  const _StatisticsContent();
  static const _musicRanking = _RankingSliver(
    kind: 'music',
    title: 'Плейлисты',
  );
  static const _soundRanking = _RankingSliver(
    kind: 'atmosphere',
    title: 'Атмосфера',
  );
  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return CustomScrollView(
      key: const PageStorageKey('statistics-scroll'),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            WaloneDesign.pagePadding,
            WaloneDesign.cardPadding,
            WaloneDesign.pagePadding,
            WaloneDesign.pagePadding + MediaQuery.paddingOf(context).bottom,
          ),
          sliver: SliverMainAxisGroup(
            slivers: [
              const SliverToBoxAdapter(child: _CollectionNotice()),
              const SliverToBoxAdapter(child: _StatisticsErrors()),
              const SliverToBoxAdapter(child: _TodayStatistics()),
              const SliverToBoxAdapter(child: SizedBox(height: 28)),
              const SliverToBoxAdapter(child: PeriodPicker()),
              const SliverToBoxAdapter(child: SizedBox(height: 14)),
              const SliverToBoxAdapter(child: PeriodStatistics()),
              if (wide)
                const SliverCrossAxisGroup(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.only(right: 16),
                      sliver: _musicRanking,
                    ),
                    SliverPadding(
                      padding: EdgeInsets.only(left: 16),
                      sliver: _soundRanking,
                    ),
                  ],
                )
              else ...const [_musicRanking, _soundRanking],
              const SliverToBoxAdapter(child: SizedBox(height: 28)),
              const SliverToBoxAdapter(child: ActivityCalendar()),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 28),
                  child: Text(
                    'Считаются музыка и атмосфера с ненулевой громкостью, в том числе в фоне; '
                    'звучащие вместе — один раз. Концентрация идёт отдельно, по запущенным таймерам: '
                    'отдых и паузы не входят. Нажатия считаются во всей системе, пока что-то звучит; '
                    'сам текст не сохраняется, защищённые поля недоступны. На macOS нужен «Мониторинг ввода». '
                    'Вся история хранится на этом устройстве.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CollectionNotice extends StatelessWidget {
  const _CollectionNotice();
  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, bool>(
        selector: (s) => s.preferences?.collecting ?? true,
        builder: (context, collecting) => collecting
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SectionCard(
                  child: Row(
                    children: [
                      const Icon(Icons.pause_circle_outline),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          'Сбор статистики выключен. История сохранена.',
                        ),
                      ),
                      TextButton(
                        onPressed: () => context
                            .read<StatisticsCubit>()
                            .configure(collecting: true),
                        child: const Text('Включить'),
                      ),
                    ],
                  ),
                ),
              ),
      );
}

class _StatisticsErrors extends StatelessWidget {
  const _StatisticsErrors();
  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, (String?, String?)>(
        selector: (s) => (s.error, s.keyboardError),
        builder: (context, errors) => Column(
          children: [
            for (final error in [errors.$1, errors.$2])
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: SelectableText(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
          ],
        ),
      );
}

class _TodayStatistics extends StatelessWidget {
  const _TodayStatistics();
  @override
  Widget build(BuildContext context) =>
      BlocSelector<
        StatisticsCubit,
        StatisticsState,
        (ActivityDay?, DailyGoalMetric, int, int?, ({int current, int best}))
      >(
        selector: (s) => (
          s.daysByKey[dayKey(s.now)],
          s.preferences?.goalMetric ?? DailyGoalMetric.listening,
          s.preferences?.dailyGoalMinutes ?? 30,
          s.preferences?.keyGoal,
          activityStreaks(s.days, s.now),
        ),
        builder: (context, value) {
          final (today, goalMetric, goalMinutes, keyGoal, streak) = value;
          final theme = Theme.of(context);
          final progressMs = goalMetric.progressMs(today);
          final progress = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Сегодня', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _clock(progressMs),
                  style: const TextStyle(
                    fontFamily: WaloneDesign.digits,
                    fontSize: 60,
                    height: 1.15,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              _Goal(
                title: goalMetric.title,
                label: '${listeningTime(progressMs)} / $goalMinutes мин',
                progress: progressMs / (goalMinutes * 60000),
              ),
              if (keyGoal != null) ...[
                const SizedBox(height: 16),
                _Goal(
                  title: 'Нажатия клавиш',
                  label: '${today?.keyPresses ?? 0} / $keyGoal',
                  progress: (today?.keyPresses ?? 0) / keyGoal,
                ),
              ],
              const SizedBox(height: 12),
              Text(
                'Дней подряд с целью: ${streak.current} · лучшая серия: ${streak.best}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          );
          final day = SectionCard(child: progress);
          return LayoutBuilder(
            builder: (context, box) => box.maxWidth < 680
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      day,
                      const SizedBox(height: 14),
                      const WeekBars(),
                    ],
                  )
                : IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 2, child: day),
                        const SizedBox(width: 14),
                        const Expanded(flex: 3, child: WeekBars()),
                      ],
                    ),
                  ),
          );
        },
      );
}

/// Последние семь дней по метрике цели; тёмные столбцы — цель выполнена.
class WeekBars extends StatelessWidget {
  const WeekBars({
    super.key,
    this.metric,
    this.goalMinutes,
    this.russian = true,
  });

  /// По умолчанию — цель из настроек статистики.
  final DailyGoalMetric? metric;
  final int? goalMinutes;
  final bool russian;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<
        StatisticsCubit,
        StatisticsState,
        (List<ActivityDay>, DateTime, DailyGoalMetric, int)
      >(
        selector: (s) => (
          s.days,
          localDay(s.now),
          s.preferences?.goalMetric ?? DailyGoalMetric.listening,
          s.preferences?.dailyGoalMinutes ?? 30,
        ),
        builder: (context, value) {
          final (_, now, chosen, dailyGoal) = value;
          final metric = this.metric ?? chosen;
          final goal = goalMinutes ?? dailyGoal;
          final weekdays = russian
              ? const ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс']
              : const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
          final byKey = context.read<StatisticsCubit>().state.daysByKey;
          final small = Theme.of(context).textTheme.bodySmall;
          final days = [
            for (var back = 6; back >= 0; back--)
              DateTime(now.year, now.month, now.day - back),
          ];
          final spent = [
            for (final day in days) metric.progressMs(byKey[dayKey(day)]),
          ];
          // У каждого дня своя цель: новая не перекрашивает прошлое.
          final goals = [
            for (final day in days)
              (metric == DailyGoalMetric.focus
                      ? byKey[dayKey(day)]?.focusGoalMinutes
                      : byKey[dayKey(day)]?.goalMinutes) ??
                  goal,
          ];
          final top = math.max(goal * 60000, spent.reduce(math.max));
          final bars = Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final (i, ms) in spent.indexed)
                Expanded(
                  child: Semantics(
                    label:
                        '${weekdays[days[i].weekday - 1]}, ${listeningTime(ms, russian: russian)}',
                    child: ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: Column(
                          children: [
                            Text(ms < 60000 ? '' : _clock(ms), style: small),
                            const SizedBox(height: 6),
                            Container(
                              height: math.max(6, 120 * ms / top),
                              decoration: _keyDecoration(
                                _shade(
                                  context,
                                  ms <= 0
                                      ? 0
                                      : ms < goals[i] * 60000
                                      ? 1
                                      : 4,
                                ),
                                6,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              weekdays[days[i].weekday - 1],
                              style: i == 6
                                  ? small?.copyWith(
                                      fontWeight: FontWeight.w700,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface,
                                    )
                                  : small,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
          final title = metric == DailyGoalMetric.focus
              ? (russian ? 'Фокус за неделю' : 'Focus this week')
              : (russian ? 'Прослушивание за неделю' : 'Listening this week');
          return SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: Text(title, style: small)),
                    Text(
                      russian ? 'цель $goal мин' : 'goal $goal min',
                      style: small,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                bars,
              ],
            ),
          );
        },
      );
}

class PeriodPicker extends StatelessWidget {
  const PeriodPicker({super.key, this.russian = true});
  final bool russian;
  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, StatisticsPeriod>(
        selector: (s) => s.period,
        builder: (context, selected) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final period in StatisticsPeriod.values)
                  ChoiceChip(
                    label: Text(
                      russian
                          ? period.title
                          : switch (period) {
                              StatisticsPeriod.week => 'Week',
                              StatisticsPeriod.month => 'Month',
                              StatisticsPeriod.all => 'All time',
                            },
                    ),
                    selected: selected == period,
                    onSelected: (_) =>
                        context.read<StatisticsCubit>().selectPeriod(period),
                  ),
              ],
            ),
          ],
        ),
      );
}

class PeriodStatistics extends StatelessWidget {
  const PeriodStatistics({super.key, this.russian = true});
  final bool russian;
  @override
  Widget build(BuildContext context) =>
      BlocSelector<
        StatisticsCubit,
        StatisticsState,
        (List<ActivityDay>, StatisticsPeriod, String)
      >(
        selector: (s) => (s.days, s.period, dayKey(s.now)),
        builder: (context, value) {
          final (days, period, today) = value;
          final since = period.since(DateTime.parse(today));
          var listening = 0, music = 0, atmosphere = 0, keys = 0;
          var focus = 0, pomodoro = 0, stopwatch = 0;
          for (final day in days) {
            if (day.day.compareTo(today) > 0 ||
                (since != null && day.day.compareTo(since) < 0)) {
              continue;
            }
            listening += day.listeningMs;
            music += day.musicMs;
            atmosphere += day.atmosphereMs;
            keys += day.keyPresses;
            focus += day.focusMs;
            pomodoro += day.pomodoroMs;
            stopwatch += day.stopwatchMs;
          }
          String t(String ru, String en) => russian ? ru : en;
          String time(int ms) => listeningTime(ms, russian: russian);
          final cards = [
            _Metric(
              t('Общее время', 'Total time'),
              time(listening),
              Icons.headphones_rounded,
            ),
            _Metric(
              t('Музыка', 'Music'),
              time(music),
              Icons.music_note_outlined,
            ),
            _Metric(
              t('Атмосфера', 'Ambience'),
              time(atmosphere),
              Icons.waves_rounded,
            ),
            _Metric(
              t('Концентрация', 'Focus'),
              time(focus),
              Icons.psychology_outlined,
            ),
            // На телефоне нажатия не считаются.
            if (keys > 0)
              _Metric(
                t('Нажатия', 'Key presses'),
                '$keys',
                Icons.keyboard_outlined,
              ),
          ];
          return LayoutBuilder(
            builder: (context, box) {
              const gap = 10.0;
              final columns = (box.maxWidth / 180).floor().clamp(
                2,
                cards.length,
              );
              final width =
                  (box.maxWidth - gap * (columns - 1)) / columns - 0.01;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final card in cards)
                        SizedBox(width: width, child: card),
                    ],
                  ),
                  if (focus > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        t(
                          'Концентрация: помидоро ${time(pomodoro)}, секундомер ${time(stopwatch)}',
                          'Focus: pomodoro ${time(pomodoro)}, stopwatch ${time(stopwatch)}',
                        ),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
              );
            },
          );
        },
      );
}

/// Сначала пять первых мест: длинный список не прячет календарь.
class _RankingSliver extends StatefulWidget {
  const _RankingSliver({required this.kind, required this.title});
  final String kind;
  final String title;
  @override
  State<_RankingSliver> createState() => _RankingSliverState();
}

class _RankingSliverState extends State<_RankingSliver> {
  static const _top = 5;
  bool _all = false;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, List<ListeningRank>>(
        selector: (s) => s.rankings,
        builder: (context, ranks) {
          final entries = ranks.where((r) => r.kind == widget.kind).toList();
          return SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.only(top: 20, bottom: 12),
                  child: Text(
                    widget.title,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              if (entries.isEmpty)
                SliverToBoxAdapter(
                  child: Text(
                    'Появится после прослушивания.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              SliverList.builder(
                itemCount: _all
                    ? entries.length
                    : math.min(_top, entries.length),
                itemBuilder: (context, i) => _RankRow(
                  key: ValueKey((widget.kind, entries[i].id)),
                  rank: entries[i],
                  share:
                      entries[i].milliseconds /
                      math.max(1, entries.first.milliseconds),
                ),
              ),
              if (entries.length > _top)
                SliverToBoxAdapter(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setState(() => _all = !_all),
                      child: Text(
                        _all ? 'Свернуть' : 'Показать все (${entries.length})',
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      );
}

class _RankRow extends StatelessWidget {
  const _RankRow({
    super.key,
    required this.rank,
    required this.share,
    this.russian = true,
  });
  final bool russian;
  final ListeningRank rank;

  /// Доля от первого места.
  final double share;

  @override
  Widget build(BuildContext context) {
    final music = context.read<MusicCubit?>();
    final name = !russian && rank.kind == 'music' && rank.id == allMusicID
        ? 'All tracks'
        : rank.name;
    // Рейтинг хранит сочетание звуков: рисуем самый громкий из них.
    final loudest = context
        .read<AtmosphereCubit?>()
        ?.state
        .presets
        .where((preset) => preset.id == rank.id)
        .firstOrNull
        ?.mix
        .layers
        .entries
        .where((layer) => layer.value.enabled)
        .fold<MapEntry<String, SoundLayer>?>(
          null,
          (best, layer) =>
              best == null || layer.value.volume > best.value.volume
              ? layer
              : best,
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        children: [
          if (rank.kind == 'atmosphere')
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SoundScene(id: loudest?.key ?? rank.id, size: 44),
            )
          else if (music != null)
            PlaylistCover(
              covers: music.repository.covers,
              tracks: music.state.library.tracksIn(rank.id),
              size: 44,
            ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Text(
                      listeningTime(rank.milliseconds, russian: russian),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                LinearProgressIndicator(
                  value: share,
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(2),
                  color: _shade(context, 3),
                  backgroundColor: _shade(context, 0),
                  semanticsLabel:
                      '$name, ${listeningTime(rank.milliseconds, russian: russian)}',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Goal extends StatelessWidget {
  const _Goal({
    required this.title,
    required this.label,
    required this.progress,
  });
  final String title;
  final String label;
  final double progress;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 12,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          Text(label),
          if (progress >= 1)
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.check_circle_outline, size: 18),
                SizedBox(width: 6),
                Text('Цель выполнена'),
              ],
            ),
        ],
      ),
      const SizedBox(height: 8),
      LinearProgressIndicator(
        value: progress.clamp(0, 1),
        minHeight: 8,
        borderRadius: BorderRadius.circular(8),
        color: _shade(context, 4),
        backgroundColor: _shade(context, 0),
        semanticsLabel: title,
      ),
    ],
  );
}

class _Metric extends StatelessWidget {
  const _Metric(this.title, this.value, this.icon);
  final String title;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) => SectionCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        const SizedBox(height: 6),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(value, style: Theme.of(context).textTheme.titleLarge),
        ),
      ],
    ),
  );
}

/// Первые места рейтинга для телефона; весь список — на компьютере.
class TopPlaylists extends StatelessWidget {
  const TopPlaylists({super.key, this.russian = true});
  final bool russian;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, List<ListeningRank>>(
        selector: (s) => s.rankings,
        builder: (context, ranks) {
          final top = ranks.where((r) => r.kind == 'music').take(5).toList();
          if (top.isEmpty) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 20, bottom: 12),
                child: Text(
                  russian ? 'Плейлисты' : 'Playlists',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              for (final rank in top)
                _RankRow(
                  key: ValueKey(rank.id),
                  rank: rank,
                  russian: russian,
                  share:
                      rank.milliseconds / math.max(1, top.first.milliseconds),
                ),
            ],
          );
        },
      );
}

class _CalendarSelectionCubit extends Cubit<String?> {
  _CalendarSelectionCubit() : super(null);
  void select(String day) => emit(day);
}

class ActivityCalendar extends StatelessWidget {
  const ActivityCalendar({super.key});
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => _CalendarSelectionCubit(),
    child: const _CalendarBody(),
  );
}

class _CalendarBody extends StatelessWidget {
  const _CalendarBody();
  static const _months = [
    'янв',
    'фев',
    'мар',
    'апр',
    'май',
    'июн',
    'июл',
    'авг',
    'сен',
    'окт',
    'ноя',
    'дек',
  ];
  @override
  Widget build(
    BuildContext context,
  ) => BlocSelector<StatisticsCubit, StatisticsState, DateTime>(
    selector: (s) => localDay(s.now),
    builder: (context, now) {
      final start = DateTime(now.year - 1, now.month, now.day + 1);
      final first = DateTime(
        start.year,
        start.month,
        start.day - start.weekday + 1,
      );
      final weeks = <DateTime>[];
      for (
        var week = first;
        !week.isAfter(now);
        week = DateTime(week.year, week.month, week.day + 7)
      ) {
        weeks.add(week);
      }
      return LayoutBuilder(
        builder: (context, box) {
          // Год занимает всю ширину; в узком окне прокручивается.
          final step = ((box.maxWidth - 28) / weeks.length).clamp(18.0, 24.0);
          final cell = step - 4;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Календарь активности',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              const _CalendarMetricPicker(),
              const SizedBox(height: 12),
              RepaintBoundary(
                child: SingleChildScrollView(
                  key: const PageStorageKey('activity-calendar-scroll'),
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 22, right: 6),
                        child: Column(
                          children: [
                            for (final label in [
                              'Пн',
                              '',
                              'Ср',
                              '',
                              'Пт',
                              '',
                              '',
                            ])
                              SizedBox(
                                height: step,
                                child: Text(
                                  label,
                                  style: const TextStyle(
                                    fontSize: 10,
                                    height: 1.3,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      for (var i = 0; i < weeks.length; i++)
                        SizedBox(
                          width: step,
                          child: Column(
                            children: [
                              SizedBox(
                                height: 22,
                                child: OverflowBox(
                                  alignment: Alignment.centerLeft,
                                  minWidth: 0,
                                  maxWidth: 50,
                                  child: Text(
                                    i == 0 ||
                                            weeks[i].month != weeks[i - 1].month
                                        ? _months[weeks[i].month - 1]
                                        : '',
                                    style: const TextStyle(fontSize: 10),
                                  ),
                                ),
                              ),
                              for (var d = 0; d < 7; d++)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Builder(
                                    builder: (_) {
                                      final date = DateTime(
                                        weeks[i].year,
                                        weeks[i].month,
                                        weeks[i].day + d,
                                      );
                                      return date.isBefore(start) ||
                                              date.isAfter(now)
                                          ? SizedBox.square(dimension: cell)
                                          : _CalendarCell(
                                              date: date,
                                              size: cell,
                                            );
                                    },
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Меньше'),
                  for (var level = 0; level < 5; level++)
                    Container(
                      width: 14,
                      height: 14,
                      decoration: _keyDecoration(_shade(context, level), 4),
                    ),
                  const Text('Больше'),
                ],
              ),
              const SizedBox(height: 8),
              const _CalendarCaption(),
              const SizedBox(height: 16),
              const _CalendarDetails(),
            ],
          );
        },
      );
    },
  );
}

class _CalendarMetricPicker extends StatelessWidget {
  const _CalendarMetricPicker();
  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, CalendarMetric>(
        selector: (s) =>
            s.preferences?.calendarMetric ?? CalendarMetric.listening,
        builder: (context, selected) => Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final metric in CalendarMetric.values)
              ChoiceChip(
                label: Text(metric.title),
                selected: selected == metric,
                onSelected: (_) => context.read<StatisticsCubit>().configure(
                  calendarMetric: metric,
                ),
              ),
          ],
        ),
      );
}

class _CalendarCaption extends StatelessWidget {
  const _CalendarCaption();
  @override
  Widget build(BuildContext context) =>
      BlocSelector<StatisticsCubit, StatisticsState, (CalendarMetric, int?)>(
        selector: (s) => (
          s.preferences?.calendarMetric ?? CalendarMetric.listening,
          s.preferences?.keyGoal,
        ),
        builder: (_, value) => Text(
          value.$1 == CalendarMetric.keys && value.$2 == null
              ? 'Последние 12 месяцев · шкала нажатий: до 1000 в день.'
              : 'Последние 12 месяцев · насыщенность — доля дневной цели.',
        ),
      );
}

class _CalendarCell extends StatelessWidget {
  const _CalendarCell({required this.date, required this.size});
  final DateTime date;
  final double size;
  @override
  Widget build(BuildContext context) =>
      BlocSelector<
        StatisticsCubit,
        StatisticsState,
        (ActivityDay?, CalendarMetric)
      >(
        selector: (s) => (
          s.daysByKey[dayKey(date)],
          s.preferences?.calendarMetric ?? CalendarMetric.listening,
        ),
        builder: (context, value) {
          final (day, metric) = value;
          final amount = switch (metric) {
            CalendarMetric.keys => day?.keyPresses ?? 0,
            CalendarMetric.listening => day?.listeningMs ?? 0,
            CalendarMetric.focus => day?.focusMs ?? 0,
          };
          final target = switch (metric) {
            CalendarMetric.keys => day?.keyGoal ?? 1000,
            CalendarMetric.listening => (day?.goalMinutes ?? 30) * 60000,
            CalendarMetric.focus => (day?.focusGoalMinutes ?? 60) * 60000,
          };
          final level = amount <= 0
              ? 0
              : (amount / target * 4).ceil().clamp(1, 4);
          final label =
              '${_dateLabel(date)}: ${listeningTime(day?.listeningMs ?? 0)}, '
              '${day?.keyPresses ?? 0} нажатий, концентрация ${listeningTime(day?.focusMs ?? 0)}';
          return Tooltip(
            message: label,
            child: BlocSelector<_CalendarSelectionCubit, String?, bool>(
              selector: (selected) =>
                  (selected ??
                      dayKey(context.read<StatisticsCubit>().state.now)) ==
                  dayKey(date),
              builder: (context, selected) => Semantics(
                label: label,
                button: true,
                selected: selected,
                child: InkWell(
                  onTap: () => context.read<_CalendarSelectionCubit>().select(
                    dayKey(date),
                  ),
                  borderRadius: BorderRadius.circular(3),
                  child: Container(
                    width: size,
                    height: size,
                    decoration: _keyDecoration(
                      _shade(context, level),
                      4,
                      border: selected
                          ? Border.all(
                              color: Theme.of(context).colorScheme.outline,
                              width: 2,
                            )
                          : null,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
}

class _CalendarDetails extends StatelessWidget {
  const _CalendarDetails();
  @override
  Widget build(
    BuildContext context,
  ) => BlocBuilder<_CalendarSelectionCubit, String?>(
    builder: (context, selected) =>
        BlocSelector<StatisticsCubit, StatisticsState, (String, ActivityDay?)>(
          selector: (s) {
            final key = selected ?? dayKey(s.now);
            return (key, s.daysByKey[key]);
          },
          builder: (context, value) {
            final (key, detail) = value;
            final completed = detail?.goalCompleted ?? false;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _dateLabel(DateTime.parse(key)),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 20,
                  runSpacing: 8,
                  children: [
                    Text('Всего: ${listeningTime(detail?.listeningMs ?? 0)}'),
                    Text('Музыка: ${listeningTime(detail?.musicMs ?? 0)}'),
                    Text(
                      'Атмосфера: ${listeningTime(detail?.atmosphereMs ?? 0)}',
                    ),
                    Text('Нажатия: ${detail?.keyPresses ?? 0}'),
                    Text(
                      'Концентрация: ${listeningTime(detail?.focusMs ?? 0)}',
                    ),
                    Text('Помидоро: ${listeningTime(detail?.pomodoroMs ?? 0)}'),
                    Text(
                      'Секундомер: ${listeningTime(detail?.stopwatchMs ?? 0)}',
                    ),
                    if (detail != null)
                      Text(
                        'Цель: ${detail.goalMetric.title} · ${detail.dailyGoalMinutes} мин',
                      ),
                    Text(
                      detail == null
                          ? 'Нет записанной активности'
                          : completed
                          ? 'Цель выполнена'
                          : 'Цель по времени не выполнена',
                    ),
                  ],
                ),
                if (detail == null)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text(
                      'Включите музыку, атмосферу или таймер — здесь появится ваша история.',
                    ),
                  ),
              ],
            );
          },
        ),
  );
}

class _PreferencesDialog extends StatefulWidget {
  const _PreferencesDialog();
  @override
  State<_PreferencesDialog> createState() => _PreferencesDialogState();
}

class _PreferencesDialogState extends State<_PreferencesDialog> {
  final _form = GlobalKey<FormState>();
  late final _minutes = TextEditingController(
    text: '${context.read<StatisticsCubit>().state.preferences!.goalMinutes}',
  );
  late final _focusMinutes = TextEditingController(
    text:
        '${context.read<StatisticsCubit>().state.preferences!.focusGoalMinutes}',
  );
  late DailyGoalMetric _goalMetric = context
      .read<StatisticsCubit>()
      .state
      .preferences!
      .goalMetric;
  late final _keys = TextEditingController(
    text:
        '${context.read<StatisticsCubit>().state.preferences!.keyGoal ?? 1000}',
  );
  late bool _collecting = context
      .read<StatisticsCubit>()
      .state
      .preferences!
      .collecting;
  late bool _keyGoal =
      context.read<StatisticsCubit>().state.preferences!.keyGoal != null;
  bool _saving = false;

  @override
  void dispose() {
    _minutes.dispose();
    _focusMinutes.dispose();
    _keys.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WaloneDialog(
    title: const Text('Настроить статистику'),
    content: SizedBox(
      width: 420,
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Собирать статистику'),
              value: _collecting,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _collecting = value),
            ),
            const SizedBox(height: 12),
            DesktopSelect<DailyGoalMetric>(
              key: const ValueKey('statistics-goal-metric'),
              value: _goalMetric,
              label: 'Цель и серия дней',
              hint: 'Выберите метрику цели',
              items: const {
                DailyGoalMetric.listening: 'По прослушиванию',
                DailyGoalMetric.focus: 'По концентрации',
              },
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _goalMetric = value),
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('statistics-listening-goal'),
              controller: _minutes,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Цель по прослушиванию, минут',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              validator: (text) {
                final value = int.tryParse(text ?? '');
                return value == null || value < 1 || value > 1440
                    ? 'От 1 до 1440 минут'
                    : null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              key: const ValueKey('statistics-focus-goal'),
              controller: _focusMinutes,
              enabled: !_saving,
              decoration: const InputDecoration(
                labelText: 'Цель по концентрации, минут',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              validator: (text) {
                final value = int.tryParse(text ?? '');
                return value == null || value < 1 || value > 1440
                    ? 'От 1 до 1440 минут'
                    : null;
              },
            ),
            const SizedBox(height: 12),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('Дополнительная цель по нажатиям'),
              value: _keyGoal,
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _keyGoal = value),
            ),
            if (_keyGoal)
              TextFormField(
                controller: _keys,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Нажатий в день'),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                validator: (text) {
                  final value = int.tryParse(text ?? '');
                  return value == null || value < 1 || value > 1000000
                      ? 'От 1 до 1 000 000'
                      : null;
                },
              ),
            const SizedBox(height: 16),
            const Text(
              'Метрика серии и цели меняются с сегодняшнего дня. Прошлые достижения '
              'сохраняются. Цель по нажатиям остаётся независимой.',
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              icon: const Icon(Icons.delete_outline),
              label: const Text('Очистить историю'),
              onPressed: _saving
                  ? null
                  : () async {
                      final cubit = context.read<StatisticsCubit>();
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (_) => const ConfirmDialog(
                          title: 'Удалить всю статистику?',
                          message:
                              'Календарь, серии и история прослушивания будут удалены '
                              'с этого устройства. Цели и настройки сохранятся.',
                        ),
                      );
                      if (confirmed != true || !mounted) return;
                      setState(() => _saving = true);
                      await cubit.clearHistory();
                      if (!mounted) return;
                      setState(() => _saving = false);
                      if (cubit.state.error == null && context.mounted) {
                        Navigator.pop(context);
                      }
                    },
            ),
            BlocSelector<StatisticsCubit, StatisticsState, String?>(
              selector: (state) => state.error,
              builder: (_, error) =>
                  error == null ? const SizedBox.shrink() : Text(error),
            ),
          ],
        ),
      ),
    ),
    actions: [
      OutlinedButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: _saving
            ? null
            : () async {
                if (!_form.currentState!.validate()) return;
                final cubit = context.read<StatisticsCubit>();
                setState(() => _saving = true);
                await cubit.configure(
                  collecting: _collecting,
                  goalMinutes: int.parse(_minutes.text),
                  focusGoalMinutes: int.parse(_focusMinutes.text),
                  goalMetric: _goalMetric,
                  keyGoal: Value(_keyGoal ? int.parse(_keys.text) : null),
                );
                if (!mounted) return;
                setState(() => _saving = false);
                if (cubit.state.error == null && context.mounted) {
                  Navigator.pop(context);
                }
              },
        child: Text(_saving ? 'Сохранение…' : 'Сохранить'),
      ),
    ],
  );
}
