#include "ik_vpf.h"
#include "ik_vpf_internal.h"

#define WIN32_LEAN_AND_MEAN
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <limits>
#include <map>

namespace {
std::mutex registryMutex;
std::map<int, std::shared_ptr<const IkVpfPreset>> registry;
std::recursive_mutex registrationMutex;

uint32_t read32(const unsigned char* data) {
  return uint32_t(data[0]) | uint32_t(data[1]) << 8
      | uint32_t(data[2]) << 16 | uint32_t(data[3]) << 24;
}

int readProfile(const char* path, std::vector<unsigned char>& bytes) {
  if (!path || !*path) return 1;
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, nullptr, 0);
  if (!count) return 1;
  std::vector<wchar_t> wide(count);
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide.data(), count)) return 1;
  FILE* file = _wfopen(wide.data(), L"rb");
  if (!file) return 1;
  std::unique_ptr<FILE, int (*)(FILE*)> stream(file, &std::fclose);
  bytes.resize(814);
  if (std::fread(bytes.data(), 1, bytes.size(), file) != bytes.size()) return 2;
  if (std::fgetc(file) != EOF || std::ferror(file)) return 2;
  static const unsigned char header[] = "ViPER4WindowsX\0\0\0\1";
  return std::memcmp(bytes.data(), header, 18) ? 2 : 0;
}

int decode(IkVpfPreset& preset) {
  const unsigned char* payload = preset.original.data() + 18;
  auto integer = [&](size_t offset) { return static_cast<int32_t>(read32(payload + offset)); };
  auto number = [&](size_t offset) {
    const uint32_t raw = read32(payload + offset);
    float value;
    std::memcpy(&value, &raw, sizeof(value));
    return value;
  };
  const size_t flags[] = {4, 532, 548, 560, 564, 580, 620, 696, 700, 704,
                         708, 712, 716, 764, 780, 788};
  for (size_t offset : flags) {
    if (integer(offset) != 0 && integer(offset) != 1) return 2;
  }
  const size_t scalars[] = {0, 8, 544, 556, 568, 572, 584, 588, 592, 596, 600,
                           604, 608, 612, 616, 720, 724, 728, 732, 736, 740,
                           744, 748, 752, 756, 760, 768, 772, 776, 792};
  for (size_t offset : scalars) if (!std::isfinite(number(offset))) return 5;
  for (size_t band = 0; band < 18; ++band) {
    const float gain = number(624 + 4 * band);
    if (!std::isfinite(gain)) return 5;
    if (gain < 0 || gain > 16) return 3;
  }
  if (number(0) < 0 || number(0) > 4 || number(792) < 0 || number(792) > 6
      || number(8) < 0 || number(8) > 16) return 3;
  if (integer(532) && (integer(536) < 0 || integer(536) > 1
      || integer(540) < 40 || integer(540) > 125 || number(544) < 0 || number(544) > 7)) return 3;
  if (integer(548) && (integer(552) < 0 || integer(552) > 2
      || number(556) < 0 || number(556) > 2)) return 3;
  if (integer(564) && (integer(576) < 0 || integer(576) > 4)) return 3;
  if (integer(580)) {
    for (size_t offset : {size_t(584), size_t(588), size_t(592), size_t(596),
                          size_t(600), size_t(604), size_t(608), size_t(612)}) {
      if (number(offset) < 0 || number(offset) > 1) return 3;
    }
    if (number(616) < 0 || number(616) > 4) return 3;
  }
  const size_t modules[] = {4, 532, 548, 564, 580, 620, 560, 696, 764, 780, 788};
  for (size_t index = 0; index < sizeof(modules) / sizeof(modules[0]); ++index) {
    if (integer(modules[index])) preset.moduleMask |= 1u << index;
  }
  return 0;
}

bool writeSnapshot(const std::wstring& path, const std::vector<unsigned char>& bytes) {
  FILE* file = _wfopen(path.c_str(), L"wb");
  if (!file) return false;
  const bool written = std::fwrite(bytes.data(), 1, bytes.size(), file) == bytes.size();
  return std::fclose(file) == 0 && written;
}

