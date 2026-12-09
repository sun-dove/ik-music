"""在实际 iOS 模拟器完整执行七项播放器音效接缝，保留逐项真实报告。"""

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import time


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--log', required=True, type=Path)
    parser.add_argument('--report', required=True, type=Path)
    args = parser.parse_args()
    marker = 'LUKMUSIC_IOS_EFFECTS_GATE='
    command = ['flutter', 'run', '--debug', '--no-pub', '-d', args.device,
               '-t', 'ios/acceptance/ios_effects_runtime_gate.dart',
               '--dart-define-from-file=ios/lukmusic-defines.json',
               '--dart-define=IK_IOS_EFFECTS=true']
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
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGINT)
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGTERM)
                    process.wait(timeout=15)
    text = args.log.read_text(encoding='utf-8', errors='replace')
    expected = {
        'load-stop-play-44100', 'clip-initial-seek-48000', 'loop-clip-player-item2',
        'queue-move-cross-index-seek', 'queue-auto-advance-shuffle-loop-all',
        'equalizer-spatial-impulse-chain', 'dispose-new-owner-isolation',
    }
    entries, summaries, playback_errors = [], [], []
    for line in text.splitlines():
        for suffix, output in [('ENTRY', entries), ('SUMMARY', summaries),
                               ('PLAYBACK_ERROR', playback_errors)]:
            prefix = f'LUKMUSIC_IOS_EFFECTS_{suffix}='
            if prefix in line:
                output.append(json.loads(line.split(prefix, 1)[1]))
    complete = (len(entries) == len(expected)
                and {entry.get('scenario') for entry in entries} == expected
                and len(summaries) == 1
                and summaries[0].get('expected') == len(expected)
                and summaries[0].get('completed') == len(expected))
    passed_count = sum(entry.get('status') == 'passed' for entry in entries)
    passed = (complete and passed_count == len(expected)
              and summaries[0].get('passed') == passed_count and not playback_errors
              and marker + 'PASS' in text and marker + 'FAIL' not in text)
    report = {'complete': complete, 'passed': passed, 'entries': entries,
              'summary': summaries[0] if len(summaries) == 1 else None,
              'playbackErrors': playback_errors, 'sourceCommit': os.environ.get('GITHUB_SHA', '')}
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(text[-14000:])
    if not passed:
        raise SystemExit('播放器音效接缝未完整通过七项，禁止启用正式产品。')
    print('真实 just_audio 七项接缝全部通过；真机后台和听感仍须独立验收。')


if __name__ == '__main__':
    main()
