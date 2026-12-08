#!/usr/bin/env python3
"""准备 iOS 音频验收素材；生成物仅位于 build/ios，不进入公开源码。"""

import argparse
import json
import shutil
import subprocess
from pathlib import Path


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
    print(f"已生成 {len(manifest)} 项真实解码验收素材：{output}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pcm-fixtures-only", action="store_true", required=True)
    args = parser.parse_args()
    if args.pcm_fixtures_only:
        prepare_pcm_fixtures(Path(__file__).resolve().parents[1])


if __name__ == "__main__":
    main()
