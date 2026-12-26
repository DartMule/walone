import 'package:flutter/material.dart';

import '../../../core/design_system.dart';
import 'music_cubit.dart';

/// Иконка приложения: волна на клавише движется вместе с музыкой.
class MusicLogo extends StatelessWidget {
  const MusicLogo({super.key, required this.music});
  final MusicCubit music;

  static const _idle = Icon(
    Icons.graphic_eq_rounded,
    color: WaloneDesign.keyInk,
    size: 22,
  );

  @override
  Widget build(BuildContext context) => KeyCap(
    size: 32,
    child: MediaQuery.disableAnimationsOf(context)
        ? _idle
        : RepaintBoundary(
            child: ValueListenableBuilder<List<double>?>(
              valueListenable: music.visualization,
              builder: (context, bars, _) => bars == null
                  ? _idle
                  : ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            for (final level in bars)
                              Container(
                                width: 2.5,
                                height: 3 + 17 * level,
                                decoration: BoxDecoration(
                                  color: WaloneDesign.keyInk,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
  );
}
