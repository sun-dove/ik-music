"""校验 iPhone 应用身份并生成供个人签名工具使用的 IPA。"""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
if any(os.environ.get(key) != '1' for key in ['IOS_NATIVE_GATE_PASSED', 'IOS_RUNTIME_GATE_PASSED', 'IOS_APP_GATE_PASSED']):
    raise SystemExit('先通过本次原生沙箱、完整运行时和正式入口启动门，再生成交付包。')
version = json.loads((root / 'lukmusic-version.json').read_text(encoding='utf-8'))
report_path = os.environ.get('IOS_NETWORK_REPORT')
if not report_path:
    raise SystemExit('缺少本次完整音源联网报告，停止打包。')
network = json.loads(Path(report_path).read_text(encoding='utf-8'))
if network.get('complete') is not True or network.get('outcome') not in ('passed', 'degraded'):
    raise SystemExit('本次音源联网报告不完整，停止打包。')
app = root / 'build/ios/iphoneos/Runner.app'
info = plistlib.loads((app / 'Info.plist').read_bytes())
expected = {
    'CFBundleDisplayName': 'LukMusic',
    'CFBundleIdentifier': 'app.videomusic.player',
    'CFBundleShortVersionString': version['version'],
    'CFBundleVersion': str(version['build']),
}
for key, value in expected.items():
    if info.get(key) != value:
        raise SystemExit(f'iOS 应用身份或版本不一致：{key}')
if 'audio' not in info.get('UIBackgroundModes', []):
    raise SystemExit('iOS 未声明后台音频')
architecture = subprocess.check_output(['lipo', '-archs', str(app / info['CFBundleExecutable'])], text=True).strip()
if architecture != 'arm64':
    raise SystemExit(f'预期 iPhone arm64，实际为 {architecture}')
output = root / 'build/lukmusic-ios'
output.mkdir(parents=True, exist_ok=True)
payload_root = root / 'build/lukmusic-ios-payload'
if payload_root.exists():
    raise SystemExit('临时 IPA 目录已存在，请核对后清理')
payload = payload_root / 'Payload'
payload.mkdir(parents=True)
ipa = output / f"LukMusic-{version['version']}-ios-arm64-unsigned.ipa"
try:
    shutil.copytree(app, payload / 'LukMusic.app', symlinks=True)
    subprocess.run(['ditto', '-c', '-k', '--keepParent', str(payload), str(ipa)], check=True)
finally:
    shutil.rmtree(payload_root)
record = {
    'name': 'LukMusic', 'version': version['version'], 'build': version['build'],
    'purpose': 'iPhone 界面与音源真机排查候选，音效尚未接入',
    'bundleId': info['CFBundleIdentifier'], 'minimumIOS': info['MinimumOSVersion'],
    'architecture': architecture, 'signedForDevice': False,
    'installation': '使用自己的 Apple 账户通过 AltStore Classic 重新签名安装',
    'sourceCommit': os.environ.get('GITHUB_SHA', ''),
    'simulator': {'device': os.environ.get('IOS_DEVICE_NAME', ''), 'runtime': os.environ.get('IOS_RUNTIME', '')},
    'dartDefines': json.loads((root / 'ios/lukmusic-defines.json').read_text(encoding='utf-8')),
    'validation': {
        'nativeSandbox': 'passed', 'pcmTransport': 'passed', 'dartRuntime': 'passed',
        'pcmStatefulLifecycle': 'pending', 'nativeAudioEffects': 'not_implemented',
        'appStartupAndSettings': 'passed', 'physicalDevice': 'pending',
        'sourceNetwork': {'outcome': network['outcome'], 'summary': network['summary']},
    },
    'ipa': ipa.name, 'sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
}
(output / 'LukMusic-iPhone-build.json').write_text(json.dumps(record, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
(output / 'LukMusic-iPhone-network.json').write_text(json.dumps(network, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
(output / 'SHA256SUMS').write_text(f"{record['sha256']}  {ipa.name}\n", encoding='utf-8')
print(f'已生成 {ipa.name}，需个人重签，真机验收待完成。')
