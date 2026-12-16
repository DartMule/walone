import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'core/storage.dart';
import 'features/atmosphere/presentation/atmosphere_cubit.dart';
import 'features/music/presentation/music_cubit.dart';

typedef WidgetItem = ({String key, String name});

class WidgetFavorites extends Cubit<List<String>> {
  WidgetFavorites(this.store, this.music, this.atmosphere) : super(const []);

  static const limit = 4;
  final JsonStore store;
  final MusicCubit music;
  final AtmosphereCubit atmosphere;

  List<WidgetItem> get available => [
    for (final list in music.state.library.playlists)
      if (list.trackIDs.isNotEmpty)
        (key: 'playlist:${list.id}', name: list.name),
    for (final preset in atmosphere.state.presets)
      (key: 'preset:${preset.id}', name: preset.name),
  ];

  List<WidgetItem> get selected {
    if (state.isEmpty) return const [];
    final byKey = {for (final item in available) item.key: item};
    return [for (final key in state) ?byKey[key]];
  }

  Future<void> initialize() async {
    try {
      final keys = (await store.read())?['keys'];
      if (keys is List && !isClosed) {
        emit(keys.whereType<String>().toSet().take(limit).toList());
      }
    } catch (error) {
      debugPrint('Walone favorites: $error');
    }
  }

  Future<void> save(Iterable<String> keys) async {
    final valid = available.map((item) => item.key).toSet();
    final next = keys.toSet().where(valid.contains).toList();
    if (next.length > limit) throw ArgumentError('Too many favorites');
    await store.write({'keys': next});
    if (!isClosed) emit(List.unmodifiable(next));
  }
}
