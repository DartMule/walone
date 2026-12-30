import 'dart:math';

import 'music.dart';

class AudioSection {
  const AudioSection(this.start, this.end, this.title);
  final double start;
  final double end;
  final String title;

  static double? timestamp(String value) {
    final parts = value.split(':');
    if (parts.length < 2 ||
        parts.length > 3 ||
        parts.any((p) => !RegExp(r'^\d+$').hasMatch(p))) {
      return null;
    }
    var result = double.tryParse(parts.first);
    if (result == null || !result.isFinite) return null;
    for (final part in parts.skip(1)) {
      final number = double.tryParse(part);
      if (part.length != 2 || number == null || number >= 60) return null;
      result = result! * 60 + number;
    }
    return result;
  }

  static List<AudioSection> fromMarks(
    List<(double, String)> input,
    double duration,
  ) {
    if (!duration.isFinite ||
        duration <= 0 ||
        input.isEmpty ||
        input.length > 1000) {
      throw const FormatException(
        'Разметка пуста или содержит больше 1000 границ',
      );
    }
    final marks = [...input];
    for (var i = 0; i < marks.length; i++) {
      if (!marks[i].$1.isFinite ||
          marks[i].$1 < 0 ||
          marks[i].$1 >= duration ||
          marks[i].$2.trim().isEmpty ||
          i > 0 && marks[i].$1 <= marks[i - 1].$1) {
        throw const FormatException(
          'Таймкоды должны возрастать и находиться внутри записи',
        );
      }
    }
    if (marks.first.$1 > 0) marks.insert(0, (0, 'Начало записи'));
    return [
      for (var i = 0; i < marks.length; i++)
        AudioSection(
          marks[i].$1,
          i + 1 < marks.length ? marks[i + 1].$1 : duration,
          marks[i].$2.trim().substring(0, min(250, marks[i].$2.trim().length)),
        ),
    ];
  }

  static List<AudioSection> parse(
    String text,
    double duration, {
    bool strict = true,
  }) {
    final regex = RegExp(
      r'^\s*(?:\d+[.)]\s+)?[\[(]?(\d+:\d{2}(?::\d{2})?)[\])]?\s*(?:[-–—|]\s*)?(.+?)\s*$',
    );
    final marks = <(double, String)>[];
    for (final line
        in text.split('\n').where((line) => line.trim().isNotEmpty)) {
      final match = regex.firstMatch(line);
      final time = match == null ? null : timestamp(match[1]!);
      if (match == null || time == null) {
        if (strict) {
          throw const FormatException(
            'Ожидается строка вида «0:00 Название трека»',
          );
        }
        continue;
      }
      marks.add((time, match[2]!));
    }
    if (!strict && marks.length < 2) return [];
    return fromMarks(marks, duration);
  }
}

enum ImportProvider { youtube, soundcloud, vk, spotify, web }

class MusicLink {
  const MusicLink({
    required this.provider,
    required this.url,
    required this.id,
    this.owner = '',
    this.accessKey = '',
    this.playlist = false,
  });
  final ImportProvider provider;
  final String url;
  final String id;
  final String owner;
  final String accessKey;
  final bool playlist;

  static MusicLink detect(String text) {
    final host = Uri.tryParse(text.trim())?.host.toLowerCase();
    final provider = switch (host) {
      'youtube.com' ||
      'www.youtube.com' ||
      'm.youtube.com' ||
      'music.youtube.com' ||
      'youtu.be' ||
      'www.youtu.be' => ImportProvider.youtube,
      'open.spotify.com' => ImportProvider.spotify,
      'soundcloud.com' ||
      'www.soundcloud.com' ||
      'm.soundcloud.com' => ImportProvider.soundcloud,
      'vk.com' ||
      'vk.ru' ||
      'm.vk.com' ||
      'm.vk.ru' ||
      'www.vk.com' ||
      'www.vk.ru' => ImportProvider.vk,
      _ => throw const FormatException(
        'Источник не поддерживается. Вставьте ссылку YouTube, SoundCloud, VK или Spotify.',
      ),
    };
    return parse(provider, text);
  }

