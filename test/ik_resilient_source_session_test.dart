import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/video_app/multi_source/quick_source_transport.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';

const _official = SourceCandidate(
  id: 'official',
  name: '官方',
  quality: AudioLevel.low,
  official: true,
);

SourceCandidate _backup(String id) =>
    SourceCandidate(id: id, name: id, quality: AudioLevel.low);

Duration _window(SourceCandidate candidate) =>
    Duration(seconds: candidate.official ? 5 : 8);

SourceSession _underTest({
  required List<SourceCandidate> candidates,
  required SourceResolve resolve,
  required DateTime Function() now,
  Duration budget = const Duration(seconds: 25),
  Duration resolveTimeout = const Duration(seconds: 5),
  Duration Function(SourceCandidate)? resolveTimeoutFor,
  bool officialStandardOnTimeout = false,
}) => officialStandardOnTimeout
    ? OfficialStandardOnTimeoutSession(
        candidates: candidates,
        resolve: resolve,
        now: now,
        budget: budget,
        resolveTimeout: resolveTimeout,
        resolveTimeoutFor: resolveTimeoutFor,
      )
    : SourceSession(
        candidates: candidates,
        resolve: resolve,
        now: now,
        budget: budget,
        resolveTimeout: resolveTimeout,
        resolveTimeoutFor: resolveTimeoutFor,
      );

ResolvedSource _resolved(SourceCandidate candidate) => ResolvedSource(
  candidate,
  Uri.https('media.example', '/${candidate.id}.mp3'),
);

