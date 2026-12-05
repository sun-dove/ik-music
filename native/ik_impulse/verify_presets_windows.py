"""正式多预设 Windows 门，使用最终 DLL 与独立原始文件重建参考核。"""
import argparse
import ctypes as c
import hashlib
import json
from pathlib import Path
import struct
import time

import numpy as np

from verify_windows import Mpv, write_wave


ROOT = Path(__file__).resolve().parent


def independent_kernel(profile, rate):
    raw = (ROOT / "data/kugou" / profile["file"]).read_bytes()
    assert hashlib.sha256(raw).hexdigest() == profile["sha256"]
    chunks = {}
    position = 12
    while position + 8 <= len(raw):
        name, length = struct.unpack_from("<4sI", raw, position)
        chunks[name] = raw[position + 8:position + 8 + length]
        position += 8 + length + (length & 1)
    encoding, channels, source_rate, _, _, bits = struct.unpack_from("<HHIIHH", chunks[b"fmt "])
    assert channels == 2
    if encoding == 3:
        original = np.frombuffer(chunks[b"data"], dtype="<f4").reshape(-1, 2).astype(np.float64)
    else:
        assert encoding == 1 and bits == 24
        data = chunks[b"data"]
        values = [int.from_bytes(data[offset:offset + 3], "little", signed=True)
                  for offset in range(0, len(data), 3)]
        original = np.asarray(values, dtype=np.float64).reshape(-1, 2) / 8388608
    assert source_rate == profile["sourceSampleRate"] and len(original) == profile["sourceFrames"]
    if rate == source_rate:
        return original * profile["gain"]
    length = profile["rates"][str(rate)]["frames"]
    output = np.zeros((length, 2), dtype=np.float64)
    ratio = rate / source_rate
    cutoff = min(1, ratio) * 0.98
    # 与生成器的批处理实现独立，逐偏移累加完整输出参考。
    positions = np.arange(length) / ratio
    for offset in range(-64, 65):
        indices = np.floor(positions).astype(np.int64) + offset
        distance = positions - indices
        valid = (indices >= 0) & (indices < len(original)) & (np.abs(distance) <= 64)
        weights = cutoff / ratio * np.sinc(cutoff * distance[valid])
        weights *= np.i0(10 * np.sqrt(1 - (distance[valid] / 64) ** 2)) / np.i0(10)
        output[valid] += original[indices[valid]] * weights[:, None]
    return output.astype(np.float32).astype(np.float64) * profile["gain"]


class PresetMpv(Mpv):
    def __init__(self, dll):
        super().__init__(dll)
        self.lib.ik_impulse_preset_count.restype = c.c_int
        assert self.lib.ik_impulse_preset_count() == 9
        self.lib.ik_impulse_report_preset.argtypes = [c.c_int64]
        self.lib.ik_impulse_report_preset.restype = c.c_int64

    def report(self, request):
        report = super().report(request)
        report["preset"] = self.lib.ik_impulse_report_preset(request)
        return report


