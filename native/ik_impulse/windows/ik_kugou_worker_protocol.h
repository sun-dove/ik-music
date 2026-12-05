#pragma once

#include <cstdint>

namespace ik_kugou {

constexpr uint32_t kMagic = 0x594b4757;
constexpr uint32_t kVersion = 1;
constexpr uint32_t kMaximumFrames = 8192;
constexpr uint32_t kBlockFrames = 512;

enum Command : uint32_t { kInitialize = 1, kProcess = 2, kReset = 3, kClose = 4 };
enum Status : int32_t {
  kSuccess = 0,
  kInvalidRequest = 1,
  kUnsupportedEngine = 2,
  kLoadFailed = 3,
  kCreateFailed = 4,
  kProcessingFailed = 5,
  kUnboundedTail = 6,
};

struct Request {
  uint32_t magic = kMagic;
  uint32_t version = kVersion;
  uint32_t command = 0;
  uint32_t sampleRate = 0;
  uint32_t frames = 0;
  uint32_t effectType = 0;
  uint32_t payloadBytes = 0;
  uint32_t reserved = 0;
};

struct Response {
  uint32_t magic = kMagic;
  uint32_t version = kVersion;
  uint32_t command = 0;
  int32_t status = kSuccess;
  uint32_t frames = 0;
  uint32_t delayFrames = 0;
  uint32_t tailFrames = 0;
  uint32_t payloadBytes = 0;
};

// 初始化负载为三个 uint32_t 字符数，然后依次为不含终止符的 UTF-16 路径。
struct InitializePaths {
  uint32_t dllCharacters;
  uint32_t vpfCharacters;
  uint32_t irsCharacters;
};

static_assert(sizeof(Request) == 32);
static_assert(sizeof(Response) == 32);
static_assert(sizeof(InitializePaths) == 12);

}  // namespace ik_kugou
