part of 'shared_playlist.dart';

/// События с одним родителем сохраняют исходный формат. При слиянии
/// подписи независимых вершин перечисляются в лексикографическом порядке.
/// Точка не входит в алфавит base64url.
class _Membership {
  final _tips = <String>{};
  final _events = <String, PlaylistEvent>{};
  final _past = <String, Set<String>>{};
  final _roles = <String, List<PlaylistEvent>>{};
  final _closures = <String>{};

  String get version => (_tips.toList()..sort()).join('.');
  bool get closed => _closures.isNotEmpty;

  Set<String> _parents(String version, int clock) {
    final ids = version.split('.');
    final past = <String>{};
    String? last;
    for (final id in ids) {
      final event = _events[id];
      if (event == null ||
          event.clock >= clock ||
          (last != null && last.compareTo(id) >= 0)) {
        throw const FormatException('Unknown or unordered membership parent');
      }
      last = id;
      past.addAll(_past[id]!);
    }
    if (ids.any(past.contains) ||
        _closures.any(past.contains) ||
        ids.any(_closures.contains)) {
      throw const FormatException('Invalid membership frontier');
    }
    return past..addAll(ids);
  }

  void record(PlaylistEvent event) {
    if (_events.containsKey(event.signature)) {
      throw const FormatException('Repeated policy');
    }
    final root = _events.isEmpty;
    if (root != (event.action == 'create') || root && event.parent.isNotEmpty) {
      throw const FormatException('Invalid policy root');
    }
    final past = root ? <String>{} : _parents(event.parent, event.clock);
    _events[event.signature] = event;
    _past[event.signature] = past;
    _tips.removeAll(event.parent.split('.'));
    _tips.add(event.signature);
    if (event.action == 'role') {
      (_roles[event.args[0] as String] ??= []).add(event);
    }
    if (event.action == 'close') _closures.add(event.signature);
  }

  /// Берём только те решения по этому участнику, которые ещё не были
  /// пересмотрены в своей ветке. Длина ветки и время на устройстве не важны.
  List<PlaylistEvent> decisions(String peer, [Set<String>? visible]) {
    final choices = <PlaylistEvent>[];
    for (final event in (_roles[peer] ?? const <PlaylistEvent>[]).reversed) {
      if (visible != null && !visible.contains(event.signature)) continue;
      if (!choices.any(
        (later) => _past[later.signature]!.contains(event.signature),
      )) {
        choices.add(event);
      }
    }
    return choices;
  }

  bool conflicting(List<PlaylistEvent> choices) =>
      choices.map((e) => e.args[2]).toSet().length > 1;

  bool resolves(PlaylistEvent event) =>
      event.action == 'role' &&
      conflicting(decisions(event.args[0] as String, _past[event.signature]!));

  MemberRole? effective(List<PlaylistEvent> choices) {
    if (choices.isEmpty || choices.any((e) => e.args[2] == null)) return null;
    if (choices.any((e) => e.args[2] == MemberRole.listener.name)) {
      return MemberRole.listener;
    }
    return MemberRole.editor;
  }

  Set<String> checkEdit(PlaylistEvent edit, String owner) {
    final visible = _parents(edit.parent, edit.clock);
    if (edit.author != owner &&
        effective(decisions(edit.author, visible)) != MemberRole.editor) {
      throw const FormatException('Unauthorized edit');
    }
    return visible;
  }

  // Для исключённого участника достаточно доказательства действующего
  // отзыва и его предков. Более поздние назначения других людей не нужны.
  Set<String> denial(String peer) {
    final stops = decisions(peer)
        .where((e) => e.args[2] == null)
        .map((e) => e.signature);
    final proofs = stops.isEmpty ? _closures : stops;
    return {
      for (final id in proofs) ...{id, ..._past[id]!},
    };
  }
}
