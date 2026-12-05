#define NOMINMAX
#include <windows.h>
#include <bcrypt.h>

#include "ik_kugou_worker_protocol.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <memory>
#include <string>
#include <vector>

namespace {

using namespace ik_kugou;
constexpr float kCanary = 1234.5f;
constexpr size_t kGuardSamples = 32;
constexpr unsigned char kVerifiedHash[32] = {
    0x97, 0x7d, 0x6f, 0xd4, 0xa6, 0xe4, 0xaf, 0x2c,
    0x86, 0xbc, 0x5c, 0xc4, 0x0d, 0xf3, 0xd7, 0x72,
    0xf1, 0x53, 0x1f, 0x1f, 0xaa, 0x3f, 0xc0, 0x6d,
    0x35, 0xe8, 0xce, 0x67, 0xa1, 0x34, 0x6e, 0xb9};

bool readExact(HANDLE pipe, void* data, size_t bytes) {
  auto* next = static_cast<unsigned char*>(data);
  while (bytes != 0) {
    DWORD count = 0;
    if (!ReadFile(pipe, next, static_cast<DWORD>(bytes), &count, nullptr) || count == 0) return false;
    next += count;
    bytes -= count;
  }
  return true;
}

bool writeExact(HANDLE pipe, const void* data, size_t bytes) {
  const auto* next = static_cast<const unsigned char*>(data);
  while (bytes != 0) {
    DWORD count = 0;
    if (!WriteFile(pipe, next, static_cast<DWORD>(bytes), &count, nullptr) || count == 0) return false;
    next += count;
    bytes -= count;
  }
  return true;
}

bool verifiedEngine(const std::wstring& path) {
  if (!std::filesystem::path(path).is_absolute()) return false;
  std::ifstream file(std::filesystem::path(path), std::ios::binary);
  if (!file) return false;
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) < 0) return false;
  bool valid = BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) >= 0;
  std::array<unsigned char, 65536> buffer{};
  while (valid && file) {
    file.read(reinterpret_cast<char*>(buffer.data()), buffer.size());
    const auto count = static_cast<ULONG>(file.gcount());
    if (count != 0) valid = BCryptHashData(hash, buffer.data(), count, 0) >= 0;
  }
  std::array<unsigned char, 32> digest{};
  valid = valid && !file.bad() && BCryptFinishHash(hash, digest.data(), static_cast<ULONG>(digest.size()), 0) >= 0;
  if (hash) BCryptDestroyHash(hash);
  BCryptCloseAlgorithmProvider(algorithm, 0);
  return valid && std::memcmp(digest.data(), kVerifiedHash, digest.size()) == 0;
}

bool regularFile(const std::wstring& path) {
  if (path.empty() || !std::filesystem::path(path).is_absolute()) return false;
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_DIRECTORY);
}

bool waveHeader(const std::wstring& path) {
  std::ifstream file(std::filesystem::path(path), std::ios::binary);
  std::array<unsigned char, 12> header{};
  if (!file.read(reinterpret_cast<char*>(header.data()), header.size()) ||
      std::memcmp(header.data(), "RIFF", 4) != 0 || std::memcmp(header.data() + 8, "WAVE", 4) != 0) return false;
  uint32_t contentBytes = 0;
  std::memcpy(&contentBytes, header.data() + 4, sizeof(contentBytes));
  file.seekg(0, std::ios::end);
  return contentBytes >= 4 && uint64_t(contentBytes) + 8 == static_cast<uint64_t>(file.tellg());
}

class Engine {
 public:
  ~Engine() {
    if (object_ && release_) release_(object_);
    if (module_) FreeLibrary(module_);
  }

