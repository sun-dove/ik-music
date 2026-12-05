import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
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

const _duration82 = Duration(seconds: 82);
const _duration231 = Duration(seconds: 231);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => PlatformUtils.setDebugOverride(AppPlatform.windows));
  tearDown(() => PlatformUtils.setDebugOverride(null));

  test('TA01 原曲媒体82秒在78秒EOF必须恢复，不落入静默完成空隙', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 78));
    expect(fixture.player.state.duration, _duration82);
    expect(fixture.backend.duration, _duration82);
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.expectRecovery(
      position: const Duration(seconds: 78),
      previous: previous,
    );
  });

  for (final end in [79, 82]) {
    test('TA02 82秒媒体在$end秒自然完成进入队列下一首', () async {
      final fixture = _Fixture(automaticResults: 2);
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progressTo(Duration(seconds: end));
      fixture.backend.finish();
      await fixture.expectNextSong();
    });
  }

  for (final scenario in [
    (position: 227, recover: true),
    (position: 228, recover: false),
  ]) {
    test('TA03 231秒媒体尾部${scenario.position}秒严格三秒边界', () async {
      final fixture = _Fixture(
        expectedDuration: _duration231,
        mediaDuration: _duration231,
        automaticResults: scenario.recover ? 1 : 2,
      );
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progressTo(Duration(seconds: scenario.position));
      final previous = fixture.player.router.mediaToken;
      fixture.backend.finish();
      if (scenario.recover) {
        await fixture.expectRecovery(
          position: Duration(seconds: scenario.position),
          previous: previous,
        );
      } else {
        await fixture.expectNextSong();
      }
    });
  }

  for (final scenario in [
    (actual: 220, position: 216, recover: true),
    (actual: 220, position: 217, recover: false),
    (actual: 240, position: 236, recover: true),
    (actual: 240, position: 237, recover: false),
  ]) {
    test(
      'TA04 原曲231秒而状态时长${scenario.actual}秒，${scenario.position}秒EOF对齐实际guard',
      () async {
        final fixture = _Fixture(
          expectedDuration: _duration231,
          mediaDuration: Duration(seconds: scenario.actual),
          automaticResults: scenario.recover ? 1 : 2,
        );
        addTearDown(fixture.close);
        await fixture.startReady();
        await fixture.acceptDuration(Duration(seconds: scenario.actual));
        await fixture.progressTo(Duration(seconds: scenario.position));
        final previous = fixture.player.router.mediaToken;
        fixture.backend.finish();
        if (scenario.recover) {
          await fixture.expectRecovery(
            position: Duration(seconds: scenario.position),
            previous: previous,
          );
        } else {
          await fixture.expectNextSong();
        }
      },
    );
  }

  test('TA05 原生79秒但状态仍78秒，EOF判定不漏过基础guard', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 78));
    fixture.backend.point = const Duration(seconds: 79);
    expect(fixture.player.state.position, const Duration(seconds: 78));
    expect(fixture.backend.position, const Duration(seconds: 79));
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.expectRecovery(
      position: const Duration(seconds: 79),
      previous: previous,
    );
  });

  test('TA05 同秒分数进度原生79.6状态79，82.5秒EOF仍需恢复', () async {
    const duration = Duration(milliseconds: 82500);
    final fixture = _Fixture(
      expectedDuration: duration,
      mediaDuration: duration,
    );
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 79));
    fixture.backend.tick(const Duration(milliseconds: 79600));
    await fixture.settle();
    expect(fixture.player.state.position, const Duration(seconds: 79));
    expect(fixture.backend.position, const Duration(milliseconds: 79600));
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.expectRecovery(
      position: const Duration(milliseconds: 79600),
      previous: previous,
    );
  });

  for (final scenario in [
    (expected: 231, actual: 220),
    (expected: 180, actual: 171),
    (expected: 40, actual: 37),
  ]) {
    test('TA06 加载${scenario.actual}/${scenario.expected}保留原5%与三秒容差', () async {
      final fixture = _Fixture(
        expectedDuration: Duration(seconds: scenario.expected),
        mediaDuration: Duration(seconds: scenario.actual),
      );
      addTearDown(fixture.close);
      await fixture.startReady();
      expect(fixture.requests, hasLength(1));
      expect(fixture.backend.duration, Duration(seconds: scenario.actual));
      expect(fixture.details, isNot(contains('音频时长不足')));
      expect(fixture.details, isNot(contains('音频提前结束')));
    });
  }

  for (final target in [40, 78]) {
    test('TA07 seek到$target秒在途EOF，完成后补判并保留目标', () async {
      final fixture = _Fixture();
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progressTo(const Duration(seconds: 30));
      final backend = fixture.backend;
      final gate = backend.seekGate = Completer<void>();
      final previous = fixture.player.router.mediaToken;
      fixture.observe(() => fixture.player.seek(Duration(seconds: target)));
      await fixture.waitFor(
        () => backend.seekTargets.contains(Duration(seconds: target)),
      );
      backend.finish();
      await fixture.settle();
      expect(fixture.requests, hasLength(1));
      expect(fixture.player.state.currentSong, fixture.song);
      gate.complete();
      await fixture.expectRecovery(
        position: Duration(seconds: target),
        previous: previous,
      );
    });
  }

  test('TA07 seek到79秒边界时EOF不误拒绝原媒体', () async {
    final fixture = _Fixture(includeNext: false);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final backend = fixture.backend;
    final gate = backend.seekGate = Completer<void>();
    final previous = fixture.player.router.mediaToken;
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => backend.seekTargets.contains(const Duration(seconds: 79)),
    );
    backend.finish();
    await fixture.settle();
    gate.complete();
    await fixture.settleActions();
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.router.mediaToken, same(previous));
    expect(previous.isCancelled, isFalse);
    expect(fixture.details, isNot(contains('音频提前结束')));
    expect(fixture.player.state.error, isNull);
  });

  test('TA08 seek到78秒失败后的EOF按实际30秒恢复，不使用虚目标', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final backend = fixture.backend;
    final gate = backend.seekGate = Completer<void>();
    backend.failNextSeek = true;
    final previous = fixture.player.router.mediaToken;
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 78)));
    await fixture.waitFor(
      () => backend.seekTargets.contains(const Duration(seconds: 78)),
    );
    backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    gate.complete();
    await fixture.expectRecovery(
      position: const Duration(seconds: 30),
      previous: previous,
    );
  });

  test('TA09 暂停78秒EOF不自播，显式继续保持首次位置并恢复', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 78));
    await fixture.player.pause();
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.settle();
    fixture.backend
      ..tick(Duration.zero)
      ..finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    fixture.observe(fixture.player.togglePlay);
    await fixture.expectRecovery(
      position: const Duration(seconds: 78),
      previous: previous,
    );
  });

  for (final scenario in [
    (name: '未启用', enable: false, autoSwitch: true, windows: true),
    (name: '关闭自动切换', enable: true, autoSwitch: false, windows: true),
    (name: 'Android', enable: true, autoSwitch: true, windows: false),
  ]) {
    test('TA10 ${scenario.name}保持旧完成处理，不扩大EOF新作用域', () async {
      PlatformUtils.setDebugOverride(
        scenario.windows ? AppPlatform.windows : AppPlatform.android,
      );
      final fixture = _Fixture(
        enable: scenario.enable,
        autoSwitch: scenario.autoSwitch,
      );
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progressTo(const Duration(seconds: 78));
      final previous = fixture.player.router.mediaToken;
      fixture.backend.finish();
      await fixture.settle();
      expect(fixture.requests, hasLength(1));
      expect(fixture.player.state.currentSong, fixture.song);
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.error, isNull);
      expect(fixture.player.router.mediaToken, same(previous));
      expect(previous.isCancelled, isFalse);
      expect(fixture.details, isNot(contains('音频提前结束')));
    });
  }

  test('TA10 原曲长未知仍不猜测不完整，即使当前状态有82秒', () async {
    final fixture = _Fixture(expectedDuration: Duration.zero);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.acceptDuration(_duration82);
    await fixture.progressTo(const Duration(seconds: 78));
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.player.router.mediaToken, same(previous));
    expect(fixture.details, isNot(contains('音频提前结束')));
  });

  test('TA11 队列最后一首完整82秒自然停在尾部，不重播或换源', () async {
    final fixture = _Fixture(includeNext: false);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(_duration82);
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.currentSong, fixture.song);
    expect(fixture.player.state.position, _duration82);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.player.router.mediaToken, same(previous));
    expect(fixture.restarts, isEmpty);
    expect(fixture.details, isNot(contains('音频提前结束')));
  });

  test('TA12 最终包装双订阅原生79状态78，同一EOF一致过滤且只恢复一次', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    fixture.tap.attachMirror();
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 78));
    fixture.tap.states.clear();
    fixture.backend.point = const Duration(seconds: 79);
    final previous = fixture.player.router.mediaToken;
    fixture.backend.finish();
    await fixture.expectRecovery(
      position: const Duration(seconds: 79),
      previous: previous,
    );
    expect(fixture.requests, hasLength(2));
    expect(
      fixture.tap.states.where(
        (event) => event.processingState == ProcessingState.completed,
      ),
      isEmpty,
    );
    expect(fixture.tap.unhandled, isEmpty);
  });

  test('TA13 暂停已拒绝EOF后位置变化，双订阅重复完成不能放行或自动下一首', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    fixture.tap.attachMirror();
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 78));
    await fixture.player.pause();
    fixture.tap.states.clear();
    fixture.backend.point = const Duration(seconds: 79);
    fixture.backend.finish();
    await fixture.settle();
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.position, const Duration(seconds: 78));
    fixture.backend.tick(const Duration(seconds: 80));
    await fixture.settle();
    fixture.backend.finish();
    await fixture.settle();
    expect(
      fixture.tap.states.where(
        (event) => event.processingState == ProcessingState.completed,
      ),
      isEmpty,
      reason: '已识别不完整的候选不得因随后位置变化再次放行completed',
    );
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.currentSong, fixture.song);
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
    expect(fixture.tap.unhandled, isEmpty);
  });

  test('TS01 近尾seek79失败前不跳曲，失败后按实际30恢复当前曲', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.backend.failNextSeek = true;
    final previous = fixture.player.router.mediaToken;
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    fixture.backend.finish();
    await fixture.settle();
    fixture.expectSeekPending();
    gate.complete();
    await fixture.expectRecovery(
      position: const Duration(seconds: 30),
      previous: previous,
    );
  });

  test('TS02 近尾seek79成功后才正常进入下一首', () async {
    final fixture = _Fixture(automaticResults: 2);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    fixture.backend.finish();
    await fixture.settle();
    fixture.expectSeekPending();
    gate.complete();
    await fixture.expectNextSong();
    await fixture.settleActions();
  });

  test('TS03 双订阅与重复seek中EOF只交付下一首一次', () async {
    final fixture = _Fixture(automaticResults: 3);
    addTearDown(fixture.close);
    fixture.tap.attachMirror();
    await fixture.startReady();
    fixture.player.addToQueue(
      const Song(
        id: 'public-tail-third',
        name: '公开第三首哨兵',
        platform: PlatformType.qq,
        artists: [],
        duration: _duration82,
      ),
    );
    await fixture.progressTo(const Duration(seconds: 30));
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.tap.states.clear();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    fixture.backend
      ..finish()
      ..finish()
      ..finish();
    await fixture.settle();
    fixture.expectSeekPending();
    gate.complete();
    await fixture.expectNextSong();
    await fixture.settleActions();
    expect(
      fixture.tap.states.where(
        (event) => event.processingState == ProcessingState.completed,
      ),
      isEmpty,
    );
    expect(fixture.tap.unhandled, isEmpty);
  });

  test('TS04 队尾近尾seek成功后明确停止且不重播', () async {
    final fixture = _Fixture(includeNext: false);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    fixture.backend.finish();
    await fixture.settle();
    fixture.expectSeekPending();
    gate.complete();
    await fixture.settleActions();
    await fixture.waitFor(() => !fixture.player.state.isPlaying);
    expect(fixture.player.state.position, const Duration(seconds: 79));
    expect(fixture.requests, hasLength(1));
    expect(fixture.restarts, isEmpty);
    expect(fixture.player.state.error, isNull);
  });

  test('TS05 单曲循环近尾seek回执后仅循环一次，下一轮自然EOF仍可循环', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    fixture.player
      ..cycleRepeatMode()
      ..cycleRepeatMode();
    expect(fixture.player.state.repeatMode, RepeatMode.one);
    await fixture.progressTo(const Duration(seconds: 30));
    final previous = fixture.player.router.mediaToken;
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    fixture.backend
      ..finish()
      ..finish();
    await fixture.settle();
    fixture.expectSeekPending();
    expect(
      fixture.seekTargets.where((value) => value == Duration.zero),
      isEmpty,
    );
    gate.complete();
    await fixture.waitFor(() => fixture.playedUrls.length == 2);
    await fixture.settleActions();
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.router.mediaToken, same(previous));
    expect(
      fixture.seekTargets.where((value) => value == Duration.zero),
      hasLength(1),
    );
    await fixture.progressTo(const Duration(seconds: 2));
    await fixture.progressTo(_duration82);
    fixture.backend.finish();
    await fixture.waitFor(() => fixture.playedUrls.length == 3);
    expect(fixture.requests, hasLength(1));
    expect(fixture.details, isNot(contains('音频提前结束')));
  });

  for (final before in [true, false]) {
    test('TS06 ${before ? 'seek前' : '回执前'}暂停，成功近尾不自动下一首，显式播放重播当前曲', () async {
      final fixture = _Fixture();
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progressTo(const Duration(seconds: 30));
      if (before) await fixture.player.pause();
      final gate = fixture.backend.seekGate = Completer<void>();
      fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
      await fixture.waitFor(
        () => fixture.seekTargets.contains(const Duration(seconds: 79)),
      );
      fixture.backend.finish();
      await fixture.settle();
      fixture.expectSeekPending();
      if (!before) await fixture.player.pause();
      gate.complete();
      await fixture.settleActions();
      fixture.expectSeekPending();
      expect(fixture.player.state.isPlaying, isFalse);
      expect(fixture.player.state.position, const Duration(seconds: 79));
      fixture.observe(fixture.player.togglePlay);
      await fixture.waitFor(() => fixture.playedUrls.length == 2);
      await fixture.settleActions();
      expect(fixture.requests, hasLength(1));
      expect(fixture.player.state.currentSong, fixture.song);
      expect(fixture.player.state.position, Duration.zero);
      await fixture.progressTo(const Duration(seconds: 2));
    });
  }

  test('TS07 seek失败但实际已79秒，仅按实际尾部正常完成', () async {
    final fixture = _Fixture(automaticResults: 2);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.backend.failNextSeek = true;
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 40)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 40)),
    );
    fixture.backend.point = const Duration(seconds: 79);
    fixture.backend.finish();
    await fixture.settle();
    fixture.expectSeekPending();
    gate.complete();
    await fixture.expectNextSong();
    await fixture.settleActions();
  });

  test('TS08 被取消token的seek尾部完成回执不复活或跳曲', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final gate = fixture.backend.seekGate = Completer<void>();
    final previous = fixture.player.router.mediaToken;
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 78)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 78)),
    );
    fixture.backend.finish();
    await fixture.settle();
    fixture.expectSeekPending();
    fixture.player.cancelSourceAttempts();
    await fixture.player.pause();
    gate.complete();
    await fixture.settleActions();
    expect(previous.isCancelled, isTrue);
    expect(fixture.requests, hasLength(1));
    expect(fixture.player.state.isPlaying, isFalse);
    expect(fixture.player.state.error, isNull);
  });

  test('TS09 重叠seek旧回执不消费新代，最新近尾完成只下一首一次', () async {
    final fixture = _Fixture(automaticResults: 2);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final oldGate = fixture.backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 78)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 78)),
    );
    fixture.backend.finish();
    await fixture.settle();
    final newGate = fixture.backend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    oldGate.complete();
    await fixture.settle();
    fixture.expectSeekPending();
    newGate.complete();
    await fixture.expectNextSong();
    await fixture.settleActions();
  });

  test('TS10 来源恢复seek中合法EOF待active提交后才完成，不丢唯一事件', () async {
    final fixture = _Fixture(automaticResults: 1);
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 78));
    fixture.backend.finish();
    await fixture.waitFor(() => fixture.requests.length == 2);
    expect(fixture.requests[1].song, fixture.song);
    final gate = fixture.backend.seekGate = Completer<void>();
    fixture.backend.onSeek = (target) {
      if (fixture.backend.currentUrl == fixture.requests[1].url &&
          target == const Duration(seconds: 78)) {
        fixture.backend.changeDuration(const Duration(seconds: 80));
        fixture.backend.finish();
      }
    };
    fixture.requests[1].succeed();
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 78)),
    );
    await fixture.settle();
    expect(fixture.requests, hasLength(2), reason: '恢复seek回执前不得交付下一首');
    expect(fixture.player.state.currentSong, fixture.song);
    gate.complete();
    await fixture.waitFor(() => fixture.requests.length == 3);
    expect(fixture.requests[2].song, fixture.nextSong);
    fixture.requests[2].succeed();
    await fixture.waitForActive(2);
    expect(fixture.player.state.currentIndex, 1);
    expect(fixture.player.state.currentSong, fixture.nextSong);
    expect(fixture.requests, hasLength(3));
    expect(fixture.player.state.error, isNull);
  });

  for (final nativeFailure in ['platform', 'timeout']) {
    for (final actual in [30, 79]) {
      test('TS11 $nativeFailure失败与EOF并发，实际$actual秒只交付对应恢复或完成', () async {
        final fixture = _Fixture(automaticResults: actual == 79 ? 2 : 1);
        addTearDown(fixture.close);
        await fixture.startReady();
        await fixture.progressTo(const Duration(seconds: 30));
        final previous = fixture.player.router.mediaToken;
        final gate = fixture.backend.seekGate = Completer<void>();
        fixture.backend.seekFailure = nativeFailure == 'platform'
            ? PlatformException(code: 'public-seek-failed')
            : TimeoutException('公开人工seek回执超时');
        fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
        await fixture.waitFor(
          () => fixture.seekTargets.contains(const Duration(seconds: 79)),
        );
        fixture.backend.point = Duration(seconds: actual);
        fixture.backend.finish();
        await fixture.settle();
        fixture.expectSeekPending();
        gate.complete();
        if (actual == 30) {
          await fixture.expectRecovery(
            position: const Duration(seconds: 30),
            previous: previous,
          );
        } else {
          await fixture.expectNextSong();
          await fixture.settleActions();
        }
        await fixture.settle();
        expect(fixture.player.router.mediaToken.isCancelled, isFalse);
        expect(fixture.backend.currentUrl, fixture.requests.last.url);
        expect(fixture.backend.playing, isTrue);
      });
    }
  }

  for (final action in ['cancel', 'seek']) {
    test('TS12 完成停止态通知中$action使旧票据失效，不再由旧完成自动切歌', () async {
      final fixture = _Fixture(automaticResults: 2);
      addTearDown(fixture.close);
      await fixture.startReady();
      await fixture.progressTo(const Duration(seconds: 30));
      final gate = fixture.backend.seekGate = Completer<void>();
      fixture.backend.failNextSeek = true;
      fixture.observe(() => fixture.player.seek(const Duration(seconds: 40)));
      await fixture.waitFor(
        () => fixture.seekTargets.contains(const Duration(seconds: 40)),
      );
      fixture.backend.point = const Duration(seconds: 79);
      fixture.backend.finish();
      await fixture.settle();
      fixture.expectSeekPending();
      var reacted = false;
      final unlisten = fixture.player.addListener((value) {
        if (reacted ||
            value.isPlaying ||
            value.position != const Duration(seconds: 79)) {
          return;
        }
        reacted = true;
        if (action == 'cancel') {
          fixture.player.cancelSourceAttempts();
        } else {
          fixture.observe(
            () => fixture.player.seek(const Duration(seconds: 20)),
          );
        }
      }, fireImmediately: false);
      gate.complete();
      await fixture.settleActions();
      unlisten();
      expect(reacted, isTrue);
      fixture.expectSeekPending();
      expect(fixture.player.state.isPlaying, isFalse);
      expect(
        fixture.player.state.position,
        Duration(seconds: action == 'cancel' ? 79 : 20),
      );
      expect(fixture.player.state.error, isNull);
    });
  }

  test('TS13 seek真实悬挂超过外层两秒后恢复实际30，旧回执迟到不污染新候选', () async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.startReady();
    await fixture.progressTo(const Duration(seconds: 30));
    final previous = fixture.player.router.mediaToken;
    final oldBackend = fixture.backend;
    final gate = oldBackend.seekGate = Completer<void>();
    fixture.observe(() => fixture.player.seek(const Duration(seconds: 79)));
    final seek = fixture.actions.last;
    await fixture.waitFor(
      () => fixture.seekTargets.contains(const Duration(seconds: 79)),
    );
    oldBackend.finish();
    await fixture.settle();
    fixture.expectSeekPending();
    await seek.future.timeout(const Duration(seconds: 4));
    expect(gate.isCompleted, isFalse);
    await fixture.expectRecovery(
      position: const Duration(seconds: 30),
      previous: previous,
    );
    expect(oldBackend.disposed, isTrue);
    final current = fixture.player.router.mediaToken;
    gate.complete();
    await fixture.settle();
    expect(fixture.requests, hasLength(2));
    expect(fixture.player.router.mediaToken, same(current));
    expect(current.isCancelled, isFalse);
    expect(fixture.player.state.currentSong, fixture.song);
    expect(fixture.player.state.currentIndex, 0);
    expect(fixture.player.state.position, const Duration(seconds: 30));
    expect(fixture.player.state.isPlaying, isTrue);
    expect(fixture.backend.currentUrl, fixture.requests.last.url);
    expect(fixture.backend.playing, isTrue);
    expect(fixture.tap.unhandled, isEmpty);
  });
}

