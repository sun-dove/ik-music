#!/usr/bin/env python3
"""复制固定 just_audio 版本并准备 iOS 音效隔离包。"""

import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from urllib.parse import unquote, urlparse


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--package-cache', type=Path, help='已下载的 just_audio 0.9.46 缓存目录')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    lock = (root / 'pubspec.lock').read_text(encoding='utf-8')
    if not re.search(r'^  just_audio:\n(?:(?!^  \S).|\n)*?    version: "0\.9\.46"$', lock, re.M):
        raise SystemExit('pubspec.lock 没有固定 just_audio 0.9.46，拒绝自动升级依赖')
    cache = args.package_cache
    if cache is None:
        config_path = root / '.dart_tool/package_config.json'
        config = json.loads(config_path.read_text(encoding='utf-8'))
        package = next(item for item in config['packages'] if item['name'] == 'just_audio')
        uri = urlparse(package['rootUri'])
        location = unquote(uri.path)
        if uri.scheme == 'file':
            if sys.platform == 'win32' and location.startswith('/'):
                location = location[1:]
            cache = Path(location)
        else:
            cache = config_path.parent / location
    cache = cache.resolve()
    if '.ik-packages' in cache.parts:
        raise SystemExit('当前依赖已指向隔离副本，请显式提供 --package-cache 原始固定版本路径')
    if cache.name != 'just_audio-0.9.46':
        raise SystemExit('缓存目录不是 just_audio-0.9.46')
    output = (root / '.ik-packages/just_audio').resolve()
    if output.parent != (root / '.ik-packages').resolve() or root not in output.parents:
        raise SystemExit('隔离包路径不在项目内')
    override = root / 'pubspec_overrides.yaml'
    expected = 'dependency_overrides:\n  just_audio:\n    path: .ik-packages/just_audio\n'
    if override.exists() and override.read_text(encoding='utf-8').strip() != expected.strip():
        raise SystemExit('现有 pubspec_overrides.yaml 含其他配置，拒绝覆盖')
    if output.exists():
        shutil.rmtree(output)
    shutil.copytree(cache, output)
    subprocess.run([sys.executable, str(root / 'native/ik_spatial/prepare_ios.py'),
                    '--package-dir', str(output)], check=True)
    override.write_text(expected, encoding='utf-8')
    print('依赖隔离完成；接着运行 flutter pub get --offline，再使用 --no-pub 构建。')
    print('请在构建后恢复原 pubspec.lock；正式源代码不提交 .ik-packages 或 overrides。')


if __name__ == '__main__':
    main()
