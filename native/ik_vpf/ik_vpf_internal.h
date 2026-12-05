#ifndef IK_VPF_INTERNAL_H
#define IK_VPF_INTERNAL_H

#include "ik_impulse_import.h"
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

struct IkVpfPreset {
  std::vector<unsigned char> original;
  std::shared_ptr<const IkImportedPreset> impulse;
  uint32_t moduleMask = 0;
  int effectType = 9;
  std::wstring directory;
  std::wstring profilePath;
  std::wstring impulsePath;
  ~IkVpfPreset();
};

std::shared_ptr<const IkVpfPreset> ik_vpf_find_imported(int presetId);
std::recursive_mutex& ik_effect_registration_mutex();
bool ik_vpf_engine_paths(std::wstring& worker, std::wstring& engine);
bool ik_vpf_prepare(const std::shared_ptr<const IkVpfPreset>& preset);

#endif
