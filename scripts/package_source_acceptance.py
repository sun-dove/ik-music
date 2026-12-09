"""封装独立 iPhone 音源验收入口；不作为正式产品交付包。"""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess


def main():
    root = Path(__file__).resolve().parents[1]
    version = json.loads((root / 'lukmusic-version.json').read_text(encoding='utf-8'))
    app = root / 'build/ios/iphoneos/Runner.app'
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    for key, value in {
        'CFBundleDisplayName': 'LukMusic',
        'CFBundleIdentifier': 'app.videomusic.player',
        'CFBundleShortVersionString': version['version'],
        'CFBundleVersion': str(version['build']),
    }.items():
        if info.get(key) != value:
            raise ValueError('验收包身份或版本不一致：' + key)
    architecture = subprocess.check_output(['lipo', '-archs', str(app / info['CFBundleExecutable'])], text=True).strip()
    if architecture != 'arm64':
        raise ValueError('验收包不是 iPhone arm64')
    assets = app / 'Frameworks/App.framework/flutter_assets'
    manifest = json.loads((assets / 'assets/bundled-sources/manifest.json').read_text(encoding='utf-8'))
    if manifest['sources'] or (assets / 'assets/source-acceptance/samples.json').exists():
        raise ValueError('公共构建中不得加入私人候选或样本')
    output = root / 'build/lukmusic-source-acceptance'
    output.mkdir(parents=True, exist_ok=True)
    staging = root / 'build/lukmusic-source-acceptance-payload'
    if staging.exists():
        raise ValueError('验收封装临时目录已存在')
    filename = f"LukMusic-SourceAcceptance-{version['version']}-build{version['build']}-ios-arm64-unsigned.ipa"
    ipa = output / filename
    if ipa.exists():
        raise ValueError('验收包已存在，不覆盖')
    payload = staging / 'Payload'
    payload.mkdir(parents=True)
    try:
        shutil.copytree(app, payload / 'LukMusic.app', symlinks=True)
        subprocess.run(['ditto', '-c', '-k', '--keepParent', str(payload), str(ipa)], check=True)
    finally:
        if staging.resolve().parent != (root / 'build').resolve():
            raise ValueError('临时目录越界')
        shutil.rmtree(staging)
    record = {
        'purpose': '独立音源播放验收入口，运行后需装回正式产品包',
        'version': version['version'], 'build': version['build'],
        'bundleId': info['CFBundleIdentifier'], 'architecture': architecture,
        'sourceCommit': os.environ.get('GITHUB_SHA', ''),
        'target': 'ios/acceptance/source_playback_host.dart',
        'containsPrivateSources': False, 'signedForDevice': False,
        'sourcePlaybackOnDevice': 'pending', 'productRelease': False,
        'ipa': filename, 'sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
    }
    (output / 'LukMusic-SourceAcceptance-build.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print('已封装独立验收入口，未执行真机源播放，不是正式产品包。')


if __name__ == '__main__':
    main()
