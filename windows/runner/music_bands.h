#ifndef RUNNER_MUSIC_BANDS_H_
#define RUNNER_MUSIC_BANDS_H_

#include <algorithm>
#include <cmath>
#include <vector>

// Те же полосы и фильтры, что в music_bands.dart. Windows декодирует
// в исходной частоте, поэтому коэффициенты зависят от формата файла.
class MusicBands {
  struct Crossover {
    Crossover(double hz, double rate)
        : g(std::tan(3.141592653589793 * (std::min)(hz / rate, 0.49))),
          gain(1 / (1 + g * (g + std::sqrt(2.0)))) {}
    double g, gain;
    double s1 = 0, s2 = 0, low = 0, high = 0;

    void Split(double sample) {
      const double band = (s1 + g * (sample - s2)) * gain;
      low = s2 + g * band;
      high = sample - std::sqrt(2.0) * band - low;
      s1 = 2 * band - s1;
      s2 = 2 * low - s2;
    }
  };

  struct Channel {
    explicit Channel(double rate) : bass(180, rate), treble(2400, rate) {}
    Crossover bass, treble;
  };

  std::vector<Channel> channels_;
  double bass_ = 0, mid_ = 0, high_ = 0;

 public:
  MusicBands(size_t channels, double rate) : channels_(channels, Channel(rate)) {}

  void Add(size_t channel, double sample) {
    auto& filters = channels_[channel];
    filters.bass.Split(sample);
    filters.treble.Split(filters.bass.high);
    const double bass = filters.bass.low;
    const double mid = filters.treble.low;
    const double high = filters.treble.high;
    bass_ += bass * bass;
    mid_ += mid * mid;
    high_ += high * high;
  }

  void Flush(std::vector<double>& output, size_t count) {
    const double n = static_cast<double>(count);
    output.push_back(std::sqrt(bass_ / n));
    output.push_back(std::sqrt(mid_ / n));
    output.push_back(std::sqrt(high_ / n));
    bass_ = mid_ = high_ = 0;
  }
};

#endif
