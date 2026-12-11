"""在实际 iOS 模拟器完整执行七项播放器音效接缝，保留逐项真实报告。"""

import argparse
import json
import math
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


def read_device_report(device, run_id, name):
    container = subprocess.check_output(
        ['xcrun', 'simctl', 'get_app_container', device, 'app.videomusic.player', 'data'],
        text=True, timeout=30,
    ).strip()
    payload = json.loads((Path(container) / 'tmp' / name).read_text(encoding='utf-8'))
    if not isinstance(payload, dict) or payload.get('runId') != run_id:
        raise ValueError('模拟器结果不属于本次运行')
    return payload


def collect_report(device, run_id, markers):
    report = {'complete': False, 'passed': False, 'entries': [], 'summary': None,
              'playbackErrors': [], 'sourceCommit': os.environ.get('GITHUB_SHA', '')}
    try:
        payload = read_device_report(device, run_id, 'lukmusic-effects-report.json')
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


def collect_mp3_report(device, run_id, markers):
    report = {'complete': False, 'passed': False, 'sourceCommit': os.environ.get('GITHUB_SHA', '')}
    try:
        payload = read_device_report(device, run_id, 'lukmusic-effects-mp3-seek.json')
        report['evidence'] = payload
        status = payload['status']
        if (payload['scenario'] != 'mp3-48000-playing-forward-backward-seek'
                or status not in ('passed', 'failed')
                or [json.loads(value) for value in markers] != [{'runId': run_id, 'status': status}]):
            raise ValueError('额外 MP3 报告与本次结束标记不一致')
        report['complete'] = True
        if status == 'failed':
            return report
        seeks = payload['seeks']
        if ([step['targetUs'] for step in seeks] != [6000000, 250000]
                or payload['fixture'] != 'assets/audio-effects/android-presets/probe-48000.mp3'
                or payload['toleranceFrames'] != 1.5
                or payload['playingChanges'] != [True] or payload['playbackErrors'] != []):
            raise ValueError('MP3 素材、两个定位目标或持续播放意图证据缺失')
        for step in seeks:
            before, after = step['before'], step['observed']
            epoch, rate, first = after['seekEpoch'], after['sampleRate'], after['firstProcessedSeekTime']
            delta = (first - step['targetUs'] / 1000000) * rate
            if (before['playing'] is not True or after['playing'] is not True or after['processingState'] != 'ready'
                    or after['positionUs'] < step['targetUs'] + 100000 or rate != 48000
                    or not (epoch > before['seekEpoch'] and epoch == after['acknowledgedSeekEpoch'] == after['appliedSeekEpoch'])
                    or after['processedFrames'] < 2048 or after.get('processingError') or after.get('error')
                    or not math.isfinite(delta) or abs(delta) > 1.5 or step['frameError'] != delta):
                raise ValueError(f"MP3 目标 {step['targetUs']} µs 的 PCM/播放证据不符，首帧偏差 {delta} 帧")
        if seeks[1]['before']['seekEpoch'] != seeks[0]['observed']['seekEpoch']:
            raise ValueError('MP3 后退定位未接续本次前进定位世代')
        report['passed'] = True
    except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError) as error:
        report['reportError'] = str(error)
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--device', required=True)
    parser.add_argument('--log', required=True, type=Path)
    parser.add_argument('--report', required=True, type=Path)
    parser.add_argument('--mp3-report', type=Path, help='额外验证合成 MP3 的播放中回跳，单独保存报告')
    args = parser.parse_args()
    marker = 'LUKMUSIC_IOS_EFFECTS_GATE='
    mp3_marker = 'LUKMUSIC_IOS_EFFECTS_MP3_SEEK='
    run_id = uuid.uuid4().hex
    command = ['flutter', 'run', '--debug', '--no-pub', '-d', args.device,
               '-t', 'ios/acceptance/ios_effects_runtime_gate.dart',
               '--dart-define-from-file=ios/lukmusic-defines.json',
               '--dart-define=IK_IOS_EFFECTS=true', f'--dart-define=IK_IOS_EFFECTS_REPORT_ID={run_id}']
    if args.mp3_report:
        command.append('--dart-define=IK_IOS_EFFECTS_MP3_SEEK=true')
    args.log.parent.mkdir(parents=True, exist_ok=True)
    with args.log.open('w', encoding='utf-8') as log:
        process = subprocess.Popen(command, stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        deadline = time.monotonic() + 2400
        try:
            while time.monotonic() < deadline:
                text = args.log.read_text(encoding='utf-8', errors='replace')
                if (marker in text and (not args.mp3_report or mp3_marker in text)) or process.poll() is not None:
                    break
                time.sleep(1)
            text = args.log.read_text(encoding='utf-8', errors='replace')
            markers = [line.split(marker, 1)[1].strip() for line in text.splitlines() if marker in line]
            report = collect_report(args.device, run_id, markers)
            if args.mp3_report:
                mp3_markers = [line.split(mp3_marker, 1)[1].strip() for line in text.splitlines() if mp3_marker in line]
                mp3_report = collect_mp3_report(args.device, run_id, mp3_markers)
                args.mp3_report.parent.mkdir(parents=True, exist_ok=True)
                args.mp3_report.write_text(json.dumps(mp3_report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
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
    if args.mp3_report and not mp3_report['passed']:
        raise SystemExit(f'额外 MP3 定位未通过，实测证据见 {args.mp3_report.name}。')


if __name__ == '__main__':
    main()
