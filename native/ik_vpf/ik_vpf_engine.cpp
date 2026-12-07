#include "ik_vpf.h"
#include "ik_vpf_internal.h"
#include "ik_kugou_worker_protocol.h"

#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <bcrypt.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>

namespace {
using namespace ik_kugou;
constexpr unsigned char kVerifiedHash[32] = {
    0x97, 0x7d, 0x6f, 0xd4, 0xa6, 0xe4, 0xaf, 0x2c,
    0x86, 0xbc, 0x5c, 0xc4, 0x0d, 0xf3, 0xd7, 0x72,
    0xf1, 0x53, 0x1f, 0x1f, 0xaa, 0x3f, 0xc0, 0x6d,
    0x35, 0xe8, 0xce, 0x67, 0xa1, 0x34, 0x6e, 0xb9};

bool regularFile(const std::wstring& path, WIN32_FILE_ATTRIBUTE_DATA* information = nullptr) {
  WIN32_FILE_ATTRIBUTE_DATA found{};
  if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &found)
      || found.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) return false;
  if (information) *information = found;
  return true;
}

std::wstring moduleDirectory() {
  HMODULE module = nullptr;
  if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
      reinterpret_cast<const wchar_t*>(&ik_kugou_engine_available), &module)) return {};
  std::vector<wchar_t> path(32768);
  const DWORD count = GetModuleFileNameW(module, path.data(), static_cast<DWORD>(path.size()));
  if (!count || count >= path.size()) return {};
  std::wstring directory(path.data(), count);
  const auto slash = directory.find_last_of(L"\\/");
  return slash == std::wstring::npos ? std::wstring() : directory.substr(0, slash);
}

std::wstring installedEngine() {
  for (HKEY root : {HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE}) {
    wchar_t directory[32768] = {};
    DWORD bytes = sizeof(directory);
    if (RegGetValueW(root, L"Software\\Kugou", L"KuGou8", RRF_RT_REG_SZ,
                    nullptr, directory, &bytes) == ERROR_SUCCESS && directory[0]) {
      const std::wstring path = std::wstring(directory) + L"\\dsp.dll";
      if (regularFile(path)) return path;
    }
  }
  return {};
}

bool hashMatches(const std::wstring& path) {
  HANDLE file = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  bool valid = BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr, 0) >= 0;
  if (valid) valid = BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) >= 0;
  std::array<unsigned char, 65536> buffer{};
  DWORD count = 0;
  while (valid) {
    if (!ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()), &count, nullptr)) {
      valid = false;
      break;
    }
    if (!count) break;
    valid = BCryptHashData(hash, buffer.data(), count, 0) >= 0;
  }
  unsigned char digest[32] = {};
  if (valid) valid = BCryptFinishHash(hash, digest, sizeof(digest), 0) >= 0;
  if (hash) BCryptDestroyHash(hash);
  if (algorithm) BCryptCloseAlgorithmProvider(algorithm, 0);
  CloseHandle(file);
  return valid && std::memcmp(digest, kVerifiedHash, sizeof(digest)) == 0;
}

class Worker {
 public:
  ~Worker() {
    if (process_ && !failed_ && WaitForSingleObject(process_, 0) == WAIT_TIMEOUT) {
      Request request;
      request.command = kClose;
      Response response;
      exchange(request, nullptr, response, nullptr, 500);
    }
    if (process_ && WaitForSingleObject(process_, 500) == WAIT_TIMEOUT) TerminateProcess(process_, 1);
    if (job_) CloseHandle(job_);
    if (process_) CloseHandle(process_);
    if (pipe_ != INVALID_HANDLE_VALUE) CloseHandle(pipe_);
    if (event_) CloseHandle(event_);
  }