class _Fixture {
  _Fixture({
    bool enable = true,
    bool autoSwitch = true,
    Duration expectedDuration = _duration82,
    this.mediaDuration = _duration82,
    this.automaticResults = 1,
    this.includeNext = true,
  }) : song = Song(
         id: 'public-tail-current',
         name: '公开人工尾部当前曲',
         platform: PlatformType.qq,
         artists: const [],
         duration: expectedDuration,
       ) {
    settings = SourceSettings(VideoPreferences(_MemoryBox()))
      ..value = SourceCollection(
        autoSwitch: autoSwitch,
        sourceFirst: true,
        entries: [
          for (final name in ['A', 'B', 'C'])
            SourceEntry(
              name,
              LxSourceConfig(
                name: '公开尾部$name',
                version: '1',
                origin: Uri.https('fixture.example', '/$name.js'),
                script: 'public-tail-fixture',
                sha256: name,
                enabled: true,
                sources: const {
                  'tx': ['128k'],
                },
              ),
            ),
        ],
      );
    MediaKitWindowsAudioController createController() => _InspectableController(
      tap: tap,
      backendFactory: () {
        final backend = _Backend(durationsByUrl);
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
      balancedPlanner: BalancedSourcePlanner(rotateColdSources: true),
      smartBalancedEnabled: () => true,
      preservePlaybackOnSettingsChange: true,
      quickSourceRecovery: true,
      quickResolveTimeout: const Duration(seconds: 5),
      quickLoadTimeout: const Duration(seconds: 5),
      quickBudget: const Duration(seconds: 15),
      resolve: (requestedSong, candidate, token) {
        final request = _Request(requestedSong, candidate, token);
        requests.add(request);
        durationsByUrl[request.url] = requestedSong == song
            ? mediaDuration
            : requestedSong.duration;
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
  final Duration mediaDuration;
  final int automaticResults;
  final bool includeNext;
  final nextSong = const Song(
    id: 'public-tail-next',
    name: '公开人工尾部下一首',
    platform: PlatformType.qq,
    artists: [],
    duration: _duration82,
  );
  final requests = <_Request>[];
  final tap = _StateTap();
  final backends = <_Backend>[];
  final durationsByUrl = <String, Duration>{};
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

  void observe(Future<void> Function() operation) =>
      actions.add(_Action(operation));

  void expectSeekPending() {
    expect(requests, hasLength(1), reason: 'seek回执前不得恢复或跳到下一首');
    expect(player.state.currentSong, song);
    expect(player.state.currentIndex, 0);
  }

  Future<void> startReady() async {
    observe(() => player.playPlaylist([song, if (includeNext) nextSong]));
    await settleActions();
    await waitForActive(0);
    expect(requests, hasLength(1));
    expect(player.state.currentSong, song);
    expect(player.state.currentIndex, 0);
    expect(playedUrls, [requests.first.url]);
  }

  Future<void> progressTo(Duration position) async {
    backend.tick(position - const Duration(seconds: 1));
    await settle();
    backend.tick(position);
    await settle();
    expect(player.state.position, position);
    expect(player.state.isPlaying, isTrue);
  }

  Future<void> acceptDuration(Duration duration) async {
    backend
      ..changeDuration(Duration.zero)
      ..changeDuration(duration);
    await settle();
    expect(player.state.duration, duration);
    expect(backend.duration, duration);
  }

  Future<void> expectRecovery({
    required Duration position,
    required CancelToken previous,
  }) async {
    await waitFor(() => requests.length >= 2, reason: '早EOF应产生下一候选恢复请求');
    expect(requests, hasLength(2));
    expect(requests[1].song, song, reason: '早EOF应换来源，不能误跳队列下一首');
    expect(requests[1].candidate.key, isNot(requests.first.candidate.key));
    expect(previous.isCancelled, isTrue);
    expect(details, contains('音频提前结束'));
    expect(restarts, isEmpty);
    requests[1].succeed();
    await waitForActive(1);
    await settleActions();
    expect(player.state.currentSong, song);
    expect(player.state.currentIndex, 0);
    expect(player.state.position, position);
    expect(seekTargets, contains(position));
    expect(player.state.error, isNull);
    expect(player.state.isPlaying, isTrue);
  }

  Future<void> expectNextSong() async {
    await waitForActive(1);
    expect(requests, hasLength(2));
    expect(requests[1].song, nextSong);
    expect(player.state.currentSong, nextSong);
    expect(player.state.currentIndex, 1);
    expect(player.state.position, Duration.zero);
    expect(player.state.error, isNull);
    expect(details, isNot(contains('音频提前结束')));
    expect(restarts, isEmpty);
  }

  Future<void> settle() async {
    for (var turn = 0; turn < 8; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> waitFor(
    bool Function() ready, {
    String reason = '公开人工尾部门条件未在有界等待内成立',
  }) async {
    final watch = Stopwatch()..start();
    while (!ready() && watch.elapsed < const Duration(seconds: 1)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ready(), isTrue, reason: reason);
    await settle();
  }

  Future<void> waitForActive(int index) => waitFor(
    () =>
        requests.length > index &&
        view.sourceName == requests[index].candidate.name &&
        !view.busy &&
        playedUrls.lastOrNull == requests[index].url &&
        backend.currentUrl == requests[index].url &&
        player.state.isPlaying &&
        !player.state.isTransitioning &&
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
      for (final backend in backends) {
        for (final gate in [
          ...backend.pendingSeekGates,
          if (backend.seekGate != null) backend.seekGate!,
        ]) {
          if (!gate.isCompleted) gate.complete();
        }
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
      }
    }
    expect(actions.map((action) => action.error).whereType<Object>(), isEmpty);
    expect(tap.unhandled, isEmpty);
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
  _Backend(this.durationsByUrl);
  final Map<String, Duration> durationsByUrl;
  final positions = StreamController<Duration>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final playingEvents = StreamController<bool>.broadcast();
  final bufferingEvents = StreamController<bool>.broadcast();
  final completedEvents = StreamController<bool>.broadcast();
  final errors = StreamController<Object>.broadcast();
  final playedUrls = <String>[];
  final restarts = <String>[];
  final seekTargets = <Duration>[];
  Completer<void>? seekGate;
  final pendingSeekGates = <Completer<void>>[];
  void Function(Duration)? onSeek;
  String currentUrl = '';
  Duration point = Duration.zero;
  Duration mediaDuration = Duration.zero;
  bool active = false;
  bool ended = false;
  bool failNextSeek = false;
  Object? seekFailure;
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

  void changeDuration(Duration duration) {
    mediaDuration = duration;
    durations.add(duration);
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
    completedEvents.add(false);
    changeDuration(Duration.zero);
    changeDuration(durationsByUrl[url]!);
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
    final gate = seekGate;
    if (gate != null) pendingSeekGates.add(gate);
    onSeek?.call(position);
    await gate?.future;
    final error = seekFailure;
    seekFailure = null;
    if (error != null) throw error;
    if (failNextSeek) {
      failNextSeek = false;
      throw StateError('公开人工seek失败');
    }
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
  }
}
