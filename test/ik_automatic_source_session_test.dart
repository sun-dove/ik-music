import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';

SourceCandidate _item(String id, [AudioLevel quality = AudioLevel.low]) =>
    SourceCandidate(
      id: id,
      name: id,
      quality: quality,
      official: id == 'official',
    );

class _Probe {
  _Probe(this.candidate, this.token);
  final SourceCandidate candidate;
  final CancelToken token;
  final result = Completer<ResolvedSource>();
  void ok([String? path]) => result.complete(
    ResolvedSource(
      candidate,
      Uri.https('media.example', '/${path ?? candidate.key}'),
    ),
  );
  void fail({bool whole = false}) => result.completeError(
    SourceFailure('refused', '该来源暂不可用', sourceWide: whole),
  );
}

class _Run {
  _Run(
    WidgetTester tester,
    List<SourceCandidate> candidates, {
    bool parallel = true,
    bool sameQuality = false,
    bool promoteStandard = false,
    Duration budget = const Duration(seconds: 30),
    Duration perItem = const Duration(seconds: 5),
    Duration Function(SourceCandidate, SourceCandidate)? hedgeDelayFor,
    void Function(SourceCandidate, Duration)? onHedge,
    Duration? Function(SourceCandidate)? firstProbeTimeoutFor,
  }) {
    session = AutomaticSourceSession(
      candidates: candidates,
      now: tester.binding.clock.now,
      allowParallel: parallel,
      sameQualityOnly: sameQuality,
      promoteOfficialStandardOnTimeout: promoteStandard,
      budget: budget,
      resolveTimeout: perItem,
      hedgeDelayFor: hedgeDelayFor,
      onHedge: onHedge,
      firstProbeTimeoutFor: firstProbeTimeoutFor,
      resolve: (candidate, token) {
        final probe = _Probe(candidate, token);
        calls.add(probe);
        return probe.result.future;
      },
    );
  }
  late final AutomaticSourceSession session;
  final calls = <_Probe>[];
  List<String> get sources => calls.map((p) => p.candidate.id).toList();
}

