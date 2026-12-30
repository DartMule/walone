import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/widgets.dart';
import '../../atmosphere/domain/atmosphere.dart';
import '../../atmosphere/presentation/atmosphere_cubit.dart';
import '../../atmosphere/presentation/sound_scene.dart';
import 'timer_cubit.dart';
import 'timer_readout.dart';

/// «Фокус»: время поверх сцены из «Атмосферы». Она в цвете, пока звучит фон
/// или идёт таймер; в тишине остаётся контур.
class TimerPage extends StatefulWidget {
  const TimerPage({super.key, this.russian = true, this.header});
  final bool russian;

  /// Заголовок телефона: стоит на сцене и берёт её цвет текста.
  final Widget? header;

  @override
  State<TimerPage> createState() => _TimerPageState();
}

class _TimerPageState extends State<TimerPage> {
  /// Последний включённый здесь звук: его сцена главнее остальных.
  String? _picked;

  /// Раскрыт ли ряд звуков.
  bool _scenes = false;

  /// Открыты счётчики «Своё»; для готовых вариантов они не нужны.
  bool _own = false;

  /// Без включённых звуков рисуется океан: он ничего не воспроизводит.
  String _scene(AtmosphereState? atmosphere) {
    final on = {
      for (final layer in {...?atmosphere?.mix.layers}.entries)
        if (layer.value.enabled) layer.key: layer.value.volume,
    };
    if (on.containsKey(_picked)) return _picked!;
    if (on.isEmpty) return 'ocean';
    return on.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }

