"""在本机副本注入音源资源；Android/iPhone 输出必须重新签名。"""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import zipfile


def digest(data):
    return hashlib.sha256(data).hexdigest()


def source_files(path):
    raw_manifest = path.read_bytes()
    manifest = json.loads(raw_manifest.decode('utf-8'))
    if (manifest.get('schemaVersion') != 1
            or not re.fullmatch(r'\d+\.\d+\.\d+', manifest.get('productVersion', ''))
            or type(manifest.get('productBuild')) is not int
            or manifest['productBuild'] < 1
            or not isinstance(manifest.get('sources'), list)
            or len(manifest['sources']) > 64):
        raise ValueError('包内清单格式无效')
    files = {'assets/bundled-sources/manifest.json': raw_manifest}
    keys, hashes, aliases = set(), set(), set()
    total = 0
    root = path.parent.resolve()
    for row in manifest['sources']:
        key, sha = row.get('sourceKey', ''), row.get('sha256', '')
        alias = row.get('publicSourceKey')
        if (not re.fullmatch(r'bundled:[a-z0-9][a-z0-9._-]{0,79}', key)
                or key in keys or not re.fullmatch('[0-9a-f]{64}', sha) or sha in hashes
                or row.get('relativeFile') != f'scripts/{sha}.js'
                or type(row.get('byteLength')) is not int
                or not 0 < row['byteLength'] <= 1024 * 1024
                or not isinstance(row.get('name'), str) or not row['name'].strip()
                or len(row['name']) > 160
                or not isinstance(row.get('version'), str) or len(row['version']) > 160
                or (alias is not None and (not isinstance(alias, str)
                    or not re.fullmatch(r'pdone:[a-z0-9]+', alias) or alias in aliases))):
            raise ValueError('音源身份、路径或预算无效')
        source = (root / row['relativeFile']).resolve()
        if not source.is_relative_to(root):
            raise ValueError('音源文件路径越界')
        data = source.read_bytes()
        if len(data) != row['byteLength'] or digest(data) != sha:
            raise ValueError('音源原始长度或摘要不匹配')
        text = data.decode('utf-8-sig', errors='strict')
        def header(field):
            match = re.search(r'^\s*(?:\*|//)?\s*@' + field + r'\s+([^\r\n]+)', text, re.MULTILINE)
            return re.sub(r'\s*\*/\s*$', '', match.group(1)).strip() if match else ''
        if header('name') != row['name'] or header('version') != row['version']:
            raise ValueError('脚本头部与清单不符')
        files['assets/bundled-sources/' + row['relativeFile']] = data
        keys.add(key)
        hashes.add(sha)
        if alias is not None:
            aliases.add(alias)
        total += len(data)
    if total > 8 * 1024 * 1024:
        raise ValueError('总资源预算超限')
    return manifest, files


