import 'package:uuid/uuid.dart';

import '../../../core/storage.dart';
import '../domain/import.dart';
import 'public_media.dart';

List<MusicLink> parseBatch(String input, {bool other = false}) {
  final unique = <String, MusicLink>{};
  for (final line in input.trim().split(RegExp(r'\s+'))) {
    if (line.length > 4096) {
      throw const FormatException('Слишком длинная ссылка');
    }
    final MusicLink link;
    if (other) {
      final uri = mediaUri(line);
      final url = uri.toString();
      link = MusicLink(provider: ImportProvider.web, url: url, id: url);
    } else {
      link = MusicLink.detect(line);
    }
    unique[link.url] = link;
    if (unique.length > 100) {
      throw const FormatException('За один раз можно добавить до 100 ссылок');
    }
  }
  return unique.values.toList();
}

class ImportJob {
  ImportJob(
    this.link,
    this.limit,
    this.target, {
    this.follow = false,
    this.browser,
    this.online = false,
    this.checked,
  });
  final MusicLink link;
  final int limit;
  final String? target;
  final bool follow;
  final String? browser;
  final bool online;
  DateTime? checked;
  // Удаление из медиатеки не сбрасывает историю подписки.
  final seen = <String>{};

  static bool canSave(MusicLink link) =>
      link.provider == ImportProvider.youtube ||
      link.provider == ImportProvider.soundcloud;
  bool get persistent => canSave(link) && browser == null;
  bool get due =>
      checked == null ||
      DateTime.now().difference(checked!) >= const Duration(hours: 6);

  factory ImportJob.create(
    MusicLink link,
    int limit,
    String? destination, {
    bool follow = false,
    String? browser,
    bool online = false,
  }) {
    final separate =
        canSave(link) &&
        (link.playlist || link.provider == ImportProvider.youtube);
    return ImportJob(
      link,
      limit,
      separate ? const Uuid().v4() : destination,
      follow: follow && link.playlist && canSave(link) && browser == null,
      browser: link.provider == ImportProvider.youtube ? browser : null,
      online: link.provider == ImportProvider.spotify && online,
    );
  }

  Map<String, dynamic> toJson() => {
    'url': link.url,
    'limit': limit,
    'target': target,
    'follow': follow,
    'checked': checked?.toUtc().toIso8601String(),
    if (follow) 'seen': seen.toList(),
  };

  factory ImportJob.read(Map<String, dynamic> json) {
    final link = MusicLink.detect(json['url'] as String);
    final limit = json['limit'] as int;
    final target = json['target'] as String?;
    final follow = json['follow'] == true;
    if (!canSave(link) ||
        limit < 0 ||
        limit > 100000 ||
        (follow && !link.playlist) ||
        ((link.playlist || link.provider == ImportProvider.youtube) &&
            (target == null || !Uuid.isValidUUID(fromString: target)))) {
      throw const FormatException();
    }
    return ImportJob(
      link,
      limit,
      target,
      follow: follow,
      checked: DateTime.tryParse(json['checked'] as String? ?? ''),
    )..seen.addAll((json['seen'] as List<dynamic>? ?? const []).cast<String>());
  }
}

class ImportQueue {
  JsonStore? _store;
  final pending = <ImportJob>[];
  final subscriptions = <ImportJob>[];

  Future<void> restore(JsonStore store) async {
    final data = await store.read();
    List<ImportJob> read(String key) => (data?[key] as List? ?? [])
        .cast<Map<String, dynamic>>()
        .map(ImportJob.read)
        .toList();
    final jobs = read('pending');
    final follows = read('subscriptions');
    if (jobs.length > 100 || follows.any((job) => !job.follow)) {
      throw const FormatException();
    }
    pending.addAll(jobs);
    subscriptions.addAll(follows);
    _store = store;
  }

  Future<void> save() async {
    await _store?.write({
      'pending': [
        for (final job in pending)
          if (job.persistent) job.toJson(),
      ],
      'subscriptions': [for (final job in subscriptions) job.toJson()],
    });
  }
}
