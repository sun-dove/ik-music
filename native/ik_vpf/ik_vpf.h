#ifndef IK_VPF_H
#define IK_VPF_H

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#define IK_VPF_EXPORT __declspec(dllexport)
#else
#define IK_VPF_EXPORT
#endif

#ifdef __cplusplus
extern "C" {
#endif

IK_VPF_EXPORT int ik_vpf_import_version(void);
IK_VPF_EXPORT int ik_vpf_import_file(int preset_id, const char* utf8_path,
                                   const char* utf8_impulse_path);
IK_VPF_EXPORT void ik_vpf_remove_imported(int preset_id);
IK_VPF_EXPORT int ik_kugou_engine_available(void);
IK_VPF_EXPORT int ik_kugou_import_builtin(int preset_id, int effect_type);

typedef struct IkVpf IkVpf;
int ik_vpf_has_imported(int preset_id);
IkVpf* ik_vpf_create(int sample_rate, int preset_id);
void ik_vpf_destroy(IkVpf* state);
void ik_vpf_reset(IkVpf* state);
int ik_vpf_process(IkVpf* state, float* left, float* right, size_t frames);
int64_t ik_vpf_delay_microseconds(const IkVpf* state);
size_t ik_vpf_tail_frames(const IkVpf* state);
uint32_t ik_vpf_module_mask(const IkVpf* state);

#ifdef __cplusplus
}
#endif
#endif
