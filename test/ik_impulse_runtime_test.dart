import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_impulse_runtime.dart';

void main() {
  test('公开脉冲缺省关闭且不触碰播放器或存储', () async {
    var lookups = 0;
    var writes = 0;
    final runtime = IkImpulseCoordinator(
      capability: () {
        lookups++;
        return _Impulse();
      },
      initial: const ImpulseSettings(),
      save: (_) async => writes++,
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.initialize();
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.off);
    expect(runtime.state.canEnable, isTrue);
    expect(lookups, 0);
    expect(writes, 0);
    expect(ImpulseSettings.fromMap(null).enabled, isFalse);
    expect(ImpulseSettings.fromMap({'enabled': 'true'}).enabled, isFalse);
  });

  test('没有原生能力不保存开启，仍可关闭', () async {
    final writes = <ImpulseSettings>[];
    final runtime = _runtime(null, writes: writes);
    await runtime.setEnabled(true);
    expect(runtime.state.status, IkImpulseStatus.unsupported);
    expect(runtime.state.effective.enabled, isFalse);
    expect(writes, isEmpty);
    await runtime.setEnabled(false);
    expect(runtime.state.status, IkImpulseStatus.off);
    expect(writes.single.enabled, isFalse);
  });

  test('配置完成后才存储，当前请求真实帧才生效', () async {
    final backend = _Impulse()..applyGate = Completer<void>();
    final writes = <ImpulseSettings>[];
    final runtime = _runtime(backend, writes: writes);
    final applying = runtime.setEnabled(true);
    await pumpEventQueue();
    expect(writes, isEmpty);
    expect(runtime.state.status, IkImpulseStatus.applying);
    backend.applyGate!.complete();
    await applying;
    expect(writes.single.enabled, isTrue);
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    backend.frames = 1024;
    backend.reportRequest = backend.request - 1;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.effectiveDelay, Duration.zero);
    backend.reportRequest = null;
    backend.reportEnabled = false;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    backend.reportEnabled = true;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
    expect(runtime.state.effectiveDelay, const Duration(microseconds: 124896));
  });

  test('150毫秒切换确认前保持原补偿，稳定关闭再清零', () async {
    final backend = _Impulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    backend.frames = 1000;
    await runtime.refresh();
    await runtime.setEnabled(false);
    backend.transitioning = true;
    backend.reportEnabled = true;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.transitioning, isTrue);
    expect(runtime.state.effectiveDelay, const Duration(microseconds: 124896));
    backend.transitioning = false;
    backend.reportEnabled = false;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.off);
    expect(runtime.state.effectiveDelay, Duration.zero);
  });

  test('开启预热时尚未有效的音效不提前补偿歌词', () async {
    final backend = _Impulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    backend.frames = 2000;
    backend.transitioning = true;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.effectiveDelay, Duration.zero);
    backend.transitioning = false;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
  });

  test('已保存的开启恢复一次，重建后重新等真实处理', () async {
    var backend = _Impulse();
    var writes = 0;
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(enabled: true),
      save: (_) async => writes++,
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.initialize();
    await runtime.initialize();
    expect(backend.applied, [true]);
    expect(writes, 0);
    backend.frames = 1000;
    await runtime.refresh();
    backend = _Impulse();
    await runtime.refresh();
    expect(backend.applied, [true]);
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.effectiveDelay, Duration.zero);
    expect(writes, 0);
  });

  test('快速开关合并为最后意图，已发请求结束后仍关闭', () async {
    final backend = _Impulse()..applyGate = Completer<void>();
    final writes = <ImpulseSettings>[];
    final runtime = _runtime(backend, writes: writes);
    final enabling = runtime.setEnabled(true);
    await pumpEventQueue();
    final disabling = runtime.setEnabled(false);
    backend.applyGate!.complete();
    await Future.wait([enabling, disabling]);
    await runtime.refresh();
    expect(backend.applied, [true, false]);
    expect(writes.map((value) => value.enabled), [false]);
    expect(runtime.state.status, IkImpulseStatus.off);
  });

  test('关闭后迟到的旧开启反馈不恢复补偿', () async {
    final backend = _Impulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    backend.frames = 1024;
    backend.readGate = Completer<ImpulseProcessingReport>();
    final oldRequest = backend.request;
    final refreshing = runtime.refresh();
    await pumpEventQueue();
    await runtime.setEnabled(false);
    backend.readGate!.complete(
      ImpulseProcessingReport(
        requestId: oldRequest,
        processedFrames: 1024,
        enabled: true,
        delayMicroseconds: 124896,
      ),
    );
    await refreshing;
    backend.readGate = null;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.off);
    expect(runtime.state.effectiveDelay, Duration.zero);
  });

  test('处理错误先请求旁路，真实反馈关闭后显示已关闭', () async {
    final backend = _Impulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    backend.frames = 1024;
    await runtime.refresh();
    backend.error = 'native_prepare_failed';
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('正在关闭'));
    expect(runtime.state.effectiveDelay, Duration.zero);
    expect(backend.applied.last, isFalse);
    backend.error = null;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('已关闭'));
    await runtime.retry();
    expect(backend.applied.last, isTrue);
    expect(runtime.state.status, IkImpulseStatus.waiting);
  });

  test('存储失败也请求旁路，关闭失败保留明确原因', () async {
    final backend = _Impulse();
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(),
      save: (_) async => throw StateError('storage_full'),
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.setEnabled(true);
    expect(backend.applied, [true, false]);
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('storage_full'));
    backend.failApply = true;
    await runtime.retry();
    expect(runtime.state.message, contains('关闭失败'));
    expect(runtime.state.effectiveDelay, Duration.zero);
  });

  test('相同后端切歌重建清空帧后回到等待', () async {
    final backend = _Impulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    backend.frames = 1000;
    await runtime.refresh();
    backend.frames = 0;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.effectiveDelay, Duration.zero);
    backend.frames = 256;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
  });

  test('初始化排队之前的新关闭意图覆盖旧保存开启', () async {
    final backend = _Impulse();
    final runtime = _runtime(
      backend,
      initial: const ImpulseSettings(enabled: true),
    );
    await runtime.setEnabled(false);
    await runtime.initialize();
    expect(backend.applied, isEmpty);
    expect(runtime.state.status, IkImpulseStatus.off);
  });

  test('旧配置仍为Clear，未知存储ID归零且所有预设可往返', () {
    expect(impulsePresets.map((preset) => preset.id), [
      0,
      35,
      109,
      211,
      255,
      4371,
      5895,
      6347,
      5741,
    ]);
    expect(ImpulseSettings.fromMap({'enabled': true}).presetId, 0);
    expect(ImpulseSettings.fromMap({'presetId': -1}).presetId, 0);
    expect(ImpulseSettings.fromMap({'presetId': '35'}).presetId, 0);
    for (final preset in impulsePresets) {
      final settings = ImpulseSettings(enabled: true, presetId: preset.id);
      expect(ImpulseSettings.fromMap(settings.toMap()).presetId, preset.id);
      expect(impulsePresetById(preset.id), same(preset));
      expect(preset.author, isNotEmpty);
    }
  });

  test('目录按界面请求发现且同时查询合并，不触碰配置或启用音效', () async {
    final backend = _PresetImpulse()..supportGate = Completer<bool>();
    var lookups = 0;
    final writes = <ImpulseSettings>[];
    final runtime = IkImpulseCoordinator(
      capability: () {
        lookups++;
        return backend;
      },
      initial: const ImpulseSettings(),
      save: (settings) async => writes.add(settings),
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.initialize();
    expect(lookups, 0);
    final first = runtime.checkPresetSupport();
    final second = runtime.checkPresetSupport();
    backend.supportGate!.complete(true);
    await Future.wait([first, second]);
    expect(lookups, 1);
    expect(backend.supportChecks, 1);
    expect(runtime.state.presetsSupported, isTrue);
    expect(runtime.state.status, IkImpulseStatus.off);
    expect(backend.applied, isEmpty);
    expect(writes, isEmpty);
  });

  test('暂停切换先关闭旧核并结束Future，恢复处理后才加载新核和补偿', () async {
    final backend = _PresetImpulse();
    final writes = <ImpulseSettings>[];
    final runtime = _runtime(backend, writes: writes);
    await runtime.setEnabled(true);
    backend.frames = 256;
    await runtime.refresh();
    backend.transitioning = true;
    backend.reportEnabled = true;
    await runtime.selectPreset(35);
    expect(runtime.state.desired.presetId, 35);
    expect(runtime.state.desired.enabled, isTrue);
    expect(backend.settings.map((value) => value.presetId), [0, 0]);
    expect(backend.applied, [true, false]);
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.effectiveDelay, const Duration(microseconds: 124896));
    expect(writes, hasLength(1));
    backend.transitioning = false;
    backend.reportEnabled = false;
    await runtime.refresh();
    expect(backend.presetId, 35);
    expect(backend.applied, [true, false, true]);
    expect(runtime.state.effectiveDelay, Duration.zero);
    expect(writes.last.presetId, 35);
    backend.reportEnabled = true;
    backend.frames = 512;
    backend.delayMicroseconds = 12345;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
    expect(runtime.state.effective.presetId, 35);
    expect(runtime.state.message, contains('SRS 3D'));
    expect(runtime.state.effectiveDelay, const Duration(microseconds: 12345));
  });

  test('连续选择合并最终预设，关闭取消等待且再次开启保留选择', () async {
    final backend = _PresetImpulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    backend.frames = 256;
    await runtime.refresh();
    backend.transitioning = true;
    backend.reportEnabled = true;
    await runtime.selectPreset(35);
    await runtime.selectPreset(109);
    await runtime.selectPreset(211);
    expect(backend.settings.map((value) => value.presetId), [0, 0]);
    await runtime.setEnabled(false);
    backend.transitioning = false;
    backend.reportEnabled = false;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.off);
    expect(runtime.state.desired.presetId, 211);
    expect(backend.settings.every((value) => value.presetId == 0), isTrue);
    await runtime.setEnabled(true);
    await runtime.refresh();
    expect(backend.presetId, 211);
    expect(
      backend.settings.where((value) => value.presetId != 0),
      hasLength(1),
    );
  });

  test('等待切换中的后端重建按最新意图直接准备并保存最终选择', () async {
    var backend = _PresetImpulse();
    final writes = <ImpulseSettings>[];
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(),
      save: (settings) async => writes.add(settings),
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.setEnabled(true);
    backend.transitioning = true;
    await runtime.selectPreset(35);
    backend = _PresetImpulse();
    await runtime.refresh();
    expect(backend.settings.single.presetId, 35);
    expect(backend.settings.single.enabled, isTrue);
    expect(runtime.state.effectiveDelay, Duration.zero);
    expect(writes.map((value) => value.presetId), [0, 35]);
  });

  test('已成功的新预设保存失败时关闭相同核并报告错误', () async {
    final backend = _PresetImpulse();
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(),
      save: (settings) async {
        if (settings.presetId == 35) throw StateError('storage_full');
      },
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.setEnabled(true);
    await runtime.selectPreset(35);
    await runtime.refresh();
    expect(backend.settings.map((value) => value.presetId), [0, 0, 35, 35]);
    expect(backend.applied, [true, false, true, false]);
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('storage_full'));
    expect(runtime.state.effectiveDelay, Duration.zero);
    await runtime.refresh();
    expect(runtime.state.message, contains('已关闭'));
  });

  test('错误代次或错误预设不冒充生效，未知ID不会写入或发送原生', () async {
    final backend = _PresetImpulse();
    final writes = <ImpulseSettings>[];
    final runtime = _runtime(backend, writes: writes);
    await runtime.selectPreset(35);
    expect(backend.applied, isEmpty);
    await runtime.setEnabled(true);
    backend.frames = 512;
    backend.reportPresetId = 109;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(runtime.state.effectiveDelay, Duration.zero);
    backend.reportPresetId = null;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
    final saved = writes.length;
    await runtime.selectPreset(999999);
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('presetId'));
    expect(backend.settings.last.presetId, 35);
    expect(backend.settings.last.enabled, isFalse);
    expect(writes, hasLength(saved));
  });

  test('旧后端保留Clear且不把新预设显示成已生效', () async {
    final backend = _Impulse();
    final runtime = _runtime(backend);
    await runtime.checkPresetSupport();
    expect(runtime.state.presetsSupported, isFalse);
    await runtime.selectPreset(35);
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('不支持此预设'));
    expect(backend.applied, isEmpty);
    await runtime.selectPreset(0);
    await runtime.setEnabled(true);
    backend.frames = 256;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
    expect(runtime.state.effective.presetId, 0);
  });

  test('非零预设图失败报告缺省ID时仍关闭并报错，旧代错误忽略', () async {
    final backend = _PresetImpulse();
    final runtime = _runtime(backend);
    await runtime.selectPreset(35);
    await runtime.setEnabled(true);
    backend.reportPresetId = 0;
    backend.error = 'graph_rejected';
    backend.reportRequest = backend.request - 1;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.waiting);
    expect(backend.applied, [true]);
    backend.reportRequest = null;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(runtime.state.message, contains('graph_rejected'));
    expect(backend.settings.last.presetId, 35);
    expect(backend.settings.last.enabled, isFalse);
    expect(runtime.state.effectiveDelay, Duration.zero);
  });

  test('导入目录恢复负ID，缺失项关闭且旧解析保持Clear', () {
    final raw = {'enabled': true, 'presetId': -2};
    final restored = ImpulseSettings.fromLibraryMap(raw, (id) => id == -2);
    expect(restored.presetId, -2);
    expect(restored.enabled, isTrue);
    expect(ImpulseSettings.fromLibraryMap(raw, (_) => false).enabled, isFalse);
    expect(ImpulseSettings.fromMap(raw).presetId, 0);
  });

  test('导入验证串行并释放临时核，失败不改变当前播放或保存', () async {
    final backend = _ImportedImpulse();
    final runtime = _runtime(backend);
    await runtime.setEnabled(true);
    final before = backend.settings.length;
    await Future.wait([
      runtime.validateImport('first.irs'),
      runtime.validateImport('second.irs'),
    ]);
    expect(backend.importEvents, [
      'import:-2147483647:first.irs',
      'remove:-2147483647',
      'import:-2147483647:second.irs',
      'remove:-2147483647',
    ]);
    backend.failImport = true;
    await expectLater(runtime.validateImport('bad.wav'), throwsFormatException);
    expect(backend.importEvents.last, 'remove:-2147483647');
    expect(backend.settings.length, before);
    expect(runtime.state.desired.enabled, isTrue);
  });

  test('导入音效经实际登记才开启，重建后重新登记并显示导入名称', () async {
    var backend = _ImportedImpulse();
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(enabled: true, presetId: -1),
      presetLookup: _importedPreset,
      importedFilePath: (_) async => 'my-effect.irs',
      save: (_) async {},
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.initialize();
    expect(backend.importEvents.single, 'import:-1:my-effect.irs');
    expect(backend.settings.single.presetId, -1);
    backend.frames = 1024;
    await runtime.refresh();
    expect(runtime.state.message, '自选音效已生效');
    backend = _ImportedImpulse();
    await runtime.refresh();
    expect(backend.importEvents.single, 'import:-1:my-effect.irs');
    expect(backend.settings.single.presetId, -1);
  });

  test('暂停删除当前导入先关闭，待切到新核后释放已删除的登记', () async {
    final backend = _ImportedImpulse();
    var removed = false;
    final saved = <ImpulseSettings>[];
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(),
      presetLookup: (id) => removed && id < 0 ? null : _importedPreset(id),
      importedFilePath: (_) async => 'my-effect.irs',
      save: (value) async => saved.add(value),
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.selectPreset(-1);
    await runtime.setEnabled(true);
    backend.frames = 1024;
    await runtime.refresh();
    backend.transitioning = true;
    backend.reportEnabled = true;
    await runtime.prepareRemoval(-1);
    removed = true;
    expect(saved.last.enabled, isFalse);
    expect(saved.last.presetId, 0);
    expect(backend.settings.last.presetId, -1);
    expect(backend.settings.last.enabled, isFalse);
    expect(backend.importEvents, isNot(contains('remove:-1')));
    await runtime.setEnabled(true);
    backend.transitioning = false;
    backend.reportEnabled = false;
    await runtime.refresh();
    expect(backend.settings.last.presetId, 0);
    expect(backend.importEvents.last, 'remove:-1');
  });

  test('导入文件损坏时关闭并呈现失败，旧后端验证给出明确提示', () async {
    final backend = _ImportedImpulse()..failImport = true;
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(enabled: true, presetId: -1),
      presetLookup: _importedPreset,
      importedFilePath: (_) async => 'bad.wav',
      save: (_) async {},
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.initialize();
    expect(runtime.state.status, IkImpulseStatus.failed);
    expect(backend.settings.every((item) => !item.enabled), isTrue);
    expect(runtime.state.message, contains('文件损坏'));
    await expectLater(
      _runtime(_PresetImpulse()).validateImport('a.irs'),
      throwsUnsupportedError,
    );
  });

  test('VPF和IRS验证共用串行保留编号，按类型注销并保留当前状态', () async {
    final backend = _VpfImpulse();
    final runtime = _runtime(backend);
    expect(await runtime.supportsVpfImports(), isTrue);
    await Future.wait([
      runtime.validateImport('first.irs'),
      runtime.validateVpfImport('headphone.vpf', 'headphone.irs'),
      runtime.validateImport('last.irs'),
    ]);
    expect(backend.importEvents, [
      'import:-2147483647:first.irs',
      'remove:-2147483647',
      'vpf:-2147483647:headphone.vpf:headphone.irs',
      'remove-vpf:-2147483647',
      'import:-2147483647:last.irs',
      'remove:-2147483647',
    ]);
    backend.failImport = true;
    await expectLater(
      runtime.validateVpfImport('bad.vpf', null),
      throwsFormatException,
    );
    expect(backend.importEvents.last, 'remove-vpf:-2147483647');
    expect(backend.settings, isEmpty);
  });

  test('VPF恢复传入完整配套路径，重建重注册，删除关闭后释放正确类型', () async {
    var backend = _VpfImpulse();
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(enabled: true, presetId: -1),
      presetLookup: _importedPreset,
      importedFilePath: (_) async => 'profile.vpf',
      importedFormat: (_) => 'vpf',
      importedVpfImpulsePath: (_) async => 'impulse.irs',
      save: (_) async {},
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.initialize();
    expect(backend.importEvents.single, 'vpf:-1:profile.vpf:impulse.irs');
    backend.frames = 1000;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
    backend = _VpfImpulse();
    await runtime.refresh();
    expect(backend.importEvents.single, 'vpf:-1:profile.vpf:impulse.irs');
    await runtime.prepareRemoval(-1);
    expect(backend.settings.last.enabled, isFalse);
    await runtime.setEnabled(true);
    await runtime.refresh();
    expect(backend.importEvents.last, 'remove-vpf:-1');
    expect(backend.importEvents, isNot(contains('remove:-1')));
  });

  test('旧后端对VPF明确报不支持，已有IRS与内置仍可用', () async {
    final runtime = _runtime(_ImportedImpulse());
    expect(await runtime.supportsVpfImports(), isFalse);
    await expectLater(
      runtime.validateVpfImport('profile.vpf', null),
      throwsUnsupportedError,
    );
    await runtime.validateImport('old.irs');
    await runtime.setEnabled(true);
    expect(runtime.state.desired.enabled, isTrue);
  });

  test('经典3D丽音经独立类型1登记，复用原播放状态且不读取配置文件', () async {
    final backend = _VpfImpulse();
    final runtime = IkImpulseCoordinator(
      capability: () => backend,
      initial: const ImpulseSettings(enabled: true, presetId: -1),
      presetLookup: _importedPreset,
      importedFormat: (_) => 'kugou3d',
      importedFilePath: (_) async => throw StateError('不需要文件'),
      save: (_) async {},
      pollAutomatically: false,
    );
    addTearDown(runtime.dispose);
    await runtime.validateKugou3d();
    expect(backend.importEvents, [
      'builtin:-2147483647:1',
      'remove-vpf:-2147483647',
    ]);
    await runtime.initialize();
    expect(backend.importEvents.last, 'builtin:-1:1');
    backend.frames = 1000;
    await runtime.refresh();
    expect(runtime.state.status, IkImpulseStatus.active);
    await runtime.prepareRemoval(-1);
    await runtime.setEnabled(true);
    await runtime.refresh();
    expect(backend.importEvents.last, 'remove-vpf:-1');
  });
}

