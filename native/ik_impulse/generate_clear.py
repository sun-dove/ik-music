"""从固定来源脉冲生成两采样率完整卷积核及可复核参数。"""
import hashlib
import json
import math
from pathlib import Path
import struct

import numpy as np

ROOT = Path(__file__).resolve().parent
SOURCE_SHA256 = "ce8b692863f96a5ef426462c217766815ccf19c48f67344d4a07f3c3617aa4ca"


def read_source():
    raw = (ROOT / "data/Clear.wav").read_bytes()
    assert hashlib.sha256(raw).hexdigest() == SOURCE_SHA256
    assert raw[:4] == b"RIFF" and raw[8:12] == b"WAVE"
    offset = 12
    chunks = {}
    while offset + 8 <= len(raw):
        name = raw[offset:offset + 4]
        size = struct.unpack_from("<I", raw, offset + 4)[0]
        chunks[name] = raw[offset + 8:offset + 8 + size]
        offset += 8 + size + (size & 1)
    encoding, channels, rate, _, _, bits = struct.unpack_from("<HHIIHH", chunks[b"fmt "])
    assert (encoding, channels, rate, bits) == (3, 2, 48000, 32)
    return np.frombuffer(chunks[b"data"], dtype="<f4").reshape(-1, 2).astype(np.float64)


def resample_ir(source):
    ratio = 147 / 160
    radius = 64
    cutoff = ratio * 0.98
    output = np.zeros((math.ceil((len(source) + radius) * ratio), 2))
    for index in range(len(output)):
        position = index / ratio
        taps = np.arange(math.ceil(position - radius), math.floor(position + radius) + 1)
        distance = position - taps
        window = np.i0(10 * np.sqrt(np.maximum(0, 1 - (distance / radius) ** 2))) / np.i0(10)
        weights = cutoff * np.sinc(distance * cutoff) * window / ratio
        valid = (taps >= 0) & (taps < len(source))
        output[index] = weights[valid] @ source[taps[valid]]
    return output.astype(np.float32).astype(np.float64)


def main():
    kernels = {48000: read_source()}
    kernels[44100] = resample_ir(kernels[48000])
    peaks = {rate: np.max(np.abs(np.fft.rfft(samples, n=1048576, axis=0)), axis=0)
             for rate, samples in kernels.items()}
    gain = 10 ** (-1 / 20) / max(float(np.max(peak)) for peak in peaks.values())
    profile = {
        "sourceSha256": SOURCE_SHA256,
        "sourceRepository": "https://github.com/Ssssakurrra/KuGou-viper--Sound-effect",
        "sourceCommit": "1ac38730c2204d7b7240f0c86bf295caf6e28062",
        "sourceFile": "Clear.wav",
        "resampling": {"algorithm": "windowed sinc / Kaiser", "ratio": "147/160",
                       "radiusInputFrames": 64, "beta": 10, "cutoff": "0.98 * 147/160",
                       "impulseAmplitudeCorrection": "1 / (147/160)",
                       "tail": "原样本完整保留并保留重采样滤波尾部", "dtype": "float32"},
        "normalizationFftSize": 1048576,
        "normalizationHeadroomDb": 1,
        "gain": gain,
        "gainDb": 20 * math.log10(gain),
        "rates": {},
    }
    lines = ["// 由 generate_clear.py 生成。来源、授权及重采样参数见 NOTICE.md。",
             "#ifndef IK_CLEAR_DATA_H", "#define IK_CLEAR_DATA_H",
             f"static const float kClearGain = {gain:.10e}f;"]
    for rate, samples in sorted(kernels.items()):
        peak_frames = np.argmax(np.abs(samples), axis=0).tolist()
        delay = round(max(peak_frames) * 1000000 / rate)
        profile["rates"][str(rate)] = {
            "frames": len(samples), "peakFrames": peak_frames, "delayMicroseconds": delay,
            "frequencyResponsePeak": peaks[rate].tolist(),
        }
        lines.extend([f"static const int kClearFrames{rate} = {len(samples)};",
                      f"static const int kClearDelay{rate} = {delay};",
                      f"static const float kClear{rate}[2][{len(samples)}] = {{"])
        for channel in range(2):
            lines.append("{")
            for start in range(0, len(samples), 8):
                lines.append(", ".join(f"{value:.9e}f" for value in samples[start:start + 8, channel]) + ",")
            lines.append("},")
        lines.append("};")
    lines.append("#endif")
    (ROOT / "ik_clear_data.h").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (ROOT / "data/clear-profile.json").write_text(json.dumps(profile, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(profile, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
