"""在实际 iOS 模拟器完整执行七项播放器音效接缝，保留逐项真实报告。"""

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import time
import uuid


SCENARIOS = {
    'load-stop-play-44100', 'clip-initial-seek-48000', 'loop-clip-player-item2',
    'queue-move-cross-index-seek', 'queue-auto-advance-shuffle-loop-all',
    'equalizer-spatial-impulse-chain', 'dispose-new-owner-isolation',
}


def collect_report(device, run_id, markers):
    report = {'complete': False, 'passed': False, 'entries': [], 'summary': None,
              'playbackErrors': [], 'sourceCommit': os.environ.get('GITHUB_SHA', '')}
    try:
        container = subprocess.check_output(
            ['xcrun', 'simctl', 'get_app_container', device, 'app.videomusic.player', 'data'],
            text=True, timeout=30,
        ).strip()
        payload = json.loads((Path(container) / 'tmp' / 'lukmusic-effects-report.json')
                             .read_text(encoding='utf-8'))
        if not isinstance(payload, dict) or payload.get('runId') != run_id:
            raise ValueError('模拟器结果不属于本次运行')
        entries, summary, errors = (payload.get(key) for key in ('entries', 'summary', 'playbackErrors'))
        if (not isinstance(entries, list) or not all(isinstance(row, dict) for row in entries)
                or not isinstance(errors, list)):
            raise ValueError('模拟器结果缺少逐项记录或播放错误列表')
        report.update(entries=entries, summary=summary, playbackErrors=errors)
        passed_count = sum(row.get('status') == 'passed' for row in entries)
        complete = (len(entries) == len(SCENARIOS)
                    and {row.get('scenario') for row in entries} == SCENARIOS
                    and all((row.get('status') == 'passed' and isinstance(row.get('evidence'), dict))
                            or (row.get('status') == 'failed' and isinstance(row.get('error'), str))
                            for row in entries)
                    and isinstance(summary, dict) and summary.get('expected') == len(SCENARIOS)
                    and summary.get('completed') == len(SCENARIOS) and summary.get('passed') == passed_count)
        report.update(complete=complete, passed=(complete and passed_count == len(SCENARIOS)
                      and not errors and payload.get('outcome') == 'PASS' and markers == ['PASS']))
    except (OSError, ValueError, TypeError, subprocess.SubprocessError) as error:
        report['reportError'] = str(error)
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--log', required=True, type=Path)
    parser.add_argument('--report', required=True, type=Path)
    args = parser.parse_args()
    marker = 'LUKMUSIC_IOS_EFFECTS_GATE='
    run_id = uuid.uuid4().hex
    command = ['flutter', 'run', '--debug', '--no-pub', '-d', args.device,
               '-t', 'ios/acceptance/ios_effects_runtime_gate.dart',
               '--dart-define-from-file=ios/lukmusic-defines.json',
               '--dart-define=IK_IOS_EFFECTS=true', f'--dart-define=IK_IOS_EFFECTS_REPORT_ID={run_id}']
    args.log.parent.mkdir(parents=True, exist_ok=True)
    with args.log.open('w', encoding='utf-8') as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        deadline = time.monotonic() + 2400
        try:
            while time.monotonic() < deadline:
                text = args.log.read_text(encoding='utf-8', errors='replace')
                if marker in text or process.poll() is not None:
                    break
                time.sleep(1)
            text = args.log.read_text(encoding='utf-8', errors='replace')
            markers = [line.split(marker, 1)[1].strip() for line in text.splitlines() if marker in line]
            report = collect_report(args.device, run_id, markers)
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGINT)
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGTERM)
                    process.wait(timeout=15)
    text = args.log.read_text(encoding='utf-8', errors='replace')
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(text[-14000:])
    if not report['passed']:
        print(json.dumps({key: value for key, value in report.items() if key != 'entries'}, ensure_ascii=False))
        raise SystemExit('播放器音效接缝未完整通过七项，禁止启用正式产品。')
    print('真实 just_audio 七项接缝全部通过；真机后台和听感仍须独立验收。')


if __name__ == '__main__':
    main()
