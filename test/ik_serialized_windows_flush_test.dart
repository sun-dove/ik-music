import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/built_in/catalog_sandbox.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/windows/ik_serialized_windows_lx_sandbox.dart';

void main() {
  testWidgets('F1 提前异常不得释放真实delegate的flush屏障，后项等待完成', (tester) async {
    final fixture = _Fixture();
    try {
      final creating = fixture.create();
      await tester.pump();
      expect(creating.settled, isTrue);
      expect(creating.error, isNull);
      final broken = fixture.evaluate('broken');
      final next = fixture.evaluate('next');
      await tester.pump();
      expect(broken.settled, isTrue);
      expect(broken.error, same(fixture.host.failure));
      expect(fixture.host.flushBusy, isTrue);
      expect(fixture.host.calls, [
        'broken',
      ], reason: 'guard早返回不能当成真实delegate.evaluate完成');
      expect(fixture.host.overlaps, 0);
      expect(next.settled, isFalse);
      fixture.host.release();
      await tester.pump();
      expect(next.settled, isTrue);
      expect(next.error, isNull);
      expect(next.value, 'ok:next');
      expect(fixture.host.calls, ['broken', 'next']);
      expect(fixture.host.overlaps, 0);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.dispose(tester);
    }
  });

  testWidgets('F2 持住flush时close即时取消活动和排队项，后项零发送', (tester) async {
    final fixture = _Fixture();
    try {
      fixture.create();
      await tester.pump();
      final active = fixture.evaluate('slow');
      final queued = fixture.evaluate('never-send');
      await tester.pump();
      expect(fixture.host.flushBusy, isTrue);
      final closing = fixture.close();
      await tester.pump();
      for (final result in [active, queued]) {
        expect(result.settled, isTrue);
        expect(
          result.error,
          isA<LxSourceException>().having(
            (error) => error.code,
            '取消类型',
            'cancelled',
          ),
        );
      }
      expect(closing.settled, isTrue);
      expect(closing.error, isNull);
      expect(fixture.host.calls, ['slow']);
      expect(fixture.host.overlaps, 0);
      expect(fixture.host.flushBusy, isFalse);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.dispose(tester);
    }
  });

  testWidgets('F3 外guard创建失败跨错误区时，既有排队项仍收到原错误和stack', (tester) async {
    final fixture = _ZoneFixture()..host.holdCreate = true;
    final failure = StateError('public-create-failure');
    final stack = StackTrace.fromString('public-create-failure-stack');
    try {
      final creating = fixture.observe(() => fixture.sandbox.create('create'));
      final queued = fixture.observe(
        () => fixture.sandbox.evaluate('create', 'queued'),
      );
      await tester.pump();
      expect(creating.settled, isFalse);
      expect(queued.settled, isFalse);
      fixture.host.creating!.completeError(failure, stack);
      await tester.pump();
      for (final result in [creating, queued]) {
        expect(result.settled, isTrue, reason: '跨guard错误区不能使调用者Future悬空');
        expect(result.error, same(failure));
        expect(
          result.stack.toString(),
          contains('public-create-failure-stack'),
        );
      }
      expect(fixture.host.calls, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester, 'create');
    }
  });

  testWidgets('F4 外guard异步求值错误跨区时，原异常保留且后项正常执行', (tester) async {
    final fixture = _ZoneFixture();
    final failure = StateError('public-evaluate-failure');
    final stack = StackTrace.fromString('public-evaluate-failure-stack');
    try {
      fixture.observe(() => fixture.sandbox.create('evaluate'));
      await tester.pump();
      final broken = fixture.observe(
        () => fixture.sandbox.evaluate('evaluate', 'held'),
      );
      final next = fixture.observe(
        () => fixture.sandbox.evaluate('evaluate', 'next'),
      );
      await tester.pump();
      expect(fixture.host.calls, ['held']);
      fixture.host.evaluating!.completeError(failure, stack);
      await tester.pump();
      expect(broken.settled, isTrue);
      expect(broken.error, same(failure));
      expect(
        broken.stack.toString(),
        contains('public-evaluate-failure-stack'),
      );
      expect(next.settled, isTrue);
      expect(next.error, isNull);
      expect(next.value, 'ok:next');
      expect(fixture.host.calls, ['held', 'next']);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester, 'evaluate');
    }
  });

  testWidgets('F5 外guard旧求值取消后迟到异常不泄漏且新代可继续', (tester) async {
    final fixture = _ZoneFixture();
    final uncaught = <Object>[];
    try {
      fixture.observe(() => fixture.sandbox.create('reused'));
      await tester.pump();
      late _Probe<String> active;
      late _Probe<String> queued;
      runZonedGuarded(() {
        active = fixture.observe(
          () => fixture.sandbox.evaluate('reused', 'held'),
        );
        queued = fixture.observe(
          () => fixture.sandbox.evaluate('reused', 'never-send'),
        );
      }, (error, stack) => uncaught.add(error));
      await tester.pump();
      final oldId = fixture.host.ids.single;
      final closing = fixture.observe(() => fixture.sandbox.close('reused'));
      await tester.pump();
      for (final result in [active, queued]) {
        expect(result.settled, isTrue);
        expect(
          result.error,
          isA<LxSourceException>().having(
            (error) => error.code,
            '取消类型',
            'cancelled',
          ),
        );
      }
      expect(closing.error, isNull);
      fixture.observe(() => fixture.sandbox.create('reused'));
      await tester.pump();
      final currentId = fixture.host.ids.last;
      expect(currentId, isNot(oldId));
      final next = fixture.observe(
        () => fixture.sandbox.evaluate('reused', 'current'),
      );
      fixture.host.evaluating!.completeError(StateError('public-late-error'));
      await tester.pump();
      expect(next.settled, isTrue);
      expect(next.error, isNull);
      expect(next.value, 'ok:current');
      expect(fixture.host.calls, ['held', 'current']);
      expect(uncaught, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      await fixture.close(tester, 'reused');
    }
  });
}