def runtime_gate(mpv, output, profiles):
    source = output / "presets-live.wav"
    write_wave(source, np.zeros((48000 * 20, 2)), 48000)
    request = 7000
    handle = mpv.create("@ikimpulse:lavfi=[ikimpulse=enabled=0:request=7000]")
    results = []
    try:
        mpv.command(handle, "loadfile", source)
        mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0)
        for index, profile in enumerate(profiles):
            preset = profile["id"]
            mpv.command(handle, "af-command", "ikimpulse", "enabled", "0")
            request += 1
            mpv.command(handle, "af-command", "ikimpulse", "request", request)
            mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0
                     and not mpv.report(request)["enabled"] and not mpv.report(request)["transitioning"])
            mpv.command(handle, "af-command", "ikimpulse", "preset", preset)
            request += 1
            mpv.command(handle, "af-command", "ikimpulse", "request", request)
            mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0)
            disabled = mpv.report(request)
            assert disabled["preset"] == preset and disabled["enabled"] == disabled["error"] == 0
            started = time.perf_counter()
            mpv.command(handle, "af-command", "ikimpulse", "enabled", "1")
            prepare_ms = (time.perf_counter() - started) * 1000
            request += 1
            mpv.command(handle, "af-command", "ikimpulse", "request", request)
            mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0
                     and mpv.report(request)["enabled"] == 1 and not mpv.report(request)["transitioning"])
            active = mpv.report(request)
            assert active["preset"] == preset and active["error"] == 0
            assert active["delay_microseconds"] == profile["rates"]["48000"]["delayMicroseconds"]
            # 开启期间修改预设必须保留当前核并提供错误状态。
            mpv.command(handle, "af-command", "ikimpulse", "preset", 0)
            rejected = mpv.report(request)
            assert rejected["preset"] == preset and rejected["enabled"] == 1 and rejected["error"] == 3
            mpv.command(handle, "af-command", "ikimpulse", "preset", 999999)
            assert mpv.report(request)["error"] == 4 and mpv.report(request)["preset"] == preset
            mpv.command(handle, "af-command", "ikimpulse", "enabled", "1")
            assert mpv.report(request)["error"] == 0
            # 保存的 af 仍为初始 Clear，内部图重建须保留最近运行时预设。
            seek_position = 1 + index * 2
            mpv.command(handle, "seek", seek_position, "absolute+exact")
            mpv.wait(handle, lambda: mpv.prop(handle, "seeking") == "no"
                     and float(mpv.prop(handle, "time-pos") or 0) >= seek_position
                     and mpv.report(request)["frames"] > 0 and mpv.report(request)["enabled"] == 1
                     and not mpv.report(request)["transitioning"])
            after_seek = mpv.report(request)
            assert after_seek["preset"] == preset and after_seek["error"] == 0, (preset, request, after_seek)
            results.append({"preset": preset, "active": active, "prepareMs": prepare_ms,
                            "rejectEnabledSwitch": True, "rejectUnknown": True, "survivesInternalReset": True})
        mpv.set(handle, "pause", "yes")
        mpv.wait(handle, lambda: mpv.prop(handle, "pause") == "yes")
        mpv.command(handle, "af-command", "ikimpulse", "enabled", "0")
        request += 1
        mpv.command(handle, "af-command", "ikimpulse", "request", request)
        mpv.set(handle, "pause", "no")
        mpv.wait(handle, lambda: mpv.report(request)["frames"] > 0
                 and not mpv.report(request)["enabled"] and not mpv.report(request)["transitioning"])
        assert mpv.report(request)["delay_microseconds"] == 0
    finally:
        mpv.destroy(handle)
    return results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--dll", required=True)
    parser.add_argument("--output-dir", required=True)
    args = parser.parse_args()
    dll, output = Path(args.dll).resolve(), Path(args.output_dir).resolve()
    output.mkdir(parents=True, exist_ok=True)
    profiles = json.loads((ROOT / "data/kugou/profiles.json").read_text(encoding="utf-8"))
    mpv = PresetMpv(dll)
    results = {"dllSha256": hashlib.sha256(dll.read_bytes()).hexdigest(), "cases": []}
    for rate in (44100, 48000):
        samples = np.zeros((rate, 2))
        positions = (rate * 2 // 5, rate * 7 // 10)
        samples[positions[0], 0] = samples[positions[1], 1] = 0.125
        source = output / f"presets-input-{rate}.wav"
        write_wave(source, samples, rate)
        _, baseline, _, _, _ = mpv.render(source, output / f"presets-dry-{rate}.wav", "", 0)
        for profile in profiles:
            preset = profile["id"]
            request = rate + preset
            base = f"ikimpulse=preset={preset}:request={request}"
            _, bypass, report, _, _ = mpv.render(source, output / f"preset-{preset}-off-{rate}.wav",
                f"@ikimpulse:lavfi=[{base}:enabled=0]", request)
            assert np.array_equal(bypass, baseline) and report["preset"] == preset and report["enabled"] == 0
            _, actual, report, _, _ = mpv.render(source, output / f"preset-{preset}-on-{rate}.wav",
                f"@ikimpulse:lavfi=[{base}:enabled=1]", request)
            kernel = independent_kernel(profile, rate)
            expected = np.zeros((len(samples) + len(kernel) - 1, 2))
            for channel, position in enumerate(positions):
                expected[position:position + len(kernel), channel] = kernel[:, channel] * 0.125
            assert len(actual) == len(expected), (preset, rate, len(actual), len(expected))
            error = float(np.max(np.abs(actual - expected)))
            assert error < 2e-6, (preset, rate, error)
            assert report["preset"] == preset and report["enabled"] == 1 and report["error"] == 0
            assert report["delay_microseconds"] == profile["rates"][str(rate)]["delayMicroseconds"]
            combined = f"@ikspatial:lavfi=[equalizer=f=1000:t=q:w=1:g=-6,ikhrtf=strength=0.65:request=43],@ikimpulse:lavfi=[{base}:enabled=1]"
            _, mixed, report, spatial_frames, _ = mpv.render(source, output / f"preset-{preset}-combined-{rate}.wav", combined, request)
            assert report["enabled"] == 1 and report["preset"] == preset and spatial_frames > 0
            assert np.all(np.isfinite(mixed)) and np.max(np.abs(mixed)) <= 1
            results["cases"].append({"preset": preset, "sampleRate": rate, "maxError": error,
                                     "frames": len(kernel), "bypassExact": True, "eqHrtfCombined": True})
    results["runtime"] = runtime_gate(mpv, output, profiles)
    source = output / "long-kernel-performance.wav"
    position = np.arange(48000 * 10) / 48000
    samples = np.column_stack((0.1 * np.sin(position * 440 * 2 * np.pi), 0.1 * np.sin(position * 660 * 2 * np.pi)))
    write_wave(source, samples, 48000)
    started = time.process_time()
    _, actual, report, _, _ = mpv.render(source, output / "long-kernel-performance-render.wav",
        "@ikimpulse:lavfi=[ikimpulse=preset=5895:enabled=1:request=9000]", 9000)
    seconds = time.process_time() - started
    assert seconds < 10 and np.all(np.isfinite(actual)) and report["preset"] == 5895
    results["longKernelPerformance"] = {"audioSeconds": 10, "cpuSeconds": seconds, "realtimeFraction": seconds / 10}
    (output / "windows-presets-results.json").write_text(json.dumps(results, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps(results, ensure_ascii=True, indent=2))


if __name__ == "__main__":
    main()