  static MusicLink parse(ImportProvider provider, String text) {
    final uri = Uri.tryParse(text.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.host.isEmpty) {
      throw const FormatException('Вставьте корректную HTTPS-ссылку');
    }
    final host = uri.host.toLowerCase();
    if (provider == ImportProvider.spotify) {
      final parts = uri.pathSegments
          .where((p) => !p.startsWith('intl-'))
          .toList();
      if (host != 'open.spotify.com' ||
          parts.length != 2 ||
          !['track', 'playlist', 'album'].contains(parts[0]) ||
          !RegExp(r'^[A-Za-z0-9]{22}$').hasMatch(parts[1])) {
        throw const FormatException(
          'Нужна ссылка на трек, альбом или плейлист Spotify',
        );
      }
      return MusicLink(
        provider: provider,
        url: 'https://open.spotify.com/${parts.join('/')}',
        id: parts[1],
        playlist: parts[0] != 'track',
      );
    }
    if (provider == ImportProvider.youtube) {
      if (![
        'youtube.com',
        'www.youtube.com',
        'm.youtube.com',
        'music.youtube.com',
        'youtu.be',
        'www.youtu.be',
      ].contains(host)) {
        throw const FormatException('Нужна ссылка YouTube');
      }
      final list = uri.queryParameters['list'];
      if (list != null &&
          (uri.path == '/playlist' ||
              uri.path == '/watch' ||
              host.endsWith('youtu.be'))) {
        if (!RegExp(r'^[A-Za-z0-9_-]{10,100}$').hasMatch(list)) {
          throw const FormatException('Некорректный ID плейлиста');
        }
        return MusicLink(
          provider: provider,
          url: 'https://www.youtube.com/playlist?list=$list',
          id: list,
          playlist: true,
        );
      }
      final parts = uri.pathSegments;
      final id = host.endsWith('youtu.be') && parts.length == 1
          ? parts.first
          : uri.path == '/watch'
          ? uri.queryParameters['v']
          : parts.length == 2 &&
                ['shorts', 'embed', 'live'].contains(parts.first)
          ? parts.last
          : null;
      if (id == null || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
        throw const FormatException('Некорректный ID видео');
      }
      return MusicLink(
        provider: provider,
        url: 'https://www.youtube.com/watch?v=$id',
        id: id,
      );
    }
    if (provider == ImportProvider.soundcloud) {
      final parts = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      const sections = {
        'tracks',
        'albums',
        'sets',
        'reposts',
        'likes',
        'spotlight',
        'comments',
      };
      if (![
            'soundcloud.com',
            'www.soundcloud.com',
            'm.soundcloud.com',
          ].contains(host) ||
          parts.isEmpty ||
          uri.path.contains('//') ||
          parts.length > 3 ||
          {
            'discover',
            'search',
            'you',
            'stream',
            'charts',
            'stations',
            'upload',
            'settings',
          }.contains(parts.first) ||
          parts.any((s) => !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(s)) ||
          parts.length == 3 && parts[1] != 'sets' ||
          parts.length == 2 &&
              sections.contains(parts[1]) &&
              parts[1] != 'tracks') {
        throw const FormatException(
          'Нужна полная ссылка на трек, плейлист или исполнителя SoundCloud',
        );
      }
      final profile =
          parts.length == 1 || parts.length == 2 && parts[1] == 'tracks';
      final path = profile ? '/${parts.first}/tracks' : '/${parts.join('/')}';
      return MusicLink(
        provider: provider,
        url: 'https://soundcloud.com$path',
        id: path,
        playlist: profile || parts.length == 3,
      );
    }
    if (![
      'vk.com',
      'vk.ru',
      'm.vk.com',
      'm.vk.ru',
      'www.vk.com',
      'www.vk.ru',
    ].contains(host)) {
      throw const FormatException('Нужна ссылка VK');
    }
    final collection = RegExp(r'^/audios(-?\d+)/?$').firstMatch(uri.path);
    if (collection != null ||
        ['/music', '/audio', '/audios'].contains(uri.path) &&
            uri.queryParameters.isEmpty) {
      final owner = collection?[1] ?? '';
      return MusicLink(
        provider: provider,
        url: owner.isEmpty
            ? 'https://m.vk.ru/audio'
            : 'https://m.vk.ru/audios$owner',
        id: 'all',
        owner: owner,
        playlist: true,
      );
    }
    var path = uri.queryParameters['z']?.startsWith('audio_playlist') == true
        ? uri.queryParameters['z']!.replaceAll('/', '_')
        : uri.path;
    if (uri.queryParameters['act']?.startsWith('audio_playlist') == true) {
      path = uri.queryParameters['act']!;
    }
    if (path.startsWith('audio_playlist') && path.split('_').length == 3) {
      final key =
          uri.queryParameters['access_hash'] ??
          uri.queryParameters['access_key'];
      if (key != null && key.isNotEmpty) path += '_$key';
    }
    final match = RegExp(
      r'^(?:/audio|/music/(playlist|album)/|/?audio_playlist)(-?\d+)_(\d+)(?:_([A-Za-z0-9]+))?/?$',
    ).firstMatch(path);
    if (match == null) {
      throw const FormatException(
        'Поддерживаются треки, альбомы и плейлисты VK',
      );
    }
    final owner = match[2]!, id = match[3]!, access = match[4] ?? '';
    final playlist = path.contains('playlist') || path.contains('/album/');
    final key = access.isEmpty ? '' : '_$access';
    return MusicLink(
      provider: provider,
      id: id,
      owner: owner,
      accessKey: access,
      playlist: playlist,
      url: playlist
          ? 'https://m.vk.ru/audio?act=audio_playlist${owner}_$id$key'
          : 'https://vk.ru/audio${owner}_$id$key',
    );
  }
}