void main() {
  testWidgets('短探测只后置一次，其他来源先获机会后慢源完整窗口仍可成功', (tester) async {
    final run = _Run(
      tester,
      [_item('A'), _item('B'), _item('C')],
      parallel: false,
      perItem: const Duration(seconds: 8),
      firstProbeTimeoutFor: (_) => const Duration(seconds: 5),
    );
    final result = run.session.next();
    await tester.pump(const Duration(seconds: 5));
    expect(run.sources, ['A', 'B']);
    expect(run.calls.first.token.isCancelled, isTrue);
    expect(
      run.session.candidates.map((candidate) => candidate.key).toSet(),
      hasLength(3),
    );
    run.calls[1].fail();
    await tester.pump();
    expect(run.sources, ['A', 'B', 'C']);
    run.calls[2].fail();
    await tester.pump();
    expect(run.sources, ['A', 'B', 'C', 'A']);
    run.calls.first.ok('late');
    await tester.pump(const Duration(seconds: 6));
    expect(run.calls.last.token.isCancelled, isFalse);
    run.calls.last.ok('retried');
    await tester.pump();
    expect((await result)?.url.path, '/retried');
    expect(
      run.session.candidates.map((candidate) => candidate.key).toSet(),
      hasLength(3),
    );
    run.session.cancel();
  });

  testWidgets('短探测全失败有限结束，明确失败及返回坏地址均不再尝试', (tester) async {
    final run = _Run(
      tester,
      [_item('A'), _item('B'), _item('C'), _item('D')],
      parallel: false,
      budget: const Duration(seconds: 60),
      perItem: const Duration(seconds: 8),
      firstProbeTimeoutFor: (_) => const Duration(seconds: 5),
    );
    final first = run.session.next();
    run.calls[0].fail();
    await tester.pump();
    run.calls[1].ok('bad');
    await tester.pump();
    run.session.failed((await first)!, const SourceFailure('load', '无效音频'));
    final remaining = run.session.next();
    await tester.pump(const Duration(seconds: 26));
    expect(await remaining, isNull);
    expect(run.sources, ['A', 'B', 'C', 'D', 'C', 'D']);
    expect(run.session.remaining, 0);
    expect(run.session.canContinue, isFalse);
    expect(run.calls.every((probe) => probe.token.isCancelled), isTrue);
    expect(run.session.candidates, hasLength(4));
    run.session.cancel();
  });

  testWidgets('短探测后取消或总截止撤销两路，已后置者续试只有原完整机会', (tester) async {
    for (final cancelled in [true, false]) {
      final run = _Run(
        tester,
        [_item('A'), _item('B'), _item('C')],
        budget: const Duration(seconds: 6),
        perItem: const Duration(seconds: 8),
        hedgeDelayFor: (_, _) => const Duration(milliseconds: 250),
        firstProbeTimeoutFor: (_) => const Duration(seconds: 5),
      );
      final result = run.session.next();
      await tester.pump(const Duration(seconds: 5));
      expect(run.sources, ['A', 'B', 'C']);
      expect(
        run.calls.where((probe) => !probe.token.isCancelled),
        hasLength(2),
      );
      if (cancelled) run.session.cancel();
      await tester.pump(const Duration(seconds: 1));
      expect(await result, isNull);
      expect(run.calls.every((probe) => probe.token.isCancelled), isTrue);
      for (final probe in run.calls) {
        probe.ok();
      }
      await tester.pump();
      if (cancelled) {
        expect(await run.session.next(), isNull);
        expect(run.session.canContinue, isFalse);
      } else {
        expect(run.sources, ['A', 'B', 'C', 'A']);
        expect(run.session.remaining, 1);
        run.session.renewBudget();
        final retry = run.session.next();
        expect(run.sources.last, 'B');
        run.calls.last.ok('full');
        await tester.pump();
        expect((await retry)?.candidate.id, 'B');
      }
      run.session.cancel();
    }
  });

  testWidgets('已知来源返回null保持原8秒窗口且不后置', (tester) async {
    final run = _Run(
      tester,
      [_item('known')],
      perItem: const Duration(seconds: 8),
      firstProbeTimeoutFor: (_) => null,
    );
    final result = run.session.next();
    await tester.pump(const Duration(seconds: 5));
    expect(run.calls.single.token.isCancelled, isFalse);
    await tester.pump(const Duration(seconds: 3));
    expect(await result, isNull);
    expect(run.sources, ['known']);
    expect(run.session.remaining, 0);
    run.session.cancel();
  });

  testWidgets('最高音质忽略短探测，完整高档未结束时低档不能前移', (tester) async {
    final run = _Run(
      tester,
      [_item('A', AudioLevel.high), _item('B')],
      sameQuality: true,
      perItem: const Duration(seconds: 8),
      firstProbeTimeoutFor: (_) => const Duration(seconds: 5),
    );
    final result = run.session.next();
    await tester.pump(const Duration(seconds: 6));
    expect(run.sources, ['A']);
    expect(run.calls.single.token.isCancelled, isFalse);
    run.calls.single.ok();
    await tester.pump();
    expect((await result)?.candidate.quality, AudioLevel.high);
    run.session.cancel();
  });

  testWidgets('自适应探测按候选缩短等待，仍遵守同源音质和串行范围', (tester) async {
    for (final parallel in [true, false]) {
      for (final sameQuality in [true, false]) {
        final pairs = <String>[];
        final hedged = <(String, Duration)>[];
        final run = _Run(
          tester,
          [
            _item('A', AudioLevel.high),
            _item('A'),
            _item('C'),
            _item('B', AudioLevel.high),
          ],
          parallel: parallel,
          sameQuality: sameQuality,
          hedgeDelayFor: (active, backup) {
            pairs.add('${active.key}/${backup.key}');
            return const Duration(milliseconds: 250);
          },
          onHedge: (active, elapsed) => hedged.add((active.id, elapsed)),
        );
        final result = run.session.next();
        await tester.pump(const Duration(milliseconds: 249));
        expect(run.sources, ['A']);
        await tester.pump(const Duration(milliseconds: 1));
        if (parallel) {
          expect(run.sources, ['A', sameQuality ? 'B' : 'C']);
          expect(pairs, [sameQuality ? 'A:high/B:high' : 'A:high/C:low']);
          expect(hedged, [('A', const Duration(milliseconds: 250))]);
        } else {
          expect(run.sources, ['A']);
          expect(pairs, isEmpty);
          expect(hedged, isEmpty);
        }
        run.session.cancel();
        expect(await result, isNull);
      }
    }
  });

  testWidgets('自适应未知官方150毫秒成功，保持单请求且不记慢观察', (tester) async {
    final hedged = <String>[];
    final run = _Run(
      tester,
      [_item('official'), _item('B')],
      hedgeDelayFor: (active, backup) => active.official
          ? const Duration(seconds: 1)
          : const Duration(milliseconds: 250),
      onHedge: (active, _) => hedged.add(active.id),
    );
    final result = run.session.next();
    await tester.pump(const Duration(milliseconds: 150));
    run.calls.single.ok();
    await tester.pump();
    run.session.loaded((await result)!);
    run.session.confirmPlayback();
    await tester.pump(const Duration(seconds: 1));
    expect(run.sources, ['official']);
    expect(hedged, isEmpty);
    run.session.cancel();
  });

  testWidgets('自适应250毫秒前取消，备用和慢观察均不触发，迟到隔离', (tester) async {
    final hedged = <String>[];
    final run = _Run(
      tester,
      [_item('A'), _item('B')],
      hedgeDelayFor: (_, _) => const Duration(milliseconds: 250),
      onHedge: (active, _) => hedged.add(active.id),
    );
    final result = run.session.next();
    await tester.pump(const Duration(milliseconds: 200));
    run.session.cancel();
    run.calls.single.ok();
    await tester.pump(const Duration(seconds: 1));
    expect(await result, isNull);
    expect(run.sources, ['A']);
    expect(run.calls.single.token.isCancelled, isTrue);
    expect(hedged, isEmpty);
  });

  testWidgets('自适应遵守总截止，慢观察按真实启动耗时记录且到期撤销两路', (tester) async {
    for (final budgetMs in [200, 500]) {
      final observed = <Duration>[];
      final run = _Run(
        tester,
        [_item('A'), _item('B'), _item('C')],
        budget: Duration(milliseconds: budgetMs),
        hedgeDelayFor: (_, _) => const Duration(milliseconds: 250),
        onHedge: (_, elapsed) => observed.add(elapsed),
      );
      final result = runZoned(
        run.session.next,
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) =>
              parent.createTimer(
                zone,
                duration == const Duration(milliseconds: 250)
                    ? const Duration(milliseconds: 325)
                    : duration,
                callback,
              ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 325));
      expect(run.sources, budgetMs == 200 ? ['A'] : ['A', 'B']);
      expect(
        observed,
        budgetMs == 200 ? isEmpty : [const Duration(milliseconds: 325)],
      );
      await tester.pump(const Duration(milliseconds: 175));
      expect(await result, isNull);
      expect(run.calls.every((probe) => probe.token.isCancelled), isTrue);
      expect(run.session.remaining, budgetMs == 200 ? 2 : 1);
      run.session.cancel();
    }
  });

  testWidgets('快官方150毫秒返回，后续时间内没有备用请求', (tester) async {
    final run = _Run(tester, [_item('official'), _item('B')]);
    final result = run.session.next();
    await tester.pump(const Duration(milliseconds: 150));
    run.calls.single.ok();
    await tester.pump();
    final source = (await result)!;
    run.session.loaded(source);
    run.session.confirmPlayback();
    await tester.pump(const Duration(seconds: 2));
    expect(run.sources, ['official']);
    run.session.cancel();
  });

  testWidgets('官方立即拒绝，A挂起时B在1秒开始，点播1.3秒拿到B', (tester) async {
    final run = _Run(tester, [
      _item('official'),
      _item('A'),
      _item('B'),
      _item('C'),
    ]);
    final result = run.session.next();
    run.calls.single.fail();
    await tester.pump();
    expect(run.sources, ['official', 'A']);
    await tester.pump(const Duration(milliseconds: 999));
    expect(run.sources, ['official', 'A']);
    await tester.pump(const Duration(milliseconds: 1));
    expect(run.sources, ['official', 'A', 'B']);
    await tester.pump(const Duration(milliseconds: 300));
    run.calls.last.ok();
    await tester.pump();
    expect((await result)?.candidate.id, 'B');
    expect(run.sources, ['official', 'A', 'B']);
    run.session.cancel();
  });

  testWidgets('只交付一个地址，加载失败后使用已准备好的备用，不再次请求', (tester) async {
    final run = _Run(tester, [_item('A'), _item('B'), _item('C')]);
    final first = run.session.next();
    await tester.pump(const Duration(seconds: 1));
    expect(run.sources, ['A', 'B']);
    run.calls.last.ok();
    run.calls.first.ok();
    await tester.pump();
    final b = (await first)!;
    expect(b.candidate.id, 'B');
    expect(await run.session.next(), isNull);
    run.session.failed(b, const SourceFailure('load', '不能解码'));
    final a = (await run.session.next())!;
    expect(a.candidate.id, 'A');
    expect(run.sources, ['A', 'B']);
    run.session.cancel();
  });

  testWidgets('同地址不能二次加载，不同URL可接手，候选键不重试', (tester) async {
    final run = _Run(tester, [_item('A'), _item('B'), _item('B'), _item('C')]);
    final first = run.session.next();
    await tester.pump(const Duration(seconds: 1));
    expect(run.sources, ['A', 'B']);
    run.calls.first.ok('same');
    run.calls.last.ok('same');
    await tester.pump();
    run.session.failed((await first)!, const SourceFailure('load', '无效音频'));
    final next = run.session.next();
    await tester.pump();
    expect(run.sources, ['A', 'B', 'C']);
    run.calls.last.ok();
    await tester.pump();
    expect((await next)?.candidate.id, 'C');
    run.session.cancel();
  });

  testWidgets('最高可用不跨档抢占，低档等待同档解码失败才开始', (tester) async {
    final run = _Run(tester, [
      _item('A', AudioLevel.high),
      _item('B', AudioLevel.high),
      _item('C'),
    ], sameQuality: true);
    final first = run.session.next();
    await tester.pump(const Duration(seconds: 1));
    expect(run.sources, ['A', 'B']);
    run.calls.first.ok();
    run.calls.last.fail();
    await tester.pump(const Duration(seconds: 2));
    expect(run.sources, ['A', 'B']);
    run.session.failed((await first)!, const SourceFailure('load', '打不开'));
    final next = run.session.next();
    expect(run.sources, ['A', 'B', 'C']);
    run.calls.last.ok();
    await tester.pump();
    expect((await next)?.candidate.id, 'C');
    run.session.cancel();
  });

  testWidgets('不同来源可跨档，同源不并发，源级失败跳过其余档', (tester) async {
    final run = _Run(tester, [
      _item('A', AudioLevel.high),
      _item('A'),
      _item('B'),
    ]);
    final first = run.session.next();
    await tester.pump(const Duration(seconds: 1));
    expect(run.sources, ['A', 'B']);
    run.calls.first.fail(whole: true);
    await tester.pump();
    run.calls.last.fail();
    await tester.pump();
    expect(await first, isNull);
    expect(run.sources, ['A', 'B']);
    expect(run.session.remaining, 0);
    expect(run.session.canContinue, isFalse);
    run.session.cancel();
  });

  testWidgets('30秒截止关闭在途请求，重试起点是未试来源，迟到地址隔离', (tester) async {
    final run = _Run(tester, [
      _item('A'),
      _item('B'),
      _item('C'),
    ], perItem: const Duration(seconds: 40));
    final first = run.session.next();
    await tester.pump(const Duration(seconds: 29, milliseconds: 999));
    expect(run.sources, ['A', 'B']);
    expect(run.calls.every((p) => !p.token.isCancelled), isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(await first, isNull);
    expect(run.calls.every((p) => p.token.isCancelled), isTrue);
    expect(run.session.remaining, 1);
    expect(run.session.canContinue, isTrue);
    run.session.renewBudget();
    final second = run.session.next();
    for (final probe in run.calls) {
      probe.ok();
    }
    await tester.pump();
    expect((await second)?.candidate.id, 'C');
    expect(run.sources, ['A', 'B', 'C']);
    run.session.cancel();
  });

  testWidgets('关闭并发后不探测；单次超时取消令牌，下一项立即启动', (tester) async {
    final run = _Run(tester, [_item('A'), _item('B')], parallel: false);
    final first = run.session.next();
    await tester.pump(const Duration(milliseconds: 4999));
    expect(run.sources, ['A']);
    await tester.pump(const Duration(milliseconds: 1));
    expect(run.calls.first.token.isCancelled, isTrue);
    expect(run.sources, ['A', 'B']);
    run.calls.first.ok();
    run.calls.last.ok();
    await tester.pump();
    expect((await first)?.candidate.id, 'B');
    run.session.cancel();
  });

  testWidgets('取消同时中断两路，在途结果和未试来源均不能继续', (tester) async {
    final run = _Run(tester, [_item('A'), _item('B'), _item('C')]);
    final first = run.session.next();
    await tester.pump(const Duration(seconds: 1));
    expect(run.sources, ['A', 'B']);
    run.session.cancel();
    expect(run.calls.every((p) => p.token.isCancelled), isTrue);
    for (final probe in run.calls) {
      probe.ok();
    }
    await tester.pump(const Duration(seconds: 31));
    expect(await first, isNull);
    expect(await run.session.next(), isNull);
    expect(run.session.canContinue, isFalse);
    expect(run.sources, ['A', 'B']);
  });

  for (final alreadyReady in [true, false]) {
    testWidgets('确认起播后若再发生故障，使用${alreadyReady ? '已就绪的A' : '未试的C'}', (
      tester,
    ) async {
      final run = _Run(tester, [_item('A'), _item('B'), _item('C')]);
      final first = run.session.next();
      await tester.pump(const Duration(seconds: 1));
      run.calls.last.ok();
      if (alreadyReady) run.calls.first.ok();
      await tester.pump();
      final playing = (await first)!;
      run.session.loaded(playing);
      run.session.confirmPlayback();
      expect(run.calls.first.token.isCancelled, isTrue);
      if (!alreadyReady) run.calls.first.ok();
      await tester.pump(const Duration(seconds: 31));
      run.session.failed(playing, const SourceFailure('playback', '媒体中断'));
      run.session.renewBudget();
      final replacement = run.session.next();
      if (!alreadyReady) run.calls.last.ok();
      await tester.pump();
      expect((await replacement)?.candidate.id, alreadyReady ? 'A' : 'C');
      expect(run.sources, alreadyReady ? ['A', 'B'] : ['A', 'B', 'C']);
      run.session.cancel();
    });
  }

  testWidgets('原官方标准保底只在已开启的跨档模式和备用超时后前移', (tester) async {
    for (final strict in [false, true]) {
      final run = _Run(
        tester,
        [
          _item('A', AudioLevel.high),
          _item('C', AudioLevel.high),
          _item('B'),
          _item('official'),
        ],
        sameQuality: strict,
        parallel: false,
        promoteStandard: true,
      );
      final first = run.session.next();
      await tester.pump(const Duration(seconds: 5));
      expect(run.sources, ['A', strict ? 'C' : 'official']);
      run.calls.last.ok();
      await tester.pump();
      expect((await first)?.candidate.id, strict ? 'C' : 'official');
      run.session.cancel();
    }
  });

  testWidgets('媒体加载失败立即补位；重复索取时只有一个消费者获得地址', (tester) async {
    final run = _Run(tester, [_item('A'), _item('B'), _item('C')]);
    final first = run.session.next();
    final duplicate = run.session.next();
    await tester.pump(const Duration(seconds: 1));
    run.calls.last.ok();
    await tester.pump();
    final playing = (await first)!;
    expect(await duplicate, isNull);
    run.session.failed(playing, const SourceFailure('load', '不能解码'));
    final next = run.session.next();
    expect(run.sources, ['A', 'B', 'C']);
    expect(run.calls.where((p) => !p.token.isCancelled).length, 2);
    run.calls.last.ok();
    await tester.pump();
    expect((await next)?.candidate.id, 'C');
    run.session.cancel();
  });

  testWidgets('最高可用的输入被热记录交错时仍先穷尽当前档', (tester) async {
    final run = _Run(tester, [
      _item('A', AudioLevel.high),
      _item('B'),
      _item('C', AudioLevel.high),
    ], sameQuality: true);
    final first = run.session.next();
    run.calls.first.fail();
    await tester.pump();
    expect(run.sources, ['A', 'C']);
    run.calls.last.ok();
    await tester.pump();
    expect((await first)?.candidate.id, 'C');
    run.session.cancel();
  });

  testWidgets('返回30秒到期的同一时刻，两个旧令牌都已取消，再续试只取未试者', (tester) async {
    final run = _Run(tester, [
      _item('A'),
      _item('B'),
      _item('C'),
    ], perItem: const Duration(seconds: 40));
    final oldTokensAtDeadline = <bool>[];
    final result = run.session.next().then((_) {
      oldTokensAtDeadline.addAll(run.calls.map((p) => p.token.isCancelled));
      run.session.renewBudget();
      return run.session.next();
    });
    await tester.pump(const Duration(seconds: 30));
    expect(oldTokensAtDeadline, [true, true]);
    expect(run.sources, ['A', 'B', 'C']);
    for (final probe in run.calls) {
      probe.ok();
    }
    await tester.pump();
    expect((await result)?.candidate.id, 'C');
    run.session.cancel();
  });

  testWidgets('毫秒计时器向下取整时，截止前半毫秒仍保留未试游标', (tester) async {
    final run = _Run(
      tester,
      [_item('A'), _item('B'), _item('C')],
      budget: const Duration(microseconds: 3050500),
      perItem: const Duration(seconds: 10),
    );
    final result = runZoned(
      run.session.next,
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) =>
            parent.createTimer(
              zone,
              Duration(milliseconds: duration.inMilliseconds),
              callback,
            ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 3050));
    expect(run.sources, ['A', 'B']);
    expect(run.calls.every((p) => !p.token.isCancelled), isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(await result, isNull);
    expect(run.session.remaining, 1);
    expect(run.calls.every((p) => p.token.isCancelled), isTrue);
    run.session.cancel();
  });

  testWidgets('媒体失败时已过总截止，索取下一源立即撤销在途请求', (tester) async {
    var now = DateTime(2026);
    final calls = <_Probe>[];
    final session = AutomaticSourceSession(
      candidates: [_item('A'), _item('B'), _item('C')],
      now: () => now,
      resolveTimeout: const Duration(seconds: 40),
      resolve: (candidate, token) {
        final probe = _Probe(candidate, token);
        calls.add(probe);
        return probe.result.future;
      },
    );
    final first = session.next();
    await tester.pump(const Duration(seconds: 1));
    calls.last.ok();
    await tester.pump();
    final source = (await first)!;
    now = now.add(const Duration(seconds: 30));
    session.failed(source, const SourceFailure('load', '打开超时'));
    expect(await session.next(), isNull);
    expect(calls.first.token.isCancelled, isTrue);
    session.renewBudget();
    final replacement = session.next();
    expect(calls.map((probe) => probe.candidate.id), ['A', 'B', 'C']);
    calls.first.ok();
    calls.last.ok();
    await tester.pump();
    expect((await replacement)?.candidate.id, 'C');
    session.cancel();
  });
}