ImpulsePreset? _importedPreset(int id) => id == -1
    ? const ImpulsePreset(id: -1, name: '自选音效', author: '')
    : impulsePresets.where((preset) => preset.id == id).firstOrNull;

IkImpulseCoordinator _runtime(
  _Impulse? backend, {
  List<ImpulseSettings>? writes,
  ImpulseSettings initial = const ImpulseSettings(),
}) {
  final runtime = IkImpulseCoordinator(
    capability: () => backend,
    initial: initial,
    save: (value) async => writes?.add(value),
    pollAutomatically: false,
  );
  addTearDown(runtime.dispose);
  return runtime;
}

class _Impulse implements ImpulseAudioCapable {
  final applied = <bool>[];
  final settings = <ImpulseSettings>[];
  int request = 0;
  int frames = 0;
  int? reportRequest;
  int presetId = 0;
  int? reportPresetId;
  int delayMicroseconds = 124896;
  bool? reportEnabled;
  bool enabled = false;
  bool transitioning = false;
  bool failApply = false;
  String? error;
  Completer<void>? applyGate;
  Completer<ImpulseProcessingReport>? readGate;

  @override
  Future<bool> supportsImpulseAudio() async => true;

  @override
  Future<void> applyImpulseAudio(ImpulseSettings value, int requestId) async {
    if (failApply) throw StateError('native_apply_failed');
    applied.add(value.enabled);
    settings.add(value);
    await applyGate?.future;
    enabled = value.enabled;
    presetId = value.presetId;
    request = requestId;
    frames = 0;
  }

