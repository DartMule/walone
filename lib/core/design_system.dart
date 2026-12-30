import 'dart:io';
import 'dart:math' show pi, sin;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Общие размеры, цвета и стили Walone. Цвета компонентов — из ColorScheme.
abstract final class WaloneDesign {
  static const space = 4.0;
  static const controlRadius = 8.0;
  static const controlHeight = 36.0;
  static const cardRadius = 12.0;
  static const playerRadius = 16.0;
  static const workspaceRadius = 20.0;

  static Color workspaceBackground(Brightness brightness) =>
      brightness == Brightness.dark
      ? const Color(0xFF171719)
      : const Color(0xFFDCDEE2);

  static const pagePadding = 24.0;
  static const cardPadding = 16.0;
  static const motion = Duration(milliseconds: 200);
  static const blue = Color(0xFF007AFF);

  /// Только цифры и двоеточие.
  static const digits = 'Unbounded';

  /// Цвета клавиши и волны с иконки приложения.
  static const keyFace = Color(0xFFEBE6DA);
  static const keyEdge = Color(0xFFBDB6A6);
  static const keyInk = Color(0xFF3A3330);
  static const defaultAccent = keyFace;
  static const accentColors = {
    'Как иконка': keyFace,
    'Синий': blue,
    'Бирюзовый': Color(0xFF009BA5),
    'Зелёный': Color(0xFF38A45C),
    'Жёлтый': Color(0xFFE3B341),
    'Оранжевый': Color(0xFFE88B35),
    'Красный': Color(0xFFE45858),
    'Розовый': Color(0xFFD85D9D),
    'Фиолетовый': Color(0xFF8B65CC),
  };

