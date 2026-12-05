/* 正式 Clear 卷积信号门，通过独立 PCM 输入检查旁路及状态。 */
#include "ik_impulse.h"
#include "ik_clear_data.h"
#include <algorithm>
#include <cassert>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <new>
#include <vector>

static size_t allocations = 0;
static size_t failAllocation = std::numeric_limits<size_t>::max();
void *operator new(size_t size) {
    ++allocations;
    if (allocations == failAllocation) throw std::bad_alloc();
    if (void *ptr = std::malloc(size)) return ptr;
    throw std::bad_alloc();
}
void *operator new[](size_t size) { return ::operator new(size); }
void operator delete(void *ptr) noexcept { std::free(ptr); }
void operator delete[](void *ptr) noexcept { std::free(ptr); }
void operator delete(void *ptr, size_t) noexcept { std::free(ptr); }
void operator delete[](void *ptr, size_t) noexcept { std::free(ptr); }

static void processChunks(IkImpulse *state, const std::vector<float>& input,
                          std::vector<float>& output) {
    const size_t chunks[] = {1, 17, 255, 256, 257, 1019, 37};
    size_t start = 0, index = 0;
    while (start < input.size() / 2) {
        size_t count = std::min(chunks[index++ % 7], input.size() / 2 - start);
        assert(ik_impulse_process(state, input.data() + start * 2, output.data() + start * 2, count) == 0);
        start += count;
    }
}

static void signalGate(int rate) {
    const int impulseFrames = rate == 48000 ? kClearFrames48000 : kClearFrames44100;
    const float *impulses[2] = {rate == 48000 ? kClear48000[0] : kClear44100[0],
                                rate == 48000 ? kClear48000[1] : kClear44100[1]};
    const int length = impulseFrames + 1024;
    std::vector<float> input(length * 2), actual(length * 2), expected(length * 2), inplace(length * 2);
    for (int frame = 0; frame < 127; ++frame) {
        input[frame * 2] = std::sin(frame * 1.17f) * 0.02f;
        input[frame * 2 + 1] = std::cos(frame * 0.67f) * 0.03f;
    }
    for (int channel = 0; channel < 2; ++channel) {
        for (int frame = 0; frame < length; ++frame) {
            double sum = 0;
            for (int sample = 0; sample < 127; ++sample) {
                int tap = frame - sample;
                if (tap >= 0 && tap < impulseFrames) sum += double(input[sample * 2 + channel]) * impulses[channel][tap];
            }
            expected[frame * 2 + channel] = float(sum * kClearGain);
        }
    }
    IkImpulse *state = ik_impulse_create(rate);
    assert(state && ik_impulse_configure(state, 1, 0) == 0);
    const size_t before = allocations;
    processChunks(state, input, actual);
    assert(allocations == before);
    float maximumError = 0;
    for (size_t i = 0; i < actual.size(); ++i) maximumError = std::max(maximumError, std::fabs(expected[i] - actual[i]));
    assert(maximumError < 0.000002f);
    ik_impulse_reset(state);
    assert(allocations == before);
    inplace = input;
    assert(ik_impulse_process(state, inplace.data(), inplace.data(), length) == 0);
    for (size_t i = 0; i < actual.size(); ++i) assert(std::fabs(inplace[i] - actual[i]) < 0.000002f);

    ik_impulse_reset(state);
    std::fill(input.begin(), input.end(), 0);
    input[0] = 0.2f;
    processChunks(state, input, actual);
    for (int frame = 0; frame < length; ++frame) assert(actual[frame * 2 + 1] == 0);
    assert(std::fabs(actual[(impulseFrames - 1) * 2] - impulses[0][impulseFrames - 1] * kClearGain * 0.2f) < 0.000002f);
    assert(ik_impulse_tail_frames(state) == size_t(impulseFrames - 1));
    ik_impulse_reset(state);
    std::fill(input.begin(), input.end(), 0);
    processChunks(state, input, actual);
    for (float value : actual) assert(value == 0);

    // 有界满幅输入的相位组合能超过频响归一化峰值，峰值保护必须介入。
    for (int frame = 0; frame < impulseFrames; ++frame) {
        input[frame * 2] = impulses[0][impulseFrames - frame - 1] < 0 ? -1.0f : 1.0f;
        input[frame * 2 + 1] = input[frame * 2];
    }
    processChunks(state, input, actual);
    for (float value : actual) assert(std::isfinite(value) && std::fabs(value) <= 0.99901f);
    assert(std::fabs(actual[(impulseFrames - 1) * 2]) > 0.9f);

    ik_impulse_configure(state, 0, 0);
    for (size_t i = 0; i < input.size(); ++i) input[i] = std::sin(i * 0.035f) * 0.15f;
    assert(ik_impulse_configure(state, 1, 1) == 0);
    assert(ik_impulse_transitioning(state) && !ik_impulse_enabled(state));
    const int peakFrame = rate == 48000 ? 5995 : 5508;
    assert(ik_impulse_process(state, input.data(), actual.data(), peakFrame) == 0);
    assert(std::memcmp(input.data(), actual.data(), peakFrame * 2 * sizeof(float)) == 0);
    assert(ik_impulse_transitioning(state) && !ik_impulse_enabled(state));
    processChunks(state, input, actual);
    assert(!ik_impulse_transitioning(state) && ik_impulse_enabled(state));
    assert(ik_impulse_delay_microseconds(state) > 124000);
    ik_impulse_configure(state, 0, 1);
    assert(ik_impulse_transitioning(state) && ik_impulse_enabled(state));
    processChunks(state, input, actual);
    assert(!ik_impulse_transitioning(state) && !ik_impulse_enabled(state));
    const int rampFrames = rate * 150 / 1000;
    assert(std::memcmp(input.data() + rampFrames * 2, actual.data() + rampFrames * 2,
                       (length - rampFrames) * 2 * sizeof(float)) == 0);
    for (int turn = 0; turn < 12; ++turn) {
        ik_impulse_configure(state, turn % 2, 1);
        ik_impulse_process(state, input.data(), actual.data(), 37);
        for (int sample = 0; sample < 74; ++sample) assert(std::isfinite(actual[sample]) && std::fabs(actual[sample]) < 1);
    }
    ik_impulse_configure(state, 1, 0);
    ik_impulse_reset(state);
    const auto start = std::chrono::steady_clock::now();
    for (int turn = 0; turn < rate * 2 / 256; ++turn) ik_impulse_process(state, input.data(), actual.data(), 256);
    const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    std::printf("IK_IMPULSE_SIGNAL rate=%d direct_error=%.9g audio_seconds=2 cpu_seconds=%.5f\n", rate, maximumError, seconds);
    assert(seconds < 2);
    ik_impulse_destroy(state);
}

