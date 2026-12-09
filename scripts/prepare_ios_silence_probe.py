#!/usr/bin/env python3
"""追加独立合法静音素材；原 PCM 素材及摘要不变，不依赖编码器版本。"""

import hashlib
import io
import json
from pathlib import Path
import struct
import wave


FILE_NAME = "probe-legal-silence-48000.wav"
SAMPLE_RATE = 48000
FRAME_COUNT = 8 * SAMPLE_RATE
ZERO_START = SAMPLE_RATE
ZERO_END = 3 * SAMPLE_RATE


def fixture_bytes() -> bytes:
    pcm = bytearray(FRAME_COUNT * 4)
    # 每段各自初始化；左右声道依次消耗一个 xorshift32 值。
    # 非零区逐样本排除零，静音区保持 bytearray 的精确正零。
    for first, last, seed in ((0, ZERO_START, 731),
                              (ZERO_END, FRAME_COUNT, 1901)):
        state = seed
        for frame in range(first, last):
            for channel in range(2):
                state ^= (state << 13) & 0xffffffff
                state ^= state >> 17
                state ^= (state << 5) & 0xffffffff
                state &= 0xffffffff
                sample = ((state >> 8) % 8192) - 4096
                struct.pack_into("<h", pcm, (frame * 2 + channel) * 2,
                                 sample if sample else 1)
    output = io.BytesIO()
    with wave.open(output, "wb") as audio:
        audio.setnchannels(2)
        audio.setsampwidth(2)
        audio.setframerate(SAMPLE_RATE)
        audio.writeframes(pcm)
    return output.getvalue()


def verify_fixture(data: bytes) -> None:
    with wave.open(io.BytesIO(data), "rb") as audio:
        if (audio.getnchannels(), audio.getsampwidth(), audio.getframerate(),
                audio.getnframes(), audio.getcomptype()) != (
                    2, 2, SAMPLE_RATE, FRAME_COUNT, "NONE"):
            raise ValueError("合法静音素材的 WAV 格式或长度不符")
        pcm = audio.readframes(FRAME_COUNT)
    if len(pcm) != FRAME_COUNT * 4:
        raise ValueError("合法静音素材未完整读取")
    for index, (sample,) in enumerate(struct.iter_unpack("<h", pcm)):
        expected_zero = ZERO_START <= index // 2 < ZERO_END
        if (sample == 0) != expected_zero:
            raise ValueError(f"素材第 {index // 2} 帧的零区/非零锚点不符")


def prepare_probe(output: Path) -> dict:
    original = output / "checksums.json"
    baseline = original.read_bytes()
    records = json.loads(baseline)

    def verify_originals() -> None:
        if original.read_bytes() != baseline:
            raise ValueError("原素材摘要被修改")
        for name, item in records.items():
            data = (output / name).read_bytes()
            if (len(data) != item["bytes"] or
                    hashlib.sha256(data).hexdigest() != item["sha256"]):
                raise ValueError("原素材已变化：" + name)

    verify_originals()
    data = fixture_bytes()
    verify_fixture(data)
    manifest = {
        "schemaVersion": 1,
        "purpose": "独立合法媒体静音门；不替代原有内容与重置门",
        "fileName": FILE_NAME,
        "byteLength": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "sampleRate": SAMPLE_RATE,
        "channels": 2,
        "sampleFormat": "signed_pcm16_little_endian",
        "frameCount": FRAME_COUNT,
        "zeroStartFrame": ZERO_START,
        "zeroEndFrameExclusive": ZERO_END,
        "generator": {
            "algorithm": "xorshift32",
            "shifts": [13, 17, 5],
            "sampleRule": "((state >> 8) % 8192) - 4096；零替换为1",
            "channelOrder": "每帧先左后右",
        },
        "regions": [
            {"firstFrame": 0, "endFrameExclusive": ZERO_START,
             "kind": "nonzero_anchor", "seed": 731},
            {"firstFrame": ZERO_START, "endFrameExclusive": ZERO_END,
             "kind": "exact_positive_zero"},
            {"firstFrame": ZERO_END, "endFrameExclusive": FRAME_COUNT,
             "kind": "nonzero_anchor", "seed": 1901},
        ],
        "originalChecksumsSha256": hashlib.sha256(baseline).hexdigest(),
    }
    (output / FILE_NAME).write_bytes(data)
    (output / "silence-probe.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    verify_originals()
    print("已追加8秒无损素材：0–1秒非零、1–3秒精确静音、3–8秒非零；原素材摘要保持。")
    return manifest


if __name__ == "__main__":
    prepare_probe(Path(__file__).resolve().parents[1] / "build/ios/lukmusic-pcm-fixtures")
