import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:just_audio/just_audio.dart' show ProcessingState;
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/player/data/media_kit_windows_audio_controller.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/data/player_audio_controller.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart'
    show RepeatMode;
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';

const _longDuration = Duration(seconds: 180);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  test('EC01 原曲与媒体180秒却在59秒完成，有限换源并恢复59秒', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    final oldMedia = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.waitForRequests(2);
    expect(oldMedia.isCancelled, isTrue);
    expect(fixture.details, contains('音频提前结束'));
    expect(fixture.player.state.currentSong, fixture.song);
    expect(fixture.restarts, isEmpty);
    fixture.requests[1].succeed();
    await fixture.waitForActive(1);
    expect(fixture.seekTargets, contains(const Duration(seconds: 59)));
    expect(fixture.player.state.position, const Duration(seconds: 59));
    expect(fixture.player.state.error, isNull);
    expect(
      fixture.requests.map((request) => request.candidate.key).toSet(),
      hasLength(2),
    );
  });

  test('EC02 原曲180秒媒体仅60秒在加载时拒绝，未play且不续预算', () async {
    final fixture = _Fixture(
      mediaDurations: const [Duration(seconds: 60), _longDuration],
      automaticResults: 0,
    );
    addTearDown(fixture.close);
    fixture.start();
    await fixture.waitForRequests(1);
    final originalDeadline = fixture.deadline;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.requests.first.succeed();
    await fixture.waitForRequests(2);
    expect(fixture.playedUrls, isNot(contains(fixture.requests.first.url)));
    expect(fixture.details, contains('音频时长不足'));
    _expectSameDeadline(fixture.deadline, originalDeadline);
    fixture.requests[1].succeed();
    await fixture.waitForActive(1);
    await fixture.settleActions();
    expect(fixture.player.state.position, Duration.zero);
    expect(fixture.player.state.error, isNull);
  });

  test('EC03 包装后真实双订阅一致吞早完成，无未处理异常且只换一次', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    fixture.tap.attachMirror();
    expect(fixture.tap.depth, greaterThan(0));
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    fixture.tap.states.clear();
    fixture.backend
      ..finish()
      ..finish()
      ..finish();
    await fixture.waitForRequests(2);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(fixture.requests, hasLength(2));
    expect(fixture.tap.unhandled, isEmpty);
    expect(
      fixture.tap.states.where(
        (state) => state.processingState == ProcessingState.completed,
      ),
      isEmpty,
    );
    expect(fixture.details, contains('音频提前结束'));
  });

  test('EC04 暂停后迟到早完成不自播，用户恢复换源而非同片段归零', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    final priorPlays = [...fixture.playedUrls];
    fixture.backend.finish();
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(fixture.requests, hasLength(1));
    expect(fixture.playedUrls, priorPlays);
    expect(fixture.player.state.isPlaying, isFalse);
    fixture.backend
      ..tick(Duration.zero)
      ..finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.playedUrls, priorPlays);
    fixture.observe(fixture.player.togglePlay);
    await fixture.waitForRequests(2);
    expect(fixture.restarts, isEmpty);
    expect(fixture.playedUrls, priorPlays);
    fixture.requests[1].succeed();
    await fixture.waitForActive(1);
    await fixture.settleActions();
    expect(fixture.player.state.position, const Duration(seconds: 59));
    expect(fixture.seekTargets, contains(const Duration(seconds: 59)));
  });

  test('EC05 A与B都有自然进度但均早结束，本会话最多完整性续时一次', () async {
    final fixture = _Fixture(automaticResults: 3);
    addTearDown(fixture.close);
    await fixture.startReady();
    final initialDeadline = fixture.deadline;
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.finish();
    await fixture.waitForActive(1);
    final renewedDeadline = fixture.deadline;
    expect(
      renewedDeadline.difference(initialDeadline),
      greaterThan(const Duration(milliseconds: 100)),
    );
    await fixture.progress(
      const Duration(seconds: 60),
      const Duration(seconds: 61),
    );
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.finish();
    await fixture.waitForActive(2);
    _expectSameDeadline(fixture.deadline, renewedDeadline);
    expect(fixture.player.state.position, const Duration(seconds: 61));
    expect(
      fixture.requests.map((request) => request.candidate.key).toSet(),
      hasLength(3),
    );
    expect(fixture.restarts, isEmpty);
  });

  test('EC06 已取消媒体的迟到完成不换源、不复活或登记新错误', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    final oldMedia = fixture.player.router.mediaToken;
    fixture.player.cancelSourceAttempts();
    await fixture.player.pause();
    fixture.backend.finish();
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(oldMedia.isCancelled, isTrue);
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.restarts, isEmpty);
  });

  for (final scenario in [
    (
      name: '原默认未启用',
      enable: false,
      platform: AppPlatform.windows,
      autoSwitch: true,
      quick: true,
    ),
    (
      name: 'Android',
      enable: true,
      platform: AppPlatform.android,
      autoSwitch: true,
      quick: true,
    ),
    (
      name: 'Linux',
      enable: true,
      platform: AppPlatform.linux,
      autoSwitch: true,
      quick: true,
    ),
    (
      name: '关闭自动切换',
      enable: true,
      platform: AppPlatform.windows,
      autoSwitch: false,
      quick: true,
    ),
    (
      name: '关闭quick',
      enable: true,
      platform: AppPlatform.windows,
      autoSwitch: true,
      quick: false,
    ),
  ]) {
    test('EC07 作用域排除：${scenario.name}保留原早完成行为', () async {
      PlatformUtils.setDebugOverride(scenario.platform);
      final fixture = _Fixture(
        enable: scenario.enable,
        autoSwitch: scenario.autoSwitch,
        quick: scenario.quick,
      );
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progress(
        const Duration(seconds: 58),
        const Duration(seconds: 59),
      );
      final media = fixture.player.router.mediaToken;
      fixture.backend.finish();
      await fixture.settle();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fixture.requests, hasLength(1));
      expect(media.isCancelled, isFalse);
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.details, isNot(contains('音频提前结束')));
    });
  }

  for (final scenario in [
    (
      name: '真正60秒短曲',
      expected: const Duration(seconds: 60),
      media: const Duration(seconds: 60),
      end: const Duration(seconds: 59),
    ),
    (
      name: '未知曲长',
      expected: Duration.zero,
      media: _longDuration,
      end: const Duration(seconds: 59),
    ),
    (
      name: '原180秒恰好三秒完成边界',
      expected: _longDuration,
      media: _longDuration,
      end: const Duration(seconds: 177),
    ),
    (
      name: '原40秒恰好三秒边界',
      expected: const Duration(seconds: 40),
      media: const Duration(seconds: 40),
      end: const Duration(seconds: 37),
    ),
  ]) {
    test('EC08 完成边界：${scenario.name}不臆测不完整媒体', () async {
      final fixture = _Fixture(
        expectedDuration: scenario.expected,
        mediaDurations: [scenario.media],
      );
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progress(
        scenario.end - const Duration(seconds: 1),
        scenario.end,
      );
      fixture.backend.finish();
      await fixture.settle();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fixture.requests, hasLength(1));
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.details, isNot(contains('音频提前结束')));
    });
  }

  for (final scenario in [
    (
      name: '180秒曲媒体171秒等号',
      expected: _longDuration,
      media: const Duration(seconds: 171),
    ),
    (
      name: '40秒曲媒体37秒等号',
      expected: const Duration(seconds: 40),
      media: const Duration(seconds: 37),
    ),
    (
      name: '未知曲长但媒体60秒',
      expected: Duration.zero,
      media: const Duration(seconds: 60),
    ),
  ]) {
    test('EC09 加载边界：${scenario.name}不拒绝', () async {
      final fixture = _Fixture(
        expectedDuration: scenario.expected,
        mediaDurations: [scenario.media],
      );
      addTearDown(fixture.close);
      await fixture.startReady();
      expect(fixture.requests, hasLength(1));
      expect(fixture.playedUrls, [fixture.requests.first.url]);
      expect(fixture.player.state.isPlaying, isTrue);
      expect(fixture.details, isNot(contains('音频时长不足')));
    });
  }

  for (final scenario in [
    (
      name: '180秒曲短于171秒一毫秒',
      expected: _longDuration,
      media: const Duration(milliseconds: 170999),
    ),
    (
      name: '40秒曲短于37秒一毫秒',
      expected: const Duration(seconds: 40),
      media: const Duration(milliseconds: 36999),
    ),
  ]) {
    test('EC10 加载显著不足：${scenario.name}必须拒绝', () async {
      final fixture = _Fixture(
        expectedDuration: scenario.expected,
        mediaDurations: [scenario.media, scenario.expected],
      );
      addTearDown(fixture.close);
      fixture.start();
      await fixture.waitForRequests(2);
      expect(fixture.playedUrls, isNot(contains(fixture.requests.first.url)));
      expect(fixture.details, contains('音频时长不足'));
    });
  }

  test('EC11 seek近末尾期间的旧位置完成不误判为早结束', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    final backend = fixture.backend;
    backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 179)));
    await fixture.waitFor(
      () => backend.seekTargets.contains(const Duration(seconds: 179)),
    );
    backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.details, isNot(contains('音频提前结束')));
    backend.seekGate!.complete();
    await fixture.settleActions();
    expect(fixture.player.state.position, const Duration(seconds: 179));
  });

  test('EC12 原默认允许短媒体加载，不把新加载策略施加到旧入口', () async {
    final fixture = _Fixture(
      enable: false,
      mediaDurations: const [Duration(seconds: 60)],
    );
    addTearDown(fixture.close);
    await fixture.startReady();
    expect(fixture.requests, hasLength(1));
    expect(fixture.playedUrls, [fixture.requests.first.url]);
    expect(fixture.backend.duration, const Duration(seconds: 60));
    expect(fixture.details, isNot(contains('音频时长不足')));
  });

  test('EC13 短时长先到而open回执未到，立即拒绝且迟到回执不复活', () async {
    final openGate = Completer<void>();
    final fixture = _Fixture(
      mediaDurations: const [Duration(seconds: 60), _longDuration],
      automaticResults: 0,
      firstOpenGate: openGate,
    );
    addTearDown(fixture.close);
    runZonedGuarded(
      fixture.start,
      (error, stack) => fixture.tap.unhandled.add(error),
    );
    await fixture.waitForRequests(1);
    final originalDeadline = fixture.deadline;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final elapsed = Stopwatch()..start();
    fixture.requests.first.succeed();
    await fixture.waitForRequests(
      2,
      timeout: const Duration(milliseconds: 180),
    );
    expect(elapsed.elapsed, lessThan(const Duration(milliseconds: 200)));
    expect(openGate.isCompleted, isFalse);
    expect(fixture.tap.unhandled, isEmpty);
    expect(fixture.playedUrls, isNot(contains(fixture.requests.first.url)));
    expect(fixture.details, contains('音频时长不足'));
    _expectSameDeadline(fixture.deadline, originalDeadline);
    fixture.requests[1].succeed();
    await fixture.waitForActive(1);
    final activeMedia = fixture.player.router.mediaToken;
    final played = [...fixture.playedUrls];
    openGate.complete();
    await fixture.settleActions();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(fixture.requests, hasLength(2));
    expect(fixture.playedUrls, played);
    expect(fixture.player.router.mediaToken, same(activeMedia));
    expect(fixture.player.state.error, isNull);
    expect(fixture.view.sourceName, fixture.requests[1].candidate.name);
    expect(fixture.tap.unhandled, isEmpty);
  });

  test('EC14 中段seek在途完成须在seek结束后补判并保留目标位置', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    final backend = fixture.backend;
    backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 90)));
    await fixture.waitFor(
      () => backend.seekTargets.contains(const Duration(seconds: 90)),
    );
    backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    backend.seekGate!.complete();
    await fixture.settleActions();
    await fixture.waitForRequests(2);
    expect(fixture.details, contains('音频提前结束'));
    fixture.requests[1].succeed();
    await fixture.waitForActive(1);
    expect(fixture.player.state.position, const Duration(seconds: 90));
    expect(
      fixture.seekTargets.where(
        (target) => target == const Duration(seconds: 90),
      ),
      hasLength(2),
    );
  });

  test('EC15 备用候选恢复seek59秒在途完成不能丢弃最后EOF', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    fixture.backend.finish();
    await fixture.waitForRequests(2);
    final renewedDeadline = fixture.deadline;
    final backend = fixture.backend;
    backend.seekGate = Completer<void>();
    fixture.requests[1].succeed();
    await fixture.waitFor(
      () =>
          backend.currentUrl == fixture.requests[1].url &&
          backend.seekTargets.contains(const Duration(seconds: 59)),
    );
    backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(2));
    backend.seekGate!.complete();
    await fixture.waitForRequests(3);
    _expectSameDeadline(fixture.deadline, renewedDeadline);
    expect(
      fixture.details,
      contains('${fixture.requests[1].candidate.label}：音频提前结束'),
    );
    fixture.requests[2].succeed();
    await fixture.waitForActive(2);
    expect(fixture.player.state.position, const Duration(seconds: 59));
    expect(
      fixture.requests.map((request) => request.candidate.key).toSet(),
      hasLength(3),
    );
    expect(fixture.restarts, isEmpty);
  });

  test('EC16 暂停早完成后直接歌曲行重播也必须撤销坏热候选', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    const hot = SourceCandidate(id: 'B', name: '公开B', quality: AudioLevel.low);
    fixture.planner.configure(fixture.settings.value);
    fixture.planner.beginAttempt(fixture.song, hot)();
    await fixture.startReady();
    expect(fixture.requests.first.candidate.key, hot.key);
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    fixture.backend.finish();
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(fixture.requests, hasLength(1));
    expect(fixture.playedUrls, hasLength(1));
    expect(fixture.player.state.isPlaying, isFalse);
    fixture.start();
    await fixture.waitForRequests(2);
    expect(fixture.requests[1].candidate.key, isNot(hot.key));
    expect(fixture.restarts, isEmpty);
  });

  test('EC17 非智能新完整性作用域已自然播放后只续原十五秒一次', () async {
    final fixture = _Fixture(balanced: false, automaticResults: 3);
    addTearDown(fixture.close);
    await fixture.startReady();
    final originalDeadline = fixture.deadline;
    expect(
      fixture.player.router.timeLeft!(),
      lessThanOrEqualTo(const Duration(seconds: 15)),
    );
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.finish();
    await fixture.waitForActive(1);
    final renewedDeadline = fixture.deadline;
    expect(
      renewedDeadline.difference(originalDeadline),
      greaterThan(const Duration(milliseconds: 100)),
    );
    expect(
      fixture.player.router.timeLeft!(),
      greaterThan(const Duration(seconds: 14)),
    );
    expect(
      fixture.player.router.timeLeft!(),
      lessThanOrEqualTo(const Duration(seconds: 15)),
    );
    await fixture.progress(
      const Duration(seconds: 60),
      const Duration(seconds: 61),
    );
    await Future<void>.delayed(const Duration(milliseconds: 180));
    fixture.backend.finish();
    await fixture.waitForActive(2);
    _expectSameDeadline(fixture.deadline, renewedDeadline);
    expect(fixture.player.state.position, const Duration(seconds: 61));
    expect(
      fixture.requests.map((request) => request.candidate.key).toSet(),
      hasLength(3),
    );
  });

  test('EC18 主动固定音质保持旧短媒体行为，后续行重播重新启用完整性', () async {
    final fixture = _Fixture(
      mediaDurations: const [
        _longDuration,
        Duration(seconds: 60),
        Duration(seconds: 60),
        _longDuration,
      ],
      automaticResults: 3,
    );
    addTearDown(fixture.close);
    await fixture.startReady();
    fixture.observe(() => fixture.player.switchQuality(AudioLevel.low));
    await fixture.settleActions();
    await fixture.waitForActive(1);
    final fixedRequest = fixture.requests[1];
    expect(fixture.backend.duration, const Duration(seconds: 60));
    expect(fixture.playedUrls, contains(fixedRequest.url));
    expect(fixture.details, isNot(contains('音频时长不足')));
    final fixedMedia = fixture.player.router.mediaToken;
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    fixture.backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(2));
    expect(fixedMedia.isCancelled, isFalse);
    final playedBeforeReplay = [...fixture.playedUrls];
    fixture.start();
    await fixture.waitForRequests(4);
    expect(fixture.details, contains('音频时长不足'));
    expect(fixture.playedUrls, playedBeforeReplay);
  });

  test('EC19 本地媒体不进入完整性取流作用域或额外请求', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    final localPath = Directory.systemTemp.uri
        .resolve('ik-public-completion-fixture.mp3')
        .toFilePath();
    final localUrl = Uri.file(localPath).toString();
    fixture.durationsByUrl[localUrl] = const Duration(seconds: 60);
    final local = Song(
      id: localPath,
      name: '公开人工本地媒体',
      platform: PlatformType.local,
      artists: const [],
      duration: _longDuration,
    );
    fixture.observe(() => fixture.player.playSong(local));
    await fixture.settleActions();
    expect(fixture.requests, isEmpty);
    expect(fixture.playedUrls, [localUrl]);
    expect(fixture.player.router.guarded, isFalse);
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    fixture.backend.finish();
    await fixture.settle();
    expect(fixture.requests, isEmpty);
    expect(fixture.player.state.currentSong, local);
    expect(fixture.player.state.error, isNull);
    expect(fixture.details, isNot(contains('音频提前结束')));
  });

  test('EC20 open在途首次play前的旧完成事件不拒绝尚未起播的新媒体', () async {
    final openGate = Completer<void>();
    final fixture = _Fixture(firstOpenGate: openGate);
    addTearDown(fixture.close);
    fixture.start();
    await fixture.waitFor(
      () =>
          fixture.backends.isNotEmpty && fixture.backend.currentUrl.isNotEmpty,
    );
    fixture.backend.completedEvents.add(true);
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.playedUrls, isEmpty);
    expect(fixture.details, isNot(contains('音频提前结束')));
    openGate.complete();
    await fixture.settleActions();
    await fixture.waitForActive(0);
    await fixture.progress(
      const Duration(seconds: 1),
      const Duration(seconds: 2),
    );
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.error, isNull);
    expect(fixture.restarts, isEmpty);
  });

  test('EC21 同媒体恢复慢回执超过一秒但自然位置前进不得误判失败', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    final media = fixture.player.router.mediaToken;
    final backend = fixture.backend;
    backend.playGate = Completer<void>();
    fixture.observe(fixture.player.togglePlay);
    await fixture.waitFor(() => backend.playedUrls.length == 2);
    backend.tick(const Duration(seconds: 60));
    await fixture.settle();
    backend.tick(const Duration(seconds: 61));
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.router.mediaToken, same(media));
    expect(media.isCancelled, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.player.state.position, const Duration(seconds: 61));
    expect(fixture.backends, hasLength(1));
    backend.playGate!.complete();
    await fixture.settleActions();
    expect(fixture.restarts, isEmpty);
  });

  test('EC22 完整媒体自然到末尾仍正确播放队列下一首', () async {
    final fixture = _Fixture(automaticResults: 2);
    addTearDown(fixture.close);
    await fixture.startReady();
    const nextSong = Song(
      id: 'public-completion-next',
      name: '公开人工下一首',
      platform: PlatformType.qq,
      artists: [],
      duration: _longDuration,
    );
    fixture.player.addToQueue(nextSong);
    await fixture.progress(
      const Duration(seconds: 178),
      const Duration(seconds: 179),
    );
    fixture.backend.finish();
    await fixture.waitForActive(1);
    expect(fixture.requests, hasLength(2));
    expect(fixture.requests[1].song, nextSong);
    expect(fixture.player.state.currentSong, nextSong);
    expect(fixture.player.state.currentIndex, 1);
    expect(fixture.player.state.position, Duration.zero);
    expect(fixture.player.state.error, isNull);
    expect(fixture.details, isNot(contains('音频提前结束')));
  });

  test('EC23 完整末尾单曲循环仍复用当前媒体从零继续', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    fixture.player
      ..cycleRepeatMode()
      ..cycleRepeatMode();
    expect(fixture.player.state.repeatMode, RepeatMode.one);
    final media = fixture.player.router.mediaToken;
    await fixture.progress(
      const Duration(seconds: 178),
      const Duration(seconds: 179),
    );
    fixture.backend.finish();
    await fixture.waitFor(() => fixture.playedUrls.length == 2);
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.router.mediaToken, same(media));
    expect(fixture.seekTargets, contains(Duration.zero));
    expect(fixture.player.state.currentSong, fixture.song);
    expect(fixture.player.state.position, Duration.zero);
    expect(fixture.player.state.error, isNull);
    await fixture.progress(
      const Duration(seconds: 1),
      const Duration(seconds: 2),
    );
    expect(fixture.details, isNot(contains('音频提前结束')));
  });

  test('EC24 新作用域恢复无自然进度时真实五秒有限失败，不无限等待', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    final media = fixture.player.router.mediaToken;
    final backend = fixture.backend;
    backend.playGate = Completer<void>();
    final elapsed = Stopwatch()..start();
    fixture.observe(fixture.player.togglePlay);
    await fixture.waitFor(() => backend.playedUrls.length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    expect(fixture.requests, hasLength(1));
    expect(media.isCancelled, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.player.state.position, const Duration(seconds: 59));
    await fixture.waitForRequests(2, timeout: const Duration(seconds: 5));
    expect(
      elapsed.elapsed,
      greaterThanOrEqualTo(const Duration(milliseconds: 4900)),
    );
    expect(elapsed.elapsed, lessThan(const Duration(milliseconds: 6200)));
    expect(media.isCancelled, isTrue);
    expect(fixture.details, contains('超时'));
    expect(backend.playGate!.isCompleted, isFalse);
    final attempts = fixture.requests.length;
    backend.playGate!.complete();
    await fixture.settleActions();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(fixture.requests, hasLength(attempts));
    expect(fixture.playedUrls, hasLength(2));
  });

  test('EC25 新作用域暂停取消慢恢复后迟到回执与位置不能复活播放', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    final media = fixture.player.router.mediaToken;
    final backend = fixture.backend;
    backend.playGate = Completer<void>();
    fixture.observe(fixture.player.togglePlay);
    await fixture.waitFor(() => backend.playedUrls.length == 2);
    await fixture.player.pause();
    expect(fixture.player.state.isPlaying, isFalse);
    backend.tick(const Duration(seconds: 60));
    backend.playGate!.complete();
    await fixture.settleActions();
    backend.tick(const Duration(seconds: 61));
    await fixture.settle();
    await Future<void>.delayed(const Duration(milliseconds: 1150));
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.requests, hasLength(1));
    expect(fixture.playedUrls, hasLength(2));
    expect(fixture.player.router.mediaToken, same(media));
    expect(fixture.backends, hasLength(1));
    expect(fixture.restarts, isEmpty);
  });

  test('EC26 未启用完整性的旧作用域慢恢复仍保持一秒超时契约', () async {
    final fixture = _Fixture(enable: false);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    final media = fixture.player.router.mediaToken;
    final backend = fixture.backend;
    backend.playGate = Completer<void>();
    final elapsed = Stopwatch()..start();
    fixture.observe(fixture.player.togglePlay);
    await fixture.waitFor(() => backend.playedUrls.length == 2);
    backend.tick(const Duration(seconds: 60));
    await fixture.settle();
    backend.tick(const Duration(seconds: 61));
    await fixture.settle();
    await fixture.waitForRequests(2, timeout: const Duration(seconds: 2));
    expect(
      elapsed.elapsed,
      greaterThanOrEqualTo(const Duration(milliseconds: 900)),
    );
    expect(elapsed.elapsed, lessThan(const Duration(seconds: 2)));
    expect(media.isCancelled, isTrue);
    expect(fixture.details, contains('超时'));
    expect(backend.playGate!.isCompleted, isFalse);
    backend.playGate!.complete();
    await fixture.settleActions();
    expect(fixture.requests, hasLength(2));
    expect(fixture.playedUrls, hasLength(2));
  });

  test('EC27 模拟路由预算已过期时同媒体恢复可自然前进且不续会话预算', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progress(
      const Duration(seconds: 58),
      const Duration(seconds: 59),
    );
    await fixture.player.pause();
    final originalTimeLeft = fixture.player.router.timeLeft!;
    final originalDeadline = DateTime.now().add(originalTimeLeft());
    final media = fixture.player.router.mediaToken;
    final backend = fixture.backend;
    backend.playGate = Completer<void>();
    fixture.player.router.timeLeft = () => Duration.zero;
    try {
      fixture.observe(fixture.player.togglePlay);
      await fixture.waitFor(() => backend.playedUrls.length == 2);
      backend.tick(const Duration(seconds: 60));
      await fixture.settle();
      backend.tick(const Duration(seconds: 61));
      await fixture.settle();
      await Future<void>.delayed(const Duration(milliseconds: 1150));
      expect(fixture.player.router.timeLeft!(), Duration.zero);
      expect(fixture.requests, hasLength(1));
      expect(fixture.player.state.position, const Duration(seconds: 61));
      expect(fixture.player.state.isPlaying, isTrue);
      expect(fixture.player.state.error, isNull);
      expect(fixture.player.router.mediaToken, same(media));
      expect(media.isCancelled, isFalse);
      expect(fixture.backends, hasLength(1));
      _expectSameDeadline(
        DateTime.now().add(originalTimeLeft()),
        originalDeadline,
      );
      backend.playGate!.complete();
      await fixture.settleActions();
    } finally {
      fixture.player.router.timeLeft = originalTimeLeft;
    }
  });
}