static void allocationFailureGate() {
    for (int rate : {44100, 48000}) {
        const size_t before = allocations;
        IkImpulse *baseline = ik_impulse_create(rate);
        assert(baseline);
        const size_t count = allocations - before;
        ik_impulse_destroy(baseline);
        for (size_t failure = 1; failure <= count; ++failure) {
            failAllocation = allocations + failure;
            IkImpulse *state = ik_impulse_create(rate);
            failAllocation = std::numeric_limits<size_t>::max();
            assert(!state);
        }
        std::printf("IK_IMPULSE_ALLOCATION_FAILURE rate=%d injected_allocations=%zu\n", rate, count);
    }
}

int main() {
    assert(ik_impulse_abi_version() == 1);
    allocationFailureGate();
    for (int rate : {44100, 48000}) {
        IkImpulse *state = ik_impulse_create(rate);
        assert(state);
        std::vector<float> input(2 * 20000), output(input.size());
        for (size_t i = 0; i < input.size(); ++i) input[i] = float(i % 97) / 100;
        assert(ik_impulse_process(state, input.data(), output.data(), 20000) == 0);
        assert(input == output);
        assert(ik_impulse_delay_microseconds(state) == 0);
        assert(ik_impulse_configure(state, 1, 0) == 0);
        assert(ik_impulse_enabled(state));
        assert(ik_impulse_delay_microseconds(state) > 120000);
        assert(ik_impulse_tail_frames(state) > 14000);
        ik_impulse_reset(state);
        std::fill(input.begin(), input.end(), 0.0f);
        assert(ik_impulse_process(state, input.data(), output.data(), 20000) == 0);
        for (float value : output) assert(value == 0.0f);
        assert(ik_impulse_configure(state, 0, 1) == 0);
        assert(ik_impulse_process(state, input.data(), output.data(), 20000) == 0);
        assert(!ik_impulse_enabled(state));
        assert(ik_impulse_delay_microseconds(state) == 0);
        ik_impulse_destroy(state);
        signalGate(rate);
    }
    assert(!ik_impulse_create(96000));
    std::puts("IK_IMPULSE_GATE PASS bypass/direct_convolution/in_place/chunks/stereo/reset/tail/limiter/warmup/switch/no_allocation/performance");
}
