import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/data/impulse_audio_capability.dart';
import 'package:mconnect/features/player/data/spatial_audio_capability.dart';
import 'package:mconnect/video_app/ios/ios_effects_bridge.dart';

class _Player {
  String get lukMusicPlayerId => 'ios-test-player';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ik.music/ios.effects');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('每次调用带 ownerId/playerId，支持探测成功后释放同一 owner', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'register' || call.method == 'supports') return true;
      return null;
    });
    final bridge = IosEffectsBridge(_Player(), enabled: true, channel: channel);

    expect(await bridge.supportsIosEqualizer(), isTrue);
    await bridge.applySpatialAudio(
      const SpatialSettings(enabled: true, strength: 0.5),
      42,
    );
    await bridge.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: 35),
      43,
    );
    await bridge.dispose();

    expect(calls.map((call) => call.method), [
      'register',
      'supports',
      'spatial.apply',
      'impulse.apply',
      'release',
    ]);
    final owner = (calls.first.arguments as Map)['ownerId'];
    for (final call in calls) {
      final arguments = call.arguments as Map;
      expect(arguments['ownerId'], owner);
      expect(arguments['playerId'], 'ios-test-player');
    }
    expect((calls[2].arguments as Map)['requestId'], 42);
    expect((calls[3].arguments as Map)['requestId'], 43);
  });

  test('未注入 just_audio getter 时明确不支持且不调用通道', () async {
    var callCount = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      callCount++;
      return true;
    });
    final bridge = IosEffectsBridge(Object(), enabled: true, channel: channel);

    expect(await bridge.supportsIosEqualizer(), isFalse);
    expect(callCount, 0);
    await bridge.dispose();
  });

  test('缺少插件时关闭音效保持原声，验证入口才报告不支持', () async {
    final bridge = IosEffectsBridge(_Player(), enabled: true, channel: channel);

    expect(await bridge.supportsIosEqualizer(), isFalse);
    await bridge.applyEqualizer(
      enabled: false,
      bandGains: const [0, 0, 0, 0, 0],
    );
    expect(
      () => bridge.applyEqualizer(
        enabled: true,
        bandGains: const [2, 1, 0, -1, -2],
        verify: true,
      ),
      throwsA(isA<UnsupportedError>()),
    );
    await bridge.dispose();
  });

  test('旧 request 的处理帧或当前请求零PCM均不能误报生效', () async {
    var readCount = 0;
    var requestId = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'register' || call.method == 'supports') return true;
      if (call.method == 'equalizer.apply') {
        requestId = (call.arguments as Map)['requestId'] as int;
        return null;
      }
      if (call.method == 'equalizer.read') {
        readCount++;
        return {
          'requestId': readCount.isOdd ? requestId - 1 : requestId,
          'processedFrames': readCount.isOdd ? 512 : 0,
          'needsPCM': true,
        };
      }
      return null;
    });
    final bridge = IosEffectsBridge(
      _Player(),
      enabled: true,
      channel: channel,
      verificationTimeout: const Duration(milliseconds: 20),
      pollInterval: const Duration(milliseconds: 1),
    );
    await expectLater(
      bridge.applyEqualizer(
        enabled: true,
        bandGains: const [2, 1, 0, -1, -2],
        verify: true,
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(readCount, greaterThan(0));
    await bridge.dispose();
  });

  for (final needsPCM in [false, true]) {
    test(needsPCM ? '当前请求有实际PCM才报告生效' : '控制面确认旁路无需等待PCM', () async {
      var requestId = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'register' || call.method == 'supports') return true;
        if (call.method == 'equalizer.apply') {
          requestId = (call.arguments as Map)['requestId'] as int;
        }
        if (call.method == 'equalizer.read') {
          return {
            'requestId': requestId,
            'processedFrames': needsPCM ? 512 : 0,
            'needsPCM': needsPCM,
          };
        }
        return null;
      });
      final bridge = IosEffectsBridge(_Player(), enabled: true);
      await bridge.applyEqualizer(
        enabled: needsPCM,
        bandGains: needsPCM ? const [2, 1, 0, -1, -2] : const [0, 0, 0, 0, 0],
        verify: true,
      );
      await bridge.dispose();
    });
  }

  test('支持探测失败不阻断原声起播，已注册owner仍可释放', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'register') return true;
      if (call.method == 'supports') {
        throw PlatformException(code: 'ios_effects', message: '准备失败');
      }
      return null;
    });
    final bridge = IosEffectsBridge(_Player(), enabled: true);
    await bridge.preparePlayback();
    await bridge.dispose();
    expect(calls, ['register', 'supports', 'release']);
  });
}
