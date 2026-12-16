import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

class SharedAudio {
  SharedAudio._(this._directory, this.files);

  static const channel = MethodChannel('dev.soyjanks.walone/share');
  final Directory _directory;
  final List<File> files;

  static Future<List<SharedAudio>> pending() async {
    final path = await channel.invokeMethod<String>('directory');
    if (path == null) return [];
    final root = Directory(path);
    if (!await root.exists()) return [];
    final batches = <SharedAudio>[];
    await for (final entry in root.list(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (RegExp(r'^\.[\da-fA-F-]{36}\.partial$').hasMatch(name)) {
        if (DateTime.now().difference((await entry.stat()).modified) >
            const Duration(days: 1)) {
          await entry.delete(recursive: true);
        }
        continue;
      }
      if (!RegExp(r'^[\da-fA-F-]{36}$').hasMatch(name)) continue;
      final files = <File>[];
      // Each source has its own numbered folder, even for identical names.
      for (var i = 0; i < 50; i++) {
        final folder = Directory(p.join(entry.path, '$i'));
        if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          break;
        }
        final contents = await folder.list(followLinks: false).toList();
        if (contents.length != 1 || contents.single is! File) {
          throw const FormatException('Invalid audio batch');
        }
        files.add(contents.single as File);
      }
      if (files.isNotEmpty) batches.add(SharedAudio._(entry, files));
    }
    return batches;
  }

  Future<void> remove() => _directory.delete(recursive: true);
}
