"""在真实 iOS 模拟器执行音源或正式启动场景，以应用输出为准。"""

import argparse
import os
from pathlib import Path
import signal
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('--device', required=True)
parser.add_argument('--log', required=True, type=Path)
parser.add_argument('--gate', choices=['runtime', 'app'], default='runtime')
parser.add_argument('--build-timeout', type=int, default=600,
                    help='包含首次原生编译的命令等待上限；应用内验收时限保持原样')
args = parser.parse_args()
if args.build_timeout <= 0:
    parser.error('--build-timeout 必须大于零')
target = f'ios/acceptance/{args.gate}_host.dart'
marker = f'LUKMUSIC_IOS_{args.gate.upper()}_GATE='
args.log.parent.mkdir(parents=True, exist_ok=True)
with args.log.open('w', encoding='utf-8') as log:
    process = subprocess.Popen([
        'flutter', 'run', '--debug', '--no-pub', '-d', args.device,
        '-t', target,
    ], stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    passed = False
    deadline = time.monotonic() + args.build_timeout
    try:
        while time.monotonic() < deadline:
            text = args.log.read_text(encoding='utf-8', errors='replace')
            if marker + 'FAIL' in text:
                break
            if marker + 'PASS' in text:
                passed = True
                break
            if process.poll() is not None:
                break
            time.sleep(1)
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGINT)
            try:
                process.wait(timeout=15)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGTERM)
                process.wait(timeout=15)
    text = args.log.read_text(encoding='utf-8', errors='replace')
    print(text[-16000:])
    if not passed:
        raise SystemExit(f'iOS {args.gate} 验收没有通过，停止打包。')
    print(f'iOS {args.gate} 验收通过。')
