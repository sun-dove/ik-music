#include "ik_impulse.h"
#include "ik_impulse_import.h"
#include "fftconvolver/AudioFFT.h"
#ifdef IK_ENABLE_VPF
#include "ik_vpf.h"
#include <mutex>
std::recursive_mutex& ik_effect_registration_mutex();
#endif

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <map>
#include <mutex>
#include <new>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace {
const size_t kMaximumFileBytes = 32 * 1024 * 1024;
const int kResampleRadius = 64;
const double kPi = 3.14159265358979323846;
std::mutex registryMutex;
std::map<int, std::shared_ptr<const IkImportedPreset>> importedPresets;

uint16_t read16(const unsigned char* data) {
  return static_cast<uint16_t>(data[0] | (data[1] << 8));
}

uint32_t read32(const unsigned char* data) {
  return uint32_t(data[0]) | (uint32_t(data[1]) << 8)
      | (uint32_t(data[2]) << 16) | (uint32_t(data[3]) << 24);
}

int readFile(const char* path, std::vector<unsigned char>& bytes) {
  if (!path || !*path) return 1;
#ifdef _WIN32
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, nullptr, 0);
  if (length == 0) return 1;
  std::vector<wchar_t> widePath(length);
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, widePath.data(), length)) return 1;
  FILE* file = _wfopen(widePath.data(), L"rb");
#else
  FILE* file = std::fopen(path, "rb");
#endif
  if (!file) return 1;
  std::unique_ptr<FILE, int (*)(FILE*)> stream(file, &std::fclose);
  if (std::fseek(file, 0, SEEK_END) != 0) return 1;
  const long lengthBytes = std::ftell(file);
  if (lengthBytes < 0 || std::fseek(file, 0, SEEK_SET) != 0) return 1;
  if (static_cast<size_t>(lengthBytes) > kMaximumFileBytes) return 4;
  bytes.resize(static_cast<size_t>(lengthBytes));
  if (std::fread(bytes.data(), 1, bytes.size(), file) != bytes.size()) return 1;
  // 拒绝读取期间增长或截断的文件，保证注册内容和幂等比较一致。
  if (std::fgetc(file) != EOF || std::ferror(file)) return 1;
  return 0;
}

int decodeWave(const std::vector<unsigned char>& bytes, int& rate,
               std::vector<float> (&channels)[2]) {
  if (bytes.size() < 12 || std::memcmp(bytes.data(), "RIFF", 4)
      || std::memcmp(bytes.data() + 8, "WAVE", 4)) return 2;
  const uint64_t riffEnd = uint64_t(read32(bytes.data() + 4)) + 8;
  if (riffEnd < 12 || riffEnd > bytes.size()) return 2;
  const unsigned char* format = nullptr;
  const unsigned char* samples = nullptr;
  size_t formatBytes = 0, sampleBytes = 0;
  size_t position = 12;
  while (position < riffEnd) {
    if (riffEnd - position < 8) return 2;
    const unsigned char* chunk = bytes.data() + position;
    const uint32_t size = read32(chunk + 4);
    position += 8;
    if (size > riffEnd - position) return 2;
    if (!std::memcmp(chunk, "fmt ", 4)) {
      if (format) return 2;
      format = bytes.data() + position;
      formatBytes = size;
    } else if (!std::memcmp(chunk, "data", 4)) {
      if (samples) return 2;
      samples = bytes.data() + position;
      sampleBytes = size;
    }
    position += size;
    if ((size & 1) && position < riffEnd) ++position;
  }
  if (!format || formatBytes < 16 || !samples || sampleBytes == 0) return 2;
  uint16_t encoding = read16(format);
  const uint16_t channelCount = read16(format + 2);
  const uint32_t sampleRate = read32(format + 4);
  const uint16_t blockBytes = read16(format + 12);
  const uint16_t bits = read16(format + 14);
  if (encoding == 0xfffe) {
    static const unsigned char guidTail[] = {0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71};
    if (formatBytes < 40 || read16(format + 16) < 22) return 2;
    if (read16(format + 18) != bits || read16(format + 26) != 0
        || std::memcmp(format + 28, guidTail, sizeof(guidTail))) return 3;
    encoding = read16(format + 24);
  }
  const bool pcm = encoding == 1 && (bits == 16 || bits == 24 || bits == 32);
  const bool floating = encoding == 3 && (bits == 32 || bits == 64);
  if ((!pcm && !floating) || (channelCount != 1 && channelCount != 2)
      || sampleRate < 8000 || sampleRate > 192000) return 3;
  const size_t sampleSize = bits / 8;
  if (blockBytes != sampleSize * channelCount || sampleBytes % blockBytes
      || read32(format + 8) != sampleRate * blockBytes) return 2;
  const size_t frames = sampleBytes / blockBytes;
  if (frames > static_cast<size_t>(sampleRate) * 10) return 4;
  rate = static_cast<int>(sampleRate);
  channels[0].resize(frames);
  channels[1].resize(frames);
  float peak = 0;
  for (size_t frame = 0; frame < frames; ++frame) {
    for (int channel = 0; channel < channelCount; ++channel) {
      const unsigned char* source = samples + frame * blockBytes + channel * sampleSize;
      double value;
      if (pcm) {
        int64_t integer = bits == 16 ? read16(source)
            : bits == 24 ? uint32_t(source[0]) | (uint32_t(source[1]) << 8) | (uint32_t(source[2]) << 16)
            : read32(source);
        const int64_t sign = int64_t(1) << (bits - 1);
        if (integer & sign) integer -= sign * 2;
        value = static_cast<double>(integer) / sign;
      } else if (bits == 32) {
        const uint32_t raw = read32(source);
        float decoded;
        std::memcpy(&decoded, &raw, sizeof(decoded));
        value = decoded;
      } else {
        const uint64_t raw = uint64_t(read32(source)) | (uint64_t(read32(source + 4)) << 32);
        std::memcpy(&value, &raw, sizeof(value));
      }
      if (!std::isfinite(value) || std::fabs(value) > std::numeric_limits<float>::max()) return 5;
      const float sample = static_cast<float>(value);
      channels[channel][frame] = sample;
      peak = std::max(peak, std::fabs(sample));
    }
  }
  if (peak == 0) return 5;
  if (channelCount == 1) channels[1] = channels[0];
  // 先做等比例缩放，避免极大或极小浮点核在 FFT 中溢出或消失。
  for (auto& channel : channels) {
    for (float& sample : channel) sample /= peak;
  }
  return 0;
}

