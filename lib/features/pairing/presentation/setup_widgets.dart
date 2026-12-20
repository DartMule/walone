import 'package:flutter/material.dart';

import '../../../core/design_system.dart';

ButtonStyle setupButtonStyle(BuildContext context) => FilledButton.styleFrom(
  minimumSize: const Size(0, 50),
  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  shape: RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(WaloneDesign.cardRadius),
  ),
  textStyle: Theme.of(context).textTheme.titleMedium,
  visualDensity: VisualDensity.standard,
);

class SetupHeader extends StatelessWidget {
  const SetupHeader({
    super.key,
    required this.title,
    required this.icon,
    this.step,
  });
  final int? step;
  final String title;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        children: [
          if (step case final current?) ...[
            Row(
              spacing: 6,
              children: [
                for (var i = 1; i <= 3; i++)
                  Expanded(
                    child: Container(
                      height: 4,
                      decoration: BoxDecoration(
                        color: i <= current
                            ? colors.primary
                            : colors.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 24),
          ],
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, size: 25, color: colors.primary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.titleLarge),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class SetupNote extends StatelessWidget {
  const SetupNote(
    this.text, {
    super.key,
    required this.icon,
    this.error = false,
  });
  final String text;
  final IconData icon;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            icon,
            color: error ? colors.error : colors.primary,
            size: 19,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: error ? colors.error : colors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class SetupPanel extends StatelessWidget {
  const SetupPanel({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surface,
    borderRadius: BorderRadius.circular(WaloneDesign.playerRadius),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: const EdgeInsets.all(WaloneDesign.cardPadding),
      child: child,
    ),
  );
}