// Явные маркеры совместной записи; запятая и & могут быть частью имени.
List<String> splitArtistNames(String text) => cleanArtistNames(
  text.split(
    RegExp(r'\s+(?:feat\.?|ft\.?|featuring)\s+|[;\n]', caseSensitive: false),
  ),
);

List<String> metadataArtistNames(Map<String, dynamic> row) {
  final names = row['artists'];
  if (names is List && names.isNotEmpty) {
    return cleanArtistNames(names.cast<String>());
  }
  return splitArtistNames(
    row['artist'] as String? ?? row['creator'] as String? ?? '',
  );
}

({String title, List<String> artists}) trackDetails(Map<String, dynamic> row) {
  var title = (row['track'] as String? ?? row['title'] as String? ?? 'Трек')
      .trim();
  var artists = metadataArtistNames(row);
  if (artists.isEmpty) {
    final parts = title.split(RegExp(r'\s+[—–-]\s+'));
    if (parts.length == 2 && parts.every((s) => s.trim().isNotEmpty)) {
      artists = splitArtistNames(parts[0]);
      title = parts[1].trim();
    }
  }
  return (title: title, artists: artists);
}

bool soundcloudPreviewOnly(Map<String, dynamic> track) {
  final formats = track['formats'];
  return track['is_preview'] == true ||
      formats is List &&
          formats.isNotEmpty &&
          formats.every(
            (f) => f is Map && '${f['format_id']}'.contains('preview'),
          );
}