double besselI0(double value) {
  double sum = 1, term = 1;
  for (int index = 1; index <= 32; ++index) {
    term *= value * value / (4.0 * index * index);
    sum += term;
    if (term < sum * 1e-16) break;
  }
  return sum;
}

void resample(const std::vector<float> (&source)[2], int sourceRate,
              IkImportedKernel& target) {
  if (sourceRate == target.rate) {
    target.channels[0] = source[0];
    target.channels[1] = source[1];
    return;
  }
  const double ratio = double(target.rate) / sourceRate;
  const double cutoff = std::min(1.0, ratio) * 0.98;
  int divisor = sourceRate, remainder = target.rate;
  while (remainder) {
    const int next = divisor % remainder;
    divisor = remainder;
    remainder = next;
  }
  const int phases = target.rate / divisor;
  const int taps = kResampleRadius * 2 + 1;
  std::vector<float> weights(static_cast<size_t>(phases) * taps);
  const double windowScale = besselI0(10);
  for (int phase = 0; phase < phases; ++phase) {
    const double fraction = double(phase) / phases;
    for (int tap = 0; tap < taps; ++tap) {
      const double distance = tap - kResampleRadius - fraction;
      if (std::fabs(distance) > kResampleRadius) continue;
      const double angle = kPi * cutoff * distance;
      const double sinc = std::fabs(angle) < 1e-12 ? 1 : std::sin(angle) / angle;
      const double unit = distance / kResampleRadius;
      const double window = besselI0(10 * std::sqrt(std::max(0.0, 1 - unit * unit))) / windowScale;
      weights[static_cast<size_t>(phase) * taps + tap] = static_cast<float>(cutoff / ratio * sinc * window);
    }
  }
  const size_t frames = static_cast<size_t>(std::ceil((source[0].size() + kResampleRadius) * ratio));
  target.channels[0].resize(frames);
  target.channels[1].resize(frames);
  for (size_t frame = 0; frame < frames; ++frame) {
    const int64_t position = static_cast<int64_t>(frame) * sourceRate;
    const int center = static_cast<int>(position / target.rate);
    const int phase = static_cast<int>(position % target.rate) / divisor;
    const float* coefficients = weights.data() + static_cast<size_t>(phase) * taps;
    double sum[2] = {};
    const int first = std::max(0, kResampleRadius - center);
    const int last = std::min(taps, static_cast<int>(source[0].size()) - center + kResampleRadius);
    for (int tap = first; tap < last; ++tap) {
      const size_t index = static_cast<size_t>(center + tap - kResampleRadius);
      sum[0] += double(source[0][index]) * coefficients[tap];
      sum[1] += double(source[1][index]) * coefficients[tap];
    }
    target.channels[0][frame] = static_cast<float>(sum[0]);
    target.channels[1][frame] = static_cast<float>(sum[1]);
  }
}

