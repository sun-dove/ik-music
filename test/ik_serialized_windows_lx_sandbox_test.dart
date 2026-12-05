import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/built_in/catalog_sandbox.dart';
import 'package:mconnect/video_app/lx_source/lx_runtime.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/windows/ik_serialized_windows_lx_sandbox.dart';

class _Probe<T> {
  _Probe(Future<T> Function() action) {
    try {
      action().then<void>(
        (result) {
          value = result;
          settled = true;
        },
        onError: (Object failure, StackTrace trace) {
          error = failure;
          stack = trace;
          settled = true;
        },
      );
    } on Object catch (failure, trace) {
      error = failure;
      stack = trace;
      settled = true;
    }
  }

  bool settled = false;
  T? value;
  Object? error;
  StackTrace? stack;
}

class _Operation<T> {
  _Operation(this.id, {this.code, this.fallback});

  final String id;
  final String? code;
  final T? fallback;
  final completion = Completer<T>();

  void succeed([T? value]) => completion.complete(value ?? fallback);

  void fail(Object error, StackTrace stack) =>
      completion.completeError(error, stack);

  void finish() {
    if (!completion.isCompleted) succeed();
  }
}

class _ControlledSandbox implements LxSandbox {
  final creates = <_Operation<void>>[];
  final evaluations = <_Operation<String>>[];
  final closes = <_Operation<void>>[];
  final createIds = <String>[];
  final live = <String>{};
  final tracked = <String>{};
  final synchronousEvaluationErrors = <String, Object>{};
  final closeOnEvaluationFailure = <String>{};
  final earlyErrors = <String, Object>{};
  final lateListeners = <Completer<void>>[];
  bool readyCreates = true;
  bool readyCloses = true;
  bool readyEvaluations = false;
  Object? synchronousCreateError;
  Object? synchronousCloseError;

  @override
  Future<void> create(String id) {
    createIds.add(id);
    final immediate = synchronousCreateError;
    synchronousCreateError = null;
    if (immediate != null) throw immediate;
    tracked.add(id);
    final operation = _Operation<void>(id);
    creates.add(operation);
    final result = operation.completion.future.then<void>((_) => live.add(id));
    if (readyCreates) operation.succeed();
    return result;
  }

  @override
  Future<String> evaluate(String id, String code) {
    final immediate = synchronousEvaluationErrors.remove(code);
    if (immediate != null) throw immediate;
    final operation = _Operation<String>(
      id,
      code: code,
      fallback: 'result:$code',
    );
    evaluations.add(operation);
    final early = earlyErrors.remove(code);
    if (early != null) {
      final listener = Completer<void>();
      lateListeners.add(listener);
      scheduleMicrotask(
        () => operation.fail(early, StackTrace.fromString('early-flush-stack')),
      );
      return listener.future.then((_) => operation.completion.future);
    }
    final result = operation.completion.future.then<String>(
      (value) => value,
      onError: (Object error, StackTrace stack) async {
        if (closeOnEvaluationFailure.contains(code)) await close(id);
        Error.throwWithStackTrace(error, stack);
      },
    );
    if (readyEvaluations) operation.succeed();
    return result;
  }

  @override
  Future<void> close(String id) {
    final immediate = synchronousCloseError;
    synchronousCloseError = null;
    if (immediate != null) throw immediate;
    final operation = _Operation<void>(id);
    closes.add(operation);
    final result = operation.completion.future.then<void>((_) {
      live.remove(id);
      tracked.remove(id);
    });
    if (readyCloses) operation.succeed();
    return result;
  }

  Future<void> shutdown() =>
      Future.wait<void>([for (final id in tracked.toList()) close(id)]);

  bool get pending =>
      creates.any((operation) => !operation.completion.isCompleted) ||
      evaluations.any((operation) => !operation.completion.isCompleted) ||
      closes.any((operation) => !operation.completion.isCompleted) ||
      lateListeners.any((listener) => !listener.isCompleted);

  void finish() {
    for (final listener in lateListeners) {
      if (!listener.isCompleted) listener.complete();
    }
    for (final operation in [...creates, ...evaluations, ...closes]) {
      operation.finish();
    }
  }
}

class _Fixture {
  _Fixture() {
    sandbox = addWrapper();
  }