class _Fixture {
  _Fixture() {
    sandbox = IkCatalogSandbox(IkSerializedWindowsLxSandbox(host));
  }

  final host = _FlushBoundarySandbox();
  late final LxSandbox sandbox;
  final probes = <_Probe<dynamic>>[];

  _Probe<T> observe<T>(Future<T> Function() action) {
    final probe = _Probe<T>(action);
    probes.add(probe);
    return probe;
  }

  _Probe<void> create() => observe(() => sandbox.create('session'));
  _Probe<String> evaluate(String code) =>
      observe(() => sandbox.evaluate('session', code));
  _Probe<void> close() => observe(() => sandbox.close('session'));

  Future<void> dispose(WidgetTester tester) async {
    close();
    host.release();
    await tester.pump();
    expect(
      probes.every((probe) => probe.settled),
      isTrue,
      reason: '所有已知操作必须收口，不用遗留Future掩盖错误',
    );
    expect(host.flushBusy, isFalse);
  }
}

class _Probe<T> {
  _Probe(Future<T> Function() action) {
    Future<T>.sync(action).then<void>(
      (result) {
        value = result;
        settled = true;
      },
      onError: (Object failure, StackTrace stack) {
        error = failure;
        this.stack = stack;
        settled = true;
      },
    );
  }

  bool settled = false;
  T? value;
  Object? error;
  StackTrace? stack;
}

class _ZoneFixture {
  _ZoneFixture() {
    sandbox = IkCatalogSandbox(IkSerializedWindowsLxSandbox(host));
  }

  final host = _ZoneBoundarySandbox();
  late final LxSandbox sandbox;
  final probes = <_Probe<dynamic>>[];

  _Probe<T> observe<T>(Future<T> Function() action) {
    final probe = _Probe<T>(action);
    probes.add(probe);
    return probe;
  }

  Future<void> close(WidgetTester tester, String id) async {
    observe(() => sandbox.close(id));
    final creating = host.creating;
    if (creating != null && !creating.isCompleted) creating.complete();
    final evaluating = host.evaluating;
    if (evaluating != null && !evaluating.isCompleted) {
      evaluating.complete('late-cleanup');
    }
    await tester.pump();
    expect(probes.every((probe) => probe.settled), isTrue);
  }
}

class _ZoneBoundarySandbox implements LxSandbox {
  bool holdCreate = false;
  Completer<void>? creating;
  Completer<String>? evaluating;
  final ids = <String>[];
  final calls = <String>[];

  @override
  Future<void> create(String id) {
    ids.add(id);
    final result = Completer<void>();
    creating = result;
    if (!holdCreate) result.complete();
    return result.future;
  }

  @override
  Future<String> evaluate(String id, String code) {
    calls.add(code);
    if (code != 'held') return Future.value('ok:$code');
    final result = Completer<String>();
    evaluating = result;
    return result.future;
  }

  @override
  Future<void> close(String id) async {}
}

class _FlushBoundarySandbox implements LxSandbox {
  final failure = const LxSourceException('script', '公开人工提前错误');
  final calls = <String>[];
  final flush = Completer<void>();
  Completer<String>? pending;
  bool flushBusy = false;
  int overlaps = 0;

  @override
  Future<void> create(String id) async {}

  @override
  Future<String> evaluate(String id, String code) async {
    calls.add(code);
    if (flushBusy) {
      overlaps++;
      throw StateError('StreamSink is bound to a stream');
    }
    if (code != 'broken' && code != 'slow') return 'ok:$code';
    flushBusy = true;
    final result = Completer<String>();
    pending = result;
    if (code == 'broken') {
      scheduleMicrotask(() => result.completeError(failure));
    }
    await flush.future;
    flushBusy = false;
    return await result.future;
  }

  @override
  Future<void> close(String id) async {
    final result = pending;
    if (result != null && !result.isCompleted) {
      result.completeError(const LxSourceException('cancelled', '公开人工取消'));
    }
    release();
  }

  void release() {
    if (!flush.isCompleted) flush.complete();
  }
}
