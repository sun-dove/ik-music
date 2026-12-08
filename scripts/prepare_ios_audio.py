#!/usr/bin/env python3
"""准备 iOS 音频验收素材；生成物仅位于 build/ios，不进入公开源码。"""

import argparse
import hashlib
import json
import shutil
import subprocess
from pathlib import Path


def expected_audio_files() -> list[str]:
    return [f"tone-{rate}.{ext}" for rate in (44100, 48000)
            for ext in ("wav", "mp3", "m4a", "flac")] + [
                "probe-48000.m4a", "probe-44100.flac", "probe-48000.mp3"]


def verify_pcm_fixtures(root: Path) -> None:
    output = root / "build" / "ios" / "lukmusic-pcm-fixtures"
    expected_manifest = [{"name": f"tone-{rate}.{ext}", "sampleRate": rate}
                         for rate in (44100, 48000)
                         for ext in ("wav", "mp3", "m4a", "flac")]
    if json.loads((output / "manifest.json").read_text(encoding="utf-8")) != expected_manifest:
        raise ValueError("PCM manifest 未完整包含既定8个格式门")
    checksums = json.loads((output / "checksums.json").read_text(encoding="utf-8"))
    expected = set(expected_audio_files() + ["manifest.json"])
    if set(checksums) != expected:
        raise ValueError("PCM 摘要清单缺项或包含非预期文件")
    for name in sorted(expected):
        content = (output / name).read_bytes()
        record = checksums[name]
        if not content or len(content) != record["bytes"] or hashlib.sha256(content).hexdigest() != record["sha256"]:
            raise ValueError(f"PCM 文件长度或SHA256不符：{name}")
    print("PCM 素材完整性通过：8项格式门、3项非周期音频及manifest的长度/SHA256均匹配")


def prepare_pcm_fixtures(root: Path) -> None:
    ffmpeg = shutil.which("ffmpeg")
    if ffmpeg is None:
        raise SystemExit("生成 PCM 正式验收素材需要 ffmpeg，请先安装 ffmpeg。")
    output = root / "build" / "ios" / "lukmusic-pcm-fixtures"
    output.mkdir(parents=True, exist_ok=True)
    codecs = {
        "wav": ["-c:a", "pcm_s16le"],
        "mp3": ["-c:a", "libmp3lame", "-b:a", "128k"],
        "m4a": ["-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"],
        "flac": ["-c:a", "flac"],
    }
    manifest = []
    for sample_rate in (44100, 48000):
        for extension, codec in codecs.items():
            name = f"tone-{sample_rate}.{extension}"
            subprocess.run(
                [ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                 "-f", "lavfi", "-i",
                 f"sine=frequency=997:sample_rate={sample_rate}:duration=8",
                 "-af", "pan=stereo|c0=c0|c1=0.7*c0", *codec, str(output / name)],
                check=True,
            )
            manifest.append({"name": name, "sampleRate": sample_rate})
    (output / "manifest.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    # 生命周期使用固定 seed 非周期素材，PCM 指纹才能区分重复数据与静音预取。
    for sample_rate, extension in ((48000, "m4a"), (44100, "flac"), (48000, "mp3")):
        subprocess.run(
            [ffmpeg, "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
             "-f", "lavfi", "-i",
             f"anoisesrc=sample_rate={sample_rate}:duration=8:color=white:seed=731:amplitude=0.15",
             "-af", "pan=stereo|c0=c0|c1=0.7*c0", *codecs[extension],
             str(output / f"probe-{sample_rate}.{extension}")], check=True)
    checksums = {}
    for name in expected_audio_files() + ["manifest.json"]:
        content = (output / name).read_bytes()
        checksums[name] = {"bytes": len(content), "sha256": hashlib.sha256(content).hexdigest()}
    (output / "checksums.json").write_text(
        json.dumps(checksums, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    verify_pcm_fixtures(root)
    print(f"已生成 {len(manifest)} 项格式门及3项非周期生命周期素材：{output}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--pcm-fixtures-only", action="store_true")
    mode.add_argument("--verify-pcm-fixtures", action="store_true")
    args = parser.parse_args()
    if args.pcm_fixtures_only:
        prepare_pcm_fixtures(Path(__file__).resolve().parents[1])
    else:
        verify_pcm_fixtures(Path(__file__).resolve().parents[1])


if __name__ == "__main__":
    main()
