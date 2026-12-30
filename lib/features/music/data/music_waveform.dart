import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'music_bands.dart';
import 'music_process.dart';

/// Амплитуда стереозвука каждые 20 мс, без хранения декодированного трека.
class MusicWaveform {
  Float32List _levels = Float32List(0);
  Float32List _bands = Float32List(0);
  int _length = 0;
  Float32List get levels => Float32List.sublistView(_levels, 0, _length);

  void addLevels(Iterable<double> values) {
    for (final value in values) {
      addLevel(value);
    }
  }

  void addLevel(double value, [MusicBands bands = silentBands]) {
    if (_length == _levels.length) {
      _levels = Float32List(max(1024, _length * 2))..setAll(0, _levels);
      _bands = Float32List(_levels.length * 3)..setAll(0, _bands);
    }
    final offset = _length * 3;
    _bands[offset] = bands.bass;
    _bands[offset + 1] = bands.mid;
    _bands[offset + 2] = bands.high;
    _levels[_length++] = value;
  }

  void _clear() {
    _length = 0;
    _bands = Float32List(0);
    _levels = Float32List(0);
  }

  Process? _process;
  bool _cancelled = false;
  static const _channel = MethodChannel('dev.soyjanks.walone/desktop');
  static int _nextID = 0;
  String? _nativeID;

  Future<void> _loadWindows(String path) async {
    final id = _nativeID = '${++_nextID}';
    try {
      await _channel.invokeMethod<void>('startWaveform', {
        'id': id,
        'path': path,
      });
      final deadline = Stopwatch()..start();
      while (!_cancelled && deadline.elapsed < const Duration(minutes: 2)) {
        final data = await _channel.invokeMapMethod<String, dynamic>(
          'readWaveform',
          id,
        );
        if (_cancelled) return;
        if (data == null || data['failed'] == true) {
          _clear();
          return;
        }
        final levels = (data['levels'] as List).cast<double>();
        final bands = (data['bands'] as List?)?.cast<double>();
        if (bands == null || bands.length != 3 * levels.length) {
          addLevels(levels);
        } else {
          for (var i = 0; i < levels.length; i++) {
            addLevel(levels[i], (
              bass: bands[i * 3],
              mid: bands[i * 3 + 1],
              high: bands[i * 3 + 2],
            ));
          }
        }
        if (data['done'] == true) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    } finally {
      await _channel.invokeMethod<void>('stopWaveform', id);
      _nativeID = null;
    }
  }

  Future<void> load(String path) async {
    if (_cancelled) return;
    Timer? deadline;
    try {
      if (defaultTargetPlatform == TargetPlatform.windows) {
        await _loadWindows(path);
        return;
      }
      final executable = await MusicProcess.executable('ffmpeg');
      if (_cancelled) return;
      final process = await Process.start(executable, [
        '-nostdin',
        '-v',
        'error',
        '-threads',
        '1',
        '-i',
        path,
        '-t',
        '21600',
        '-vn',
        '-ac',
        '2',
        '-ar',
        '$analysisRate',
        '-f',
        'u8',
        'pipe:1',
      ]);
      _process = process;
      if (_cancelled) process.kill();
      deadline = Timer(const Duration(minutes: 2), cancel);
      final errors = process.stderr.drain<void>();
      await for (final frame in analyzeStereo(process.stdout)) {
        if (!_cancelled) addLevel(frame.level, frame.bands);
      }
      final code = await process.exitCode;
      await errors;
      if (code != 0) _clear();
    } catch (_) {
      // Отказ декодера визуализации не мешает воспроизведению музыки.
      _clear();
    } finally {
      deadline?.cancel();
      _process = null;
    }
  }

  void cancel() {
    _cancelled = true;
    _process?.kill();
    final id = _nativeID;
    if (id != null) {
      unawaited(
        _channel
            .invokeMethod<void>('stopWaveform', id)
            .catchError((Object _) {}),
      );
    }
    _clear();
  }

  /// Интерполяция по позиции плеера без отдельного таймера. Короткий
  /// спад сглаживает движение, не задерживая начало удара.
  MusicBands bandsAt(double seconds) {
    final position = seconds * 50;
    if (position < 0 || position >= _length) return silentBands;
    final index = position.floor();
    final fraction = position - index;
    double band(int channel, double sensitivity, int decay) {
      final offset = index * 3 + channel;
      var value = _bands[offset];
      if (index + 1 < _length) {
        value += (_bands[offset + 3] - value) * fraction;
      }
      for (var i = 0; i < decay && i <= index; i++) {
        value = max(
          value,
          _bands[offset - 3 * i] * (1 - (i + fraction) / decay),
        );
      }
      final level = max(0.0, value - .004) * sensitivity;
      return level / (1 + level);
    }

    return (bass: band(0, 7, 7), mid: band(1, 10, 10), high: band(2, 24, 5));
  }

  /// Сила недавнего акцента. Считаем от позиции, чтобы при перемотке
  /// не оставалось послесвечения от предыдущего фрагмента.
  double pulse(double seconds) {
    final position = seconds * 50;
    if (position < 0 || position >= _length) return 0;
    final last = min(position.ceil(), _length - 1);
    var peak = 0.0;
    // Берём следующий блок (до 20 мс), чтобы пик совпал с атакой звука.
    const decay = 9; // 180 мс до полного затухания.
    for (var i = last; i >= 1 && position - i < decay; i--) {
      final level = _levels[i];
      if (level < .02 || level <= _levels[i - 1]) continue;
      // За 80 мс предыдущий удар успевает выйти из среднего даже при частом ритме.
      final start = max(0, i - 4);
      var mean = 0.0;
      for (var j = start; j < i; j++) {
        mean += _levels[j];
      }
      mean /= i - start;
      // Отсекаем мелкие колебания и медленное нарастание громкости.
      final rise = min(level - 1.15 * mean, 2 * (level - _levels[i - 1]));
      if (rise <= 0) continue;
      // Подчёркиваем средние удары, сохраняя различия между сильными.
      final accent = (rise / (mean + .08)).clamp(0.0, 1.0);
      final strength = accent * (2 - accent);
      final age = position - i;
      final fade = 1 - age / decay;
      final envelope = age < 0 ? 1 + age : fade * fade;
      peak = max(peak, strength * envelope);
    }
    return peak;
  }

  List<double> bars(double seconds, double volume) => List.generate(5, (bar) {
    final index = (seconds * 50).floor() - (4 - bar) * 2;
    if (index < 0 || index >= _length) return 0.0;
    return (sqrt(_levels[index] * volume.clamp(0, 1)) * 1.8).clamp(0.0, 1.0);
  });
}
