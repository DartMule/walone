import 'dart:math';

const analysisRate = 16000;

typedef MusicBands = ({double bass, double mid, double high});
const silentBands = (bass: 0.0, mid: 0.0, high: 0.0);
typedef MusicFrame = ({double level, MusicBands bands});

/// Два фильтра Баттерворта второго порядка на каждый канал. Состояние
/// сохраняется между блоками PCM, даже если пакет закончился внутри кадра.
class _Crossover {
  _Crossover(double frequency, int rate) : g = tan(pi * frequency / rate);
  final double g;
  late final double gain = 1 / (1 + g * (g + sqrt2));
  double _s1 = 0, _s2 = 0;
  double low = 0, high = 0;

  void split(double sample) {
    final band = (_s1 + g * (sample - _s2)) * gain;
    low = _s2 + g * band;
    high = sample - sqrt2 * band - low;
    _s1 = 2 * band - _s1;
    _s2 = 2 * low - _s2;
  }
}

class _Channel {
  _Channel(int rate)
    : bass = _Crossover(180, rate),
      treble = _Crossover(2400, rate);
  final _Crossover bass, treble;
}

/// RMS стерео за 20 мс. Энергию считаем до объединения каналов,
/// чтобы противофазный сигнал не пропадал.
Stream<MusicFrame> analyzeStereo(Stream<List<int>> pcm) async* {
  final channels = [_Channel(analysisRate), _Channel(analysisRate)];
  var count = 0;
  var energy = 0.0, bass = 0.0, mid = 0.0, high = 0.0;
  MusicFrame frame() => (
    level: sqrt(energy / count),
    bands: (
      bass: sqrt(bass / count),
      mid: sqrt(mid / count),
      high: sqrt(high / count),
    ),
  );
  await for (final bytes in pcm) {
    for (final byte in bytes) {
      final sample = (byte - 128) / 128;
      final channel = channels[count % 2];
      final lo = channel.bass..split(sample);
      final hi = channel.treble..split(lo.high);
      energy += sample * sample;
      bass += lo.low * lo.low;
      mid += hi.low * hi.low;
      high += hi.high * hi.high;
      if (++count == analysisRate * 2 ~/ 50) {
        yield frame();
        count = 0;
        energy = bass = mid = high = 0;
      }
    }
  }
  if (count > 0) yield frame();
}
