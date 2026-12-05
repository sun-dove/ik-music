import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final entry = File('lib/main_video.dart')
      .readAsStringSync()
      .replaceAll(RegExp(r'\s+'), '');

  test('串行W01 仅Windows引擎内包串行层，外guard保留异步异常归属', () {
    expect(
      entry,
      contains(
        "import'video_app/windows/ik_serialized_windows_lx_sandbox.dart';",
      ),
    );
    expect(
      entry,
      contains(
        'sandbox:prewarmedSandbox==null?null:IkCatalogSandbox(IkSerializedWindowsLxSandbox(prewarmedSandbox)),',
      ),
    );
    expect(
      RegExp(r'IkSerializedWindowsLxSandbox\(').allMatches(entry),
      hasLength(1),
    );
  });

  test('串行W02 Managed平台守卫、空白预热与退出shutdown保持', () {
    expect(
      entry,
      contains(
        'finalwindowsSandbox=PlatformUtils.isWindows?ManagedWindowsLxSandbox():null;',
      ),
    );
    expect(
      entry,
      contains(
        'finalprewarmedSandbox=windowsSandbox==null?null:IkPrewarmedWindowsLxSandbox(windowsSandbox);',
      ),
    );
    expect(
      RegExp(r'IkPrewarmedWindowsLxSandbox\(').allMatches(entry),
      hasLength(1),
    );
    expect(
      entry,
      contains(
        'WidgetsBinding.instance.addPostFrameCallback((_){prewarmedSandbox?.warmUp();',
      ),
    );
    expect(
      entry,
      contains(
        'awaitprewarmedSandbox?.shutdown();awaitwindowsSandbox!.shutdown();',
      ),
    );
  });

  test('串行W03 播放下载导入更新手动管理共用原sourceEngine', () {
    for (final wiring in [
      'IkFixedSourceImporter(engine:sourceEngine)',
      'IkSourceUpdater(coordinator:catalogCoordinator,engine:sourceEngine,',
      'IkLocalLxSourceBridge(settings:sourceSettings,engine:sourceEngine,',
      'MultiSourceService(platformResolver:PlatformRegistry.get,engine:sourceEngine,',
      'lxEngine:sourceEngine,',
      'sourceEngine:sourceEngine,',
    ]) {
      expect(entry, contains(wiring));
    }
  });
}