void _expectSameDeadline(DateTime actual, DateTime expected) {
  expect(actual.difference(expected).inMilliseconds.abs(), lessThan(60));
}

class _Fixture {
  _Fixture({
    bool enable = true,
    bool autoSwitch = true,
    bool quick = true,
    bool balanced = true,
    Duration expectedDuration = _longDuration,
    this.mediaDurations = const [_longDuration],
    this.automaticResults = 1,
    this.firstOpenGate,
  }) : song = Song(
         id: 'public-incomplete-media',
         name: '公开人工完整播放门',
         platform: PlatformType.qq,
         artists: const [],
         duration: expectedDuration,
       ) {
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: autoSwitch,
        sourceFirst: true,
        entries: [
          for (final name in ['A', 'B', 'C', 'D'])
            SourceEntry(
              name,
              LxSourceConfig(
                name: '公开$name',
                version: '1',
                origin: Uri.https('fixture.example', '/$name.js'),
                script: 'public-fixture',
                sha256: name,
                enabled: true,
                sources: const {
                  'tx': ['128k'],
                },
              ),
            ),
        ],
      );
    _InspectableController createController() => _InspectableController(
      tap: tap,
      backendFactory: () {
        final backend = _Backend(durationsByUrl, openGates);
        backends.add(backend);
        return backend;
      },
    );
    player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      )..enableWindowsProgressConfirmedPlay(),
      balancedPlanner: planner,
      smartBalancedEnabled: () => balanced,
      preservePlaybackOnSettingsChange: true,
      quickSourceRecovery: quick,
      quickResolveTimeout: const Duration(seconds: 5),
      quickLoadTimeout: const Duration(seconds: 5),
      quickBudget: const Duration(seconds: 15),
      resolve: (song, candidate, token) {
        final request = _Request(song, candidate, token);
        final index = requests.length;
        requests.add(request);
        if (index == 0 && firstOpenGate != null) {
          openGates[request.url] = firstOpenGate!;
        }
        durationsByUrl[request.url] =
            mediaDurations[index < mediaDurations.length
                ? index
                : mediaDurations.length - 1];
        if (requests.length <= automaticResults) request.succeed();
        return request.result.future;
      },
      onProgress: (value) {
        view = value;
        views.add(value);
      },
      audioController: createController(),
      audioControllerFactory: createController,
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    )..enableResilientBalancedRecovery();
    if (enable) player.enableIncompleteMediaRecovery();
  }

  final Song song;
  final List<Duration> mediaDurations;
  final int automaticResults;
  final Completer<void>? firstOpenGate;
  final planner = BalancedSourcePlanner(rotateColdSources: true);
  final tap = _StateTap();
  final requests = <_Request>[];
  final backends = <_Backend>[];
  final durationsByUrl = <String, Duration>{};
  final openGates = <String, Completer<void>>{};
  final actions = <_Action>[];
  final views = <SourcePlaybackView>[];
  late final SourceSettings settings;
  late final MultiSourceVideoPlayerNotifier player;
  SourcePlaybackView view = const SourcePlaybackView();
  bool closed = false;

  _Backend get backend => backends.last;
  String get details => views.map((value) => value.details).join('\n');
  List<String> get playedUrls =>
      backends.expand((backend) => backend.playedUrls).toList();
  List<String> get restarts =>
      backends.expand((backend) => backend.restarts).toList();
  List<Duration> get seekTargets =>
      backends.expand((backend) => backend.seekTargets).toList();
  DateTime get deadline => DateTime.now().add(player.router.timeLeft!());

  void observe(Future<void> Function() operation) =>
      actions.add(_Action(operation));
  void start() => observe(() => player.playSong(song));

  Future<void> startReady() async {
    start();
    await settleActions();
    expect(requests, hasLength(1));
    expect(player.state.error, isNull);
    expect(player.state.isPlaying, isTrue);
    expect(playedUrls, [requests.first.url]);
    expect(view.sourceName, requests.first.candidate.name);
  }

  Future<void> progress(Duration first, Duration second) async {
    backend.tick(first);
    await settle();
    backend.tick(second);
    await settle();
    expect(player.state.position, second);
    expect(player.state.isPlaying, isTrue);
  }

  Future<void> settle() async {
    for (var turn = 0; turn < 8; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> waitFor(
    bool Function() ready, {
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final watch = Stopwatch()..start();
    while (!ready() && watch.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(
      ready(),
      isTrue,
      reason: '公开人工条件未在${timeout.inMilliseconds}毫秒有界等待内发生',
    );
    await settle();
  }

  Future<void> waitForRequests(
    int count, {
    Duration timeout = const Duration(seconds: 3),
  }) => waitFor(() => requests.length >= count, timeout: timeout);
  Future<void> waitForActive(int index) => waitFor(
    () =>
        requests.length > index &&
        view.sourceName == requests[index].candidate.name &&
        playedUrls.lastOrNull == requests[index].url &&
        backend.currentUrl == requests[index].url &&
        player.state.isPlaying &&
        player.state.error == null,
  );

  Future<void> settleActions() async {
    await waitFor(() => actions.every((action) => action.done));
    expect(actions.map((action) => action.error).whereType<Object>(), isEmpty);
  }

  Future<void> close() async {
    if (closed) return;
    closed = true;
    try {
      player.cancelSourceAttempts();
      for (final gate in openGates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      for (final backend in backends) {
        final gate = backend.seekGate;
        if (gate != null && !gate.isCompleted) gate.complete();
        final playGate = backend.playGate;
        if (playGate != null && !playGate.isCompleted) playGate.complete();
      }
      final pause = player.pause();
      for (final request in requests) {
        request.succeed();
      }
      await pause.timeout(const Duration(seconds: 3));
      await Future.wait(actions.map((action) => action.future))
          .timeout(const Duration(seconds: 3));
    } finally {
      await tap.close();
      player.dispose();
      settings.dispose();
      await settle();
      for (final backend in backends) {
        await backend.dispose();
        await backend.closed.future.timeout(const Duration(seconds: 3));
      }
    }
    expect(tap.unhandled, isEmpty);
    expect(actions.map((action) => action.error).whereType<Object>(), isEmpty);
  }
}

class _Action {
  _Action(Future<void> Function() operation) {
    future = Future<void>.sync(operation).then<void>(
      (_) => done = true,
      onError: (Object failure, StackTrace stack) {
        error = failure;
        done = true;
      },
    );
  }
  bool done = false;
  Object? error;
  late final Future<void> future;
}

class _Request {
  _Request(this.song, this.candidate, this.token);
  final Song song;
  final SourceCandidate candidate;
  final CancelToken token;
  final result = Completer<ResolvedSource>();
  String get url => Uri.https(
    'fixture.example',
    '/${song.id}/${candidate.key}.mp3',
  ).toString();
  void succeed() {
    if (!result.isCompleted) {
      result.complete(ResolvedSource(candidate, Uri.parse(url)));
    }
  }
}

class _MemoryBox extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

class _StateTap {
  Stream<AudioPlaybackState>? stream;
  int depth = -1;
  final states = <AudioPlaybackState>[];
  final unhandled = <Object>[];
  StreamSubscription<AudioPlaybackState>? mirror;

  void capture(Stream<AudioPlaybackState> value, int transformations) {
    if (transformations < depth) return;
    stream = value;
    depth = transformations;
  }

  void attachMirror() {
    expect(stream, isNotNull);
    expect(depth, greaterThan(0));
    runZonedGuarded(
      () => mirror = stream!.listen(states.add),
      (error, stack) => unhandled.add(error),
    );
  }

  Future<void> close() async => mirror?.cancel();
}

class _InspectableController extends MediaKitWindowsAudioController {
  _InspectableController({required this.tap, required super.backendFactory});
  final _StateTap tap;
  @override
  Stream<AudioPlaybackState> get playerStateStream =>
      _InspectableStream(super.playerStateStream, tap, 0);
}

class _InspectableStream extends Stream<AudioPlaybackState> {
  _InspectableStream(this.delegate, this.tap, this.depth);
  final Stream<AudioPlaybackState> delegate;
  final _StateTap tap;
  final int depth;

  @override
  StreamSubscription<AudioPlaybackState> listen(
    void Function(AudioPlaybackState)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    tap.capture(this, depth);
    return delegate.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }

  @override
  Stream<AudioPlaybackState> where(bool Function(AudioPlaybackState) test) =>
      _InspectableStream(delegate.where(test), tap, depth + 1);

  @override
  Stream<Result> transform<Result>(
    StreamTransformer<AudioPlaybackState, Result> streamTransformer,
  ) {
    final transformed = delegate.transform(streamTransformer);
    return transformed is Stream<AudioPlaybackState>
        ? _InspectableStream(
            transformed as Stream<AudioPlaybackState>,
            tap,
            depth + 1,
          ) as Stream<Result>
        : transformed;
  }

  @override
  Stream<Result> map<Result>(Result Function(AudioPlaybackState) convert) {
    final mapped = delegate.map(convert);
    return mapped is Stream<AudioPlaybackState>
        ? _InspectableStream(
            mapped as Stream<AudioPlaybackState>,
            tap,
            depth + 1,
          ) as Stream<Result>
        : mapped;
  }
}

class _Backend implements MediaKitWindowsBackend {
  _Backend(this.durationsByUrl, this.openGates);
  final Map<String, Duration> durationsByUrl;
  final Map<String, Completer<void>> openGates;
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final playingEvents = StreamController<bool>.broadcast();
  final bufferingEvents = StreamController<bool>.broadcast();
  final completedEvents = StreamController<bool>.broadcast();
  final errors = StreamController<Object>.broadcast();
  final playedUrls = <String>[];
  final restarts = <String>[];
  final seekTargets = <Duration>[];
  final closed = Completer<void>();
  Completer<void>? seekGate;
  Completer<void>? playGate;
  String currentUrl = '';
  Duration point = Duration.zero;
  Duration mediaDuration = Duration.zero;
  bool active = false;
  bool ended = false;
  bool disposed = false;

  @override
  bool get playing => active;
  @override
  Duration get position => point;
  @override
  Duration get duration => mediaDuration;
  @override
  Stream<Duration> get positionStream => positions.stream;
  @override
  Stream<Duration> get durationStream => durations.stream;
  @override
  Stream<bool> get playingStream => playingEvents.stream;
  @override
  Stream<bool> get bufferingStream => bufferingEvents.stream;
  @override
  Stream<bool> get completedStream => completedEvents.stream;
  @override
  Stream<Object> get errorStream => errors.stream;

  void tick(Duration position) {
    point = position;
    positions.add(position);
  }

  void finish() {
    ended = true;
    active = false;
    playingEvents.add(false);
    completedEvents.add(true);
  }

  @override
  Future<void> open(String url) async {
    currentUrl = url;
    point = Duration.zero;
    ended = false;
    mediaDuration = durationsByUrl[url]!;
    completedEvents.add(false);
    durations
      ..add(Duration.zero)
      ..add(mediaDuration);
    await openGates[url]?.future;
  }

  @override
  Future<void> play() async {
    playedUrls.add(currentUrl);
    active = true;
    playingEvents.add(true);
    if (ended) {
      restarts.add(currentUrl);
      tick(Duration.zero);
    }
    ended = false;
    completedEvents.add(false);
    await playGate?.future;
  }

  @override
  Future<void> pause() async {
    active = false;
    playingEvents.add(false);
  }

  @override
  Future<void> stop() async {
    active = false;
    ended = false;
    point = Duration.zero;
    playingEvents.add(false);
    completedEvents.add(false);
  }

  @override
  Future<void> seek(Duration position) async {
    seekTargets.add(position);
    await seekGate?.future;
    tick(position);
  }

  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setAudioFilter(String filter) async {}
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    await Future.wait([
      positions.close(),
      durations.close(),
      playingEvents.close(),
      bufferingEvents.close(),
      completedEvents.close(),
      errors.close(),
    ]);
    closed.complete();
  }
}
