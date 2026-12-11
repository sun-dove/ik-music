import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mconnect/features/player/data/impulse_audio_capability.dart';
import 'package:mconnect/features/player/data/spatial_audio_capability.dart';
import 'package:mconnect/video_app/ios/ios_effects_bridge.dart';

final _playbackErrors = <Map<String, Object?>>[];

/// 独立正式门：由真正 just_audio 方法通道驱动原 AVQueuePlayer。
/// PCM 内容、频响与 seek 首块由原生门核对；这里覆盖产品真实队列接缝。
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: Scaffold(body: Text('LukMusic 音效接线验收'))));
  unawaited(_run());
}

Future<void> _run() async {
  Directory? fixtureRoot;
  final entries = <Map<String, Object?>>[];
  Map<String, Object?>? summary;
  var outcome = 'PASS';
  try {
    if (!Platform.isIOS || !ikIosEffectsEnabled) {
      throw StateError('必须在 iOS 上显式使用 IK_IOS_EFFECTS=true 验收');
    }
    final audioSession = await AudioSession.instance;
    await audioSession.configure(const AudioSessionConfiguration.music());
    fixtureRoot = await Directory.systemTemp.createTemp(
      'lukmusic-effects-gate-',
    );
    final at44100 = await _writeWave(fixtureRoot, 44100);
    final at48000 = await _writeWave(fixtureRoot, 48000);
    final scenarios = <String, Future<Map<String, Object?>> Function()>{
      'load-stop-play-44100': () => _withPlayer((player, bridge) async {
        await player.setFilePath(at44100.path);
        _start(player);
        final first = await _verified(bridge);
        await player.stop();
        final stopped = await bridge.readEqualizerProcessing();
        _expect(_number(stopped, 'processedFrames') == 0, 'stop 后旧item帧仍被报告');
        _start(player);
        final restored = await _verified(bridge);
        _expect(_number(restored, 'sampleRate') == 44100, '重建后采样率错误');
        return {'first': first, 'stopped': stopped, 'restored': restored};
      }),
      'clip-initial-seek-48000': () => _withPlayer((player, bridge) async {
        await player.setAudioSource(
          ClippingAudioSource(
            child: AudioSource.uri(at48000.uri),
            start: const Duration(seconds: 1),
            end: const Duration(seconds: 6),
          ),
          initialPosition: const Duration(milliseconds: 800),
        );
        _start(player);
        final report = await _verified(bridge);
        _expect(
          player.position >= const Duration(milliseconds: 700),
          'clip 初始位置丢失',
        );
        _expect(_number(report, 'seekEpoch') > 0, 'clip 没有登记真实seek');
        _expect(
          _number(report, 'seekEpoch') == _number(report, 'appliedSeekEpoch'),
          'clip seek没有清理DSP历史',
        );
        return {'report': report, 'positionMs': player.position.inMilliseconds};
      }),
      'loop-clip-player-item2': () => _withPlayer((player, bridge) async {
        await player.setAudioSource(
          ClippingAudioSource(
            child: AudioSource.uri(at48000.uri),
            start: const Duration(seconds: 1),
            end: const Duration(milliseconds: 2200),
          ),
        );
        await player.setLoopMode(LoopMode.one);
        var wraps = 0;
        var previous = Duration.zero;
        final positions = player
            .createPositionStream(
              steps: 100,
              minPeriod: const Duration(milliseconds: 25),
              maxPeriod: const Duration(milliseconds: 50),
            )
            .listen((position) {
              if (previous - position > const Duration(milliseconds: 400)) {
                wraps++;
              }
              previous = position;
            });
        try {
          _start(player);
          final first = await _verified(bridge);
          await _until(() => wraps >= 2, 'clip 未完成两次真实循环');
          final repeated = await _verified(bridge);
          _expect(player.playing, 'loop 后播放器没有保持播放');
          return {'wraps': wraps, 'first': first, 'repeated': repeated};
        } finally {
          await positions.cancel();
        }
      }),
      'queue-move-cross-index-seek': () => _withPlayer((player, bridge) async {
        final queue = ConcatenatingAudioSource(
          children: [
            AudioSource.uri(at44100.uri),
            AudioSource.uri(at48000.uri),
            AudioSource.uri(at44100.uri),
          ],
        );
        await player.setAudioSource(queue);
        _start(player);
        final first = await _verified(bridge);
        await queue.move(2, 1);
        await player.seek(const Duration(seconds: 2), index: 2);
        final moved = await _verified(bridge);
        _expect(player.currentIndex == 2, '重排后的index不正确');
        _expect(_number(moved, 'sampleRate') == 48000, '跨index定位用了旧item');
        _expect(_number(moved, 'seekEpoch') > 0, '跨index定位未登记seek');
        _expect(
          _number(moved, 'seekEpoch') == _number(moved, 'appliedSeekEpoch'),
          '跨index定位未重置DSP',
        );
        await queue.insert(1, AudioSource.uri(at48000.uri));
        await queue.removeAt(0);
        await player.seek(const Duration(seconds: 3), index: 0);
        final inserted = await _verified(bridge);
        _expect(_number(inserted, 'sampleRate') == 48000, '新插入item未接入tap');
        return {'first': first, 'moved': moved, 'inserted': inserted};
      }),
      'queue-auto-advance-shuffle-loop-all': () =>
          _withPlayer((player, bridge) async {
            AudioSource clip(File file) => ClippingAudioSource(
              child: AudioSource.uri(file.uri),
              end: const Duration(milliseconds: 1600),
            );
            final queue = ConcatenatingAudioSource(
              children: [clip(at44100), clip(at48000), clip(at44100)],
            );
            await player.setAudioSource(queue);
            await player.setLoopMode(LoopMode.all);
            _start(player);
            final first = await _verified(bridge);
            await _until(() => player.currentIndex == 1, '队列未自动进入第二首');
            final advanced = await _verified(bridge);
            _expect(_number(advanced, 'sampleRate') == 48000, '自动推进仍在报告前首PCM');
            await player.pause();
            await player.shuffle();
            await player.setShuffleModeEnabled(true);
            final target = player.shuffleIndices!.last;
            await player.seek(const Duration(milliseconds: 800), index: target);
            final currentIndex = player.currentIndex;
            _start(player);
            await _until(
              () => player.currentIndex != currentIndex,
              'shuffle尾首没有loopAll回到首位',
            );
            final looped = await _verified(bridge);
            return {'first': first, 'advanced': advanced, 'looped': looped};
          }),
      'equalizer-spatial-impulse-chain': () => _withPlayer((
        player,
        bridge,
      ) async {
        await player.setFilePath(at48000.path);
        _start(player);
        const spatialRequest = 31001, impulseRequest = 32001;
        await bridge.applySpatialAudio(
          const SpatialSettings(enabled: true, azimuth: 30),
          spatialRequest,
        );
        await bridge.applyImpulseAudio(
          const ImpulseSettings(enabled: true, presetId: 35),
          impulseRequest,
        );
        final report = await _verified(bridge);
        final spatial = await bridge.readSpatialAudio();
        final impulse = await bridge.readImpulseAudio();
        _expect(
          spatial.requestId == spatialRequest && spatial.processedFrames > 0,
          '空间音效请求未处理PCM',
        );
        _expect(
          impulse.requestId == impulseRequest &&
              impulse.processedFrames > 0 &&
              impulse.enabled,
          '脉冲音效请求未处理PCM',
        );
        await bridge.applyImpulseAudio(
          const ImpulseSettings(),
          impulseRequest + 1,
        );
        await bridge.applySpatialAudio(
          const SpatialSettings(),
          spatialRequest + 1,
        );
        await bridge.applyEqualizer(
          enabled: false,
          bandGains: const [0, 0, 0, 0, 0],
          verify: true,
        );
        return {
          'report': report,
          'spatialFrames': spatial.processedFrames,
          'impulseFrames': impulse.processedFrames,
        };
      }),
      'dispose-new-owner-isolation': () async {
        final first = AudioPlayer();
        final firstBridge = IosEffectsBridge(first);
        final second = AudioPlayer();
        final secondBridge = IosEffectsBridge(second);
        var firstDisposed = false;
        try {
          _expect(await firstBridge.supportsIosEqualizer(), '首个owner未注册');
          _expect(await secondBridge.supportsIosEqualizer(), '第二owner未注册');
          await first.setFilePath(at44100.path);
          _start(first);
          final firstReport = await _verified(firstBridge);
          await first.stop();
          await second.setFilePath(at48000.path);
          _start(second);
          final secondReport = await _verified(secondBridge);
          await first.dispose();
          await firstBridge.dispose();
          firstDisposed = true;
          _expect(!await firstBridge.supportsIosEqualizer(), '旧owner销毁后仍支持调用');
          await second.seek(const Duration(seconds: 2));
          final surviving = await _verified(secondBridge);
          _expect(
            _number(surviving, 'sampleRate') == 48000,
            '销毁旧owner影响新owner',
          );
          return {
            'first': firstReport,
            'second': secondReport,
            'surviving': surviving,
          };
        } finally {
          if (!firstDisposed) {
            await first.dispose();
            await firstBridge.dispose();
          }
          await second.dispose();
          await secondBridge.dispose();
        }
      },
    };
    for (final scenario in scenarios.entries) {
      final timer = Stopwatch()..start();
      try {
        final evidence = await scenario.value();
        entries.add({
          'scenario': scenario.key,
          'status': 'passed',
          'elapsedMs': timer.elapsedMilliseconds,
          'evidence': evidence,
        });
      } catch (error, stack) {
        entries.add({
          'scenario': scenario.key,
          'status': 'failed',
          'elapsedMs': timer.elapsedMilliseconds,
          'error': error.toString(),
          'stack': stack.toString(),
        });
      }
      _emit('ENTRY', entries.last);
    }
    summary = {
      'expected': scenarios.length,
      'completed': entries.length,
      'passed': entries.where((entry) => entry['status'] == 'passed').length,
    };
    _emit('SUMMARY', summary);
    if (entries.any((entry) => entry['status'] != 'passed')) {
      throw StateError('真实 just_audio 接线存在失败场景');
    }
  } catch (error) {
    outcome = 'FAIL:$error';
  } finally {
    try {
      if (fixtureRoot != null) {
        final temporaryRoot = await Directory.systemTemp.resolveSymbolicLinks();
        final target = await fixtureRoot.resolveSymbolicLinks();
        if (!target.startsWith('$temporaryRoot${Platform.pathSeparator}') ||
            !fixtureRoot.path
                .split(Platform.pathSeparator)
                .last
                .startsWith('lukmusic-effects-gate-')) {
          throw StateError('拒绝清理临时目录之外的路径');
        }
        await fixtureRoot.delete(recursive: true);
      }
    } catch (error) {
      outcome = 'FAIL:验收临时文件清理失败:$error';
    }
  }
  if (_playbackErrors.isNotEmpty && outcome == 'PASS') {
    outcome = 'FAIL:播放器报告了异步播放错误';
  }
  const runId = String.fromEnvironment('IK_IOS_EFFECTS_REPORT_ID');
  if (runId.isNotEmpty) {
    try {
      // iOS 会截断控制台长行。先写全量结果，再通知宿主可以读取。
      File('${Directory.systemTemp.path}/lukmusic-effects-report.json')
          .writeAsStringSync(
            jsonEncode({
              'runId': runId,
              'entries': entries,
              'summary': summary,
              'playbackErrors': _playbackErrors,
              'outcome': outcome,
            }),
            flush: true,
          );
    } catch (error) {
      outcome = 'FAIL:无法保存音效验收结果:$error';
    }
  }
  _marker(outcome);
  if (const bool.fromEnvironment('IK_IOS_EFFECTS_MP3_SEEK')) {
    await _runMp3Seek(runId);
  }
}

