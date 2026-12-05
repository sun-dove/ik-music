import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/windows/ik_prewarmed_windows_lx_sandbox.dart';

class _Sandbox implements LxSandbox {
  final creates = <String>[];
  final pending = <String, Completer<void>>{};
  final evaluations = <(String, String)>[];
  final live = <String>{};
  final closes = <String>[];
  bool ready = true;
  bool failCreate = false;

  @override
  Future<void> create(String id) async {
    creates.add(id);
    if (failCreate) throw const LxSourceException('runtimeMissing', '无法创建');
    if (!ready) {
      final gate = pending[id] = Completer<void>();
      await gate.future;
    }
    live.add(id);
  }

  @override
  Future<String> evaluate(String id, String code) async {
    expect(live, contains(id));
    evaluations.add((id, code));
    return '$id/$code';
  }

  @override
  Future<void> close(String id) async {
    closes.add(id);
    live.remove(id);
  }

  void completeCreates() {
    for (final gate in pending.values) {
      if (!gate.isCompleted) gate.complete();
    }
  }
}

void main() {
  testWidgets('空白预热只建一份，领取后补一份，已执行脚本宿主不复用', (tester) async {
    final delegate = _Sandbox();
    final sandbox = IkPrewarmedWindowsLxSandbox(delegate);
    sandbox.warmUp();
    sandbox.warmUp();
    await tester.pump();
    expect(delegate.creates, hasLength(1));
    expect(delegate.evaluations, isEmpty);
    final first = delegate.creates.single;
    await sandbox.create('song');
    await sandbox.evaluate('song', 'first-script');
    await tester.pump();
    expect(delegate.creates, hasLength(2));
    expect(delegate.evaluations.single, (first, 'first-script'));
    await sandbox.close('song');
    expect(delegate.live, isNot(contains(first)));
    await sandbox.create('song');
    await sandbox.evaluate('song', 'second-script');
    expect(delegate.evaluations.last.$1, isNot(first));
    expect(delegate.evaluations.map((event) => event.$2), [
      'first-script',
      'second-script',
    ]);
    await sandbox.shutdown();
    expect(delegate.live, isEmpty);
  });

  testWidgets('两路同时领取不同宿主，始终最多保留一个空白槽', (tester) async {
    final delegate = _Sandbox();
    final sandbox = IkPrewarmedWindowsLxSandbox(delegate);
    sandbox.warmUp();
    await tester.pump();
    await Future.wait([sandbox.create('A'), sandbox.create('B')]);
    await Future.wait([
      sandbox.evaluate('A', 'script-A'),
      sandbox.evaluate('B', 'script-B'),
    ]);
    expect(delegate.creates, hasLength(3));
    expect(delegate.evaluations.map((event) => event.$1).toSet(), hasLength(2));
    await sandbox.close('A');
    expect(delegate.live, hasLength(2));
    await sandbox.evaluate('B', 'still-B');
    expect(delegate.evaluations.last.$1, delegate.evaluations[1].$1);
    await sandbox.shutdown();
    expect(delegate.live, isEmpty);
  });

  testWidgets('创建中取消立即拒绝旧调用，迟到宿主被回收且相同外ID的新调用独立', (tester) async {
    final delegate = _Sandbox()..ready = false;
    final sandbox = IkPrewarmedWindowsLxSandbox(delegate);
    final creating = sandbox.create('same');
    final cancelled = expectLater(
      creating,
      throwsA(
        isA<LxSourceException>().having(
          (error) => error.code,
          '分类',
          'cancelled',
        ),
      ),
    );
    final previous = delegate.creates.first;
    final closing = sandbox.close('same');
    await tester.pump();
    await cancelled;
    final replacement = sandbox.create('same');
    delegate.completeCreates();
    await tester.pump();
    await closing;
    await replacement;
    await sandbox.evaluate('same', 'new-script');
    expect(delegate.evaluations.single.$1, isNot(previous));
    expect(delegate.live, isNot(contains(previous)));
    expect(delegate.closes.where((id) => id == previous), hasLength(2));
    await sandbox.shutdown();
    expect(delegate.live, isEmpty);
  });

  testWidgets('退出等待创建收尾并禁用补建，重复退出不遗留宿主', (tester) async {
    final delegate = _Sandbox()..ready = false;
    final sandbox = IkPrewarmedWindowsLxSandbox(delegate);
    sandbox.warmUp();
    var stopped = false;
    final shuttingDown = sandbox.shutdown().then((_) => stopped = true);
    sandbox.warmUp();
    await tester.pump();
    expect(stopped, isFalse);
    delegate.completeCreates();
    await tester.pump();
    await shuttingDown;
    await sandbox.shutdown();
    expect(delegate.creates, hasLength(1));
    expect(delegate.live, isEmpty);
    await expectLater(
      sandbox.create('late'),
      throwsA(isA<LxSourceException>()),
    );
  });

  testWidgets('预热失败无自动重试循环，实际调用错误返回后新调用可恢复', (tester) async {
    final delegate = _Sandbox()..failCreate = true;
    final sandbox = IkPrewarmedWindowsLxSandbox(delegate);
    sandbox.warmUp();
    await tester.pump(const Duration(seconds: 20));
    expect(delegate.creates, hasLength(1));
    expect(delegate.live, isEmpty);
    await expectLater(
      sandbox.create('failure'),
      throwsA(
        isA<LxSourceException>().having(
          (error) => error.code,
          '分类',
          'runtimeMissing',
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 20));
    expect(delegate.creates, hasLength(3));
    delegate.failCreate = false;
    await sandbox.create('success');
    await sandbox.evaluate('success', 'only-success-script');
    expect(delegate.evaluations, hasLength(1));
    await sandbox.shutdown();
    expect(delegate.live, isEmpty);
  });
}
