"""在真实 iOS 模拟器执行音源或正式启动场景，以应用输出为准。"""

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument('--device', required=True)
parser.add_argument('--log', required=True, type=Path)
parser.add_argument('--gate', choices=['runtime', 'app', 'network'], default='runtime')
parser.add_argument('--dart-define-from-file', type=Path)
parser.add_argument('--network-report', type=Path,
                    help='保存逐项联网报告；报告完整但源不可用会明确记录为 degraded')
parser.add_argument('--build-timeout', type=int, default=600,
                    help='包含首次原生编译的命令等待上限；应用内验收时限保持原样')
args = parser.parse_args()
if args.build_timeout <= 0:
    parser.error('--build-timeout 必须大于零')
if args.network_report is not None and args.gate != 'network':
    parser.error('--network-report 仅用于 network 门')
target = f'ios/acceptance/{args.gate}_host.dart'
marker = f'LUKMUSIC_IOS_{args.gate.upper()}_GATE='
command = ['flutter', 'run', '--debug', '--no-pub', '-d', args.device, '-t', target]
if args.dart_define_from_file is not None:
    command.append(f'--dart-define-from-file={args.dart_define_from_file}')
args.log.parent.mkdir(parents=True, exist_ok=True)
with args.log.open('w', encoding='utf-8') as log:
    process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                               start_new_session=True)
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
    if args.gate == 'network' and args.network_report is not None:
        entries = []
        summaries = []
        events = []
        for line in text.splitlines():
            for kind, collection in [('ENTRY', entries), ('SUMMARY', summaries), ('EVENT', events)]:
                prefix = f'LUKMUSIC_IOS_NETWORK_{kind}='
                if prefix in line:
                    collection.append(json.loads(line.split(prefix, 1)[1]))
        root = Path(__file__).resolve().parents[1]
        catalog = json.loads((root / 'assets/source-catalog/pdone-v1.json').read_text(encoding='utf-8'))
        expected = {entry['sourceKey']: entry['autoPolicy'] for entry in catalog['entries']}
        actual = {entry['sourceKey']: entry['status'] for entry in entries}
        complete = (
            len(summaries) == 1 and summaries[0].get('complete') is True
            and len(entries) == len(expected) and actual.keys() == expected.keys()
            and all(actual[key] in (['ready', 'failed'] if policy == 'prepare' else ['metadataOnly'])
                    for key, policy in expected.items())
        )
        ready = sum(entry['status'] == 'ready' for entry in entries)
        failed = sum(entry['status'] == 'failed' for entry in entries)
        metadata_only = sum(entry['status'] == 'metadataOnly' for entry in entries)
        if complete:
            summary = summaries[0]
            complete = all(summary.get(key) == value for key, value in {
                'total': len(expected), 'prepareExpected': ready + failed,
                'attempted': ready + failed, 'ready': ready, 'failed': failed,
                'metadataOnly': metadata_only,
            }.items())
        outcome = 'passed' if complete and failed == 0 else 'degraded' if complete else 'incomplete'
        expected_marker = marker + ('PASS' if outcome == 'passed' else 'FAIL:source_unavailable')
        if complete and expected_marker not in text:
            complete = False
            outcome = 'incomplete'
        report = {
            'outcome': outcome, 'complete': complete,
            'catalogVersion': catalog['catalogVersion'], 'catalogCommit': catalog['commit'],
            'summary': summaries[0] if len(summaries) == 1 else None,
            'entries': entries, 'events': events,
        }
        args.network_report.parent.mkdir(parents=True, exist_ok=True)
        args.network_report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        if not complete:
            raise SystemExit('iOS 全量音源联网报告不完整，停止打包。')
        if outcome == 'degraded':
            print(f'::warning::iOS 音源联网报告完整：{ready} 成功、{failed} 失败、{metadata_only} 仅元数据。不得标记为全部可用。')
        else:
            print(f'iOS 音源联网报告通过：{ready} 成功、{metadata_only} 仅元数据。')
        raise SystemExit(0)
    if not passed:
        raise SystemExit(f'iOS {args.gate} 验收没有通过，停止打包。')
    print(f'iOS {args.gate} 验收通过。')