  int initialize(uint32_t rate, uint32_t type, const std::wstring& dllPath,
                 const std::wstring& vpfPath, const std::wstring& irsPath) {
    if ((rate != 44100 && rate != 48000) || (type != 1 && type != 9)) return kInvalidRequest;
    if (type == 9 && !regularFile(vpfPath)) return kInvalidRequest;
    if (!irsPath.empty() && (!regularFile(irsPath) || !waveHeader(irsPath))) return kInvalidRequest;
    if (!verifiedEngine(dllPath)) return kUnsupportedEngine;
    module_ = LoadLibraryExW(dllPath.c_str(), nullptr,
                             LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!module_) return kLoadFailed;
    auto create = reinterpret_cast<Create>(GetProcAddress(module_,
        "?CreateAudioEffect@DSPPlugin@@SA_NIPEB_W0_NPEAPEAV1@PEBUThreeDLiyinPlusParams@audio_effect@@@Z"));
    release_ = reinterpret_cast<Release>(GetProcAddress(module_, "?Release@DSPPlugin@@QEBA_NXZ"));
    if (!create || !release_) return kUnsupportedEngine;
    if (!create(type == 1 ? 0x39 : 0x20000, irsPath.c_str(), vpfPath.c_str(), true, &object_, nullptr) || !object_) {
      return kCreateFailed;
    }
    auto** table = *reinterpret_cast<void***>(object_);
    const auto base = reinterpret_cast<uintptr_t>(module_);
    if (reinterpret_cast<uintptr_t>(table) != base + 0x1d5478 ||
        reinterpret_cast<uintptr_t>(table[0x30 / 8]) != base + 0x6f7c ||
        reinterpret_cast<uintptr_t>(table[0x138 / 8]) != base + 0x9a64 ||
        reinterpret_cast<uintptr_t>(table[0x168 / 8]) != base + 0x98a4) return kUnsupportedEngine;
    process_ = reinterpret_cast<Process>(table[0x168 / 8]);
    flush_ = reinterpret_cast<Flush>(table[0x138 / 8]);
    reinterpret_cast<Enable>(table[0x30 / 8])(object_, true);
    rate_ = rate;
    if (type == 9) {
      // 已验证版本的 CAudioEffect 包装层没有传入采样率。
      // 使用原 ViperWrapper 控制方法设置实际 PCM 格式，方法内部持锁并重置滤波器。
      auto* effect = *reinterpret_cast<unsigned char**>(static_cast<unsigned char*>(object_) + 0x90);
      if (!effect) return kCreateFailed;
      auto* wrapper = *reinterpret_cast<unsigned char**>(effect + 0x10);
      if (!wrapper) return kCreateFailed;
      auto* core = *reinterpret_cast<unsigned char**>(wrapper + 0x28);
      if (!core) return kCreateFailed;
      using SetControl = void(__cdecl*)(void*, uint32_t, uint32_t);
      reinterpret_cast<SetControl>(base + 0x47ed0)(wrapper, 0x9002, rate_);
      if (*reinterpret_cast<uint32_t*>(core + 8) != rate_) return kProcessingFailed;
    }
    const int calibrated = calibrate();
    if (calibrated != kSuccess) return calibrated;
    reset();
    return kSuccess;
  }

  void reset() {
    flush_(object_, 0, static_cast<double>(rate_));
    pendingFrames_ = 0;
    outputReadFrame_ = 0;
    output_.fill(0);
    input_.fill(0);
    streamFrames_ = 0;
  }

  bool process(float* samples, uint32_t frames) {
    for (uint32_t frame = 0; frame < frames; ++frame) {
      for (size_t channel = 0; channel < 2; ++channel) {
        const float value = samples[frame * 2 + channel];
        if (!std::isfinite(value)) return false;
        input_[pendingFrames_ * 2 + channel] = value;
        samples[frame * 2 + channel] = output_[outputReadFrame_ * 2 + channel];
      }
      ++pendingFrames_;
      ++outputReadFrame_;
      if (pendingFrames_ == kBlockFrames) {
        if (!runBlock(input_.data(), output_.data(), streamFrames_)) return false;
        pendingFrames_ = 0;
        outputReadFrame_ = 0;
        streamFrames_ += kBlockFrames;
      }
    }
    return true;
  }