/// Название без «(from …)» и «(feat. …)»: их редко повторяют в самих записях.
String searchTitle(String title) {
  final short = title
      .replaceAll(
        RegExp(
          r'\s*[(\[](?:from|feat\.?|ft\.?|with)\s[^)\]]*[)\]]',
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(
        RegExp(r'\s+-\s+from\s.*?(?=\s+-\s|$)', caseSensitive: false),
        '',
      )
      .trim();
  return short.isEmpty ? title : short;
}

/// Запрос для поиска записи [song].
String songQuery(Map<String, dynamic> song) =>
    '${metadataArtistNames(song).join(' ')} ${searchTitle(song['name'] as String)}';

/// Приписки, которые не меняют запись: участники, паблики, сайты, источник.
final _harmlessNote = RegExp(
  r'^(?:(?:feat\.?|ft\.?|featuring|with|from|music from|из|prod\.?)\s.*'
  r'|рифмы и панчи|rhymes & punches|#?nr|nzk|студийная банда|animenewmusic'
  r'|bonus track|explicit|official(?: music)?(?: audio| video)?|original mix'
  r'|#(?!\s*\d).*'
  r'|.*\b[\w-]+\.(?:com|net|org|ru|su)\b.*'
  r'|.*\b(?:ost|soundtrack)\b.*|.*\s(?:op|ed))$',
);

/// Слова другой записи: приписка с любым из них остаётся частью названия.
// ponytail: список слов; незнакомая приписка и так остаётся в названии.
final _otherVersion = RegExp(
  r'\b(?:re-?mix|rmx|mix|cover|live|acoustic|instrumental|sped|speed|slowed'
  r'|nightcore|bass\w*|demo|version|ver|edit|reverb|minus|karaoke|parts?|pt'
  r'|remaster\w*|extended|tv|piano|strings|orchestra\w*|intro|outro|reprise'
  r'|alternat\w*|full|short|rus|eng|bootleg|flip|mashup|vocal|phonk)\b'
  r'|ремикс|ремастер|кавер|концерт|акуст|минус|инструмент|ускорен|замедл'
  r'|верси|караоке|демо|част|русск|пианино|фортепиано',
);

String _recordingText(String text) {
  String drop(Match match) {
    final note = match[1]!.trim();
    final harmless =
        note == 'original mix' ||
        _harmlessNote.hasMatch(note) && !_otherVersion.hasMatch(note);
    return harmless ? ' ' : match[0]!;
  }

  final lower = text.toLowerCase().replaceAll('ё', 'е');
  final words = lower
      .replaceAllMapped(RegExp(r'[(\[{【]([^()\[\]{}【】]*)[)\]}】]'), drop)
      // То же без скобок: «… feat. X», «… - from Y». Просто «from» бывает и
      // частью названия: «Greetings from Tokyo».
      .replaceAllMapped(
        RegExp(
          r'\s(?:-\s+)?((?:(?:feat|ft|prod)\.|(?<=\s-\s+)from\s)[^-()\[\]]*)',
        ),
        drop,
      )
      .replaceAll(RegExp("['’`´]"), '')
      .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ')
      .trim();
  return words.isEmpty ? lower.trim() : words;
}

Set<String> _recordingArtists(Iterable<String> names) => {
  for (final name in names)
    // VK пишет всех исполнителей одной строкой.
    for (final part in name.split(
      RegExp(r'\s*[,&;]\s*|\s+(?:feat\.?|ft\.?|featuring)\s+'),
    ))
      if (part.trim().isNotEmpty) _recordingText(part),
};

/// Название для сравнения записей. Скобки с одними именами исполнителей
/// тоже приписка: «Song (A & B)».
String recordingTitle(String title, Iterable<String> artists) {
  final names = _recordingArtists(artists);
  final short = title.replaceAllMapped(RegExp(r'[(\[]([^()\[\]]*)[)\]]'), (m) {
    final inside = _recordingArtists([m[1]!]);
    return inside.isNotEmpty && names.containsAll(inside) ? ' ' : m[0]!;
  });
  return _recordingText(short.trim().isEmpty ? title : short);
}

/// Участники и источники из приписок. Если они названы у обеих записей и не
/// совпали, песни разные: «Theme (from A)» и «Theme (from B)».
Set<String> _recordingNotes(String title) => {
  for (final match in RegExp(
    r'(?:^|[\s(\[{【])(feat\.?|ft\.?|featuring|with|from|из)\s+([^()\[\]{}【】]+)',
  ).allMatches(title.toLowerCase().replaceAll('ё', 'е')))
    '${switch (match[1]) {
      'from' => 'from',
      'из' => 'from',
      _ => 'feat',
    }} ${_recordingText(match[2]!)}',
};

