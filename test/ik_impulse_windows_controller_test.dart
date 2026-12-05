import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/features/player/data/impulse_audio_capability.dart';
import 'package:mconnect/features/player/data/media_kit_windows_audio_controller.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/data/spatial_audio_capability.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/platform/qq/qq_platform.dart';
import 'package:mconnect/video_app/multi_source/multi_source_player.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';
import 'package:mconnect/video_app/video_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实多音源播放器入口透传公开脉冲能力且首次访问前保持惰性', () async {
    var created = 0;
    final backend = _VpfBackend();
    final settings = SourceSettings(VideoPreferences(_Box()));
    final player = MultiSourceVideoPlayerNotifier(
      settings: settings,
      router: PreparedSourceRouter(
        platformResolver: (_) => QqPlatform(),
        fixedQuality: (_) => AudioLevel.low,
      ),
      resolve: (_, candidate, _) async =>
          ResolvedSource(candidate, Uri.https('example.test', '/track')),
      audioControllerFactory: () {
        created++;
        return MediaKitWindowsAudioController(backendFactory: () => backend);
      },
      notificationController: const NoopPlaybackNotificationController(),
      keepAliveController: const NoopPlaybackKeepAliveController(),
    );
    addTearDown(player.dispose);
    addTearDown(settings.dispose);
    expect(created, 0);
    final capability = player.impulseAudioCapability!;
    expect(created, 1);
    expect(await capability.supportsImpulseAudio(), isTrue);
    expect(capability, isA<ImpulsePresetCapable>());
    expect(
      await (capability as ImpulsePresetCapable).supportsImpulsePresets(),
      isTrue,
    );
    await capability.applyImpulseAudio(
      const ImpulseSettings(enabled: true),
      42,
    );
    expect(backend.filters.single, contains('request=42'));
    expect(await capability.readImpulseAudio(), same(backend.report));
    expect(capability, isA<ImpulseImportCapable>());
    final imports = capability as ImpulseImportCapable;
    expect(await imports.supportsImpulseImports(), isTrue);
    await imports.importImpulseFile(-1, 'C:/音效/试听.irs');
    expect(backend.imports.single, (-1, 'C:/音效/试听.irs'));
    await capability.applyImpulseAudio(const ImpulseSettings(presetId: -1), 43);
    await capability.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: -1),
      44,
    );
    expect(backend.updates.last, contains('preset=-1'));
    await imports.removeImportedImpulse(-1);
    expect(backend.removedImports.single, -1);
    expect(capability, isA<VpfImportCapable>());
    final vpf = capability as VpfImportCapable;
    expect(await vpf.supportsVpfImports(), isTrue);
    await vpf.importVpfFile(-2, 'C:/音效/耳机.vpf', impulsePath: 'C:/音效/耳机.irs');
    expect(backend.vpfImports.single, (-2, 'C:/音效/耳机.vpf', 'C:/音效/耳机.irs'));
    await vpf.removeImportedVpf(-2);
    expect(backend.removedVpf.single, -2);
    expect(capability, isA<KugouBuiltinEffectCapable>());
    await (capability as KugouBuiltinEffectCapable).importKugouBuiltin(-3, 1);
    expect(backend.builtinImports.single, (-3, 1));
  });

  test('从未开启公开脉冲时关闭不初始化Windows播放器', () async {
    var created = 0;
    final controller = MediaKitWindowsAudioController(
      backendFactory: () {
        created++;
        return _Backend();
      },
    );
    addTearDown(controller.dispose);
    await controller.applyImpulseAudio(const ImpulseSettings(), 1);
    await controller.supportsImpulsePresets();
    expect(created, 0);
  });

  test('Windows导入失败不给负ID授权，注销登记后拒绝重开', () async {
    final backend = _Backend()..failImport = true;
    final controller = _controller(backend);
    await controller.supportsImpulseAudio();
    await expectLater(
      controller.importImpulseFile(-4, 'broken.irs'),
      throwsFormatException,
    );
    await expectLater(
      controller.applyImpulseAudio(
        const ImpulseSettings(enabled: true, presetId: -4),
        1,
      ),
      throwsArgumentError,
    );
    expect(backend.filters, isEmpty);
    backend.failImport = false;
    await controller.importImpulseFile(-4, 'valid.irs');
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: -4),
      2,
    );
    expect(backend.filters.single, contains('preset=-4'));
    await controller.removeImportedImpulse(-4);
    await expectLater(
      controller.applyImpulseAudio(
        const ImpulseSettings(enabled: true, presetId: -4),
        3,
      ),
      throwsArgumentError,
    );
  });

  test('新预设图和运行时命令保留ID，seek变速切歌仍恢复相同图', () async {
    final backend = _Backend();
    final controller = _controller(backend);
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: 35),
      100,
    );
    expect(backend.filters.last, contains('request=100:preset=35'));
    await controller.applyImpulseAudio(
      const ImpulseSettings(presetId: 35),
      101,
    );
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: 5895),
      102,
    );
    expect(backend.updates.last, contains('request=102:preset=5895'));
    await controller.seek(const Duration(seconds: 10));
    await controller.setPlaybackSpeed(1.1);
    await controller.setUrl('https://example.test/next.mp3');
    expect(
      backend.filters
          .skip(1)
          .every((filter) => filter.contains('request=102:preset=5895')),
      isTrue,
    );
    backend.report = const ImpulseProcessingReport(
      requestId: 102,
      processedFrames: 1024,
      enabled: true,
      presetId: 5895,
    );
    expect((await controller.readImpulseAudio()).presetId, 5895);
  });

  test('旧Windows后端仍支持Clear并明确拒绝新预设，未知ID不创建图', () async {
    final backend = _Backend()..presetsSupported = false;
    final controller = _controller(backend);
    await controller.applyImpulseAudio(const ImpulseSettings(enabled: true), 1);
    expect(await controller.supportsImpulsePresets(), isFalse);
    await expectLater(
      controller.applyImpulseAudio(
        const ImpulseSettings(enabled: true, presetId: 35),
        2,
      ),
      throwsUnsupportedError,
    );
    await expectLater(
      controller.applyImpulseAudio(
        const ImpulseSettings(enabled: true, presetId: 999),
        3,
      ),
      throwsArgumentError,
    );
    expect(backend.filters, hasLength(1));
    expect(backend.updates, isEmpty);
  });

  test('非零预设停止后无音频图仍能确认关闭，真实处理中及错误不回填', () async {
    final backend = _Backend();
    final controller = _controller(backend);
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: 35),
      1,
    );
    await controller.stop();
    await controller.applyImpulseAudio(const ImpulseSettings(presetId: 35), 2);
    backend.report = const ImpulseProcessingReport(
      requestId: 2,
      processedFrames: 0,
    );
    final stopped = await controller.readImpulseAudio();
    expect(stopped.requestId, 2);
    expect(stopped.presetId, 35);
    expect(stopped.enabled, isFalse);
    expect(stopped.transitioning, isFalse);
    expect(stopped.delayMicroseconds, 0);
    for (final report in [
      const ImpulseProcessingReport(
        requestId: 2,
        processedFrames: 0,
        enabled: true,
      ),
      const ImpulseProcessingReport(
        requestId: 2,
        processedFrames: 0,
        transitioning: true,
      ),
      const ImpulseProcessingReport(
        requestId: 2,
        processedFrames: 0,
        error: 'native_failed',
      ),
      const ImpulseProcessingReport(
        requestId: 2,
        processedFrames: 0,
        sampleRate: 48000,
      ),
    ]) {
      backend.report = report;
      expect(await controller.readImpulseAudio(), same(report));
    }
  });

  test('EQ、耳机3D和公开脉冲组合保留三者，关闭时保留旁路节点', () async {
    final backend = _Backend();
    final controller = _controller(backend);
    await controller.applyEqualizerVerified(
      enabled: true,
      bandGains: [1, 2, 3, 4, 5],
    );
    await controller.applySpatialAudio(
      const SpatialSettings(enabled: true),
      11,
    );
    final previous = backend.filters.last;
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true),
      22,
    );
    expect(
      backend.filters.last,
      '$previous,@ikimpulse:lavfi=[ikimpulse=enabled=1:request=22]',
    );
    await controller.applyEqualizer(enabled: false, bandGains: []);
    expect(backend.filters.last, contains('ikhrtf=enabled=1:'));
    expect(backend.filters.last, contains('ikimpulse=enabled=1:request=22'));
    expect(backend.filters.last, isNot(contains('equalizer=')));
    await controller.applyImpulseAudio(const ImpulseSettings(), 23);
    expect(backend.updates.single, contains('ikimpulse=enabled=0:request=23'));
    await controller.applySpatialAudio(const SpatialSettings(), 12);
    expect(backend.filters.last, contains('ikhrtf=enabled=0:'));
    expect(backend.filters.last, contains('ikimpulse=enabled=0:request=23'));
  });

  test('普通开关只发送运行时命令，跨seek/切歌/变速重放保存图', () async {
    final backend = _Backend();
    final controller = _controller(backend);
    await controller.applyImpulseAudio(const ImpulseSettings(enabled: true), 1);
    await controller.applyImpulseAudio(const ImpulseSettings(), 2);
    expect(backend.filters, hasLength(1));
    expect(backend.updates, hasLength(1));
    await controller.seek(const Duration(seconds: 10));
    await controller.setPlaybackSpeed(1.5);
    await controller.setUrl('https://example.test/new.mp3');
    expect(backend.filters, hasLength(4));
    for (final filter in backend.filters.skip(1)) {
      expect(filter, contains('ikimpulse=enabled=0:request=2'));
    }
    expect(
      backend.events,
      containsAllInOrder([
        'filter',
        'seek',
        'filter',
        'speed',
        'filter',
        'open',
      ]),
    );
  });

  test('公开脉冲挂载失败恢复原EQ及HRTF链', () async {
    final backend = _Backend();
    final controller = _controller(backend);
    await controller.applyEqualizerVerified(
      enabled: true,
      bandGains: [2, 0, 0, 0, 0],
    );
    await controller.applySpatialAudio(const SpatialSettings(enabled: true), 9);
    final original = backend.filters.last;
    backend.failVerified = true;
    await expectLater(
      controller.applyImpulseAudio(const ImpulseSettings(enabled: true), 10),
      throwsStateError,
    );
    expect(backend.filters.last, original);
  });

  test('旁路命令失败回退到先前链，原生状态字段透传', () async {
    final backend = _Backend();
    final controller = _controller(backend);
    await controller.applyImpulseAudio(const ImpulseSettings(enabled: true), 3);
    backend.failCommand = true;
    await expectLater(
      controller.applyImpulseAudio(const ImpulseSettings(), 4),
      throwsStateError,
    );
    expect(backend.filters.last, contains('ikimpulse=enabled=1:request=3'));
    backend.report = const ImpulseProcessingReport(
      requestId: 3,
      processedFrames: 200,
      enabled: true,
      sampleRate: 48000,
      delayMicroseconds: 124896,
    );
    expect(await controller.readImpulseAudio(), same(backend.report));
  });

  test('Windows VPF附加能力独立探测，登记后使用原切换链，注销后拒绝开启', () async {
    final backend = _VpfBackend();
    final controller = _controller(backend);
    await controller.supportsImpulseAudio();
    expect(await controller.supportsVpfImports(), isTrue);
    backend.failImport = true;
    await expectLater(
      controller.importVpfFile(-9, '失败.vpf'),
      throwsFormatException,
    );
    await expectLater(
      controller.applyImpulseAudio(
        const ImpulseSettings(enabled: true, presetId: -9),
        1,
      ),
      throwsArgumentError,
    );
    backend.failImport = false;
    await controller.importVpfFile(-9, '耳机.vpf', impulsePath: '耳机.irs');
    expect(backend.vpfImports.single, (-9, '耳机.vpf', '耳机.irs'));
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: -9),
      2,
    );
    expect(backend.filters.last, contains('preset=-9'));
    await controller.removeImportedVpf(-9);
    expect(backend.removedVpf, [-9]);
    await expectLater(
      controller.applyImpulseAudio(
        const ImpulseSettings(enabled: true, presetId: -9),
        3,
      ),
      throwsArgumentError,
    );
    await controller.importKugouBuiltin(-10, 1);
    expect(backend.builtinImports.single, (-10, 1));
    await controller.applyImpulseAudio(
      const ImpulseSettings(enabled: true, presetId: -10),
      4,
    );
    expect(backend.updates.last, contains('preset=-10'));
    await controller.removeImportedVpf(-10);
    expect(backend.removedVpf, [-9, -10]);
  });
}

