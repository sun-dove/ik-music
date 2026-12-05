#include <jni.h>
#include <stdint.h>
#include <vector>
#include "ik_impulse.h"

#define JNI_METHOD(name) Java_com_ryanheise_just_1audio_IkImpulseProcessor_##name
#define CORE(ptr) reinterpret_cast<IkImpulse *>(static_cast<intptr_t>(ptr))

extern "C" {
JNIEXPORT jlong JNICALL JNI_METHOD(create)(JNIEnv *, jclass, jint rate) {
    return static_cast<jlong>(reinterpret_cast<intptr_t>(ik_impulse_create(rate)));
}
JNIEXPORT jlong JNICALL JNI_METHOD(createPreset)(JNIEnv *, jclass, jint rate, jint preset) {
    return static_cast<jlong>(reinterpret_cast<intptr_t>(ik_impulse_create_preset(rate, preset)));
}
JNIEXPORT jint JNICALL JNI_METHOD(preset)(JNIEnv *, jclass, jlong ptr) { return ik_impulse_preset(CORE(ptr)); }
JNIEXPORT jint JNICALL JNI_METHOD(presetCount)(JNIEnv *, jclass) { return ik_impulse_preset_count(); }
JNIEXPORT jint JNICALL JNI_METHOD(importVersion)(JNIEnv *, jclass) { return ik_impulse_import_version(); }
JNIEXPORT jint JNICALL JNI_METHOD(importFileNative)(JNIEnv* env, jclass, jint preset, jbyteArray path) {
    if (!path) return 1;
    try {
        const jsize length = env->GetArrayLength(path);
        std::vector<char> bytes(static_cast<size_t>(length) + 1);
        env->GetByteArrayRegion(path, 0, length, reinterpret_cast<jbyte*>(bytes.data()));
        if (env->ExceptionCheck()) return 1;
        return ik_impulse_import_file(preset, bytes.data());
    } catch (...) {
        return 6;
    }
}
JNIEXPORT void JNICALL JNI_METHOD(removeImportedNative)(JNIEnv *, jclass, jint preset) {
    ik_impulse_remove_imported(preset);
}
JNIEXPORT jboolean JNICALL JNI_METHOD(hasPreset)(JNIEnv *, jclass, jint preset) { return ik_impulse_has_preset(preset); }
JNIEXPORT void JNICALL JNI_METHOD(destroy)(JNIEnv *, jclass, jlong ptr) { ik_impulse_destroy(CORE(ptr)); }
JNIEXPORT void JNICALL JNI_METHOD(resetNative)(JNIEnv *, jclass, jlong ptr) { ik_impulse_reset(CORE(ptr)); }
JNIEXPORT jint JNICALL JNI_METHOD(configure)(JNIEnv *, jclass, jlong ptr, jboolean enabled, jboolean smooth) {
    return ik_impulse_configure(CORE(ptr), enabled, smooth);
}
JNIEXPORT jboolean JNICALL JNI_METHOD(enabled)(JNIEnv *, jclass, jlong ptr) { return ik_impulse_enabled(CORE(ptr)); }
JNIEXPORT jboolean JNICALL JNI_METHOD(transitioning)(JNIEnv *, jclass, jlong ptr) { return ik_impulse_transitioning(CORE(ptr)); }
JNIEXPORT jlong JNICALL JNI_METHOD(delay)(JNIEnv *, jclass, jlong ptr) { return ik_impulse_delay_microseconds(CORE(ptr)); }
JNIEXPORT jint JNICALL JNI_METHOD(tailFrames)(JNIEnv *, jclass, jlong ptr) { return static_cast<jint>(ik_impulse_tail_frames(CORE(ptr))); }
JNIEXPORT jint JNICALL JNI_METHOD(process)(JNIEnv *env, jclass, jlong ptr,
    jobject input, jint offset, jobject output, jint frames, jint channels) {
    if (!ptr || frames < 0 || (channels != 1 && channels != 2)) return -1;
    const uint8_t *bytes = static_cast<const uint8_t *>(env->GetDirectBufferAddress(input));
    int16_t *destination = static_cast<int16_t *>(env->GetDirectBufferAddress(output));
    if (!bytes || !destination || offset < 0 ||
        env->GetDirectBufferCapacity(input) < static_cast<jlong>(offset) + frames * channels * 2LL ||
        env->GetDirectBufferCapacity(output) < frames * 4LL) return -1;
    const int16_t *source = reinterpret_cast<const int16_t *>(bytes + offset);
    float block[256 * 2], processed[256 * 2];
    for (int start = 0; start < frames; start += 256) {
        const int count = frames - start < 256 ? frames - start : 256;
        for (int frame = 0; frame < count; ++frame) {
            block[frame * 2] = source[(start + frame) * channels] / 32768.0f;
            block[frame * 2 + 1] = source[(start + frame) * channels + channels - 1] / 32768.0f;
        }
        int result = ik_impulse_process(CORE(ptr), block, processed, count);
        if (result != 0) return result;
        for (int sample = 0; sample < count * 2; ++sample) {
            float value = processed[sample] * 32768.0f;
            destination[start * 2 + sample] = static_cast<int16_t>(value > 32767 ? 32767 : value < -32768 ? -32768 : value);
        }
    }
    return 0;
}
}
