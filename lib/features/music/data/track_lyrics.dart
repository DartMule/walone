import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../domain/import.dart';
import '../domain/music.dart';

/// Строка текста; [at] — секунда, с которой её поют, или null без разметки.
typedef LyricsLine = ({double? at, String text});

/// Сервер просит подождать.
class LyricsBusy implements Exception {}

/// Тексты песен из открытой базы LRCLIB. Найденные лежат на диске и доступны
/// без сети; в архивы, копии и обмен они не входят.
// ponytail: файлы удалённых треков остаются, это считаные килобайты; если
// станет заметно, чистить как TrackCovers._prune.
class TrackLyrics {
  TrackLyrics(this.directory, {Uri? server})
    : _server = server ?? Uri.https('lrclib.net');
  final Directory directory;
  final Uri _server;

  static const _limit = 1024 * 1024;
  static const _wait = Duration(seconds: 15);
  final _active = <String, Future<List<LyricsLine>>>{};
  final _missing = <String>{};
  @visibleForTesting
  DateTime? get busyUntil => _busyUntil;
  DateTime? _busyUntil;

  /// Имя зависит и от названия с длиной: после исправления или замены записи
  /// текст ищется заново, иначе остались бы метки времени прежней версии.
  File file(MusicTrack track) {
    final song = [
      track.title,
      ...track.artists,
      '${track.duration.round()}',
    ].join('\n');
    final hash = '${sha256.convert(utf8.encode(song))}'.substring(0, 16);
    return File(p.join(directory.path, '${track.id}-$hash.lrc'));
  }

  /// Пустой список: текста нет. Ошибка сети передаётся вызвавшему.
  Future<List<LyricsLine>> request(MusicTrack track) {
    final target = file(track);
    return _active[target.path] ??= _load(track, target).whenComplete(() {
      _active.remove(target.path);
    });
  }

  Future<List<LyricsLine>> _load(MusicTrack track, File file) async {
    if (_missing.contains(file.path)) return const [];
    try {
      if (await file.exists()) return parse(await file.readAsString());
    } on FileSystemException {
      // Повреждённый файл загрузится заново.
    }
    final text = await _find(track);
    if (text == null) {
      _missing.add(file.path);
      return const [];
    }
    try {
      await directory.create(recursive: true);
      final draft = File('${file.path}.part');
      await draft.writeAsString(text, flush: true);
      await draft.rename(file.path);
    } on FileSystemException {
      // Без места на диске текст всё равно виден.
    }
    return parse(text);
  }

  Future<String?> _find(MusicTrack track) async {
    final title = recordingTitle(track.title, track.artists);
    final artist = track.artists.firstOrNull ?? '';
    if (title.trim().isEmpty || artist.trim().isEmpty) return null;
    final client = HttpClient()..connectionTimeout = _wait;
    try {
      final exact = await _get(client, '/api/get', {
        'track_name': title,
        'artist_name': artist,
        if (track.duration >= 1 && track.duration <= 3600)
          'duration': '${track.duration.round()}',
      });
      if (exact is Map && _text(exact) != null) return _text(exact);
      final found = await _get(client, '/api/search', {
        'track_name': title,
        'artist_name': artist,
      });
      if (found is! List) return null;
      double gap(Map<dynamic, dynamic> row) => switch (row['duration']) {
        final num seconds => (seconds - track.duration).abs().toDouble(),
        _ => double.infinity,
      };
      final rows = found.whereType<Map<dynamic, dynamic>>().toList()
        ..sort((a, b) => gap(a).compareTo(gap(b)));
      // Разметка чужой версии разойдётся с музыкой, слова останутся верны.
      return rows
              .where((row) => gap(row) <= 3)
              .map(_text)
              .nonNulls
              .firstOrNull ??
          rows
              .where((row) => gap(row) <= 30)
              .map((row) => _string(row['plainLyrics']))
              .nonNulls
              .firstOrNull;
    } finally {
      client.close(force: true);
    }
  }

