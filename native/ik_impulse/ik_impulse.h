#ifndef IK_IMPULSE_H
#define IK_IMPULSE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
#ifdef _WIN32
#define IK_IMPULSE_EXPORT __declspec(dllexport)
#else
#define IK_IMPULSE_EXPORT
#endif

typedef struct IkImpulse IkImpulse;
IK_IMPULSE_EXPORT int ik_impulse_abi_version(void);
IK_IMPULSE_EXPORT int ik_impulse_preset_count(void);
IK_IMPULSE_EXPORT int ik_impulse_import_version(void);
IK_IMPULSE_EXPORT int ik_impulse_import_file(int preset_id, const char* utf8_path);
IK_IMPULSE_EXPORT void ik_impulse_remove_imported(int preset_id);
int ik_impulse_has_preset(int preset_id);
IkImpulse *ik_impulse_create(int sample_rate);
IkImpulse *ik_impulse_create_preset(int sample_rate, int preset_id);
int ik_impulse_preset(const IkImpulse *state);
void ik_impulse_destroy(IkImpulse *state);
void ik_impulse_reset(IkImpulse *state);
int ik_impulse_configure(IkImpulse *state, int enabled, int smooth);
int ik_impulse_process(IkImpulse *state, const float *input, float *output,
                       size_t frames);
uint64_t ik_impulse_frames(const IkImpulse *state);
int ik_impulse_enabled(const IkImpulse *state);
int ik_impulse_transitioning(const IkImpulse *state);
int ik_impulse_sample_rate(const IkImpulse *state);
int64_t ik_impulse_delay_microseconds(const IkImpulse *state);
size_t ik_impulse_tail_frames(const IkImpulse *state);

#ifdef __cplusplus
}
#endif
#endif
