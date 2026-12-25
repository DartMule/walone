import '../../../core/storage.dart';

/// Строки CSV по RFC 4180: кавычки, запятые и переносы внутри полей.
List<List<String>> parseCsv(String text) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  void endField() {
    row.add(field.toString());
    field.clear();
  }

  void endRow() {
    endField();
    if (row.any((value) => value.isNotEmpty)) rows.add(row);
    row = [];
  }

  final input = text.startsWith('\uFEFF') ? text.substring(1) : text;
  for (var i = 0; i < input.length; i++) {
    final char = input[i];
    if (quoted) {
      if (char != '"') {
        field.write(char);
      } else if (i + 1 < input.length && input[i + 1] == '"') {
        field.write(char);
        i++;
      } else {
        quoted = false;
      }
    } else if (char == '"') {
      quoted = true;
    } else if (char == ',') {
      endField();
    } else if (char == '\n') {
      endRow();
    } else if (char != '\r') {
      field.write(char);
    }
  }
  if (quoted) throw const FormatException('CSV повреждён: не закрыта кавычка');
  endRow();
  return rows;
}

/// Треки из экспорта Exportify, сгруппированные по плейлистам.
/// Колонка Playlist необязательна: без неё все строки идут в [name].
({Map<String, List<Map<String, dynamic>>> playlists, int skipped})
parseTrackList(String text, String name) {
  final rows = parseCsv(text);
  final header = rows.isEmpty
      ? const <String>[]
      : rows.first.map((h) => h.trim().toLowerCase()).toList();
  int column(List<String> names) =>
      header.indexWhere((value) => names.contains(value));
  final uri = column(['track uri', 'spotify uri', 'track id']);
  final title = column(['track name']);
  final artists = column(['artist name(s)', 'artist name']);
  final duration = column(['track duration (ms)', 'duration (ms)']);
  final playlist = column(['playlist']);
  if (title < 0 || artists < 0 || duration < 0) {
    throw const FormatException(
      'Нужен CSV из Exportify с колонками Track Name, Artist Name(s) и Track Duration (ms)',
    );
  }
  final playlists = <String, List<Map<String, dynamic>>>{};
  var skipped = 0;
  for (final row in rows.skip(1)) {
    String value(int index) =>
        index < 0 || index >= row.length ? '' : row[index].trim();
    final milliseconds = int.tryParse(value(duration)) ?? 0;
    // ponytail: запятая внутри имени («Tyler, The Creator») делит его на два,
    // если экспорт не разделяет исполнителей точкой с запятой.
    final names = value(artists)
        .split(value(artists).contains(';') ? ';' : ',')
        .map((name) => name.trim())
        .where((name) => name.isNotEmpty)
        .toList();
    if (value(title).isEmpty ||
        names.isEmpty ||
        milliseconds <= 0 ||
        milliseconds > Duration.millisecondsPerDay) {
      skipped++;
      continue;
    }
    final id = RegExp(r'^(?:spotify:track:)?([A-Za-z0-9]{22})$')
        .firstMatch(value(uri))?[1];
    final list = value(playlist).isEmpty ? name.trim() : value(playlist);
    playlists
        .putIfAbsent(
          checkedName(String.fromCharCodes(list.runes.take(80))),
          () => [],
        )
        .add({
          'song_id': id ?? '${names.join(';')}:${value(title)}:$milliseconds',
          'name': value(title),
          'artists': names,
          'duration': milliseconds / 1000,
        });
  }
  if (playlists.isEmpty) throw const FormatException('В CSV нет треков');
  return (playlists: playlists, skipped: skipped);
}