  final delegate = _ControlledSandbox();
  final wrappers = <LxSandbox>[];
  final ids = <String>{};
  final probes = <_Probe<dynamic>>[];
  late LxSandbox sandbox;

  LxSandbox addWrapper({bool guard = false}) {
    final serialized = IkSerializedWindowsLxSandbox(delegate);
    final LxSandbox wrapper = guard ? IkCatalogSandbox(serialized) : serialized;
    wrappers.add(wrapper);
    return wrapper;
  }

  _Probe<T> observe<T>(Future<T> Function() action) {
    final probe = _Probe<T>(action);
    probes.add(probe);
    return probe;
  }

  _Probe<void> create(String id, {LxSandbox? owner}) {
    ids.add(id);
    return observe(() => (owner ?? sandbox).create(id));
  }

  _Probe<String> evaluate(String id, String code, {LxSandbox? owner}) {
    ids.add(id);
    return observe(() => (owner ?? sandbox).evaluate(id, code));
  }

  _Probe<void> close(String id, {LxSandbox? owner}) {
    ids.add(id);
    return observe(() => (owner ?? sandbox).close(id));
  }

  Future<void> ready(WidgetTester tester, String id, {LxSandbox? owner}) async {
    final creating = create(id, owner: owner);
    await tester.pump();
    _success(creating);
  }

  Future<void> dispose(WidgetTester tester) async {
    delegate.readyCreates = true;
    delegate.readyCloses = true;
    delegate.readyEvaluations = true;
    for (final wrapper in wrappers) {
      for (final id in ids) {
        close(id, owner: wrapper);
      }
    }
    do {
      delegate.finish();
      await tester.pump();
    } while (delegate.pending);
    expect(
      probes.every((probe) => probe.settled),
      isTrue,
      reason: '本门全部已知调用最终必须收口，不能以遗留Future掩盖失败',
    );
  }
}

void _success(_Probe<dynamic> probe) {
  expect(probe.settled, isTrue);
  expect(probe.error, isNull);
}

void _cancelled(_Probe<dynamic> probe) {
  expect(probe.settled, isTrue);
  expect(
    probe.error,
    isA<LxSourceException>().having((error) => error.code, '取消类型', 'cancelled'),
  );
}

void _scenario(
  String name,
  Future<void> Function(WidgetTester, _Fixture) body,
) {
  testWidgets(name, (tester) async {
    final fixture = _Fixture();
    try {
      await body(tester, fixture);
    } finally {
      await fixture.dispose(tester);
    }
  });
}