  bool start(const std::wstring& path) {
    static std::atomic<unsigned long> serial{0};
    const std::wstring pipeName = L"\\\\.\\pipe\\YueyinKugou-" + std::to_wstring(GetCurrentProcessId())
        + L"-" + std::to_wstring(++serial);
    pipe_ = CreateNamedPipeW(pipeName.c_str(), PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
        1, 65536, 65536, 0, nullptr);
    if (pipe_ == INVALID_HANDLE_VALUE) return false;
    event_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!event_) return false;
    SECURITY_ATTRIBUTES security{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
    HANDLE childPipe = CreateFileW(pipeName.c_str(), GENERIC_READ | GENERIC_WRITE,
        0, &security, OPEN_EXISTING, 0, nullptr);
    if (childPipe == INVALID_HANDLE_VALUE) return false;
    HANDLE error = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
        &security, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (error == INVALID_HANDLE_VALUE) {
      CloseHandle(childPipe);
      return false;
    }
    OVERLAPPED connection{};
    connection.hEvent = event_;
    const bool connected = ConnectNamedPipe(pipe_, &connection) || GetLastError() == ERROR_PIPE_CONNECTED;
    bool started = false;
    if (connected) {
      SIZE_T attributesSize = 0;
      InitializeProcThreadAttributeList(nullptr, 1, 0, &attributesSize);
      std::vector<unsigned char> storage(attributesSize);
      auto* attributes = reinterpret_cast<PPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
      if (InitializeProcThreadAttributeList(attributes, 1, 0, &attributesSize)) {
        HANDLE inherited[] = {childPipe, error};
        if (UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST,
            inherited, sizeof(inherited), nullptr, nullptr)) {
          STARTUPINFOEXW startup{};
          startup.StartupInfo.cb = sizeof(startup);
          startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
          startup.StartupInfo.wShowWindow = SW_HIDE;
          startup.StartupInfo.hStdInput = startup.StartupInfo.hStdOutput = childPipe;
          startup.StartupInfo.hStdError = error;
          startup.lpAttributeList = attributes;
          PROCESS_INFORMATION process{};
          std::wstring command = L"\"" + path + L"\"";
          if (CreateProcessW(path.c_str(), &command[0], nullptr, nullptr, TRUE,
              CREATE_NO_WINDOW | CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT,
              nullptr, nullptr, &startup.StartupInfo, &process)) {
            process_ = process.hProcess;
            job_ = CreateJobObjectW(nullptr, nullptr);
            JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits{};
            limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            if (job_ && SetInformationJobObject(job_, JobObjectExtendedLimitInformation, &limits, sizeof(limits))
                && AssignProcessToJobObject(job_, process_)) {
              started = ResumeThread(process.hThread) != static_cast<DWORD>(-1);
            }
            if (!started) TerminateProcess(process_, 1);
            CloseHandle(process.hThread);
          }
        }
        DeleteProcThreadAttributeList(attributes);
      }
    }
    CloseHandle(childPipe);
    CloseHandle(error);
    return started;
  }

  bool exchange(const Request& request, const void* payload, Response& response,
                void* result, DWORD timeout) {
    if (failed_ || !process_) return false;
    const ULONGLONG deadline = GetTickCount64() + timeout;
    bool success = transfer(false, const_cast<Request*>(&request), sizeof(request), deadline)
        && (!request.payloadBytes || transfer(false, const_cast<void*>(payload), request.payloadBytes, deadline))
        && transfer(true, &response, sizeof(response), deadline);
    success = success && response.magic == kMagic && response.version == kVersion
        && response.command == request.command && response.status == kSuccess;
    if (success && request.command == kProcess) {
      success = response.frames == request.frames && response.payloadBytes == request.payloadBytes
          && result && transfer(true, result, response.payloadBytes, deadline);
    } else {
      success = success && response.frames == 0 && response.payloadBytes == 0;
    }
    if (!success) {
      failed_ = true;
      TerminateProcess(process_, 1);
    }
    return success;
  }

 private:
  bool transfer(bool read, void* data, DWORD bytes, ULONGLONG deadline) {
    auto* next = static_cast<unsigned char*>(data);
    while (bytes) {
      if (GetTickCount64() >= deadline) return false;
      ResetEvent(event_);
      OVERLAPPED operation{};
      operation.hEvent = event_;
      DWORD done = 0;
      const BOOL immediate = read ? ReadFile(pipe_, next, bytes, &done, &operation)
                                 : WriteFile(pipe_, next, bytes, &done, &operation);
      if (!immediate) {
        if (GetLastError() != ERROR_IO_PENDING) return false;
        HANDLE waits[] = {event_, process_};
        const ULONGLONG now = GetTickCount64();
        const DWORD remaining = now < deadline ? static_cast<DWORD>(deadline - now) : 0;
        if (WaitForMultipleObjects(2, waits, FALSE, remaining) != WAIT_OBJECT_0) {
          CancelIoEx(pipe_, &operation);
          GetOverlappedResult(pipe_, &operation, &done, TRUE);
          return false;
        }
        if (!GetOverlappedResult(pipe_, &operation, &done, FALSE)) return false;
      }
      if (!done) return false;
      next += done;
      bytes -= done;
    }
    return true;
  }

  HANDLE pipe_ = INVALID_HANDLE_VALUE;
  HANDLE event_ = nullptr;
  HANDLE process_ = nullptr;
  HANDLE job_ = nullptr;
  bool failed_ = false;
};
}  // namespace

bool ik_vpf_engine_paths(std::wstring& worker, std::wstring& engine) {
  worker = moduleDirectory() + L"\\lukmusic_audio_worker.exe";
  if (!regularFile(worker)) worker = moduleDirectory() + L"\\ik_kugou_worker.exe";
  engine = installedEngine();
  WIN32_FILE_ATTRIBUTE_DATA info{};
  if (!regularFile(worker) || engine.empty() || !regularFile(engine, &info)) return false;
  static std::mutex cacheMutex;
  static std::wstring cachedPath;
  static WIN32_FILE_ATTRIBUTE_DATA cachedInfo{};
  static bool verified = false;
  std::lock_guard<std::mutex> lock(cacheMutex);
  if (engine != cachedPath || info.nFileSizeHigh != cachedInfo.nFileSizeHigh
      || info.nFileSizeLow != cachedInfo.nFileSizeLow
      || CompareFileTime(&info.ftLastWriteTime, &cachedInfo.ftLastWriteTime)) {
    verified = hashMatches(engine);
    cachedPath = engine;
    cachedInfo = info;
  }
  return verified;
}