bool _notesClash(String a, String b) {
  final first = _recordingNotes(a), second = _recordingNotes(b);
  return ['from ', 'feat '].any((kind) {
    final x = first.where((note) => note.startsWith(kind));
    final y = second.where((note) => note.startsWith(kind));
    return x.isNotEmpty && y.isNotEmpty && !x.any(y.contains);
  });
}

typedef Recording = ({String title, List<String> artists, double duration});

Recording recordingOf(MusicTrack track) =>
    (title: track.title, artists: track.artists, duration: track.duration);

/// Одна и та же запись. Внутри одного сервиса ([sameService]) у него уже две
/// разные строки, поэтому там нужны все те же исполнители и та же длина.
/// Лучше оставить дубль, чем слить две разные песни.
bool sameRecording(Recording a, Recording b, {required bool sameService}) {
  if ((a.duration - b.duration).abs() >= (sameService ? 2 : 3) ||
      recordingTitle(a.title, a.artists) !=
          recordingTitle(b.title, b.artists) ||
      _notesClash(a.title, b.title)) {
    return false;
  }
  final first = _recordingArtists(a.artists);
  final second = _recordingArtists(b.artists);
  return sameService
      ? first.isNotEmpty &&
            first.length == second.length &&
            first.containsAll(second)
      : first.any(second.contains);
}

Set<String> _services(MusicTrack track) => {
  for (final key in track.sourceIDs)
    key.replaceFirst('online:', '').split(':').first,
};

/// Пары «оставить — убрать». Убирается только онлайн-трек; остаётся скачанный
/// файл, затем VK (играет прямо из VK), затем тот, что раньше в медиатеке.
/// [lost] — записи без файла: их не трогаем. [copies] — что уже слито с треком:
/// его копии тоже должны быть той же записью.
List<({MusicTrack keep, MusicTrack drop})> duplicateTracks(
  Iterable<MusicTrack> tracks, {
  Set<String> lost = const {},
  Map<String, Recording> Function(String trackID)? copies,
}) {
  int rank(MusicTrack t) => !t.online
      ? 0
      : _services(t).contains('vk')
      ? 1
      : 2;
  final kept = <String, List<MusicTrack>>{};
  final pairs = <({MusicTrack keep, MusicTrack drop})>[];
  // Копия должна совпасть со всеми, кто уже слился с тем же треком.
  final merged = <String, List<MusicTrack>>{};
  List<(Set<String>, Recording)> recordings(MusicTrack track) => [
    (_services(track), recordingOf(track)),
    for (final MapEntry(:key, :value)
        in (copies?.call(track.id) ?? const <String, Recording>{}).entries)
      ({key.split(':').first}, value),
  ];
  bool same(MusicTrack a, MusicTrack b) {
    final second = recordings(b);
    return recordings(a).every(
      (x) => second.every(
        (y) => sameRecording(x.$2, y.$2, sameService: x.$1.any(y.$1.contains)),
      ),
    );
  }

  final usable = tracks.where((t) => !lost.contains(t.id)).toList();
  for (var i = 0; i < 3; i++) {
    for (final track in usable.where((t) => rank(t) == i)) {
      final group = kept.putIfAbsent(
        recordingTitle(track.title, track.artists),
        () => [],
      );
      final keep = !track.online
          ? null
          : group
                .where(
                  (other) => [
                    other,
                    ...?merged[other.id],
                  ].every((t) => same(t, track)),
                )
                .firstOrNull;
      if (keep == null) {
        group.add(track);
      } else {
        pairs.add((keep: keep, drop: track));
        (merged[keep.id] ??= []).add(track);
      }
    }
  }
  return pairs;
}

