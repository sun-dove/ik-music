import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/data/android_impulse_audio.dart';
import 'package:mconnect/features/player/data/impulse_audio_capability.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('ik.music/impulse');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('安卓未接入插件时明确不支持', () async {
    expect(await AndroidImpulseAudio().supportsImpulseAudio(), isFalse);
    expect(await AndroidImpulseAudio().supportsImpulsePresets(), isFalse);
    expect(await AndroidImpulseAudio().supportsImpulseImports(), isFalse);
  });

  test('安卓独立通道传递开关和代次，并读回原生处理状态', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'supports':
          return true;
        case 'read':
          return {
            'requestId': 42,
            'processedFrames': 4096,
            'enabled': true,
            'sampleRate': 48000,
            'delayMicroseconds': 124896,
            'transitioning': true,
          };
        default:
          return null;
      }
    });
    final adapter = AndroidImpulseAudio();
    expect(await adapter.supportsImpulseAudio(), isTrue);
    await adapter.applyImpulseAudio(const ImpulseSettings(enabled: true), 42);
    expect(calls.last.arguments, {'enabled': true, 'requestId': 42});
    final report = await adapter.readImpulseAudio();
    expect(report.requestId, 42);
    expect(report.processedFrames, 4096);
    expect(report.enabled, isTrue);
    expect(report.sampleRate, 48000);
    expect(report.delayMicroseconds, 124896);
    expect(report.transitioning, isTrue);
    expect(report.error, isNull);
    expect(report.presetId, 0);
  });

  test('安卓不完整报告缺省关闭并保留错误', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'error': 'format_unsupported'},
    );
    final report = await AndroidImpulseAudio().readImpulseAudio();
    expect(report.requestId, -1);
    expect(report.processedFrames, 0);
    expect(report.enabled, isFalse);
    expect(report.delayMicroseconds, 0);
    expect(report.error, 'format_unsupported');
    expect(report.presetId, 0);
  });

  test('安卓预设能力、选中ID和实际处理ID完整透传', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'supportsPresets') return true;
      if (call.method == 'read') {
        return {
          'requestId': 52,
          'processedFrames': 4096,
          'enabled': true,
          'presetId': 5895,
        };
      }
      return null;
    });
    final adapter = AndroidImpulseAudio();
    expect(await adapter.supportsImpulsePresets(), isTrue);
    await adapter.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: 5895),
      52,
    );
    expect(calls.last.arguments, {
      'enabled': true,
      'presetId': 5895,
      'requestId': 52,
    });
    expect((await adapter.readImpulseAudio()).presetId, 5895);
  });

  test('Android音频服务包装透传独立能力', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'supports') return true;
      if (call.method == 'supportsPresets') return true;
      if (call.method == 'read') return {'requestId': 7, 'processedFrames': 16};
      return null;
    });
    final controller = AudioServicePlayerController.instance;
    expect(await controller.supportsImpulseAudio(), isTrue);
    expect(await controller.supportsImpulsePresets(), isTrue);
    await controller.applyImpulseAudio(const ImpulseSettings(enabled: true), 7);
    expect((await controller.readImpulseAudio()).requestId, 7);
    expect(calls.map((call) => call.method), [
      'supports',
      'supportsPresets',
      'apply',
      'read',
    ]);
  });

  test('安卓音频服务透传导入与删除，文件错误给出中文原因', () async {
    var code = 0;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'supportsImports') return true;
      if (call.method == 'importFile') return code;
      return null;
    });
    final service = AudioServicePlayerController.instance;
    expect(await service.supportsImpulseImports(), isTrue);
    await service.importImpulseFile(-1, '/应用/音效.irs');
    expect(calls.last.arguments, {'presetId': -1, 'path': '/应用/音效.irs'});
    await service.removeImportedImpulse(-1);
    expect(calls.last.method, 'removeImported');
    expect(calls.last.arguments, {'presetId': -1});
    code = 4;
    await expectLater(
      service.importImpulseFile(-2, '/too-long.irs'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          '说明',
          contains('10 秒'),
        ),
      ),
    );
  });
}