def verify_base(args, source, manifest, asset_root):
    if args.platform == 'windows':
        original = json.loads((source / asset_root / 'assets/bundled-sources/manifest.json').read_text(encoding='utf-8'))
        environment = dict(os.environ, LUKMUSIC_VERSION_EXE=str(source / 'lukmusic.exe'))
        command = '$v=[Diagnostics.FileVersionInfo]::GetVersionInfo($env:LUKMUSIC_VERSION_EXE); @{version=(@($v.FileMajorPart,$v.FileMinorPart,$v.FileBuildPart)-join ".");build=$v.FilePrivatePart}|ConvertTo-Json -Compress'
        metadata = json.loads(subprocess.check_output(['powershell.exe', '-NoLogo', '-NoProfile', '-Command', command], env=environment, text=True))
        version, build = metadata['version'], metadata['build']
    else:
        with zipfile.ZipFile(source) as archive:
            original = json.loads(archive.read(asset_root + 'assets/bundled-sources/manifest.json'))
            if args.platform == 'ios':
                metadata = plistlib.loads(archive.read('Payload/LukMusic.app/Info.plist'))
                if metadata.get('CFBundleIdentifier') != 'app.videomusic.player' or metadata.get('CFBundleDisplayName') != 'LukMusic':
                    raise ValueError('iPhone 基础包产品身份不符')
                version, build = metadata['CFBundleShortVersionString'], int(metadata['CFBundleVersion'])
            else:
                if args.android_aapt is None or not args.android_aapt.is_file():
                    raise ValueError('Android 注入前必须用 --android-aapt 指定 SDK 的 aapt2.exe 核对基础包身份')
                badging = subprocess.check_output([str(args.android_aapt.resolve()), 'dump', 'badging', str(source)], text=True, encoding='utf-8')
                match = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.MULTILINE)
                if not match or match[1] != 'app.videomusic.player':
                    raise ValueError('Android 基础包产品身份不符')
                version, code = match[3], int(match[2])
                architectures = {name.split('/')[1] for name in archive.namelist() if name.startswith('lib/') and name.endswith('.so')}
                offset = {'armeabi-v7a': 1000, 'arm64-v8a': 2000, 'x86_64': 3000}
                build = code
                if code != manifest['productBuild']:
                    build = code - offset.get(next(iter(architectures)), -1) if len(architectures) == 1 else -1
    if (version != manifest['productVersion'] or build != manifest['productBuild']
            or original.get('schemaVersion') != 1
            or original.get('productVersion') != version or original.get('productBuild') != build):
        raise ValueError('基础程序、基础清单和注入清单的版本/build不一致')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--platform', required=True, choices=['windows', 'android', 'ios'])
    parser.add_argument('--input', required=True, type=Path, help='Windows 完整目录，或基础 APK/未签名 IPA')
    parser.add_argument('--output', required=True, type=Path, help='必须尚不存在；不覆盖旧交付物')
    parser.add_argument('--manifest', required=True, type=Path)
    parser.add_argument('--acceptance-samples', type=Path, help='仅独立验收入口使用，不用于正式产品包')
    parser.add_argument('--android-aapt', type=Path, help='Android SDK 的 aapt2，用于读取基础 APK 实际身份和版本')
    args = parser.parse_args()
    source, output = args.input.resolve(), args.output.resolve()
    report = output.parent / (output.name + '.sources.json')
    if output.exists() or report.exists() or output == source or output.is_relative_to(source):
        raise ValueError('输出或报告已存在，或输出在输入目录内')
    manifest, files = source_files(args.manifest.resolve())
    if args.acceptance_samples is not None:
        sample_bytes = args.acceptance_samples.read_bytes()
        samples = json.loads(sample_bytes.decode('utf-8'))
        hashes = [row['sha256'] for row in manifest['sources']]
        expected = samples.get('expectedSourceHashes', [])
        if (samples.get('schemaVersion') != 1 or not samples.get('songs')
                or len(expected) != len(set(expected)) or set(expected) != set(hashes)):
            raise ValueError('验收样本必须完整覆盖注入候选集合')
        files['assets/source-acceptance/samples.json'] = sample_bytes
    roots = {
        'windows': 'data/flutter_assets/',
        'android': 'assets/flutter_assets/',
        'ios': 'Payload/LukMusic.app/Frameworks/App.framework/flutter_assets/',
    }
    asset_root = roots[args.platform]
    verify_base(args, source, manifest, asset_root)
    replacements = {asset_root + name: data for name, data in files.items()}
    output.parent.mkdir(parents=True, exist_ok=True)
    stripped_signatures = 0
    stripped_framework_signatures = 0
    if args.platform == 'windows':
        if not (source / 'lukmusic.exe').is_file() or not (source / asset_root / 'AssetManifest.bin').is_file():
            raise ValueError('不是完整的 Windows LukMusic 程序目录')
        shutil.copytree(source, output)
        for relative, data in replacements.items():
            target = output / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        package_hash = None
        base_hash = digest((source / 'lukmusic.exe').read_bytes())
    else:
        with zipfile.ZipFile(source) as archive:
            names = archive.namelist()
            if len(set(names)) != len(names):
                raise ValueError('基础包包含重复条目')
            if asset_root + 'AssetManifest.bin' not in names:
                raise ValueError('基础包未找到预期 Flutter 资源路径')
            if args.platform == 'ios' and any(name.startswith('Payload/LukMusic.app/_CodeSignature/') or name.endswith('/embedded.mobileprovision') for name in names):
                raise ValueError('iPhone 只接受未签名基础包，在 AltServer 签名前注入')
            with zipfile.ZipFile(output, 'x') as result:
                for entry in archive.infolist():
                    if entry.filename in replacements:
                        continue
                    if args.platform == 'android' and re.fullmatch(r'META-INF/[^/]+\.(?:SF|RSA|DSA|EC|MF)', entry.filename, re.IGNORECASE):
                        stripped_signatures += 1
                        continue
                    if args.platform == 'ios' and entry.filename.startswith('Payload/LukMusic.app/Frameworks/App.framework/_CodeSignature/'):
                        stripped_framework_signatures += 1
                        continue
                    result.writestr(entry, archive.read(entry))
                for relative, data in replacements.items():
                    result.writestr(relative, data, compress_type=zipfile.ZIP_DEFLATED)
        base_hash = digest(source.read_bytes())
        package_hash = digest(output.read_bytes())
        with zipfile.ZipFile(output) as check:
            for relative, data in replacements.items():
                if check.read(relative) != data:
                    raise ValueError('注入后回读不一致')
    record = {
        'platform': args.platform,
        'productVersion': manifest['productVersion'], 'productBuild': manifest['productBuild'],
        'purpose': '独立音源验收' if args.acceptance_samples else '本机包内音源资源注入',
        'sources': [{'sourceKey': row['sourceKey'], 'sha256': row['sha256']} for row in manifest['sources']],
        'manifestSha256': digest(files['assets/bundled-sources/manifest.json']),
        'baseSha256': base_hash, 'outputSha256': package_hash,
        'requiresSigning': args.platform != 'windows',
        'requiresAndroidZipalign': args.platform == 'android',
        'removedJarSignatureEntries': stripped_signatures,
        'removedChangedFrameworkSignatureEntries': stripped_framework_signatures,
        'note': '此脚本只校验并打包字节；可用性取决于对应平台播放报告。Android 需重新 zipalign 及原证书签名；iPhone 需原账户重新签名。',
    }
    report.write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps({'platform': args.platform, 'sources': len(manifest['sources']), 'output': str(output), 'requiresSigning': record['requiresSigning']}, ensure_ascii=False))


if __name__ == '__main__':
    main()