  uint32_t delayFrames() const { return delayFrames_; }
  uint32_t tailFrames() const { return tailFrames_; }

 private:
  using Create = bool(__cdecl*)(unsigned int, const wchar_t*, const wchar_t*, bool, void**, const void*);
  using Release = bool(__cdecl*)(void*);
  using Enable = bool(__cdecl*)(void*, bool);
  using Flush = void(__cdecl*)(void*, int64_t, double);
  using Process = int(__cdecl*)(void*, float*, int, int, int, int, int64_t, bool);

  bool runBlock(const float* input, float* output, uint64_t position) {
    guarded_.fill(kCanary);
    float* pcm = guarded_.data() + kGuardSamples;
    std::copy_n(input, kBlockFrames * 2, pcm);
    const int frames = process_(object_, pcm, 2, kBlockFrames, kBlockFrames, rate_,
                                static_cast<int64_t>(position * 10000000 / rate_), false);
    if (frames != kBlockFrames) return false;
    for (size_t index = 0; index < kGuardSamples; ++index) {
      if (guarded_[index] != kCanary || guarded_[kGuardSamples + kBlockFrames * 2 + index] != kCanary) return false;
    }
    for (size_t index = 0; index < kBlockFrames * 2; ++index) {
      if (!std::isfinite(pcm[index])) return false;
      output[index] = pcm[index];
    }
    return true;
  }

  int calibrate() {
    uint32_t peakFrame = 0;
    uint32_t lastActiveFrame = 0;
    const uint32_t blocks = (rate_ * 8 + kBlockFrames - 1) / kBlockFrames;
    for (size_t channel = 0; channel < 2; ++channel) {
      flush_(object_, 0, static_cast<double>(rate_));
      std::array<float, kBlockFrames * 2> input{};
      std::array<float, kBlockFrames * 2> output{};
      std::vector<float> response;
      response.reserve(blocks * output.size());
      input[channel] = 0.25f;
      for (uint32_t block = 0; block < blocks; ++block) {
        if (!runBlock(input.data(), output.data(), block * kBlockFrames)) return kProcessingFailed;
        input.fill(0);
        response.insert(response.end(), output.begin(), output.end());
      }
      // 原 VPF 引擎的 int16 反馈滤波器可能留下恒定的小量化偏置。
      // 末段须已收敛，尾部按相对该稳定值的动态响应测量。
      std::array<float, 2> baseline{};
      const size_t quietStart = response.size() - 16 * output.size();
      for (size_t index = quietStart; index < response.size(); ++index) {
        baseline[index % 2] += response[index] / (16 * kBlockFrames);
      }
      for (size_t index = quietStart; index < response.size(); ++index) {
        if (std::fabs(response[index] - baseline[index % 2]) > 1e-4f ||
            std::fabs(baseline[index % 2]) > 0.01f) return kUnboundedTail;
      }
      float peak = 0;
      uint32_t channelPeakFrame = 0;
      for (size_t index = 0; index < response.size(); ++index) {
        const float magnitude = std::fabs(response[index] - baseline[index % 2]);
        const uint32_t frame = static_cast<uint32_t>(index / 2);
        if (magnitude > peak) {
          peak = magnitude;
          channelPeakFrame = frame;
        }
        if (magnitude > 1e-4f) {
          lastActiveFrame = std::max(lastActiveFrame, frame);
        }
      }
      if (peak <= 1e-6f) return kProcessingFailed;
      peakFrame = std::max(peakFrame, channelPeakFrame);
    }
    delayFrames_ = peakFrame + kBlockFrames;
    tailFrames_ = lastActiveFrame + 1 + kBlockFrames;
    return kSuccess;
  }