  static String? _string(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  static String? _text(Map<dynamic, dynamic> row) =>
      _string(row['syncedLyrics']) ?? _string(row['plainLyrics']);

  Future<Object?> _get(
    HttpClient client,
    String path,
    Map<String, String> query,
  ) => () async {
    if (_busyUntil?.isAfter(DateTime.now()) ?? false) throw LyricsBusy();
    final request =
        await client.getUrl(_server.replace(path: path, queryParameters: query))
          ..followRedirects = false;
    // Сервис просит приложения называть себя.
    request.headers.set(HttpHeaders.userAgentHeader, 'Walone');
    final response = await request.close();
    if (response.statusCode == HttpStatus.notFound) return null;
    if (response.statusCode == HttpStatus.tooManyRequests ||
        response.statusCode == HttpStatus.serviceUnavailable) {
      final until = _retryAt(
        response.headers.value(HttpHeaders.retryAfterHeader),
      );
      // Более поздний срок из параллельного ответа не сокращается.
      if (_busyUntil?.isBefore(until) ?? true) _busyUntil = until;
      throw LyricsBusy();
    }
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('Текст песни: ответ ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length > _limit) {
        throw const HttpException('Слишком большой ответ');
      }
    }
    return jsonDecode(utf8.decode(bytes)) as Object?;
  }().timeout(_wait);

  /// `Retry-After` бывает числом секунд и датой.
  static DateTime _retryAt(String? header) {
    final now = DateTime.now();
    var wait = const Duration(seconds: 30);
    if (int.tryParse(header ?? '') case final seconds?) {
      // Предел только у самих дат: 2^40 секунд — это 35 тысяч лет.
      wait = Duration(seconds: seconds.clamp(1, 1 << 40));
    } else if (header != null) {
      try {
        wait = HttpDate.parse(header).difference(now);
      } on HttpException {
        // Непонятный срок: ждём обычный.
      }
    }
    return now.add(wait + const Duration(seconds: 1));
  }

  static final _stamp = RegExp(r'\[(\d+):(\d{1,2}(?:[.:]\d+)?)\]');
  static final _offset = RegExp(
    r'^\[offset:\s*([+-]?\d+)\s*\]$',
    caseSensitive: false,
  );
  static final _tag = RegExp(r'^\[[a-z#]+:.*\]$', caseSensitive: false);

  /// Разбирает LRC и обычный текст. У строки может быть несколько отметок.
  static List<LyricsLine> parse(String source) {
    final timed = <({double at, String text})>[];
    final plain = <LyricsLine>[];
    // Общий сдвиг в миллисекундах: с плюсом строки появляются раньше.
    var shift = 0.0;
    for (final raw in const LineSplitter().convert(source)) {
      final line = raw.trim();
      if (_offset.firstMatch(line) case final match?) {
        shift = int.parse(match[1]!) / 1000;
        continue;
      }
      final stamps = _stamp.allMatches(line).toList();
      final text = line.replaceAll(_stamp, '').trim();
      for (final stamp in stamps) {
        final seconds = double.parse(stamp[2]!.replaceFirst(':', '.'));
        timed.add((at: int.parse(stamp[1]!) * 60 + seconds, text: text));
      }
      if (stamps.isEmpty && !_tag.hasMatch(line)) {
        plain.add((at: null, text: line));
      }
    }
    if (timed.isEmpty) {
      while (plain.isNotEmpty && plain.last.text.isEmpty) {
        plain.removeLast();
      }
      return plain;
    }
    timed.sort((a, b) => a.at.compareTo(b.at));
    return [
      for (final line in timed) (at: max(0, line.at - shift), text: line.text),
    ];
  }

  /// Строка, которую поют на секунде [position]; -1 до начала.
  static int current(List<LyricsLine> lines, double position) =>
      lines.lastIndexWhere((l) => l.at != null && l.at! <= position);
}