  static ThemeData theme(
    Brightness brightness, {
    Color accentColor = defaultAccent,
  }) {
    final dark = brightness == Brightness.dark;
    final warm = accentColor == keyFace;
    // Рядом с кремовым нейтральный серый выглядит синеватым.
    Color neutral(int cool, int cream) => Color(warm ? cream : cool);
    final font = Platform.isMacOS
        ? '.AppleSystemUIFont'
        : Platform.isWindows
        ? 'Segoe UI'
        : null;
    var accents = ColorScheme.fromSeed(
      seedColor: accentColor,
      brightness: brightness,
    );
    if (accentColor == blue) {
      accents = accents.copyWith(
        primary: dark ? const Color(0xFF64B5FF) : const Color(0xFF0066CC),
        onPrimary: dark ? const Color(0xFF001D36) : Colors.white,
        primaryContainer: dark
            ? const Color(0xFF193B5C)
            : const Color(0xFFE4F0FF),
        onPrimaryContainer: dark
            ? const Color(0xFFD3E8FF)
            : const Color(0xFF004080),
      );
    }
    if (warm) {
      accents = accents.copyWith(
        primary: dark ? keyFace : keyInk,
        onPrimary: dark ? keyInk : const Color(0xFFFDFBF5),
        primaryContainer: Color(dark ? 0xFF463F37 : 0xFFE4DDCD),
        onPrimaryContainer: Color(dark ? 0xFFF5EFE2 : 0xFF2C2623),
        secondary: dark ? keyEdge : const Color(0xFF5F564E),
        onSecondary: dark ? keyInk : Colors.white,
        secondaryContainer: Color(dark ? 0xFF463F37 : 0xFFE4DDCD),
        onSecondaryContainer: Color(dark ? 0xFFF5EFE2 : 0xFF2C2623),
      );
    }
    final scheme = accents.copyWith(
      surface: dark ? neutral(0xFF242426, 0xFF262220) : Colors.white,
      surfaceContainerLowest: dark
          ? neutral(0xFF1C1C1E, 0xFF1B1816)
          : Colors.white,
      surfaceContainerLow: dark
          ? neutral(0xFF222224, 0xFF221E1C)
          : neutral(0xFFF5F5F7, 0xFFF4F0E6),
      surfaceContainer: dark
          ? neutral(0xFF2C2C2E, 0xFF2F2A27)
          : neutral(0xFFEEEEF0, 0xFFECE7DB),
      surfaceContainerHigh: dark
          ? neutral(0xFF343436, 0xFF38322E)
          : neutral(0xFFE8E8ED, 0xFFE6E0D2),
      surfaceContainerHighest: dark
          ? neutral(0xFF3A3A3C, 0xFF403934)
          : neutral(0xFFE2E2E7, 0xFFDFD8C9),
      onSurface: dark
          ? neutral(0xFFF2F2F7, 0xFFF4EFE6)
          : neutral(0xFF1D1D1F, 0xFF241F1C),
      onSurfaceVariant: dark
          ? neutral(0xFFAEAEB2, 0xFFC2B9AD)
          : neutral(0xFF636366, 0xFF5F564E),
      outline: dark
          ? neutral(0xFF8E8E93, 0xFF978D81)
          : neutral(0xFF76767B, 0xFF7C7268),
      outlineVariant: dark
          ? neutral(0xFF48484A, 0xFF4E463F)
          : neutral(0xFFD1D1D6, 0xFFD3CBBB),
      error: dark ? const Color(0xFFFF6961) : const Color(0xFFBA1A1A),
      surfaceTint: Colors.transparent,
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(controlRadius),
    );
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: font,
      visualDensity: VisualDensity.compact,
      adaptations: const [_SwitchColors()],
      switchTheme: SwitchThemeData(
        trackColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? scheme.primary : null,
        ),
        thumbColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? scheme.onPrimary : null,
        ),
      ),
    );
    final text = base.textTheme
        .copyWith(
          headlineSmall: const TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.5,
          ),
          titleLarge: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.3,
          ),
          titleMedium: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
          titleSmall: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.4,
          ),
          bodyLarge: const TextStyle(fontSize: 15, height: 1.5),
          bodyMedium: const TextStyle(fontSize: 13, height: 1.5),
          bodySmall: TextStyle(
            fontSize: 12,
            height: 1.4,
            color: scheme.onSurfaceVariant,
          ),
          labelLarge: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
          labelMedium: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: scheme.onSurfaceVariant,
          ),
        )
        .apply(
          fontFamily: font,
          bodyColor: scheme.onSurface,
          displayColor: scheme.onSurface,
        );
    return base.copyWith(
      textTheme: text,
      scaffoldBackgroundColor: dark
          ? neutral(0xFF1C1C1E, 0xFF1B1816)
          : neutral(0xFFF5F5F7, 0xFFF4F0E6),
      cupertinoOverrideTheme: CupertinoThemeData(
        brightness: brightness,
        primaryColor: scheme.primary,
        scaffoldBackgroundColor: scheme.surfaceContainerLow,
        textTheme: CupertinoTextThemeData(primaryColor: scheme.primary),
      ),
      splashFactory: NoSplash.splashFactory,
      highlightColor: Colors.transparent,
      hoverColor: scheme.primary.withValues(alpha: 0.06),
      focusColor: scheme.primary.withValues(alpha: 0.16),
      listTileTheme: ListTileThemeData(
        shape: shape,
        iconColor: scheme.onSurfaceVariant,
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        titleSpacing: pagePadding,
        toolbarHeight: 64,
        titleTextStyle: text.titleLarge,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
      iconTheme: IconThemeData(size: 20, color: scheme.onSurfaceVariant),
      iconButtonTheme: IconButtonThemeData(
        style:
            IconButton.styleFrom(
              shape: shape,
              minimumSize: const Size(controlHeight, controlHeight),
            ).copyWith(
              // Один цвет на все состояния скрыл бы включённые переключатели.
              foregroundColor: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.disabled)
                    ? scheme.onSurface.withValues(alpha: 0.38)
                    : states.contains(WidgetState.selected)
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
              backgroundColor: WidgetStateProperty.resolveWith(
                (states) =>
                    states.contains(WidgetState.selected) &&
                        !states.contains(WidgetState.disabled)
                    ? scheme.primary.withValues(alpha: 0.16)
                    : null,
              ),
            ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          shape: shape,
          minimumSize: const Size(0, controlHeight),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          textStyle: text.labelLarge,
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          shape: shape,
          minimumSize: const Size(0, controlHeight),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          foregroundColor: scheme.onSurface,
          backgroundColor: scheme.surfaceContainerHigh,
          disabledForegroundColor: scheme.onSurface.withValues(alpha: 0.38),
          disabledBackgroundColor: scheme.surfaceContainer,
          textStyle: text.labelLarge,
          side: BorderSide(color: scheme.outlineVariant, width: 0.5),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          shape: shape,
          minimumSize: const Size(0, controlHeight),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          textStyle: text.labelLarge,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(shape),
          side: const WidgetStatePropertyAll(BorderSide.none),
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? (dark ? scheme.primaryContainer : scheme.surface)
                : scheme.surfaceContainer,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? scheme.onSurface.withValues(alpha: 0.38)
                : states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: shape,
        side: BorderSide.none,
        selectedColor: scheme.primaryContainer,
        backgroundColor: scheme.surfaceContainer,
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        constraints: const BoxConstraints(minHeight: controlHeight),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        labelStyle: text.bodySmall,
        hintStyle: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        floatingLabelStyle: WidgetStateTextStyle.resolveWith(
          (states) => text.bodySmall!.copyWith(
            color: states.contains(WidgetState.error)
                ? scheme.error
                : states.contains(WidgetState.focused)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
        prefixIconColor: scheme.onSurfaceVariant,
        suffixIconColor: scheme.onSurfaceVariant,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(color: scheme.outlineVariant, width: 0.5),
        ),
        disabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
        errorStyle: text.bodySmall?.copyWith(color: scheme.error),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        side: BorderSide(color: scheme.outline),
      ),
      dialogTheme: DialogThemeData(
        barrierColor: Colors.black.withValues(alpha: dark ? 0.38 : 0.20),
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(playerRadius),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 10,
        shadowColor: Colors.black.withValues(alpha: dark ? 0.30 : 0.16),
        menuPadding: const EdgeInsets.all(space),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(controlRadius),
          side: BorderSide(color: scheme.outlineVariant, width: 0.5),
        ),
        textStyle: text.bodyMedium,
        position: PopupMenuPosition.under,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        labelTextStyle: WidgetStatePropertyAll(text.bodySmall),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 0.5,
        space: 1,
      ),
    );
  }
}

