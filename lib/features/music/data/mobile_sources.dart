import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../../core/audio.dart';
import '../../../core/storage.dart';
import '../domain/music.dart';
import 'music_process.dart';
import 'online_audio.dart';
import 'soundcloud_audio.dart';
import 'source_chain.dart';
import 'track_search.dart';
import 'web_library.dart';

/// Звук и поиск на телефоне: без yt-dlp и FFmpeg.
class MobileSources {
  MobileSources(
    this.online,
    this._store, {
    required this._audio,
    this.vk,
    SoundcloudAudio? soundcloud,
    this._client = HttpClient.new,
  }) : _soundcloud = soundcloud ?? SoundcloudAudio();

  final OnlineAudio online;
  final JsonStore _store;
  final AudioFactory _audio;
  final HttpClient Function() _client;
  final SoundcloudAudio _soundcloud;

  /// Страница VK; null там, где встроенного окна нет.
  final VkLibrary? vk;

  /// Вход в VK. Без него страница зря задерживала бы каждый трек.
  final connected = ValueNotifier(false);

  /// Источники, которые работают на этом устройстве.
  Set<AudioSource> get available => {
    AudioSource.soundcloud,
    if (vk != null) AudioSource.vk,
  };

  Future<void> initialize() async {
    try {
      connected.value = (await _store.read())?['vk'] == true;
    } catch (_) {
      // Повреждённая отметка означает новый вход, а не отказ запуска.
    }
    online.loader = _load;
  }

  Future<void> _setConnected(bool value) async {
    if (connected.value != value) {
      connected.value = value;
      online.missing.value = const {};
    }
    await _store.write({'vk': value});
  }

  Future<void> connect() async {
    vk!.shut();
    await vk!.start(login: true);
    // Плеер откроет свою страницу: она появится уже со входом.
    vk!.shut();
    await _setConnected(true);
  }

  Future<void> disconnect() async {
    vk!.shut();
    await vk!.forget();
    await _setConnected(false);
  }

  Future<List<Map<String, dynamic>>> _searchVk(
    String query,
    void Function() check,
  ) async {
    if (!connected.value) throw const LoginRequired('VK');
    try {
      return await vk!.search(query, check: check);
    } on LoginRequired {
      await _setConnected(false);
      rethrow;
    }
  }

  int _searches = 0;

  /// Новые треки сразу из нескольких сервисов, каждый отвечает сам.
  Map<String, Future<List<MusicTrack>>> search(String query) {
    final request = ++_searches;
    // Прежний поиск не занимает очередь перед новым и перед плеером.
    void check() {
      if (request != _searches) throw ImportCancelled();
    }

    Future<List<MusicTrack>> findVk() async => [
      for (final row in await _searchVk(query, check)) ?foundTrack('vk', row),
    ];
    return {
      for (final source in online.order)
        if (source == AudioSource.youtube)
          'YouTube Music': TrackSearch.find(query)
        else if (available.contains(source) && !online.off.contains(source))
          source.label: source == AudioSource.vk
              ? findVk()
              : _soundcloud.search(query),
    };
  }

  Future<void> _load(MusicTrack track, File target, MusicProcess worker) =>
      loadFromSources(online, track, worker, {
        AudioSource.soundcloud: () => _soundcloud.load(
          track,
          target,
          worker,
          own: online.ownID(track, AudioSource.soundcloud),
        ),
        if (vk != null)
          AudioSource.vk: () => loadFromVk(
            online,
            track,
            worker,
            // Поиск отдаёт адрес сразу, вместе с самой записью трека.
            audio: (_) async => null,
            search: (query) => _searchVk(query, worker.check),
            save: (url, duration) => _save(url, duration, target, worker),
          ),
      }, advice: 'Скачайте трек на компьютере и синхронизируйте.');

  Future<void> _save(
    Uri url,
    double duration,
    File target,
    MusicProcess worker,
  ) async {
    // ponytail: на телефоне VK отдаёт MP3 целиком. Если перейдёт на
    // зашифрованные части, понадобится их расшифровка.
    if (url.path.endsWith('.m3u8')) {
      throw OnlineUnavailable('запись отдаётся в другом формате');
    }
    final client = _client()..connectionTimeout = const Duration(seconds: 10);
    worker.onCancel = () => client.close(force: true);
    final probe = _audio();
    try {
      final request = await client.getUrl(url);
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != HttpStatus.ok) {
        throw OnlineUnavailable('запись не загрузилась');
      }
      final output = await target.open(mode: FileMode.write);
      try {
        var size = 0;
        await for (final data in response.timeout(
          const Duration(seconds: 20),
        )) {
          worker.check();
          size += data.length;
          if (size > 200 * 1024 * 1024) {
            throw OnlineUnavailable('запись слишком большая');
          }
          await output.writeFrom(data);
        }
      } finally {
        await output.close();
      }
      // Вместо недоступной записи VK отдаёт короткую заглушку.
      final actual = await probe
          .load(target.path)
          .timeout(const Duration(seconds: 30));
      worker.check();
      if ((actual.inMilliseconds / 1000 - duration).abs() > 5) {
        throw OnlineUnavailable('получен неполный фрагмент');
      }
    } on IOException {
      worker.check();
      throw ImportTemporaryFailure('Нет связи с VK. Проверьте интернет');
    } finally {
      worker.onCancel = null;
      client.close(force: true);
      await probe.dispose();
    }
  }

  void close() => vk?.shut();
}