int normalize(IkImportedPreset& preset) {
  const size_t fftSize = 1048576;
  std::vector<float> padded(fftSize);
  std::vector<float> real(audiofft::AudioFFT::ComplexSize(fftSize));
  std::vector<float> imaginary(real.size());
  audiofft::AudioFFT fft;
  fft.init(fftSize);
  double maximumResponse = 0;
  for (auto& kernel : preset.kernels) {
    size_t peakFrame = 0;
    for (const auto& channel : kernel.channels) {
      const auto peak = std::max_element(channel.begin(), channel.end(),
          [](float a, float b) { return std::fabs(a) < std::fabs(b); });
      peakFrame = std::max(peakFrame, static_cast<size_t>(peak - channel.begin()));
      std::fill(padded.begin(), padded.end(), 0);
      std::copy(channel.begin(), channel.end(), padded.begin());
      fft.fft(padded.data(), real.data(), imaginary.data());
      for (size_t bin = 0; bin < real.size(); ++bin) {
        const double magnitude = std::hypot(double(real[bin]), double(imaginary[bin]));
        if (!std::isfinite(magnitude)) return 5;
        maximumResponse = std::max(maximumResponse, magnitude);
      }
    }
    kernel.delayMicroseconds = static_cast<int>(std::llround(double(peakFrame) * 1000000 / kernel.rate));
  }
  if (maximumResponse <= 0) return 5;
  const float gain = static_cast<float>(std::pow(10.0, -1.0 / 20) / maximumResponse);
  for (auto& kernel : preset.kernels) kernel.gain = gain;
  return 0;
}
}  // namespace

std::shared_ptr<const IkImportedPreset> ik_impulse_find_imported(int presetId) {
  std::lock_guard<std::mutex> lock(registryMutex);
  const auto found = importedPresets.find(presetId);
  return found == importedPresets.end() ? nullptr : found->second;
}

int ik_impulse_read_imported(const char* path,
                            std::shared_ptr<const IkImportedPreset>& result) {
  try {
    std::shared_ptr<IkImportedPreset> imported(new IkImportedPreset);
    int status = readFile(path, imported->original);
    if (status) return status;
    int sourceRate = 0;
    std::vector<float> source[2];
    status = decodeWave(imported->original, sourceRate, source);
    if (status) return status;
    imported->kernels[0].rate = 44100;
    imported->kernels[1].rate = 48000;
    for (auto& kernel : imported->kernels) resample(source, sourceRate, kernel);
    status = normalize(*imported);
    if (status) return status;
    result = imported;
    return 0;
  } catch (const std::bad_alloc&) {
    return 6;
  } catch (...) {
    return 2;
  }
}

int ik_impulse_import_version(void) { return 1; }

int ik_impulse_import_file(int presetId, const char* path) {
  if (presetId >= 0 || presetId == std::numeric_limits<int>::min()) return 7;
#ifdef IK_ENABLE_VPF
  std::lock_guard<std::recursive_mutex> registration(ik_effect_registration_mutex());
  if (ik_vpf_has_imported(presetId)) return 8;
#endif
  try {
    std::shared_ptr<IkImportedPreset> imported(new IkImportedPreset);
    int result = readFile(path, imported->original);
    if (result) return result;
    const auto previous = ik_impulse_find_imported(presetId);
    if (previous) return previous->original == imported->original ? 0 : 8;
    int sourceRate = 0;
    std::vector<float> source[2];
    result = decodeWave(imported->original, sourceRate, source);
    if (result) return result;
    imported->kernels[0].rate = 44100;
    imported->kernels[1].rate = 48000;
    for (auto& kernel : imported->kernels) resample(source, sourceRate, kernel);
    result = normalize(*imported);
    if (result) return result;
    std::lock_guard<std::mutex> lock(registryMutex);
    const auto inserted = importedPresets.emplace(presetId, imported);
    return inserted.second || inserted.first->second->original == imported->original ? 0 : 8;
  } catch (const std::bad_alloc&) {
    return 6;
  } catch (...) {
    return 2;
  }
}

void ik_impulse_remove_imported(int presetId) {
#ifdef IK_ENABLE_VPF
  std::lock_guard<std::recursive_mutex> registration(ik_effect_registration_mutex());
#endif
  std::lock_guard<std::mutex> lock(registryMutex);
  importedPresets.erase(presetId);
}