class _Box extends Fake implements Box {
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => defaultValue;
}

MediaKitWindowsAudioController _controller(_Backend backend) {
  final controller = MediaKitWindowsAudioController(
    backendFactory: () => backend,
  );
  addTearDown(controller.dispose);
  return controller;
}

class _Backend
    implements
        MediaKitWindowsBackend,
        VerifiedAudioFilterBackend,
        SpatialFilterBackend,
        ImpulseFilterBackend,
        ImpulsePresetFilterBackend,
        ImpulseImportCapable,
        ImpulseFilterCommandBackend {
  final imports = <(int, String)>[];
  final removedImports = <int>[];
  bool failImport = false;
  @override
  Future<bool> supportsImpulseImports() async => true;
  @override
  Future<void> importImpulseFile(int id, String path) async {
    if (failImport) throw const FormatException('音效文件损坏');
    imports.add((id, path));
  }

  @override
  Future<void> removeImportedImpulse(int id) async => removedImports.add(id);
  final filters = <String>[];
  final updates = <String>[];
  final events = <String>[];
  bool failVerified = false;
  bool failCommand = false;
  bool presetsSupported = true;
  ImpulseProcessingReport report = const ImpulseProcessingReport(
    requestId: -1,
    processedFrames: 0,
  );
  @override
  bool get supportsImpulseFilter => true;
  @override
  bool get supportsImpulsePresetFilter => presetsSupported;
  @override
  bool get supportsSpatialFilter => true;
  @override
  bool get playing => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => Duration.zero;
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration> get durationStream => const Stream.empty();
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<bool> get bufferingStream => const Stream.empty();
  @override
  Stream<bool> get completedStream => const Stream.empty();
  @override
  Stream<Object> get errorStream => const Stream.empty();
  @override
  Future<void> setAudioFilter(String filter) async {
    filters.add(filter);
    events.add('filter');
  }

  @override
  Future<void> setAudioFilterVerified(String filter) async {
    if (failVerified) throw StateError('graph_rejected');
    await setAudioFilter(filter);
  }

  @override
  Future<void> updateImpulseFilter(
    ImpulseSettings settings,
    int requestId,
    String filter,
  ) async {
    if (failCommand) throw StateError('command_rejected');
    updates.add(filter);
  }

  @override
  Future<ImpulseProcessingReport> readImpulseFilter() async => report;
  @override
  Future<SpatialProcessingReport> readSpatialFilter() async =>
      const SpatialProcessingReport(requestId: 0, processedFrames: 0);
  @override
  Future<void> open(String url) async => events.add('open');
  @override
  Future<void> seek(Duration position) async => events.add('seek');
  @override
  Future<void> setSpeed(double speed) async => events.add('speed');
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> dispose() async {}
}

class _VpfBackend extends _Backend
    implements VpfImportCapable, KugouBuiltinEffectCapable {
  final vpfImports = <(int, String, String?)>[];
  final removedVpf = <int>[];
  final builtinImports = <(int, int)>[];

  @override
  Future<bool> supportsVpfImports() async => true;

  @override
  Future<void> importVpfFile(
    int presetId,
    String path, {
    String? impulsePath,
  }) async {
    if (failImport) throw VpfImportException(2);
    vpfImports.add((presetId, path, impulsePath));
  }

  @override
  Future<void> removeImportedVpf(int presetId) async =>
      removedVpf.add(presetId);

  @override
  Future<void> importKugouBuiltin(int presetId, int effectType) async {
    builtinImports.add((presetId, effectType));
  }
}