void main() {
  _scenario('L01 同ID完整evaluate先进先出，结果与原代码逐项对应', (tester, fixture) async {
    await fixture.ready(tester, 'same');
    final first = fixture.evaluate('same', 'first');
    final second = fixture.evaluate('same', 'second');
    final third = fixture.evaluate('same', 'third');
    await tester.pump();
    expect(fixture.delegate.evaluations.map((operation) => operation.code), [
      'first',
    ]);
    expect(second.settled || third.settled, isFalse);
    final underlying = fixture.delegate.creates.single.id;
    expect(underlying, isNot('same'));

    fixture.delegate.evaluations[0].succeed('one');
    await tester.pump();
    expect(first.value, 'one');
    expect(fixture.delegate.evaluations.map((operation) => operation.code), [
      'first',
      'second',
    ]);
    fixture.delegate.evaluations[1].succeed('two');
    await tester.pump();
    expect(second.value, 'two');
    expect(fixture.delegate.evaluations.map((operation) => operation.code), [
      'first',
      'second',
      'third',
    ]);
    fixture.delegate.evaluations[2].succeed('three');
    await tester.pump();
    expect(third.value, 'three');
    expect(
      fixture.delegate.evaluations.map((operation) => operation.id),
      everyElement(underlying),
    );
  });

  _scenario('L02 不同ID可并行，一路未返回不阻塞另一路', (tester, fixture) async {
    await fixture.ready(tester, 'alpha');
    await fixture.ready(tester, 'beta');
    final first = fixture.evaluate('alpha', 'slow');
    final second = fixture.evaluate('beta', 'fast');
    await tester.pump();
    expect(fixture.delegate.evaluations, hasLength(2));
    expect(
      fixture.delegate.evaluations.map((operation) => operation.id).toSet(),
      hasLength(2),
    );
    fixture.delegate.evaluations[1].succeed('fast-result');
    await tester.pump();
    expect(first.settled, isFalse);
    _success(second);
    expect(second.value, 'fast-result');
    fixture.delegate.evaluations[0].succeed('slow-result');
    await tester.pump();
    expect(first.value, 'slow-result');
  });

  _scenario('L03 create未就绪不发求值，已排队任务仍保持提交顺序', (tester, fixture) async {
    fixture.delegate.readyCreates = false;
    final creating = fixture.create('waiting');
    final first = fixture.evaluate('waiting', 'first');
    final second = fixture.evaluate('waiting', 'second');
    await tester.pump();
    expect(creating.settled, isFalse);
    expect(fixture.delegate.evaluations, isEmpty);
    fixture.delegate.creates.single.succeed();
    await tester.pump();
    _success(creating);
    expect(fixture.delegate.evaluations.map((operation) => operation.code), [
      'first',
    ]);
    fixture.delegate.evaluations.single.succeed();
    await tester.pump();
    _success(first);
    expect(fixture.delegate.evaluations.last.code, 'second');
    fixture.delegate.evaluations.last.succeed();
    await tester.pump();
    _success(second);
  });

  for (final synchronous in [false, true]) {
    _scenario('L04 ${synchronous ? '同步' : '异步'}求值异常原样交还且后续队列继续', (
      tester,
      fixture,
    ) async {
      await fixture.ready(tester, 'errors');
      final failure = StateError('offline-evaluate-failure');
      final stack = StackTrace.fromString('offline-evaluate-stack');
      if (synchronous) {
        fixture.delegate.synchronousEvaluationErrors['broken'] = failure;
      }
      final broken = fixture.evaluate('errors', 'broken');
      final next = fixture.evaluate('errors', 'next');
      await tester.pump();
      if (!synchronous) {
        expect(fixture.delegate.evaluations, hasLength(1));
        fixture.delegate.evaluations.first.fail(failure, stack);
        await tester.pump();
        expect(broken.stack.toString(), contains('offline-evaluate-stack'));
      }
      expect(broken.settled, isTrue);
      expect(broken.error, same(failure));
      expect(fixture.delegate.evaluations.last.code, 'next');
      fixture.delegate.evaluations.last.succeed('recovered');
      await tester.pump();
      _success(next);
      expect(next.value, 'recovered');
    });
  }

  for (final lateError in [false, true]) {
    _scenario('L05 close立即下发并取消活动及排队项，迟到${lateError ? '异常' : '成功'}不交付', (
      tester,
      fixture,
    ) async {
      await fixture.ready(tester, 'closing');
      fixture.delegate.readyCloses = false;
      final active = fixture.evaluate('closing', 'active');
      final queued = fixture.evaluate('closing', 'queued');
      final last = fixture.evaluate('closing', 'last');
      await tester.pump();
      expect(fixture.delegate.evaluations, hasLength(1));
      final closing = fixture.close('closing');
      expect(fixture.delegate.closes, hasLength(1));
      expect(
        fixture.delegate.closes.single.id,
        fixture.delegate.creates.single.id,
      );
      await tester.pump();
      _cancelled(active);
      _cancelled(queued);
      _cancelled(last);
      expect(closing.settled, isFalse);
      final after = fixture.evaluate('closing', 'after-close');
      await tester.pump();
      _cancelled(after);
      expect(fixture.delegate.evaluations, hasLength(1));
      if (lateError) {
        fixture.delegate.evaluations.single.fail(
          StateError('late-error'),
          StackTrace.current,
        );
      } else {
        fixture.delegate.evaluations.single.succeed('late-success');
      }
      await tester.pump();
      _cancelled(active);
      expect(fixture.delegate.evaluations, hasLength(1));
      fixture.delegate.closes.single.succeed();
      await tester.pump();
      _success(closing);
    });
  }

  for (final lateError in [false, true]) {
    _scenario('L06 创建中close不等就绪，迟到创建${lateError ? '失败' : '成功'}仅清理旧代', (
      tester,
      fixture,
    ) async {
      fixture.delegate.readyCreates = false;
      fixture.delegate.readyCloses = false;
      final creating = fixture.create('creating');
      final queued = fixture.evaluate('creating', 'never-send');
      await tester.pump();
      final underlying = fixture.delegate.creates.single.id;
      final closing = fixture.close('creating');
      expect(fixture.delegate.closes.single.id, underlying);
      await tester.pump();
      _cancelled(creating);
      _cancelled(queued);
      expect(fixture.delegate.evaluations, isEmpty);
      fixture.delegate.closes.single.succeed();
      await tester.pump();
      _success(closing);
      fixture.delegate.readyCloses = true;
      if (lateError) {
        fixture.delegate.creates.single.fail(
          StateError('late-create-error'),
          StackTrace.current,
        );
      } else {
        fixture.delegate.creates.single.succeed();
      }
      await tester.pump();
      _cancelled(creating);
      expect(fixture.delegate.live, isEmpty);
      expect(fixture.delegate.tracked, isEmpty);
      expect(
        fixture.delegate.closes.map((operation) => operation.id),
        everyElement(underlying),
      );
    });
  }

  _scenario('L07 从未创建或已关闭的ID求值取消，不向delegate发送', (tester, fixture) async {
    final missing = fixture.evaluate('missing', 'not-created');
    await tester.pump();
    _cancelled(missing);
    expect(fixture.delegate.evaluations, isEmpty);
    await fixture.ready(tester, 'closed');
    final closing = fixture.close('closed');
    await tester.pump();
    _success(closing);
    final after = fixture.evaluate('closed', 'after');
    await tester.pump();
    _cancelled(after);
    expect(fixture.delegate.evaluations, isEmpty);
  });

  _scenario('L08 create异步失败原异常传给创建和既有排队项，清lane后可重建', (tester, fixture) async {
    fixture.delegate.readyCreates = false;
    final failure = StateError('create-failure');
    final stack = StackTrace.fromString('create-failure-stack');
    final creating = fixture.create('retry');
    final first = fixture.evaluate('retry', 'queued-one');
    final second = fixture.evaluate('retry', 'queued-two');
    await tester.pump();
    final oldId = fixture.delegate.creates.single.id;
    fixture.delegate.creates.single.fail(failure, stack);
    await tester.pump();
    for (final result in [creating, first, second]) {
      expect(result.settled, isTrue);
      expect(result.error, same(failure));
      expect(result.stack.toString(), contains('create-failure-stack'));
    }
    expect(fixture.delegate.evaluations, isEmpty);
    final withoutCreate = fixture.evaluate('retry', 'not-recreated');
    await tester.pump();
    _cancelled(withoutCreate);
    fixture.delegate.readyCreates = true;
    await fixture.ready(tester, 'retry');
    expect(fixture.delegate.creates.last.id, isNot(oldId));
    final result = fixture.evaluate('retry', 'new-generation');
    await tester.pump();
    expect(
      fixture.delegate.evaluations.single.id,
      fixture.delegate.creates.last.id,
    );
    fixture.delegate.evaluations.single.succeed('new-ok');
    await tester.pump();
    expect(result.value, 'new-ok');
  });

  _scenario('L08 create同步抛错保持原对象，下一次create不被失效lane阻塞', (tester, fixture) async {
    final failure = StateError('sync-create-failure');
    fixture.delegate.synchronousCreateError = failure;
    final creating = fixture.create('sync-failure');
    await tester.pump();
    expect(creating.settled, isTrue);
    expect(creating.error, same(failure));
    final after = fixture.evaluate('sync-failure', 'uncreated');
    await tester.pump();
    _cancelled(after);
    await fixture.ready(tester, 'sync-failure');
    expect(fixture.delegate.createIds.toSet(), hasLength(2));
  });

  for (final lateError in [false, true]) {
    _scenario(
      'L09 同公开ID重复create独立底层代次，旧创建迟到${lateError ? '失败' : '成功'}不清新lane',
      (tester, fixture) async {
        fixture.delegate.readyCreates = false;
        final oldCreate = fixture.create('replace');
        final oldQueued = fixture.evaluate('replace', 'old-queued');
        await tester.pump();
        final oldOperation = fixture.delegate.creates.single;
        final newCreate = fixture.create('replace');
        final next = fixture.evaluate('replace', 'new-code');
        await tester.pump();
        expect(fixture.delegate.creates, hasLength(2));
        final newOperation = fixture.delegate.creates.last;
        expect(newOperation.id, isNot(oldOperation.id));
        _cancelled(oldCreate);
        _cancelled(oldQueued);
        newOperation.succeed();
        await tester.pump();
        _success(newCreate);
        expect(fixture.delegate.evaluations.single.id, newOperation.id);
        fixture.delegate.evaluations.single.succeed('current');
        await tester.pump();
        expect(next.value, 'current');
        if (lateError) {
          oldOperation.fail(
            StateError('old-create-failure'),
            StackTrace.current,
          );
        } else {
          oldOperation.succeed();
        }
        await tester.pump();
        expect(fixture.delegate.live, {newOperation.id});
        expect(fixture.delegate.tracked, {newOperation.id});
        expect(
          fixture.delegate.closes.map((operation) => operation.id),
          isNot(contains(newOperation.id)),
        );
        final stillCurrent = fixture.evaluate('replace', 'still-current');
        await tester.pump();
        expect(fixture.delegate.evaluations.last.id, newOperation.id);
        fixture.delegate.evaluations.last.succeed('still-ok');
        await tester.pump();
        expect(stillCurrent.value, 'still-ok');
      },
    );
  }

  for (final lateError in [false, true]) {
    _scenario('L10 旧活动求值迟到${lateError ? '内部关闭' : '成功'}不影响新代，shutdown仍跟踪新底层ID', (
      tester,
      fixture,
    ) async {
      await fixture.ready(tester, 'reused');
      fixture.delegate.readyCloses = false;
      if (lateError) {
        fixture.delegate.closeOnEvaluationFailure.add('old-active');
      }
      final active = fixture.evaluate('reused', 'old-active');
      final queued = fixture.evaluate('reused', 'old-queued');
      await tester.pump();
      final oldEvaluation = fixture.delegate.evaluations.single;
      final oldId = oldEvaluation.id;
      final creating = fixture.create('reused');
      await tester.pump();
      _success(creating);
      _cancelled(active);
      _cancelled(queued);
      expect(fixture.delegate.creates, hasLength(2));
      final newId = fixture.delegate.creates.last.id;
      expect(newId, isNot(oldId));
      expect(
        fixture.delegate.closes.map((operation) => operation.id),
        everyElement(oldId),
      );
      final next = fixture.evaluate('reused', 'new-active');
      await tester.pump();
      expect(fixture.delegate.evaluations, hasLength(2));
      expect(fixture.delegate.evaluations.last.id, newId);
      if (lateError) {
        oldEvaluation.fail(StateError('old-timeout'), StackTrace.current);
      } else {
        oldEvaluation.succeed('old-result');
      }
      await tester.pump();
      for (final closing in fixture.delegate.closes) {
        closing.finish();
      }
      await tester.pump();
      expect(fixture.delegate.tracked, {newId});
      expect(fixture.delegate.live, {newId});
      expect(next.settled, isFalse);
      fixture.delegate.evaluations.last.succeed('new-result');
      await tester.pump();
      expect(next.value, 'new-result');
      _cancelled(active);
      fixture.delegate.readyCloses = true;
      final shutdown = fixture.observe(fixture.delegate.shutdown);
      await tester.pump();
      _success(shutdown);
      expect(fixture.delegate.closes.last.id, newId);
      expect(fixture.delegate.tracked, isEmpty);
      expect(fixture.delegate.live, isEmpty);
    });
  }

  _scenario('L11 多包装共享delegate同公开ID也不碰撞，关闭一路不取消另一路', (tester, fixture) async {
    final other = fixture.addWrapper();
    await fixture.ready(tester, 'shared');
    await fixture.ready(tester, 'shared', owner: other);
    expect(
      fixture.delegate.creates.map((operation) => operation.id).toSet(),
      hasLength(2),
    );
    final first = fixture.evaluate('shared', 'first-owner');
    final second = fixture.evaluate('shared', 'second-owner', owner: other);
    await tester.pump();
    expect(fixture.delegate.evaluations, hasLength(2));
    final firstId = fixture.delegate.evaluations.first.id;
    final secondId = fixture.delegate.evaluations.last.id;
    expect(firstId, isNot(secondId));
    final closing = fixture.close('shared');
    await tester.pump();
    _success(closing);
    _cancelled(first);
    expect(second.settled, isFalse);
    expect(fixture.delegate.live, {secondId});
    fixture.delegate.evaluations.last.succeed('other-owner-ok');
    await tester.pump();
    expect(second.value, 'other-owner-ok');
    fixture.delegate.evaluations.first.succeed('discarded');
    await tester.pump();
    _cancelled(first);
  });

  _scenario('L12 连续三代乱序就绪，只有最新代可执行且旧清理不交叉', (tester, fixture) async {
    fixture.delegate.readyCreates = false;
    final first = fixture.create('rapid');
    final firstQueued = fixture.evaluate('rapid', 'first');
    final second = fixture.create('rapid');
    final secondQueued = fixture.evaluate('rapid', 'second');
    final third = fixture.create('rapid');
    final thirdQueued = fixture.evaluate('rapid', 'third');
    await tester.pump();
    expect(fixture.delegate.creates, hasLength(3));
    expect(
      fixture.delegate.creates.map((operation) => operation.id).toSet(),
      hasLength(3),
    );
    fixture.delegate.creates[2].succeed();
    await tester.pump();
    fixture.delegate.creates[0].succeed();
    fixture.delegate.creates[1].succeed();
    await tester.pump();
    _cancelled(first);
    _cancelled(firstQueued);
    _cancelled(second);
    _cancelled(secondQueued);
    _success(third);
    expect(fixture.delegate.evaluations.map((operation) => operation.code), [
      'third',
    ]);
    final currentId = fixture.delegate.creates[2].id;
    expect(fixture.delegate.live, {currentId});
    expect(fixture.delegate.tracked, {currentId});
    fixture.delegate.evaluations.single.succeed('latest-only');
    await tester.pump();
    expect(thirdQueued.value, 'latest-only');
  });

  for (final synchronous in [false, true]) {
    _scenario('L13 close${synchronous ? '同步' : '异步'}失败保留原异常，lane仍立即失效可重建', (
      tester,
      fixture,
    ) async {
      await fixture.ready(tester, 'close-error');
      final failure = StateError('close-failure');
      if (synchronous) {
        fixture.delegate.synchronousCloseError = failure;
      } else {
        fixture.delegate.readyCloses = false;
      }
      final active = fixture.evaluate('close-error', 'active');
      await tester.pump();
      final closing = fixture.close('close-error');
      await tester.pump();
      _cancelled(active);
      if (!synchronous) {
        fixture.delegate.closes.single.fail(failure, StackTrace.current);
        await tester.pump();
      }
      expect(closing.settled, isTrue);
      expect(closing.error, same(failure));
      final after = fixture.evaluate('close-error', 'after');
      await tester.pump();
      _cancelled(after);
      fixture.delegate.readyCloses = true;
      await fixture.ready(tester, 'close-error');
      expect(
        fixture.delegate.creates.map((operation) => operation.id).toSet(),
        hasLength(2),
      );
      fixture.delegate.evaluations.single.succeed('late');
      await tester.pump();
      _cancelled(active);
    });
  }

  _scenario('L14 组合既有guard时早于flush的异常受控，后续队列继续且无全局泄漏', (tester, fixture) async {
    fixture.sandbox = fixture.addWrapper(guard: true);
    await fixture.ready(tester, 'early-error');
    final failure = StateError('early-before-flush');
    fixture.delegate.earlyErrors['broken'] = failure;
    final uncaught = <Object>[];
    late _Probe<String> broken;
    late _Probe<String> next;
    runZonedGuarded(() {
      broken = fixture.evaluate('early-error', 'broken');
      next = fixture.evaluate('early-error', 'next');
    }, (error, _) => uncaught.add(error));
    await tester.pump();
    expect(broken.settled, isTrue);
    expect(broken.error, same(failure));
    expect(fixture.delegate.evaluations, hasLength(1));
    expect(fixture.delegate.evaluations.single.code, 'broken');
    expect(next.settled, isFalse);
    fixture.delegate.lateListeners.single.complete();
    await tester.pump();
    expect(fixture.delegate.evaluations.last.code, 'next');
    fixture.delegate.evaluations.last.succeed('next-result');
    await tester.pump();
    expect(next.value, 'next-result');
    expect(uncaught, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