void main() {
  testWidgets('S1 缺省候选回调保持原5秒截止与迟到结果隔离', (tester) async {
    final candidate = _backup('legacy');
    final pending = Completer<ResolvedSource>();
    late CancelToken token;
    final session = _underTest(
      candidates: [candidate],
      now: tester.binding.clock.now,
      resolve: (_, current) {
        token = current;
        return pending.future;
      },
    );
    final result = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 4999));
    final beforeLimit = !result.completed && !token.isCancelled;
    await tester.pump(const Duration(milliseconds: 1));
    final atLimit = result.completed && token.isCancelled;
    pending.complete(_resolved(candidate));
    await tester.pump();
    session.cancel();

    expect(beforeLimit, isTrue);
    expect(atLimit, isTrue);
    expect(result.error, isNull);
    expect(result.value, isNull);
    expect(session.attempts.single.stage, SourceStage.failed);
  });

  testWidgets('S2 同轮官方5秒与LX8秒逐候选选择且只创建一次Token', (tester) async {
    final backup = _backup('lx');
    final deferred = <Completer<ResolvedSource>>[];
    final tokens = <CancelToken>[];
    final calls = <String>[];
    final session = _underTest(
      candidates: [_official, backup],
      now: tester.binding.clock.now,
      resolveTimeoutFor: _window,
      resolve: (candidate, token) {
        calls.add(candidate.key);
        tokens.add(token);
        final response = Completer<ResolvedSource>();
        deferred.add(response);
        return response.future;
      },
    );
    final result = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 4999));
    final officialWaiting = tokens.length == 1 && !tokens.first.isCancelled;
    await tester.pump(const Duration(milliseconds: 1));
    final officialStopped = tokens.first.isCancelled && tokens.length == 2;
    await tester.pump(const Duration(milliseconds: 7999));
    final backupWaiting = !result.completed && !tokens.last.isCancelled;
    await tester.pump(const Duration(milliseconds: 1));
    final backupStopped = result.completed && tokens.last.isCancelled;
    for (var index = 0; index < deferred.length; index++) {
      deferred[index].complete(_resolved(session.candidates[index]));
    }
    await tester.pump();
    session.cancel();

    expect(officialWaiting, isTrue);
    expect(officialStopped, isTrue);
    expect(backupWaiting, isTrue);
    expect(backupStopped, isTrue);
    expect(tokens.toSet(), hasLength(2));
    expect(calls, [_official.key, backup.key]);
    expect(result.value, isNull);
    expect(result.error, isNull);
    expect(session.attempts.map((attempt) => attempt.stage), [
      SourceStage.failed,
      SourceStage.failed,
    ]);
  });

  testWidgets('S3 元信息宿主初始化HTTP清理共6秒在8秒内只交付一次', (tester) async {
    final candidate = _backup('six-seconds');
    final phases = <String>[];
    var requests = 0;
    var cancelledBeforeCleanup = false;
    final session = _underTest(
      candidates: [candidate],
      now: tester.binding.clock.now,
      resolveTimeoutFor: _window,
      resolve: (current, token) async {
        requests++;
        try {
          await Future<void>.delayed(const Duration(seconds: 1));
          phases.add('metadata');
          await Future<void>.delayed(const Duration(seconds: 2));
          phases.add('create');
          await Future<void>.delayed(const Duration(seconds: 1));
          phases.add('bootstrap');
          await Future<void>.delayed(const Duration(seconds: 1));
          phases.add('http');
          return _resolved(current);
        } finally {
          cancelledBeforeCleanup = token.isCancelled;
          await Future<void>.delayed(const Duration(seconds: 1));
          phases.add('cleanup');
        }
      },
    );
    final result = _Result(session.next());
    await tester.pump(const Duration(seconds: 5));
    final stillResolving =
        !result.completed &&
        session.attempts.single.stage == SourceStage.resolving;
    await tester.pump(const Duration(seconds: 1));
    session.cancel();

    expect(stillResolving, isTrue);
    expect(cancelledBeforeCleanup, isFalse);
    expect(phases, ['metadata', 'create', 'bootstrap', 'http', 'cleanup']);
    expect(requests, 1);
    expect(result.completed, isTrue);
    expect(result.error, isNull);
    expect(result.value?.candidate.key, candidate.key);
    expect(session.attempts.single.stage, SourceStage.resolved);
  });

  testWidgets('S4 LX8秒硬上限取消Quick共享Token且9秒迟到地址不交付', (tester) async {
    final candidate = _backup('late');
    late CancelToken token;
    var returnedLate = false;
    var requests = 0;
    final session = _underTest(
      candidates: [candidate],
      now: tester.binding.clock.now,
      resolveTimeoutFor: _window,
      resolve: (current, currentToken) {
        token = currentToken;
        return QuickSourceTransport.run(
          token,
          () async {
            requests++;
            await Future<void>.delayed(const Duration(seconds: 9));
            returnedLate = true;
            return _resolved(current);
          },
          failedHosts: <String>{},
          timeout: _window(current),
        );
      },
    );
    final result = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 7999));
    final beforeLimit = !result.completed && !token.isCancelled;
    await tester.pump(const Duration(milliseconds: 1));
    final atLimit = result.completed && token.isCancelled;
    await tester.pump(const Duration(seconds: 1));
    session.cancel();

    expect(beforeLimit, isTrue);
    expect(atLimit, isTrue);
    expect(returnedLate, isTrue);
    expect(requests, 1);
    expect(result.error, isNull);
    expect(result.value, isNull);
    expect(session.attempts.single.stage, SourceStage.failed);
  });

  testWidgets('S5 剩余3秒小于LX8秒时3秒截止且继续不重置游标', (tester) async {
    final first = _backup('first');
    final second = _backup('second');
    final pending = Completer<ResolvedSource>();
    final calls = <String>[];
    late CancelToken token;
    final session = _underTest(
      candidates: [first, second],
      now: tester.binding.clock.now,
      budget: const Duration(seconds: 3),
      resolveTimeoutFor: _window,
      resolve: (candidate, current) {
        calls.add(candidate.id);
        if (candidate.id == first.id) {
          token = current;
          return pending.future;
        }
        return Future.value(_resolved(candidate));
      },
    );
    final firstResult = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 2999));
    final beforeDeadline = !firstResult.completed && !token.isCancelled;
    await tester.pump(const Duration(milliseconds: 1));
    final stopped =
        firstResult.completed &&
        token.isCancelled &&
        session.budgetExpired &&
        session.canContinue &&
        session.remaining == 1;
    final withoutRenew = _Result(session.next());
    await tester.pump();
    final noAutomaticRenew = withoutRenew.completed && calls.length == 1;
    session.renewBudget();
    final continued = _Result(session.next());
    await tester.pump();
    pending.complete(_resolved(first));
    await tester.pump();
    session.cancel();

    expect(beforeDeadline, isTrue);
    expect(stopped, isTrue);
    expect(noAutomaticRenew, isTrue);
    expect(firstResult.value, isNull);
    expect(continued.value?.candidate.id, second.id);
    expect(calls, [first.id, second.id]);
    expect(session.remaining, 0);
    expect([
      firstResult.error,
      withoutRenew.error,
      continued.error,
    ], everyElement(isNull));
  });

  testWidgets('S6 单轮25秒按8加8加8加1截断且续试保留完整候选', (tester) async {
    final candidates = [
      for (final id in ['A', 'B', 'C', 'D', 'E']) _backup(id),
    ];
    final pending =
        <({SourceCandidate candidate, Completer<ResolvedSource> response})>[];
    final durations = <String, Duration>{};
    final calls = <String>[];
    var lastEnabled = false;
    final session = _underTest(
      candidates: candidates,
      now: tester.binding.clock.now,
      resolveTimeoutFor: _window,
      resolve: (candidate, token) {
        calls.add(candidate.id);
        final started = tester.binding.clock.now();
        unawaited(
          token.whenCancel.then((_) {
            durations[candidate.id] = tester.binding.clock.now().difference(
              started,
            );
          }),
        );
        if (lastEnabled && candidate.id == 'E') {
          return Future.value(_resolved(candidate));
        }
        final response = Completer<ResolvedSource>();
        pending.add((candidate: candidate, response: response));
        return response.future;
      },
    );
    final firstRound = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 24999));
    final beforeDeadline = !firstRound.completed;
    await tester.pump(const Duration(milliseconds: 1));
    final expired = session.budgetExpired && firstRound.completed;
    final firstRoundRemaining = session.remaining;
    final firstRoundCalls = List<String>.of(calls);
    lastEnabled = true;
    session.renewBudget();
    final continued = _Result(session.next());
    await tester.pump();
    for (final item in pending) {
      item.response.complete(_resolved(item.candidate));
    }
    await tester.pump();
    session.cancel();

    expect(beforeDeadline, isTrue);
    expect(expired, isTrue);
    expect(firstRoundRemaining, 1);
    expect(firstRoundCalls, ['A', 'B', 'C', 'D']);
    expect(
      [
        for (final id in ['A', 'B', 'C', 'D']) durations[id],
      ],
      const [
        Duration(seconds: 8),
        Duration(seconds: 8),
        Duration(seconds: 8),
        Duration(seconds: 1),
      ],
    );
    expect(firstRound.value, isNull);
    expect(continued.value?.candidate.id, 'E');
    expect(calls, ['A', 'B', 'C', 'D', 'E']);
    expect(
      session.attempts.map((attempt) => attempt.candidate.key).toSet(),
      candidates.map((candidate) => candidate.key).toSet(),
    );
    expect(session.attempts, hasLength(candidates.length));
    expect(session.remaining, 0);
    expect([firstRound.error, continued.error], everyElement(isNull));
  });

  testWidgets('S7 LX超时保留官方标准一次前置机会且后续不重试已用官方', (tester) async {
    final slow = _backup('slow');
    final other = _backup('other');
    const officialHigh = SourceCandidate(
      id: 'official',
      name: '官方',
      quality: AudioLevel.high,
      official: true,
    );
    final pending = Completer<ResolvedSource>();
    final calls = <String>[];
    final session = _underTest(
      candidates: [slow, other, officialHigh, _official],
      now: tester.binding.clock.now,
      resolveTimeoutFor: _window,
      officialStandardOnTimeout: true,
      resolve: (candidate, _) {
        calls.add(candidate.key);
        if (candidate.key == slow.key) return pending.future;
        if (candidate.key == _official.key) {
          return Future.value(_resolved(candidate));
        }
        return Future.error(const SourceFailure('requestTimeout', '人工超时'));
      },
    );
    final firstResult = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 7999));
    final waiting = !firstResult.completed && calls.length == 1;
    await tester.pump(const Duration(milliseconds: 1));
    final remaining = _Result(session.next());
    await tester.pump();
    pending.complete(_resolved(slow));
    await tester.pump();
    session.cancel();

    expect(waiting, isTrue);
    expect(firstResult.value?.candidate.key, _official.key);
    expect(calls, [slow.key, _official.key, other.key, officialHigh.key]);
    expect(calls.where((key) => key == _official.key), hasLength(1));
    expect(remaining.value, isNull);
    expect(session.remaining, 0);
    expect([firstResult.error, remaining.error], everyElement(isNull));
  });

  testWidgets('S8 用户取消不触发官方前置也不交付迟到LX地址', (tester) async {
    final candidate = _backup('cancelled');
    final pending = Completer<ResolvedSource>();
    final calls = <String>[];
    late CancelToken token;
    final session = _underTest(
      candidates: [candidate, _official],
      now: tester.binding.clock.now,
      resolveTimeoutFor: _window,
      officialStandardOnTimeout: true,
      resolve: (current, currentToken) {
        calls.add(current.key);
        token = currentToken;
        return pending.future;
      },
    );
    final result = _Result(session.next());
    await tester.pump(const Duration(seconds: 2));
    session.cancel();
    await tester.pump();
    pending.complete(_resolved(candidate));
    await tester.pump();

    expect(result.completed, isTrue);
    expect(result.value, isNull);
    expect(result.error, isNull);
    expect(token.isCancelled, isTrue);
    expect(calls, [candidate.key]);
    expect(session.attempts.single.stage, SourceStage.cancelled);
    expect(session.canContinue, isFalse);
  });

  testWidgets('S11 LX恰耗尽本轮后官方标准只在用户续试获得原5秒且不重复', (tester) async {
    final slow = _backup('round-end');
    final other = _backup('after-official');
    final late = Completer<ResolvedSource>();
    final officialLate = Completer<ResolvedSource>();
    final calls = <String>[];
    late CancelToken officialToken;
    final session = _underTest(
      candidates: [slow, other, _official],
      now: tester.binding.clock.now,
      budget: const Duration(seconds: 8),
      resolveTimeoutFor: _window,
      officialStandardOnTimeout: true,
      resolve: (candidate, token) {
        calls.add(candidate.key);
        if (candidate.key == slow.key) return late.future;
        if (candidate.official) {
          officialToken = token;
          return officialLate.future;
        }
        return Future.value(_resolved(candidate));
      },
    );
    final firstRound = _Result(session.next());
    await tester.pump(const Duration(seconds: 8));
    final firstRoundCalls = List<String>.of(calls);
    final remainingAfterRound = session.remaining;
    final waitingForUser =
        firstRound.completed &&
        firstRound.value == null &&
        session.budgetExpired &&
        session.canContinue;
    session.renewBudget();
    final continued = _Result(session.next());
    await tester.pump(const Duration(milliseconds: 4999));
    final officialStillWaiting =
        !continued.completed && !officialToken.isCancelled;
    await tester.pump(const Duration(milliseconds: 1));
    final officialStopped = officialToken.isCancelled;
    late.complete(_resolved(slow));
    officialLate.complete(_resolved(_official));
    await tester.pump();
    session.cancel();

    expect(firstRoundCalls, [slow.key]);
    expect(remainingAfterRound, 2);
    expect(waitingForUser, isTrue);
    expect(officialStillWaiting, isTrue);
    expect(officialStopped, isTrue);
    expect(continued.value?.candidate.key, other.key);
    expect(calls, [slow.key, _official.key, other.key]);
    expect(session.attempts.map((attempt) => attempt.stage), [
      SourceStage.failed,
      SourceStage.failed,
      SourceStage.resolved,
    ]);
    expect([firstRound.error, continued.error], everyElement(isNull));
  });

  test('S9 Quick真实时钟多阶段共享初始deadline不为下一HTTP重开窗口', () async {
    final optionsSeen = <RequestOptions>[];
    final dio = Dio(BaseOptions(responseType: ResponseType.plain))
      ..httpClientAdapter = _Adapter((options, _) async {
        optionsSeen.add(options);
        return ResponseBody.fromString('fixture', 200);
      });
    QuickSourceTransport.install(dio);
    final token = CancelToken();
    addTearDown(() {
      token.cancel();
      dio.close(force: true);
    });
    await QuickSourceTransport.run(
      token,
      () async {
        await dio.get<String>('https://fixture.example/metadata');
        await Future<void>.delayed(const Duration(milliseconds: 60));
        await dio.get<String>('https://fixture.example/stream');
      },
      failedHosts: <String>{},
      timeout: const Duration(seconds: 1),
    );

    expect(optionsSeen, hasLength(2));
    final first = optionsSeen.first.receiveTimeout!;
    final second = optionsSeen.last.receiveTimeout!;
    expect(first, lessThanOrEqualTo(const Duration(seconds: 1)));
    expect(second, greaterThan(Duration.zero));
    expect(
      first - second,
      greaterThanOrEqualTo(const Duration(milliseconds: 40)),
    );
    expect(
      optionsSeen.map((options) => options.cancelToken),
      everyElement(same(token)),
    );
  });

  test('S10 Quick首请求接收同候选与Session剩余预算的较小窗口', () async {
    final candidate = _backup('limited-quick');
    final optionsSeen = <RequestOptions>[];
    final dio = Dio(BaseOptions(responseType: ResponseType.plain))
      ..httpClientAdapter = _Adapter((options, _) async {
        optionsSeen.add(options);
        return ResponseBody.fromString('fixture', 200);
      });
    QuickSourceTransport.install(dio);
    late SourceSession session;
    late CancelToken candidateToken;
    Duration? selectedWindow;
    session = _underTest(
      candidates: [candidate],
      now: () => DateTime.utc(2026, 11, 28),
      budget: const Duration(seconds: 3),
      resolveTimeoutFor: _window,
      resolve: (current, token) {
        candidateToken = token;
        final allowed = _window(current);
        selectedWindow = session.timeLeft < allowed
            ? session.timeLeft
            : allowed;
        return QuickSourceTransport.run(
          token,
          () async {
            await dio.get<String>('https://fixture.example/stream');
            return _resolved(current);
          },
          failedHosts: <String>{},
          timeout: selectedWindow!,
        );
      },
    );
    addTearDown(() {
      session.cancel();
      dio.close(force: true);
    });
    final result = await session.next();

    expect(selectedWindow, const Duration(seconds: 3));
    expect(optionsSeen, hasLength(1));
    expect(optionsSeen.single.cancelToken, same(candidateToken));
    expect(
      optionsSeen.single.receiveTimeout,
      lessThanOrEqualTo(selectedWindow!),
    );
    expect(optionsSeen.single.receiveTimeout, greaterThan(Duration.zero));
    expect(result?.candidate.key, candidate.key);
  });
}

class _Result {
  _Result(Future<ResolvedSource?> operation) {
    unawaited(
      operation.then<void>(
        (result) {
          value = result;
          completed = true;
        },
        onError: (Object failure, StackTrace stack) {
          error = failure;
          completed = true;
        },
      ),
    );
  }

  bool completed = false;
  ResolvedSource? value;
  Object? error;
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.handle);
  final Future<ResponseBody> Function(RequestOptions, Future<void>?) handle;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handle(options, cancelFuture);

  @override
  void close({bool force = false}) {}
}