/// Без этого Switch.adaptive на macOS и iOS остаётся системно-зелёным.
class _SwitchColors extends Adaptation<SwitchThemeData> {
  const _SwitchColors();
  @override
  SwitchThemeData adapt(ThemeData theme, SwitchThemeData defaultValue) =>
      defaultValue;
}

/// Клавиша с иконки приложения.
class KeyCap extends StatelessWidget {
  const KeyCap({super.key, required this.size, required this.child});
  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.27);
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: WaloneDesign.keyEdge,
          borderRadius: radius,
        ),
        child: Padding(
          padding: EdgeInsets.only(bottom: size * 0.08),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: WaloneDesign.keyFace,
              borderRadius: radius,
              // На светлом фоне грань клавиши иначе сливается с ним.
              border: Theme.of(context).brightness == Brightness.light
                  ? Border.all(color: WaloneDesign.keyEdge)
                  : null,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// Главная кнопка плеера: одна и та же на компьютере и телефоне.
class PlayKey extends StatelessWidget {
  const PlayKey({
    super.key,
    required this.size,
    required this.playing,
    required this.tooltip,
    required this.onPressed,
    this.loading = false,
  });
  final double size;
  final bool playing;

  /// Трек ещё загружается: вместо паузы бежит волна с иконки.
  final bool loading;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => KeyCap(
    size: size,
    child: IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: Colors.transparent,
        disabledBackgroundColor: Colors.transparent,
        foregroundColor: WaloneDesign.keyInk,
        disabledForegroundColor: WaloneDesign.keyInk.withValues(alpha: 0.38),
        minimumSize: Size.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(size * 0.27),
        ),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: loading
          ? _LoadingWave(size: size * 0.5)
          : Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: size * 0.55,
            ),
    ),
  );
}

class _LoadingWave extends StatelessWidget {
  const _LoadingWave({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: SizedBox.square(
      dimension: size,
      child: Looping(
        duration: const Duration(milliseconds: 1100),
        builder: (_, phase) => AnimatedBuilder(
          animation: phase,
          builder: (context, _) => Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (var i = 0; i < 5; i++)
                Container(
                  width: size * 0.13,
                  height:
                      size * (0.55 + 0.4 * sin(2 * pi * (phase.value - i / 5))),
                  decoration: BoxDecoration(
                    color: WaloneDesign.keyInk,
                    borderRadius: BorderRadius.circular(size),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Анимация по кругу: стоит, пока не [running] или движение отключено в системе.
class Looping extends StatefulWidget {
  const Looping({
    super.key,
    required this.duration,
    required this.builder,
    this.running = true,
  });
  final Duration duration;
  final bool running;
  final Widget Function(BuildContext context, Animation<double> phase) builder;

  @override
  State<Looping> createState() => _LoopingState();
}

class _LoopingState extends State<Looping> with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: widget.duration,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(Looping old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (!widget.running || MediaQuery.disableAnimationsOf(context)) {
      _phase.stop();
    } else if (!_phase.isAnimating) {
      _phase.repeat();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _phase);
}
