import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

typedef AvailableBytes = Future<int?> Function(Directory directory);

Future<int?> availableBytes(Directory directory) async {
  const storage = MethodChannel('dev.soyjanks.walone/storage');
  try {
    final bytes = await storage.invokeMethod<int>(
      'availableBytes',
      directory.path,
    );
    return bytes != null && bytes >= 0 ? bytes : null;
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  }
}

/// Локальная оценка. На другую установку уходят только запросы файлов.
class LibrarySpace {
  LibrarySpace(this.directory, this._available);

  // Оставляем место для SQLite, журнала и временных файлов.
  static const reserve = 32 * 1024 * 1024;
  final Directory directory;
  final AvailableBytes _available;

  int requiredBytes = 0;
  int deferredBytes = 0;
  final deferred = <String>[];
  int? _free;
  int? get shortage =>
      _free == null ? null : max(0, deferredBytes + reserve - _free!);
  int? initialShortage;

  Future<void> prepare(int bytes) async {
    requiredBytes = bytes;
    if (bytes == 0) return;
    _free = await _available(directory);
    if (_free != null) initialShortage = max(0, bytes + reserve - _free!);
  }

  Future<bool> request(String id, int bytes) async {
    if (bytes == 0) return true;
    final free = await _available(directory);
    if (free != null) _free = min(_free ?? free, free);
    if (_free != null && bytes + reserve > _free!) {
      deferred.add(id);
      deferredBytes += bytes;
      return false;
    }
    if (_free != null) _free = _free! - bytes;
    return true;
  }
}
