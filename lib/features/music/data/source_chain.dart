import 'dart:async';
import 'dart:io';

import '../domain/import.dart';
import '../domain/music.dart';
import 'music_process.dart';
import 'online_audio.dart';
import 'soundcloud_audio.dart';
import 'web_library.dart';

/// Перебирает [sources] в порядке из настроек, пока один не отдаст запись.
Future<void> loadFromSources(
  OnlineAudio online,
  MusicTrack track,
  MusicProcess worker,
  Map<AudioSource, Future<void> Function()> sources, {
  required String advice,
}) async {
  // Трек, взятый прямо из сервиса, сначала ищется там же.
  bool own(AudioSource source) =>
      source != AudioSource.youtube && online.ownID(track, source) != null;
  final enabled = online.order.where(
    (s) => sources.containsKey(s) && !online.off.contains(s),
  );
  final reasons = <String>[];
  Object? temporary;
  for (final source in [
    ...enabled.where(own),
    ...enabled.where((s) => !own(s)),
  ]) {
    try {
      await sources[source]!();
      worker.source = source;
      return;
    } on ImportCancelled {
      rethrow;
    } catch (error) {
      worker.check();
      if (error is StorageFailure || error is FileSystemException) {
        throw StorageFailure();
      }
      // Сбой связи или поиска затронет все треки, а не только этот.
      if (error is ImportTemporaryFailure ||
          error is ImportRateLimited ||
          error is TimeoutException) {
        temporary ??= error;
      }
      reasons.add(
        '${source.label} — ${switch (error) {
          LoginRequired() => 'нужен вход',
          YoutubeAccessRequired() => online.browser == null ? 'нужен вход' : 'не принял вход из браузера',
          StateError(:final message) => message.replaceFirst(RegExp(r'\.$'), ''),
          _ => 'запись не загрузилась',
        }}',
      );
    }
  }
  if (temporary != null) throw temporary;
  throw OnlineUnavailable(
    '«${track.title}» не удалось найти. ${reasons.join(', ')}. $advice',
  );
}

/// Сначала сама запись VK, если трек пришёл оттуда, затем похожие.
Future<void> loadFromVk(
  OnlineAudio online,
  MusicTrack track,
  MusicProcess worker, {
  Future<Uri?> Function(String id)? audio,
  required Future<List<Map<String, dynamic>>> Function(String query) search,
  required Future<void> Function(Uri url, double duration) save,
}) async {
  // Зависшая страница VK не должна задерживать остальные источники.
  const wait = Duration(minutes: 1);
  final own = online.ownID(track, AudioSource.vk);
  Object? failure;
  Future<bool> saved(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on ImportCancelled {
      rethrow;
    } catch (error) {
      worker.check();
      failure = error;
      return false;
    }
  }

  if (own != null && audio != null) {
    Uri? url;
    if (await saved(() async {
          url = await audio(own).timeout(wait);
          worker.check();
          if (url != null) await save(url!, track.duration);
        }) &&
        url != null) {
      return;
    }
  }
  final song = {
    'name': track.title,
    'artists': track.artists,
    'duration': track.duration,
  };
  final found = await search(songQuery(song)).timeout(wait);
  worker.check();
  for (final row in ownFirst(own, song, found).take(3)) {
    if (await saved(
      () => save(
        Uri.parse(row['url'] as String),
        (row['duration'] as num).toDouble(),
      ),
    )) {
      return;
    }
  }
  throw failure ?? OnlineUnavailable('записи нет');
}