  @override
  Future<ImpulseProcessingReport> readImpulseAudio() async {
    if (readGate != null) return readGate!.future;
    return ImpulseProcessingReport(
      requestId: reportRequest ?? request,
      processedFrames: frames,
      enabled: reportEnabled ?? enabled,
      sampleRate: 48000,
      delayMicroseconds: delayMicroseconds,
      transitioning: transitioning,
      presetId: reportPresetId ?? presetId,
      error: error,
    );
  }
}

class _PresetImpulse extends _Impulse implements ImpulsePresetCapable {
  int supportChecks = 0;
  Completer<bool>? supportGate;

  @override
  Future<bool> supportsImpulsePresets() async {
    supportChecks++;
    return supportGate == null ? true : await supportGate!.future;
  }
}

class _ImportedImpulse extends _PresetImpulse implements ImpulseImportCapable {
  final importEvents = <String>[];
  bool failImport = false;

  @override
  Future<bool> supportsImpulseImports() async => true;

  @override
  Future<void> importImpulseFile(int presetId, String path) async {
    importEvents.add('import:$presetId:$path');
    if (failImport) throw const FormatException('文件损坏');
  }

  @override
  Future<void> removeImportedImpulse(int presetId) async {
    importEvents.add('remove:$presetId');
  }
}

class _VpfImpulse extends _ImportedImpulse
    implements VpfImportCapable, KugouBuiltinEffectCapable {
  @override
  Future<bool> supportsVpfImports() async => true;

  @override
  Future<void> importVpfFile(
    int presetId,
    String path, {
    String? impulsePath,
  }) async {
    importEvents.add('vpf:$presetId:$path:$impulsePath');
    if (failImport) throw VpfImportException(2);
  }

  @override
  Future<void> removeImportedVpf(int presetId) async {
    importEvents.add('remove-vpf:$presetId');
  }

  @override
  Future<void> importKugouBuiltin(int presetId, int effectType) async {
    importEvents.add('builtin:$presetId:$effectType');
  }
}
