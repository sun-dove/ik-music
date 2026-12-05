/* 导入音效的格式、完整信号与注册生命周期正式门。 */
#include "ik_impulse.h"
#include <algorithm>
#include <cassert>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <cstdlib>
#include <fstream>
#include <limits>
#include <new>
#include <string>
#include <thread>
#include <vector>

static std::atomic<bool> failNextAllocation{false};
void* operator new(size_t size) {
  if (failNextAllocation.exchange(false)) throw std::bad_alloc();
  if (void* pointer = std::malloc(size)) return pointer;
  throw std::bad_alloc();
}
void* operator new[](size_t size) { return ::operator new(size); }
void operator delete(void* pointer) noexcept { std::free(pointer); }
void operator delete[](void* pointer) noexcept { std::free(pointer); }
void operator delete(void* pointer, size_t) noexcept { std::free(pointer); }
void operator delete[](void* pointer, size_t) noexcept { std::free(pointer); }

static void append(std::vector<unsigned char>& bytes, uint64_t value, int length) {
  for (int index = 0; index < length; ++index) bytes.push_back(static_cast<unsigned char>(value >> (index * 8)));
}

static void replace32(std::vector<unsigned char>& bytes, size_t offset, uint32_t value) {
  for (int index = 0; index < 4; ++index) bytes[offset + index] = static_cast<unsigned char>(value >> (index * 8));
}

static std::vector<unsigned char> wave(int encoding, int bits, int channels, int rate, size_t frames = 128) {
  std::vector<unsigned char> bytes{'R', 'I', 'F', 'F'};
  append(bytes, 36 + frames * channels * bits / 8, 4);
  for (char value : std::string("WAVEfmt ")) bytes.push_back(value);
  append(bytes, 16, 4);
  append(bytes, encoding, 2);
  append(bytes, channels, 2);
  append(bytes, rate, 4);
  append(bytes, rate * channels * bits / 8, 4);
  append(bytes, channels * bits / 8, 2);
  append(bytes, bits, 2);
  for (char value : std::string("data")) bytes.push_back(value);
  append(bytes, frames * channels * bits / 8, 4);
  for (size_t frame = 0; frame < frames; ++frame) {
    for (int channel = 0; channel < channels; ++channel) {
      const double sample = frame == size_t(channel == 0 ? 64 : 32) ? (channel == 0 ? 0.5 : -0.25) : 0;
      uint64_t raw = 0;
      if (encoding == 1) raw = static_cast<uint64_t>(static_cast<int64_t>(sample * double(uint64_t(1) << (bits - 1))));
      else if (bits == 32) {
        const float value = static_cast<float>(sample);
        uint32_t integer;
        std::memcpy(&integer, &value, 4);
        raw = integer;
      } else std::memcpy(&raw, &sample, 8);
      append(bytes, raw, bits / 8);
    }
  }
  return bytes;
}

static void save(const std::string& path, const std::vector<unsigned char>& bytes) {
  std::ofstream file(path, std::ios::binary | std::ios::trunc);
  file.write(reinterpret_cast<const char*>(bytes.data()), bytes.size());
  assert(file.good());
}

static void signal(int id, int rate, int channels) {
  IkImpulse* state = ik_impulse_create_preset(rate, id);
  assert(state && ik_impulse_preset(state) == id);
  assert(ik_impulse_configure(state, 1, 0) == 0);
  std::vector<float> input(2048), output(input.size());
  input[0] = 0.125f;
  input[1] = 0.25f;
  assert(ik_impulse_process(state, input.data(), output.data(), 1024) == 0);
  const float left = output[64 * 2];
  const size_t rightFrame = channels == 1 ? 64 : 32;
  assert(left > 0.110f && left < 0.112f);
  assert(std::fabs(output[rightFrame * 2 + 1] - left * (channels == 1 ? 2 : -1)) < 1e-6f);
  for (size_t frame = 0; frame < 1024; ++frame) {
    if (frame != 64) assert(std::fabs(output[frame * 2]) < 1e-6f);
    if (frame != rightFrame) assert(std::fabs(output[frame * 2 + 1]) < 1e-6f);
  }
  assert(ik_impulse_delay_microseconds(state) == std::llround(64.0 * 1000000 / rate));
  assert(ik_impulse_tail_frames(state) == 127);
  ik_impulse_remove_imported(id);
  assert(!ik_impulse_has_preset(id) && !ik_impulse_create_preset(rate, id));
  ik_impulse_reset(state);
  std::vector<float> repeated(input.size());
  assert(ik_impulse_process(state, input.data(), repeated.data(), 1024) == 0);
  assert(output == repeated);
  ik_impulse_destroy(state);
}