bool snapshot(IkVpfPreset& preset) {
  wchar_t temporary[MAX_PATH + 1] = {};
  wchar_t unique[MAX_PATH + 1] = {};
  const DWORD count = GetTempPathW(MAX_PATH, temporary);
  if (!count || count >= MAX_PATH || !GetTempFileNameW(temporary, L"ykg", 0, unique)) return false;
  if (!DeleteFileW(unique) || !CreateDirectoryW(unique, nullptr)) return false;
  preset.directory = unique;
  preset.profilePath = preset.directory + L"\\profile.vpf";
  if (!writeSnapshot(preset.profilePath, preset.original)) return false;
  if (preset.impulse) {
    preset.impulsePath = preset.directory + L"\\impulse.irs";
    if (!writeSnapshot(preset.impulsePath, preset.impulse->original)) return false;
  }
  return true;
}

bool sameProfile(const IkVpfPreset& first, const IkVpfPreset& second) {
  if (first.effectType != second.effectType || first.original != second.original
      || bool(first.impulse) != bool(second.impulse)) return false;
  return !first.impulse || first.impulse->original == second.impulse->original;
}

int registerPreset(int presetId, const std::shared_ptr<IkVpfPreset>& preset) {
  const auto existing = ik_vpf_find_imported(presetId);
  if (existing) return sameProfile(*existing, *preset) ? 0 : 6;
  if (preset->effectType == 9 && !snapshot(*preset)) return 8;
  if (!ik_vpf_prepare(preset)) return 8;
  std::lock_guard<std::mutex> lock(registryMutex);
  registry.emplace(presetId, preset);
  return 0;
}
}  // namespace

IkVpfPreset::~IkVpfPreset() {
  if (!profilePath.empty()) DeleteFileW(profilePath.c_str());
  if (!impulsePath.empty()) DeleteFileW(impulsePath.c_str());
  if (!directory.empty()) RemoveDirectoryW(directory.c_str());
}

std::recursive_mutex& ik_effect_registration_mutex() { return registrationMutex; }

std::shared_ptr<const IkVpfPreset> ik_vpf_find_imported(int presetId) {
  std::lock_guard<std::mutex> lock(registryMutex);
  const auto found = registry.find(presetId);
  return found == registry.end() ? nullptr : found->second;
}

int ik_vpf_import_version(void) { return 1; }
int ik_vpf_has_imported(int presetId) { return ik_vpf_find_imported(presetId) ? 1 : 0; }

int ik_vpf_import_file(int presetId, const char* path, const char* impulsePath) {
  if (presetId >= 0 || presetId == std::numeric_limits<int>::min()) return 3;
  try {
    std::lock_guard<std::recursive_mutex> registration(registrationMutex);
    if (ik_impulse_find_imported(presetId)) return 6;
    std::shared_ptr<IkVpfPreset> preset(new IkVpfPreset);
    int result = readProfile(path, preset->original);
    if (result) return result;
    result = decode(*preset);
    if (result) return result;
    if (preset->moduleMask & 1u) {
      if (!impulsePath || !*impulsePath) return 7;
      result = ik_impulse_read_imported(impulsePath, preset->impulse);
      if (result) return result == 6 ? 8 : result;
    }
    return registerPreset(presetId, preset);
  } catch (const std::bad_alloc&) {
    return 8;
  } catch (...) {
    return 2;
  }
}

int ik_kugou_import_builtin(int presetId, int effectType) {
  if (presetId >= 0 || presetId == std::numeric_limits<int>::min() || effectType != 1) return 3;
  try {
    std::lock_guard<std::recursive_mutex> registration(registrationMutex);
    if (ik_impulse_find_imported(presetId)) return 6;
    std::shared_ptr<IkVpfPreset> preset(new IkVpfPreset);
    preset->effectType = effectType;
    preset->moduleMask = 1u << 6;
    return registerPreset(presetId, preset);
  } catch (...) {
    return 8;
  }
}

void ik_vpf_remove_imported(int presetId) {
  std::lock_guard<std::recursive_mutex> registration(registrationMutex);
  std::lock_guard<std::mutex> lock(registryMutex);
  registry.erase(presetId);
}
