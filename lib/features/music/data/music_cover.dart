import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'music_process.dart';

Future<Uint8List?> readMusicCover(String path) async {
  Process? process;
  Timer? timeout;
  try {
    if (!await File(path).exists()) return null;
    final executable = await MusicProcess.executable('ffmpeg');
    final decoder = process = await Process.start(executable, [
      '-nostdin',
      '-v',
      'error',
      '-protocol_whitelist',
      'file,pipe',
      '-i',
      path,
      '-map',
      // Исключаем обычное видео. Выбор по disp доступен лишь с FFmpeg 7.1.
      '0:v',
      '-map',
      '-0:V',
      '-frames:v',
      '1',
      '-vf',
      'scale=1200:1200:force_original_aspect_ratio=decrease',
      '-c:v',
      'mjpeg',
      '-q:v',
      '2',
      '-f',
      'image2pipe',
      'pipe:1',
    ]);
    timeout = Timer(const Duration(seconds: 5), () => decoder.kill());
    unawaited(decoder.stderr.drain<void>());
    final bytes = BytesBuilder(copy: false);
    await decoder.stdout.forEach(bytes.add);
    if (await decoder.exitCode == 0 && bytes.isNotEmpty) {
      return bytes.takeBytes();
    }
  } catch (_) {
    // Без FFmpeg или встроенной картинки плеер рисует свою обложку.
    process?.kill();
  } finally {
    timeout?.cancel();
  }
  return null;
}