int main(int argc, char** argv) {
  assert(argc == 2 && ik_impulse_import_version() == 1);
  const std::string path = std::string(argv[1]) + "/import-fixture.wav";
  assert(ik_impulse_import_file(0, path.c_str()) == 7);
  assert(ik_impulse_import_file(std::numeric_limits<int>::min(), path.c_str()) == 7);
  assert(ik_impulse_import_file(-1, nullptr) == 1);
  assert(ik_impulse_import_file(-1, (path + ".missing").c_str()) == 1);
  int id = -1;
  for (int rate : {44100, 48000}) {
    for (int channels : {1, 2}) {
      for (const auto& format : {std::pair<int, int>{1, 16}, {1, 24}, {1, 32}, {3, 32}, {3, 64}}) {
        const auto bytes = wave(format.first, format.second, channels, rate);
        save(path, bytes);
        assert(ik_impulse_import_file(id, path.c_str()) == 0);
        assert(ik_impulse_import_file(id, path.c_str()) == 0);
        assert(ik_impulse_has_preset(id));
        const int otherRate = rate == 44100 ? 48000 : 44100;
        IkImpulse* resampled = ik_impulse_create_preset(otherRate, id);
        assert(resampled);
        ik_impulse_configure(resampled, 1, 0);
        assert(std::abs(ik_impulse_delay_microseconds(resampled) - std::llround(64.0 * 1000000 / rate)) < 25);
        ik_impulse_destroy(resampled);
        save(path, wave(1, 16, 1, 32000));
        assert(ik_impulse_import_file(id, path.c_str()) == 8);
        signal(id, rate, channels);
        --id;
      }
    }
  }
  for (int rate : {8000, 32000, 96000, 192000}) {
    save(path, wave(1, 24, 2, rate));
    assert(ik_impulse_import_file(id, path.c_str()) == 0);
    for (int outputRate : {44100, 48000}) {
      IkImpulse* state = ik_impulse_create_preset(outputRate, id);
      assert(state);
      ik_impulse_configure(state, 1, 0);
      const size_t frames = ik_impulse_tail_frames(state) + 1;
      std::vector<float> input(frames * 2), output(input.size());
      input[0] = 0.125f;
      ik_impulse_process(state, input.data(), output.data(), frames);
      size_t peak = 0;
      for (size_t frame = 0; frame < frames; ++frame) {
        assert(std::isfinite(output[frame * 2]) && output[frame * 2 + 1] == 0);
        if (std::fabs(output[frame * 2]) > std::fabs(output[peak * 2])) peak = frame;
      }
      assert(std::abs(static_cast<int64_t>(peak) - std::llround(64.0 * outputRate / rate)) <= 1);
      assert(ik_impulse_delay_microseconds(state) == std::llround(double(peak) * 1000000 / outputRate));
      ik_impulse_destroy(state);
    }
    ik_impulse_remove_imported(id--);
  }
  auto valid = wave(3, 32, 1, 48000);
  auto extensible = valid;
  extensible[20] = 0xfe; extensible[21] = 0xff;
  const unsigned char extension[] = {22, 0, 32, 0, 4, 0, 0, 0, 3, 0, 0, 0,
      0, 0, 0x10, 0, 0x80, 0, 0, 0xaa, 0, 0x38, 0x9b, 0x71};
  extensible.insert(extensible.begin() + 36, extension, extension + sizeof(extension));
  replace32(extensible, 16, 40);
  replace32(extensible, 4, static_cast<uint32_t>(extensible.size() - 8));
  save(path, extensible);
  assert(ik_impulse_import_file(id, path.c_str()) == 0);
  signal(id--, 48000, 1);
  extensible[59] = 0;
  save(path, extensible);
  assert(ik_impulse_import_file(id, path.c_str()) == 3);
  auto invalid = valid;
  invalid.pop_back(); save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 2);
  invalid = valid; invalid[0] = 'X'; save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 2);
  invalid = valid; replace32(invalid, 40, 0); save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 2);
  invalid = valid; invalid[22] = 6; save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 3);
  invalid = valid; invalid[20] = 2; save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 3);
  invalid = valid; replace32(invalid, 24, 192001); save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 3);
  invalid = valid; invalid[32] = 5; save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 2);
  invalid = valid; replace32(invalid, 44, 0x7fc00000); save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 5);
  invalid = valid; replace32(invalid, 44, 0x7f800000); save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 5);
  invalid = valid; std::fill(invalid.begin() + 44, invalid.end(), 0); save(path, invalid);
  assert(ik_impulse_import_file(id, path.c_str()) == 5);
  save(path, wave(1, 16, 1, 8000, 80001));
  assert(ik_impulse_import_file(id, path.c_str()) == 4);
  save(path, std::vector<unsigned char>(32 * 1024 * 1024 + 1));
  assert(ik_impulse_import_file(id, path.c_str()) == 4);
  assert(!ik_impulse_has_preset(id));

  save(path, valid);
  failNextAllocation.store(true);
  assert(ik_impulse_import_file(id, path.c_str()) == 6);
  assert(!ik_impulse_has_preset(id));
  const int temporaryId = std::numeric_limits<int>::min() + 1;
  assert(ik_impulse_import_file(temporaryId, path.c_str()) == 0);
  ik_impulse_remove_imported(temporaryId);
  assert(ik_impulse_import_file(id, path.c_str()) == 0);
  std::vector<std::thread> readers;
  for (int worker = 0; worker < 4; ++worker) {
    readers.emplace_back([id] {
      for (int turn = 0; turn < 100; ++turn) {
        IkImpulse* state = ik_impulse_create_preset(48000, id);
        if (state) {
          float input[4] = {0.125f, -0.125f}, output[4];
          ik_impulse_configure(state, 1, 0);
          assert(ik_impulse_process(state, input, output, 2) == 0);
          ik_impulse_destroy(state);
        }
        ik_impulse_has_preset(id);
      }
    });
  }
  ik_impulse_remove_imported(id);
  assert(ik_impulse_import_file(id, path.c_str()) == 0);
  for (auto& reader : readers) reader.join();
  ik_impulse_remove_imported(id);
  assert(ik_impulse_preset_count() == 9);
  assert(std::remove(path.c_str()) == 0);
  std::puts("IK_IMPORT_GATE PASS 20_format_signal_routes/8_resampled_routes/extensible/idempotence/conflict/invalid/limits/allocation_failure/remove_live_state/concurrent_registry/legacy_count");
}
