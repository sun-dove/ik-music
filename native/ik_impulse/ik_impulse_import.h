#ifndef IK_IMPULSE_IMPORT_H
#define IK_IMPULSE_IMPORT_H

#include <memory>
#include <vector>

struct IkImportedKernel {
  int rate = 0;
  int delayMicroseconds = 0;
  float gain = 1;
  std::vector<float> channels[2];
};

struct IkImportedPreset {
  std::vector<unsigned char> original;
  IkImportedKernel kernels[2];
};

std::shared_ptr<const IkImportedPreset> ik_impulse_find_imported(int presetId);
int ik_impulse_read_imported(const char* path,
                            std::shared_ptr<const IkImportedPreset>& result);

#endif
