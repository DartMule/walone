import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../domain/music.dart';
import 'music_cubit.dart';
import 'wave.dart';

/// «Моя волна»: начинает волну, а играющую ставит на паузу.
class WaveButton extends StatelessWidget {
  const WaveButton({super.key, required this.music, this.russian = true});
  final MusicCubit music;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final wave = music.wave;
    return ListenableBuilder(
      listenable: Listenable.merge([wave.loading, wave.error]),
      builder: (context, _) =>
          BlocSelector<MusicCubit, MusicState, (bool, bool)>(
            bloc: music,
            selector: (s) => (MusicWave.playing(s.library), s.active),
            builder: (context, value) {
              final (mine, active) = value;
              final starting = wave.loading.value && !mine;
              final error = wave.error.value;
              final theme = Theme.of(context);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  FilledButton.tonalIcon(
                    onPressed: starting
                        ? null
                        : !mine
                        ? wave.start
                        : active
                        ? music.pause
                        : music.play,
                    icon: starting
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            mine && active
                                ? Icons.pause_rounded
                                : Icons.waves_rounded,
                            size: 18,
                          ),
                    label: Text(
                      starting
                          ? (russian ? 'Подбираем…' : 'Mixing…')
                          : (russian ? 'Моя волна' : 'My wave'),
                    ),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        russian ? error.$1 : error.$2,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
    );
  }
}

/// Сердечко на месте «Перемешать»: порядок волны и так всегда новый.
class WaveLike extends StatelessWidget {
  const WaveLike({
    super.key,
    required this.music,
    required this.library,
    this.russian = true,
  });
  final MusicCubit music;
  final MusicLibrary library;
  final bool russian;

  @override
  Widget build(BuildContext context) {
    final track = library.queued(library.trackID);
    final liked = library.tracks.any((t) => t.id == track?.id);
    return IconButton(
      tooltip: liked
          ? (russian ? 'Уже в медиатеке' : 'Already in library')
          : (russian
                ? 'Нравится: добавить в медиатеку'
                : 'Like: add to library'),
      isSelected: liked,
      onPressed: liked || track == null ? null : () => music.wave.like(track),
      icon: Icon(liked ? Icons.favorite : Icons.favorite_border),
    );
  }
}