int ik_kugou_engine_available(void) {
  try {
    std::wstring worker, engine;
    return ik_vpf_engine_paths(worker, engine) ? 1 : 0;
  } catch (...) {
    return 0;
  }
}

struct IkVpf {
  std::shared_ptr<const IkVpfPreset> preset;
  Worker worker;
  uint32_t rate = 0;
  uint32_t delayFrames = 0;
  uint32_t tailFrames = 0;
  bool valid = false;

  bool initialize(int sampleRate, const std::shared_ptr<const IkVpfPreset>& source) {
    std::wstring workerPath, enginePath;
    if (!ik_vpf_engine_paths(workerPath, enginePath)) return false;
    preset = source;
    rate = sampleRate;
    InitializePaths paths{static_cast<uint32_t>(enginePath.size()),
        static_cast<uint32_t>(preset->profilePath.size()), static_cast<uint32_t>(preset->impulsePath.size())};
    std::vector<unsigned char> payload(sizeof(paths) + (paths.dllCharacters + paths.vpfCharacters + paths.irsCharacters) * 2);
    std::memcpy(payload.data(), &paths, sizeof(paths));
    size_t offset = sizeof(paths);
    const std::wstring* orderedPaths[] = {&enginePath, &preset->profilePath, &preset->impulsePath};
    for (const auto* path : orderedPaths) {
      std::memcpy(payload.data() + offset, path->data(), path->size() * 2);
      offset += path->size() * 2;
    }
    if (!worker.start(workerPath)) return false;
    Request request;
    request.command = kInitialize;
    request.sampleRate = sampleRate;
    request.effectType = preset->effectType;
    request.payloadBytes = static_cast<uint32_t>(payload.size());
    Response response;
    if (!worker.exchange(request, payload.data(), response, nullptr, 15000)) return false;
    if (response.delayFrames > rate * 8 + 512 || response.tailFrames > rate * 8 + 1024) return false;
    delayFrames = response.delayFrames;
    tailFrames = response.tailFrames;
    valid = true;
    return true;
  }
};

bool ik_vpf_prepare(const std::shared_ptr<const IkVpfPreset>& preset) {
  for (int rate : {44100, 48000}) {
    IkVpf candidate;
    if (!candidate.initialize(rate, preset)) return false;
  }
  return true;
}

IkVpf* ik_vpf_create(int sampleRate, int presetId) {
  if (sampleRate != 44100 && sampleRate != 48000) return nullptr;
  try {
    const auto preset = ik_vpf_find_imported(presetId);
    if (!preset) return nullptr;
    std::unique_ptr<IkVpf> state(new IkVpf);
    return state->initialize(sampleRate, preset) ? state.release() : nullptr;
  } catch (...) {
    return nullptr;
  }
}

void ik_vpf_destroy(IkVpf* state) { delete state; }

void ik_vpf_reset(IkVpf* state) {
  if (!state || !state->valid) return;
  Request request;
  request.command = kReset;
  Response response;
  state->valid = state->worker.exchange(request, nullptr, response, nullptr, 2000);
}

int ik_vpf_process(IkVpf* state, float* left, float* right, size_t frames) {
  if (!state || !state->valid || frames > 256) return -1;
  if (!frames) return 0;
  std::array<float, 512> samples{};
  for (size_t frame = 0; frame < frames; ++frame) {
    samples[frame * 2] = left[frame];
    samples[frame * 2 + 1] = right[frame];
  }
  Request request;
  request.command = kProcess;
  request.frames = static_cast<uint32_t>(frames);
  request.payloadBytes = static_cast<uint32_t>(frames * 2 * sizeof(float));
  Response response;
  state->valid = state->worker.exchange(request, samples.data(), response, samples.data(), 200);
  if (!state->valid) return -1;
  for (size_t frame = 0; frame < frames; ++frame) {
    if (!std::isfinite(samples[frame * 2]) || !std::isfinite(samples[frame * 2 + 1])) {
      state->valid = false;
      return -1;
    }
    left[frame] = samples[frame * 2];
    right[frame] = samples[frame * 2 + 1];
  }
  return 0;
}

int64_t ik_vpf_delay_microseconds(const IkVpf* state) {
  return state ? (int64_t(state->delayFrames) * 1000000 + state->rate / 2) / state->rate : 0;
}

size_t ik_vpf_tail_frames(const IkVpf* state) { return state ? state->tailFrames : 0; }
uint32_t ik_vpf_module_mask(const IkVpf* state) { return state ? state->preset->moduleMask : 0; }