Future<void> _runMp3Seek(String runId) async {
  const fixture = 'assets/audio-effects/android-presets/probe-48000.mp3';
  final seeks = <Map<String, Object?>>[];
  final playingChanges = <bool>[];
  final playbackErrors = <String>[];
  final evidence = <String, Object?>{
    'runId': runId,
    'scenario': 'mp3-48000-playing-forward-backward-seek',
    'fixture': fixture,
    'toleranceFrames': 1.5,
    'seeks': seeks,
    'playingChanges': playingChanges,
    'playbackErrors': playbackErrors,
  };
  try {
    await _withPlayer((player, bridge) async {
      await player.setAsset(fixture);
      unawaited(
        player.play().catchError((Object e) => playbackErrors.add('$e')),
      );
      var pcm = await _verified(bridge);
      await _until(() => player.position.inMilliseconds >= 300, 'MP3 起播未推进');
      Map<String, Object?> snapshot() => {
        ...pcm,
        'playing': player.playing,
        'processingState': player.processingState.name,
        'positionUs': player.position.inMicroseconds,
        'speed': player.speed,
      };
      final subscription = player.playingStream.distinct().listen(
        playingChanges.add,
      );
      try {
        for (final target in const [
          Duration(seconds: 6),
          Duration(milliseconds: 250),
        ]) {
          pcm = await bridge.readEqualizerProcessing();
          final previousEpoch = pcm['seekEpoch'] as int;
          final step = <String, Object?>{
            'targetUs': target.inMicroseconds,
            'before': snapshot(),
          };
          seeks.add(step);
          _expect(player.playing, 'seek 前播放意图已丢失');
          try {
            await player.seek(target).timeout(const Duration(seconds: 15));
          } finally {
            pcm = await bridge.readEqualizerProcessing();
            step['afterSeek'] = snapshot();
          }
          final timer = Stopwatch()..start();
          while (true) {
            pcm = await bridge.readEqualizerProcessing();
            final observed = snapshot();
            step['observed'] = observed;
            final epoch = _number(pcm, 'seekEpoch');
            final first = pcm['firstProcessedSeekTime'] as num?;
            final rate = _number(pcm, 'sampleRate');
            if (first != null && first.isFinite && first >= 0 && rate > 0) {
              step['frameError'] =
                  (first - target.inMicroseconds / 1000000) * rate;
            } else {
              step['frameError'] = null;
            }
            _expect(
              pcm['error'] == null && pcm['processingError'] == null,
              'MP3 原生处理错误',
            );
            if (epoch > previousEpoch &&
                epoch == pcm['acknowledgedSeekEpoch'] &&
                epoch == pcm['appliedSeekEpoch'] &&
                _number(pcm, 'processedFrames') >= 2048 &&
                observed['playing'] == true &&
                observed['processingState'] == ProcessingState.ready.name &&
                _number(observed, 'positionUs') >=
                    target.inMicroseconds + 100000 &&
                step['frameError'] != null) {
              break;
            }
            if (timer.elapsed >= const Duration(seconds: 18)) {
              throw TimeoutException('等待 $target 同代 PCM 和实际播放推进超时');
            }
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      } finally {
        await subscription.cancel();
      }
      return const {};
    });
    _expect(
      playingChanges.contains(true) &&
          !playingChanges.contains(false) &&
          playbackErrors.isEmpty,
      'MP3 定位期间播放意图中断或发生播放错误',
    );
    for (final step in seeks) {
      final observed = step['observed'] as Map<String, Object?>;
      _expect(
        observed['sampleRate'] == 48000 &&
            (step['frameError'] as num).abs() <= 1.5,
        '目标 ${step['targetUs']} µs，实测 ${observed['sampleRate']} Hz，首帧偏差 ${step['frameError']} 帧',
      );
    }
    evidence['status'] = 'passed';
  } catch (error, stack) {
    evidence.addAll({'status': 'failed', 'error': '$error', 'stack': '$stack'});
  }
  try {
    File('${Directory.systemTemp.path}/lukmusic-effects-mp3-seek.json')
        .writeAsStringSync(jsonEncode(evidence), flush: true);
  } finally {
    _emit('MP3_SEEK', {'runId': runId, 'status': evidence['status']});
  }
}

Future<Map<String, Object?>> _withPlayer(
  Future<Map<String, Object?>> Function(AudioPlayer, IosEffectsBridge) body,
) async {
  final player = AudioPlayer();
  final bridge = IosEffectsBridge(player);
  try {
    _expect(await bridge.supportsIosEqualizer(), '未载入隔离音效插件');
    return await body(player, bridge);
  } finally {
    try {
      await player.dispose();
    } finally {
      await bridge.dispose();
    }
  }
}

void _start(AudioPlayer player) {
  unawaited(
    player.play().catchError((Object error) {
      final detail = {'error': error.toString()};
      _playbackErrors.add(detail);
      _emit('PLAYBACK_ERROR', detail);
    }),
  );
}

Future<Map<String, Object?>> _verified(IosEffectsBridge bridge) async {
  await bridge.applyEqualizer(
    enabled: true,
    bandGains: const [6, 3, -2, 1, 0],
    verify: true,
  );
  var report = await bridge.readEqualizerProcessing();
  // 自动推进可能发生在验证回包和第二次read之间；等当前item再次有有效PCM。
  final deadline = DateTime.now().add(const Duration(seconds: 4));
  while (_number(report, 'processedFrames') == 0 && report['error'] == null) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('没有真实PCM帧');
    await Future<void>.delayed(const Duration(milliseconds: 40));
    report = await bridge.readEqualizerProcessing();
  }
  _expect(report['error'] == null, '原生处理错误：${report['error']}');
  _expect(_number(report, 'inputEnergy') > 0, '真实输入没有能量');
  _expect(_number(report, 'outputEnergy') > 0, '处理输出没有能量');
  _expect(_number(report, 'requestId') > 0, '请求归属缺失');
  return report;
}

Future<void> _until(bool Function() condition, String failure) async {
  final deadline = DateTime.now().add(const Duration(seconds: 12));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException(failure);
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

num _number(Map<String, Object?> report, String key) =>
    report[key] as num? ?? 0;
void _expect(bool condition, String error) {
  if (!condition) throw StateError(error);
}

Future<File> _writeWave(Directory root, int rate) async {
  final frames = rate * 9;
  final bytes = ByteData(44 + frames * 4);
  void text(int offset, String value) {
    for (var i = 0; i < value.length; i++) {
      bytes.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  bytes.setUint32(16, 16, Endian.little);
  bytes.setUint16(20, 1, Endian.little);
  bytes.setUint16(22, 2, Endian.little);
  bytes.setUint32(24, rate, Endian.little);
  bytes.setUint32(28, rate * 4, Endian.little);
  bytes.setUint16(32, 4, Endian.little);
  bytes.setUint16(34, 16, Endian.little);
  text(36, 'data');
  bytes.setUint32(40, frames * 4, Endian.little);
  for (var i = 0; i < frames; i++) {
    final t = i / rate;
    final signal =
        (math.sin(2 * math.pi * 230 * t) * 0.12 +
            math.sin(2 * math.pi * 997 * t) * 0.08) *
        32767;
    bytes.setInt16(44 + i * 4, signal.round(), Endian.little);
    bytes.setInt16(46 + i * 4, (signal * 0.7).round(), Endian.little);
  }
  return File('${root.path}/tone-$rate.wav')
      .writeAsBytes(bytes.buffer.asUint8List(), flush: true);
}

void _emit(String kind, Map<String, Object?> data) {
  // ignore: avoid_print
  print('LUKMUSIC_IOS_EFFECTS_$kind=${jsonEncode(data)}');
}

void _marker(String value) {
  // ignore: avoid_print
  print('LUKMUSIC_IOS_EFFECTS_GATE=$value');
}