/// Что останется от пары: звук от [keep], название без лишней приписки, а
/// исполнители по возможности от Spotify, там они записаны раздельно.
MusicTrack mergedTrack(MusicTrack keep, MusicTrack drop) => !keep.online
    ? keep
    : keep.copyWith(
        title: drop.title.length < keep.title.length ? drop.title : null,
        artists: drop.sourceID!.startsWith('online:spotify:')
            ? drop.artists
            : null,
      );

bool spotifyMatch(Map<String, dynamic> song, Map<String, dynamic> candidate) {
  final title = _matchWords(searchTitle(song['name'] as String));
  final artist = _matchWords(metadataArtistNames(song).join(' '));
  final candidateTitle = _matchWords('${candidate['title'] ?? ''}');
  final found = _matchWords(
    '${candidate['title'] ?? ''} ${metadataArtistNames(candidate).join(' ')} ${candidate['uploader'] ?? ''}',
  );
  final duration = candidate['duration'];
  final expected = song['duration'];
  if (candidate['is_live'] == true ||
      soundcloudPreviewOnly(candidate) ||
      duration is! num ||
      !duration.isFinite ||
      duration <= 0 ||
      expected is! num ||
      !expected.isFinite ||
      expected <= 0 ||
      (duration - expected).abs() > max(8, expected * 0.05)) {
    return false;
  }
  if (title.isEmpty ||
      artist.isEmpty ||
      !candidateTitle.containsAll(title) ||
      !found.containsAll(artist)) {
    return false;
  }
  for (final version in [
    'live',
    'remix',
    'cover',
    'karaoke',
    'sped',
    'slowed',
    'nightcore',
    'mashup',
    'instrumental',
    'acoustic',
    'radio',
    'edit',
    'extended',
    'remaster',
    'remastered',
    'preview',
    'snippet',
  ]) {
    if (candidateTitle.contains(version) != title.contains(version)) {
      return false;
    }
  }
  return true;
}

Set<String> _matchWords(String text) => text
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim()
    .split(RegExp(r'\s+'))
    .where((w) => w.isNotEmpty)
    .toSet();

List<Map<String, dynamic>> rankedSpotifyMatches(
  Map<String, dynamic> song,
  Iterable<Map<String, dynamic>> candidates,
) {
  final artists = metadataArtistNames(song).map(_matchWords).toList();
  bool same(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
  int sourceRank(Map<String, dynamic> row) {
    // ponytail: совпадение имени — эвристика; подтверждённые URL профилей нужны для проверки подлинности.
    final uploader = _matchWords('${row['uploader'] ?? ''}');
    if (artists.any((a) => same(a, uploader))) return 2;
    final metadata = _matchWords(metadataArtistNames(row).join(' '));
    return artists.every(metadata.containsAll) ? 1 : 0;
  }

  int titleRank(Map<String, dynamic> row) =>
      same(
        _matchWords(searchTitle(trackDetails(row).title)),
        _matchWords(searchTitle(song['name'] as String)),
      )
      ? 1
      : 0;
  double difference(Map<String, dynamic> row) =>
      ((row['duration'] as num) - (song['duration'] as num)).abs().toDouble();
  num plays(Map<String, dynamic> row) {
    final count = row['view_count'];
    return count is num && count.isFinite && count >= 0 ? count : -1;
  }

  final matches = candidates
      .where((c) => spotifyMatch(song, c))
      .indexed
      .toList();
  matches.sort((a, b) {
    var order = sourceRank(b.$2).compareTo(sourceRank(a.$2));
    if (order == 0) order = titleRank(b.$2).compareTo(titleRank(a.$2));
    if (order == 0) order = difference(a.$2).compareTo(difference(b.$2));
    if (order == 0) order = plays(b.$2).compareTo(plays(a.$2));
    return order == 0 ? a.$1.compareTo(b.$1) : order;
  });
  return matches.map((m) => m.$2).toList();
}

const youtubeBrowsers = {
  'chrome': 'Chrome',
  'firefox': 'Firefox',
  'safari': 'Safari',
  'edge': 'Edge',
  'brave': 'Brave',
};