  HMODULE module_ = nullptr;
  void* object_ = nullptr;
  Release release_ = nullptr;
  Process process_ = nullptr;
  Flush flush_ = nullptr;
  uint32_t rate_ = 0;
  uint32_t delayFrames_ = 0;
  uint32_t tailFrames_ = 0;
  uint32_t pendingFrames_ = 0;
  uint32_t outputReadFrame_ = 0;
  uint64_t streamFrames_ = 0;
  std::array<float, kBlockFrames * 2> input_{};
  std::array<float, kBlockFrames * 2> output_{};
  std::array<float, kBlockFrames * 2 + kGuardSamples * 2> guarded_{};
};

bool parsePaths(const std::vector<unsigned char>& payload, std::array<std::wstring, 3>& paths) {
  if (payload.size() < sizeof(InitializePaths)) return false;
  InitializePaths lengths{};
  std::memcpy(&lengths, payload.data(), sizeof(lengths));
  const uint32_t counts[] = {lengths.dllCharacters, lengths.vpfCharacters, lengths.irsCharacters};
  size_t expected = sizeof(lengths);
  for (uint32_t count : counts) {
    if (count > 32767) return false;
    expected += count * sizeof(wchar_t);
  }
  if (expected != payload.size()) return false;
  size_t offset = sizeof(lengths);
  for (size_t index = 0; index < paths.size(); ++index) {
    paths[index].resize(counts[index]);
    std::memcpy(paths[index].data(), payload.data() + offset, counts[index] * sizeof(wchar_t));
    if (paths[index].find(L'\0') != std::wstring::npos) return false;
    offset += counts[index] * sizeof(wchar_t);
  }
  return true;
}

int run() {
  HANDLE input = GetStdHandle(STD_INPUT_HANDLE);
  HANDLE output = GetStdHandle(STD_OUTPUT_HANDLE);
  std::unique_ptr<Engine> engine;
  std::array<float, kMaximumFrames * 2> samples{};
  Request request{};
  while (readExact(input, &request, sizeof(request))) {
    Response response{};
    response.command = request.command;
    if (request.magic != kMagic || request.version != kVersion || request.reserved != 0) return 1;
    if (request.command == kInitialize) {
      if (engine || request.payloadBytes > 12 + 3 * 32767 * 2) return 1;
      std::vector<unsigned char> payload(request.payloadBytes);
      if (!readExact(input, payload.data(), payload.size())) return 1;
      std::array<std::wstring, 3> paths;
      response.status = kInvalidRequest;
      if (parsePaths(payload, paths)) {
        auto candidate = std::make_unique<Engine>();
        response.status = candidate->initialize(request.sampleRate, request.effectType, paths[0], paths[1], paths[2]);
        if (response.status == kSuccess) engine = std::move(candidate);
      }
    } else if (request.command == kProcess) {
      if (!engine || request.frames == 0 || request.frames > kMaximumFrames ||
          request.payloadBytes != request.frames * 2 * sizeof(float)) return 1;
      if (!readExact(input, samples.data(), request.payloadBytes)) return 1;
      response.status = engine->process(samples.data(), request.frames) ? kSuccess : kProcessingFailed;
      if (response.status == kSuccess) {
        response.frames = request.frames;
        response.payloadBytes = request.payloadBytes;
      }
    } else if (request.command == kReset) {
      if (!engine || request.payloadBytes != 0) return 1;
      engine->reset();
    } else if (request.command == kClose) {
      if (request.payloadBytes != 0) return 1;
      engine.reset();
    } else {
      return 1;
    }
    if (engine) {
      response.delayFrames = engine->delayFrames();
      response.tailFrames = engine->tailFrames();
    }
    if (!writeExact(output, &response, sizeof(response))) return 1;
    if (response.payloadBytes != 0 && !writeExact(output, samples.data(), response.payloadBytes)) return 1;
    if (response.status != kSuccess || request.command == kClose) return response.status;
  }
  return 0;
}

}  // namespace

int wmain() {
  SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX | SEM_NOOPENFILEERRORBOX);
  try {
    return run();
  } catch (...) {
    return 10;
  }
}
