"""从随源保留的八款脉冲生成完整双采样率核，原 Clear 数据单独保留。"""
import hashlib
import json
import math
from pathlib import Path
import struct

import numpy as np


ROOT = Path(__file__).resolve().parent
DATA = ROOT / "data/kugou"


def read_wave(path):
    raw = path.read_bytes()
    if raw[:4] != b"RIFF" or raw[8:12] != b"WAVE":
        raise ValueError(f"无效 WAV 文件 {path.name}")
    chunks = {}
    offset = 12
    while offset + 8 <= len(raw):
        name, size = struct.unpack_from("<4sI", raw, offset)
        if offset + 8 + size > len(raw):
            raise ValueError(f"WAV 块超出文件长度 {path.name}")
        chunks[name] = raw[offset + 8:offset + 8 + size]
        offset += 8 + size + (size & 1)
    encoding, channels, rate, _, alignment, bits = struct.unpack_from("<HHIIHH", chunks[b"fmt "])
    if channels != 2 or rate not in (44100, 48000):
        raise ValueError(f"未支持的声道或采样率 {path.name}")
    data = chunks[b"data"]
    if len(data) % alignment:
        raise ValueError(f"WAV 样本未对齐 {path.name}")
    if (encoding, bits, alignment) == (3, 32, 8):
        samples = np.frombuffer(data, dtype="<f4").reshape(-1, 2).astype(np.float64)
    elif (encoding, bits, alignment) == (1, 24, 6):
        packed = np.frombuffer(data, dtype=np.uint8).reshape(-1, 3).astype(np.int32)
        values = packed[:, 0] | (packed[:, 1] << 8) | (packed[:, 2] << 16)
        values = (values ^ 0x800000) - 0x800000
        samples = (values.astype(np.float64) / 8388608).reshape(-1, 2)
    else:
        raise ValueError(f"未支持的 WAV 编码 {path.name}")
    if not len(samples) or not np.all(np.isfinite(samples)):
        raise ValueError(f"WAV 包含空核或非有限值 {path.name}")
    return rate, samples


def resample_ir(source, source_rate, target_rate):
    ratio = target_rate / source_rate
    radius = 64
    cutoff = min(1, ratio) * 0.98
    length = math.ceil((len(source) + radius) * ratio)
    output = np.zeros((length, 2), dtype=np.float64)
    # 批量计算相同的 Kaiser 窗 sinc，保留原核及重采样尾部。
    for start in range(0, length, 8192):
        positions = np.arange(start, min(length, start + 8192)) / ratio
        centers = np.floor(positions).astype(np.int64)
        block = output[start:start + len(positions)]
        for offset in range(-radius, radius + 1):
            indices = centers + offset
            distance = positions - indices
            valid = (indices >= 0) & (indices < len(source)) & (np.abs(distance) <= radius)
            weights = cutoff / ratio * np.sinc(cutoff * distance[valid])
            weights *= np.i0(10 * np.sqrt(1 - (distance[valid] / radius) ** 2)) / np.i0(10)
            block[valid] += source[indices[valid]] * weights[:, None]
    return output.astype(np.float32).astype(np.float64)


def main():
    sources = json.loads((DATA / "sources.json").read_text(encoding="utf-8"))
    lines = ["// 由 generate_presets.py 生成，来源与完整参数见 data/kugou。",
             "#ifndef IK_PRESET_DATA_H", "#define IK_PRESET_DATA_H"]
    profiles = []
    for source in sources["presets"]:
        path = DATA / source["file"]
        raw = path.read_bytes()
        if len(raw) != source["bytes"] or hashlib.sha256(raw).hexdigest() != source["sha256"]:
            raise ValueError(f"脉冲来源校验失败 {path.name}")
        source_rate, samples = read_wave(path)
        kernels = {source_rate: samples}
        target_rate = 44100 if source_rate == 48000 else 48000
        kernels[target_rate] = resample_ir(samples, source_rate, target_rate)
        peaks = {rate: np.max(np.abs(np.fft.rfft(kernel, n=1048576, axis=0)), axis=0)
                 for rate, kernel in kernels.items()}
        gain = 10 ** (-1 / 20) / max(float(np.max(peak)) for peak in peaks.values())
        preset_id = source["id"]
        profile = {**source, "sourceSampleRate": source_rate,
                   "sourceFrames": len(samples), "gain": gain, "gainDb": 20 * math.log10(gain),
                   "normalizationFftSize": 1048576, "normalizationHeadroomDb": 1,
                   "resampling": {"algorithm": "windowed sinc / Kaiser", "radiusInputFrames": 64,
                                  "beta": 10, "cutoff": "min(1, target/source) * 0.98",
                                  "impulseAmplitudeCorrection": "source / target",
                                  "tail": "完整原核及重采样尾部", "dtype": "float32"}, "rates": {}}
        for rate, kernel in sorted(kernels.items()):
            peak_frames = np.argmax(np.abs(kernel), axis=0).tolist()
            delay = round(max(peak_frames) * 1000000 / rate)
            profile["rates"][str(rate)] = {
                "frames": len(kernel), "peakFrames": peak_frames, "delayMicroseconds": delay,
                "frequencyResponsePeak": peaks[rate].tolist(),
            }
            lines.append(f"static const float kPreset{preset_id}_{rate}[2][{len(kernel)}] = {{")
            for channel in range(2):
                lines.append("{")
                for start in range(0, len(kernel), 8):
                    lines.append(", ".join(f"{value:.9e}f" for value in kernel[start:start + 8, channel]) + ",")
                lines.append("},")
            lines.append("};")
        profiles.append(profile)
    lines.extend(["struct IkPresetKernel {", "    int preset, rate, frames, delayMicroseconds;",
                  "    float gain;", "    const float *channels[2];", "};",
                  "static const IkPresetKernel kPresetKernels[] = {"])
    for profile in profiles:
        for rate, values in sorted(profile["rates"].items()):
            name = f"kPreset{profile['id']}_{rate}"
            lines.append(f"    {{{profile['id']}, {rate}, {values['frames']}, {values['delayMicroseconds']}, "
                         f"{profile['gain']:.10e}f, {{{name}[0], {name}[1]}}}},")
    lines.extend(["};", "#endif"])
    (ROOT / "ik_preset_data.h").write_text("\n".join(lines) + "\n", encoding="utf-8")
    (DATA / "profiles.json").write_text(json.dumps(profiles, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps([{key: profile[key] for key in ("id", "name", "sourceFrames", "gainDb", "rates")}
                      for profile in profiles], ensure_ascii=True, indent=2))


if __name__ == "__main__":
    main()