  @override
  Widget build(BuildContext context) {
    final atmosphere = context.watch<AtmosphereCubit?>();
    final scene = _scene(atmosphere?.state);
    final layer = atmosphere?.state.mix.layers[scene];
    final volume = layer?.volume ?? 0.5;
    final sounding =
        (layer?.enabled ?? false) &&
        atmosphere!.state.running &&
        !atmosphere.state.paused;
    final still = MediaQuery.disableAnimationsOf(context);
    return BlocBuilder<TimerCubit, TimerState>(
      buildWhen: (previous, next) => _shown(previous) != _shown(next),
      builder: (context, state) {
        final theme = Theme.of(context);
        final lit = sounding || state.current.running;
        final ink = lit
            ? ScenePanorama.ink(scene)
            : theme.colorScheme.onSurface;
        final page = Stack(
          fit: StackFit.expand,
          children: [
            AnimatedSwitcher(
              duration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 600),
              layoutBuilder: (child, previous) =>
                  Stack(fit: StackFit.expand, children: [...previous, ?child]),
              child: ScenePanorama(
                key: ValueKey((scene, lit)),
                id: scene,
                volume: volume,
                lit: lit,
              ),
            ),
            // Подписи и значки берут цвет, читаемый на выбранной сцене.
            Theme(
              data: theme.copyWith(
                textButtonTheme: TextButtonThemeData(
                  style: TextButton.styleFrom(foregroundColor: ink),
                ),
                iconButtonTheme: IconButtonThemeData(
                  style: theme.iconButtonTheme.style?.copyWith(
                    foregroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.disabled)
                          ? ink.withValues(alpha: 0.38)
                          : ink,
                    ),
                    backgroundColor: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? ink.withValues(alpha: 0.14)
                          : null,
                    ),
                  ),
                ),
              ),
              child: DefaultTextStyle.merge(
                style: TextStyle(color: ink),
                child: _content(context, state, atmosphere, scene, ink),
              ),
            ),
          ],
        );
        if (widget.header == null) return page;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: ink.computeLuminance() > 0.5
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: page,
        );
      },
    );
  }

  Widget _content(
    BuildContext context,
    TimerState state,
    AtmosphereCubit? atmosphere,
    String scene,
    Color ink,
  ) {
    final cubit = context.read<TimerCubit>();
    String t(String ru, String en) => widget.russian ? ru : en;
    final phone = widget.header != null;
    final current = state.current;
    final focus = state.mode == TimerMode.pomodoro;
    final configurable =
        focus &&
        !current.running &&
        current.elapsed == Duration.zero &&
        current.phase == 0;
    final top = Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 16,
      runSpacing: 12,
      children: [
        _ModeSwitch(
          mode: state.mode,
          ink: ink,
          russian: widget.russian,
          onChanged: cubit.selectMode,
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (atmosphere != null)
              TextButton.icon(
                style: _soft(ink),
                onPressed: () => setState(() => _scenes = !_scenes),
                icon: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: SoundScene(id: scene, size: 28),
                ),
                label: Text(
                  (widget.russian ? ambientTitles : ambientTitlesEn)[scene]!,
                ),
              ),
            if (!phone && atmosphere != null) const SizedBox(width: 8),
            if (!phone)
              IconButton(
                tooltip: 'Показывать в трее',
                isSelected: state.showInTray,
                onPressed: () => cubit.setShowInTray(!state.showInTray),
                icon: const Icon(Icons.push_pin_outlined, size: 18),
                selectedIcon: const Icon(Icons.push_pin_rounded, size: 18),
              ),
          ],
        ),
      ],
    );
    final note = Text(
      _note(state, t),
      style: TextStyle(fontSize: 14, color: ink.withValues(alpha: 0.86)),
    );
    final key = PlayKey(
      size: 64,
      playing: current.running,
      tooltip: current.running ? t('Пауза', 'Pause') : t('Запустить', 'Start'),
      onPressed: cubit.toggle,
    );
    final resting = current.phase.isOdd;
    final keys = [
      if (!configurable) ...[
        if (focus && !current.finished && current.phase < state.repeats * 2 - 1)
          TextButton.icon(
            style: _soft(ink),
            onPressed: cubit.skip,
            icon: const Icon(Icons.skip_next_rounded, size: 20),
            label: Text(
              resting ? t('К работе', 'To focus') : t('К отдыху', 'To rest'),
            ),
          ),
        if (focus || current.running || current.elapsed > Duration.zero)
          TextButton(
            onPressed: cubit.reset,
            child: Text(t('Закончить', 'Finish')),
          ),
      ],
    ];
    const sets = [(25, 5), (50, 10), (90, 15)];
    final own = _own || !sets.contains((state.workMinutes, state.restMinutes));
    final choices = [
      for (final (work, rest) in sets)
        _Choice(
          label: '$work / $rest',
          semantics: t(
            '$work минут работы, $rest отдыха',
            '$work minutes of focus, $rest of rest',
          ),
          ink: ink,
          selected:
              !own && (work, rest) == (state.workMinutes, state.restMinutes),
          onPressed: () {
            setState(() => _own = false);
            cubit.configure(workMinutes: work, restMinutes: rest);
          },
        ),
      _Choice(
        label: t('Своё', 'Custom'),
        ink: ink,
        selected: own,
        onPressed: () => setState(() => _own = true),
      ),
    ];
    // Числа могут совпасть с готовыми: счётчики остаются, пока их крутят.
    void tune({int? work, int? rest, int? repeats}) {
      setState(() => _own = true);
      cubit.configure(workMinutes: work, restMinutes: rest, repeats: repeats);
    }

    final steps = [
      _Stepper(
        label: t('Работа, мин', 'Focus, min'),
        russian: widget.russian,
        value: state.workMinutes,
        min: 1,
        max: 180,
        onChanged: (v) => tune(work: v),
      ),
      _Stepper(
        label: t('Отдых, мин', 'Rest, min'),
        russian: widget.russian,
        value: state.restMinutes,
        min: 1,
        max: 60,
        onChanged: (v) => tune(rest: v),
      ),
      _Stepper(
        label: t('Повторы', 'Repeats'),
        russian: widget.russian,
        value: state.repeats,
        min: 1,
        max: 12,
        onChanged: (v) => tune(repeats: v),
      ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= 640;
        final side = wide
            ? 48.0
            : phone
            ? 16.0
            : 24.0;
        final width = box.maxWidth - side * 2;
        // На телефоне минуты стоят над секундами: цифры вдвое крупнее.
        final stacked = phone && !wide && box.maxHeight > box.maxWidth;
        final size = stacked
            ? min(width * 0.42, box.maxHeight * 0.165)
            : min(168.0, min(width * 0.24, box.maxHeight * 0.25));
        final time = shortTimerTime(state.time);
        return SingleChildScrollView(
          key: const PageStorageKey('focus'),
          padding: EdgeInsets.fromLTRB(
            side,
            (phone ? 4 : 24) + MediaQuery.paddingOf(context).top,
            side,
            24 + (phone ? 0 : MediaQuery.paddingOf(context).bottom),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ?widget.header,
              if (phone) const SizedBox(height: 8),
              SizedBox(width: width, child: top),
              if (_scenes && atmosphere != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _ScenePicker(
                    atmosphere: atmosphere,
                    ink: ink,
                    russian: widget.russian,
                    onPicked: (id) => setState(() => _picked = id),
                  ),
                ),
              SizedBox(
                height: phone ? 20 : (box.maxHeight * 0.075).clamp(20, 64),
              ),
              Text(
                _title(state, t),
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              Semantics(
                label: '${_title(state, t)}: ${state.time}',
                child: ExcludeSemantics(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Transform.translate(
                      // У шрифта поле слева от цифры: равняем с подписью.
                      offset: Offset(-size * 0.07, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final (i, part)
                              in (stacked ? time.split(':') : [time]).indexed)
                            TimerReadout(
                              key: ValueKey(i),
                              value: part,
                              style: TextStyle(
                                fontFamily: WaloneDesign.digits,
                                fontSize: size,
                                height: 1.05,
                                color: ink,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (focus) ...[
                      _Phases(ink: ink),
                      const SizedBox(height: 10),
                    ],
                    note,
                  ],
                ),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  key,
                  if (configurable)
                    Wrap(spacing: 8, runSpacing: 8, children: choices)
                  else
                    ...keys,
                ],
              ),
              if (configurable && own) ...[
                const SizedBox(height: 16),
                Wrap(spacing: 20, runSpacing: 12, children: steps),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Всё, что видно на экране, кроме полосы этапов: она обновляется чаще.
Object _shown(TimerState s) => (
  s.mode,
  s.time,
  s.label,
  s.current.running,
  s.current.finished,
  s.current.phase,
  s.current.elapsed == Duration.zero,
  s.workMinutes,
  s.restMinutes,
  s.repeats,
  s.showInTray,
);

/// «00:18:42» → «18:42»: часы появляются только когда они есть.
String shortTimerTime(String time) =>
    time.startsWith('00:') ? time.substring(3) : time;

typedef _Text = String Function(String ru, String en);

String _title(TimerState s, _Text t) {
  if (s.mode == TimerMode.stopwatch) {
    return s.stopwatch.running
        ? t('Секундомер идёт', 'Stopwatch running')
        : s.stopwatch.elapsed > Duration.zero
        ? t('На паузе', 'Paused')
        : t('Секундомер', 'Stopwatch');
  }
  final p = s.pomodoro;
  if (p.finished) return t('Готово, можно отдохнуть', 'Done, time to rest');
  if (!p.running && p.elapsed == Duration.zero && p.phase == 0) {
    return t('Готово к работе', 'Ready to focus');
  }
  final round = p.phase ~/ 2 + 1;
  final phase = s.resting
      ? t('Отдых, $round из ${s.repeats}', 'Rest, $round of ${s.repeats}')
      : t('Работа, $round из ${s.repeats}', 'Focus, $round of ${s.repeats}');
  return p.running ? phase : t('На паузе: ', 'Paused: ') + phase.toLowerCase();
}

String _length(int minutes, _Text t) => [
  if (minutes >= 60) '${minutes ~/ 60} ${t('ч', 'h')}',
  if (minutes % 60 > 0) '${minutes % 60} ${t('мин', 'min')}',
].join(' ');

String _note(TimerState s, _Text t) {
  if (s.mode == TimerMode.stopwatch) {
    return t('Считает время, пока не остановите', 'Counts until you stop it');
  }
  final p = s.pomodoro;
  final work = _length(s.workMinutes * s.repeats, t);
  if (p.finished) return t('Отработано $work', 'Focused for $work');
  if (!p.running) {
    final all = _length((s.workMinutes + s.restMinutes) * s.repeats, t);
    return t(
      'Работы $work, вместе с отдыхом $all',
      '$work of focus, $all with rest',
    );
  }
  String at(Duration left) {
    final time = DateTime.now().add(left);
    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
  }

  var left = s.remaining;
  final next = at(left);
  for (var phase = p.phase + 1; phase < s.repeats * 2; phase++) {
    left += Duration(minutes: phase.isOdd ? s.restMinutes : s.workMinutes);
  }
  if (p.phase == s.repeats * 2 - 1) {
    return t('Закончите в $next', 'Done at $next');
  }
  final end = at(left);
  return s.resting
      ? t('Работа в $next, закончите в $end', 'Focus at $next, done at $end')
      : t('Перерыв в $next, закончите в $end', 'Break at $next, done at $end');
}

/// Спокойная кнопка в цвете сцены.
ButtonStyle _soft(Color ink) => TextButton.styleFrom(
  foregroundColor: ink,
  backgroundColor: ink.withValues(alpha: 0.12),
  minimumSize: const Size(44, 44),
  padding: const EdgeInsets.symmetric(horizontal: 12),
);

/// Готовая длина работы и отдыха; выбранная залита цветом текста сцены.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.label,
    required this.ink,
    required this.selected,
    required this.onPressed,
    this.semantics,
  });
  final String label;
  final String? semantics;
  final Color ink;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    selected: selected,
    child: TextButton(
      style: selected
          ? _soft(ink).copyWith(
              backgroundColor: WidgetStatePropertyAll(ink),
              foregroundColor: WidgetStatePropertyAll(
                ink.computeLuminance() > 0.5 ? Colors.black87 : Colors.white,
              ),
            )
          : _soft(ink),
      onPressed: onPressed,
      child: Text(label, semanticsLabel: semantics),
    ),
  );
}

/// Этапы отрезками по их длине: 25 минут работы, 5 отдыха и так далее.
class _Phases extends StatelessWidget {
  const _Phases({required this.ink});
  final Color ink;

  @override
  Widget build(BuildContext context) =>
      BlocSelector<
        TimerCubit,
        TimerState,
        (Duration, int, bool, int, int, int)
      >(
        selector: (s) => (
          s.pomodoro.elapsed,
          s.pomodoro.phase,
          s.pomodoro.finished,
          s.workMinutes,
          s.restMinutes,
          s.repeats,
        ),
        builder: (context, value) {
          final (elapsed, phase, finished, work, rest, repeats) = value;
          return ExcludeSemantics(
            child: Row(
              children: [
                for (var i = 0; i < repeats * 2; i++) ...[
                  if (i > 0) SizedBox(width: repeats > 5 ? 3 : 6),
                  Expanded(
                    flex: i.isEven ? work : rest,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        minHeight: 6,
                        color: ink,
                        backgroundColor: ink.withValues(alpha: 0.2),
                        value: finished || i < phase
                            ? 1
                            : i > phase
                            ? 0
                            : elapsed.inMilliseconds /
                                  Duration(minutes: i.isEven ? work : rest)
                                      .inMilliseconds,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      );
}

class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({
    required this.mode,
    required this.ink,
    required this.russian,
    required this.onChanged,
  });
  final TimerMode mode;
  final bool russian;
  final Color ink;
  final ValueChanged<TimerMode> onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<TimerMode>(
    showSelectedIcon: false,
    style: ButtonStyle(
      foregroundColor: WidgetStatePropertyAll(ink),
      backgroundColor: WidgetStateProperty.resolveWith(
        (states) => ink.withValues(
          alpha: states.contains(WidgetState.selected) ? 0.22 : 0.08,
        ),
      ),
    ),
    segments: [
      ButtonSegment(
        value: TimerMode.pomodoro,
        label: Text(russian ? 'Помодоро' : 'Pomodoro'),
      ),
      ButtonSegment(
        value: TimerMode.stopwatch,
        label: Text(russian ? 'Секундомер' : 'Stopwatch'),
      ),
    ],
    selected: {mode},
    onSelectionChanged: (value) => onChanged(value.single),
  );
}

/// Быстрое включение звуков; рамкой отмечены включённые.
class _ScenePicker extends StatelessWidget {
  const _ScenePicker({
    required this.atmosphere,
    required this.ink,
    required this.russian,
    required this.onPicked,
  });
  final AtmosphereCubit atmosphere;
  final bool russian;
  final Color ink;
  final ValueChanged<String> onPicked;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    key: const PageStorageKey('focus-scenes'),
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final MapEntry(key: id, value: title)
            in (russian ? ambientTitles : ambientTitlesEn).entries)
          _tile(id, title),
      ],
    ),
  );

  Widget _tile(String id, String title) {
    final state = atmosphere.state;
    final chosen = state.mix.layers[id]?.enabled ?? false;
    // Выбор переживает перезапуск, а звук нет: нажатие сначала включает его.
    final on = chosen && state.running && !state.paused;
    return Tooltip(
      message: title,
      child: Semantics(
        label: title,
        button: true,
        toggled: on,
        // Своя поверхность: иначе фокус рисуется под сценой.
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey(('scene', id)),
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              if (!on) onPicked(id);
              atmosphere.setLayer(id, enabled: !on, start: !on);
            },
            child: Container(
              padding: const EdgeInsets.all(2),
              margin: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: on
                      ? ink
                      : chosen
                      ? ink.withValues(alpha: 0.35)
                      : Colors.transparent,
                  width: 2,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: SoundScene(id: id, size: 32),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Stepper extends StatelessWidget {
  const _Stepper({
    required this.label,
    required this.russian,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });
  final String label;
  final bool russian;
  final int value;
  final int min;
  final int max;
  final ValueChanged<int>? onChanged;
  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(label, style: const TextStyle(fontSize: 13)),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '${russian ? 'Уменьшить' : 'Decrease'}: $label',
            onPressed: onChanged != null && value > min
                ? () => onChanged!(value - 1)
                : null,
            icon: const Icon(Icons.remove_rounded, size: 18),
          ),
          SizedBox(
            width: 32,
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              child: Text(
                '$value',
                key: ValueKey(value),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '${russian ? 'Увеличить' : 'Increase'}: $label',
            onPressed: onChanged != null && value < max
                ? () => onChanged!(value + 1)
                : null,
            icon: const Icon(Icons.add_rounded, size: 18),
          ),
        ],
      ),
    ],
  );
}
