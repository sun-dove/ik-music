"""追加独立编解码对照素材；既有PCM素材与摘要保持原样。"""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess


def main():
    ffmpeg = shutil.which('ffmpeg')
    if not ffmpeg:
        raise SystemExit('独立编解码对照需要 ffmpeg')
    root = Path(__file__).resolve().parents[1]
    output = root / 'build/ios/lukmusic-pcm-fixtures'
    original = output / 'checksums.json'
    baseline = original.read_bytes()
    records = []
    for name, codec in [
        ('probe-codec-nopns-48000.m4a', ['-c:a', 'aac', '-b:a', '128k', '-aac_pns', '0', '-movflags', '+faststart']),
        ('probe-codec-lossless-48000.wav', ['-c:a', 'pcm_s16le']),
    ]:
        path = output / name
        subprocess.run([
            ffmpeg, '-hide_banner', '-loglevel', 'error', '-nostdin', '-y',
            '-f', 'lavfi', '-i', 'anoisesrc=sample_rate=48000:duration=8:color=white:seed=731:amplitude=0.15',
            '-af', 'pan=stereo|c0=c0|c1=0.7*c0', *codec, str(path),
        ], check=True)
        data = path.read_bytes()
        records.append({'file': name, 'bytes': len(data), 'sha256': hashlib.sha256(data).hexdigest(), 'encoderOptions': codec})
    if original.read_bytes() != baseline:
        raise SystemExit('原素材摘要被修改')
    # 原文件逐项再次校验，追加素材不能改写旧AAC，或把不同素材冒作复用结果。
    for name, item in json.loads(baseline).items():
        data = (output / name).read_bytes()
        if len(data) != item['bytes'] or hashlib.sha256(data).hexdigest() != item['sha256']:
            raise SystemExit('原素材已变化：' + name)
    (output / 'codec-probes.json').write_text(json.dumps({
        'schemaVersion': 1, 'purpose': '独立解码对照，不替代原PCM内容门',
        'ffmpeg': subprocess.check_output([ffmpeg, '-version'], text=True).splitlines()[0],
        'originalChecksumsSha256': hashlib.sha256(baseline).hexdigest(), 'files': records,
    }, ensure_ascii=False, indent=2), encoding='utf-8')
    print('已追加关闭PNS的AAC与无损WAV对照；原素材长度与摘要逐项保持。')


if __name__ == '__main__':
    main()
