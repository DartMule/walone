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
import 'vk_route.dart';
import 'youtube_audio.dart';

/// Звук и поиск на телефоне: без yt-dlp и FFmpeg.
class MobileSources {
  MobileSources(
    this.online,
    this._store, {
    required this._audio,
    this.vk,
    SoundcloudAudio? soundcloud,
    YoutubeAudio? youtube,
    this._client = HttpClient.new,
  }) : _soundcloud = soundcloud ?? SoundcloudAudio(),
       _youtube = youtube ?? YoutubeAudio();

  final OnlineAudio online;
  final JsonStore _store;
  final AudioFactory _audio;
  final HttpClient Function() _client;
  final SoundcloudAudio _soundcloud;
  final YoutubeAudio _youtube;

  /// Страница VK; null там, где встроенного окна нет.
  final VkLibrary? vk;

  /// Вход в VK. Без него страница зря задерживала бы каждый трек.
  final connected = ValueNotifier(false);

  /// Источники, которые работают на этом устройстве.
  Set<AudioSource> get available => {
    AudioSource.soundcloud,
    if (vk != null) AudioSource.vk,
    AudioSource.youtube,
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
        AudioSource.youtube: () => _youtube.load(
          track,
          worker,
          own: online.ownID(track, AudioSource.youtube),
          save: (found) => _save(
            found.url,
            found.duration,
            target,
            worker,
            source: AudioSource.youtube,
          ),
        ),
        if (vk != null)
          AudioSource.vk: () => vk!.hold(
            () => loadFromVk(
              online,
              track,
              worker,
              // Поиск отдаёт адрес сразу, вместе с самой записью трека.
              search: (query) => _searchVk(query, worker.check),
              save: (url, duration) => _save(url, duration, target, worker),
            ),
          ),
      }, advice: 'Скачайте трек на компьютере и синхронизируйте.');

  Future<void> _save(
    Uri url,
    double duration,
    File target,
    MusicProcess worker, {
    AudioSource source = AudioSource.vk,
  }) async {
    // ponytail: на телефоне VK отдаёт MP3 целиком. Если перейдёт на
    // зашифрованные части, понадобится их расшифровка.
    if (url.path.endsWith('.m3u8')) {
      throw OnlineUnavailable('запись отдаётся в другом формате');
    }
    final port = source == AudioSource.vk ? vk!.proxyPort : null;
    if (port != null && url.scheme != 'https') throw VkRouteError();
    final client = _client()..connectionTimeout = const Duration(seconds: 10);
    if (port != null) client.findProxy = (_) => 'PROXY 127.0.0.1:$port';
    worker.onCancel = () => client.close(force: true);
    final probe = _audio();
    // iOS определяет формат по имени файла, а у черновика его нет.
    final audio = File('${target.path}.m4a');
    try {
      final request = await client.getUrl(url);
      if (port != null) request.followRedirects = false;
      if (source == AudioSource.youtube) {
        // Как yt-dlp: без диапазона YouTube может замедлять загрузку.
        request.headers
          ..set(HttpHeaders.userAgentHeader, YoutubeAudio.userAgent)
          ..set(HttpHeaders.rangeHeader, 'bytes=0-');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      // Сбой сервера не значит, что записи нет.
      if (response.statusCode == HttpStatus.tooManyRequests ||
          response.statusCode >= 500) {
        throw ImportTemporaryFailure('${source.label} временно не отвечает');
      }
      if (source == AudioSource.youtube &&
          response.statusCode == HttpStatus.forbidden) {
        throw YoutubeRefused();
      }
      if (response.statusCode != HttpStatus.ok &&
          response.statusCode != HttpStatus.partialContent) {
        throw OnlineUnavailable('запись не загрузилась');
      }
      final output = await audio.open(mode: FileMode.write);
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
          .load(audio.path)
          .timeout(const Duration(seconds: 30));
      worker.check();
      if ((actual.inMilliseconds / 1000 - duration).abs() > 5) {
        throw OnlineUnavailable('получен неполный фрагмент');
      }
      await audio.rename(target.path);
    } on FileSystemException {
      worker.check();
      throw StorageFailure();
    } on IOException {
      worker.check();
      throw ImportTemporaryFailure(
        'Нет связи с ${source.label}. Проверьте интернет',
      );
    } finally {
      worker.onCancel = null;
      client.close(force: true);
      await probe.dispose();
      if (await audio.exists()) await audio.delete();
    }
  }

  void close() => vk?.shut();
}
