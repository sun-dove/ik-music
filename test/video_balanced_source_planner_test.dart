import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/source_candidates_v3.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';

Song _song(String id, [PlatformType platform = PlatformType.qq]) =>
    Song(id: id, platform: platform, name: '同名歌曲', artists: const []);

class _Fixture {
  DateTime now = DateTime.utc(2026, 11, 26);
  final bool rotateColdSources;
  late final planner = BalancedSourcePlanner(
    now: () => now,
    rotateColdSources: rotateColdSources,
  );
  SourceCollection policy = const SourceCollection(
    autoSwitch: true,
    sourceFirst: true,
  );

  _Fixture({
    this.rotateColdSources = false,
    List<String> sources = const ['A', 'B', 'C'],
  }) {
    for (final id in sources) {
      policy = policy.upsert(
        LxSourceConfig(
          name: id,
          version: '1',
          origin: Uri.parse('https://example.com/$id.js'),
          sha256: id,
          script: 'fixture',
          enabled: true,
          sources: const {
            'tx': ['128k', '320k', 'flac', 'flac24bit'],
            'kg': ['128k', '320k', 'flac', 'flac24bit'],
          },
        ),
      );
    }
  }

  List<SourceCandidate> eligible(Song song) => buildSourceCandidatesV3(
    song,
    AudioLevel.low,
    policy.copyWith(highestQuality: true),
  );
  List<SourceCandidate> plan(Song song) =>
      planner.plan(song, policy, eligible(song));
  void advance(Duration by) => now = now.add(by);
  void Function() start(Song song, String source, AudioLevel level) {
    final candidate = plan(song)
        .singleWhere((c) => c.name == source && c.quality == level);
    return planner.beginAttempt(song, candidate);
  }

  void heard(Song song, String source, AudioLevel level, int ms) {
    final heard = start(song, source, level);
    advance(Duration(milliseconds: ms));
    heard();
  }
}

void main() {
  test('持久记忆仅在真实起播回执后保存，重启后优先备用且不提前官方探测', () {
    final f = _Fixture();
    f.policy = f.policy.copyWith(sourceFirst: false);
    final song = _song('first');
    final candidates = buildSourceCandidatesV3(song, AudioLevel.low, f.policy);
    final saved = <Map<String, Object?>>[];
    f.planner.enablePersistentHistory(null, f.policy, saved.add);
    final c = candidates.firstWhere((candidate) => candidate.name == 'C');
    final heard = f.planner.beginAttempt(song, c);
    expect(saved.last['entries'], isEmpty);
    expect(saved, hasLength(1));
    heard();
    heard();
    f.planner.beginAttempt(song, candidates.first)();
    expect(saved, hasLength(2));
    final record = (saved.last['entries'] as List).single as Map;
    expect(
      record.keys,
      unorderedEquals(['platform', 'sourceId', 'quality', 'heardAtMs']),
    );
    expect(record['sourceId'], c.id);
    expect(saved.last['fingerprint'], matches(RegExp(r'^[a-f0-9]{64}$')));
    final restored = BalancedSourcePlanner(now: () => f.now);
    restored.enablePersistentHistory(saved.last, f.policy, (_) {});
    expect(restored.hasRecentSourceSuccess(song, c), isTrue);
    final ordered = restored.orderAdaptiveBackups(
      _song('next'),
      f.policy,
      candidates,
      keepQualityOrder: true,
    );
    expect(ordered.first, same(candidates.first));
    expect(ordered.skip(1).map((candidate) => candidate.name), ['C', 'A', 'B']);
    expect(
      restored.adaptiveHedgeDelay(
        _song('next'),
        ordered.first,
        c,
        fallback: const Duration(seconds: 1),
      ),
      const Duration(seconds: 1),
    );
    expect(
      restored.orderAdaptiveBackups(
        _song('other', PlatformType.kugou),
        f.policy,
        candidates,
        keepQualityOrder: true,
      ),
      candidates,
    );
  });

  test('持久记忆24小时失效，异常未来时间和未知来源不会恢复', () {
    final f = _Fixture();
    f.policy = f.policy.copyWith(sourceFirst: false);
    final song = _song('age');
    final candidates = buildSourceCandidatesV3(song, AudioLevel.low, f.policy);
    final saved = <Map<String, Object?>>[];
    f.planner.enablePersistentHistory(null, f.policy, saved.add);
    final c = candidates.last;
    f.planner.beginAttempt(song, c)();
    final valid = saved.last;
    f.advance(const Duration(hours: 23));
    final restored = BalancedSourcePlanner(now: () => f.now);
    restored.enablePersistentHistory(valid, f.policy, (_) {});
    expect(restored.hasRecentSourceSuccess(song, c), isTrue);
    expect(
      restored.orderAdaptiveBackups(
        song,
        f.policy,
        candidates,
        keepQualityOrder: true,
      )[1],
      c,
    );
    f.advance(const Duration(hours: 1));
    expect(restored.hasRecentSourceSuccess(song, c), isFalse);
    expect(
      restored.orderAdaptiveBackups(
        song,
        f.policy,
        candidates,
        keepQualityOrder: true,
      ),
      candidates,
    );
    final invalid = {
      ...valid,
      'entries': [
        ...(valid['entries'] as List),
        {
          'platform': 'qq',
          'sourceId': c.id,
          'quality': 'low',
          'heardAtMs': f.now
              .add(const Duration(minutes: 1))
              .millisecondsSinceEpoch,
        },
        {
          'platform': 'qq',
          'sourceId': 'missing',
          'quality': 'low',
          'heardAtMs': f.now.millisecondsSinceEpoch,
        },
        {
          'platform': 'missing',
          'sourceId': c.id,
          'quality': 'low',
          'heardAtMs': f.now.millisecondsSinceEpoch,
        },
      ],
    };
    restored.enablePersistentHistory(invalid, f.policy, saved.add);
    expect(saved.last['entries'], isEmpty);
    expect(restored.hasRecentSourceSuccess(song, c), isFalse);
  });

  test('配置及账号清空按快照通知，迟到回执不能重新写回旧成功', () {
    final f = _Fixture();
    final song = _song('clear');
    final saved = <Map<String, Object?>>[];
    f.planner.enablePersistentHistory(null, f.policy, saved.add);
    final candidate = f
        .eligible(song)
        .firstWhere((candidate) => candidate.name == 'C');
    f.planner.beginAttempt(song, candidate)();
    final before = saved.last;
    final stale = f.planner.beginAttempt(_song('late'), candidate);
    f.planner.clear();
    stale();
    expect(saved.last['entries'], isEmpty);
    expect(before['entries'], hasLength(1));
    f.planner.beginAttempt(song, candidate)();
    final changed = f.policy.copyWith(preferredId: candidate.id);
    f.planner.configure(changed);
    expect(saved.last['entries'], isEmpty);
    expect(saved.last['fingerprint'], isNot(before['fingerprint']));
    final restored = BalancedSourcePlanner(now: () => f.now);
    restored.enablePersistentHistory(before, changed, saved.add);
    expect(saved.last['entries'], isEmpty);
  });

  test('单档撤销精确清理持久记忆，源级失败清除本平台全部档位', () {
    final f = _Fixture();
    final song = _song('forget');
    final saved = <Map<String, Object?>>[];
    f.planner.enablePersistentHistory(null, f.policy, saved.add);
    final candidates = f.eligible(song);
    final low = candidates.singleWhere(
      (candidate) =>
          candidate.name == 'C' && candidate.quality == AudioLevel.low,
    );
    final high = candidates.singleWhere(
      (candidate) =>
          candidate.name == 'C' && candidate.quality == AudioLevel.high,
    );
    f.planner.beginAttempt(song, low)();
    f.planner.beginAttempt(song, high)();
    f.planner.beginAttempt(_song('kg', PlatformType.kugou), low)();
    expect(saved.last['entries'], hasLength(3));
    f.planner.forgetSuccess(song, low);
    expect(saved.last['entries'], hasLength(2));
    f.planner.observeSourceFailure(
      song,
      high,
      const SourceFailure('quality', '单档不可用'),
    );
    expect(saved.last['entries'], hasLength(2));
    f.planner.observeSourceFailure(
      song,
      high,
      const SourceFailure('script', '源不可用', sourceWide: true),
    );
    final remaining = (saved.last['entries'] as List).single as Map;
    expect(remaining['platform'], 'kugou');
    expect(f.planner.hasRecentSourceSuccess(song, high), isFalse);
  });

  test('恢复保留本次已听记录，最高与固定音质和关闭自动切换守原约束', () {
    final f = _Fixture();
    f.policy = f.policy.copyWith(sourceFirst: false);
    final song = _song('already');
    final candidates = f.eligible(song);
    f.planner.configure(f.policy);
    final c = candidates.singleWhere(
      (candidate) =>
          candidate.name == 'C' && candidate.quality == AudioLevel.low,
    );
    f.planner.beginAttempt(song, c)();
    final saved = <Map<String, Object?>>[];
    f.planner.enablePersistentHistory(null, f.policy, saved.add);
    expect(saved.last['entries'], hasLength(1));
    final ordered = f.planner.orderAdaptiveBackups(
      song,
      f.policy,
      candidates,
      keepQualityOrder: true,
    );
    expect(
      ordered.map((candidate) => candidate.quality.index).toList(),
      candidates.map((candidate) => candidate.quality.index).toList(),
    );
    final fixed = buildSourceCandidatesV3(song, AudioLevel.high, f.policy);
    expect(
      f.planner.orderAdaptiveBackups(
        song,
        f.policy,
        fixed,
        keepQualityOrder: true,
      ),
      fixed,
    );
    final disabled = f.policy.copyWith(autoSwitch: false);
    expect(
      f.planner.orderAdaptiveBackups(
        song,
        disabled,
        candidates,
        keepQualityOrder: false,
      ),
      candidates,
    );
    expect(saved.last['entries'], isEmpty);
  });

  test('持久记忆按来源平台档位去重，最多保留最近32项', () {
    final f = _Fixture(sources: List.generate(35, (index) => 'S$index'));
    final song = _song('bounded');
    final saved = <Map<String, Object?>>[];
    f.planner.enablePersistentHistory(null, f.policy, saved.add);
    final candidates = buildSourceCandidatesV3(
      song,
      AudioLevel.low,
      f.policy,
    ).where((candidate) => !candidate.official).toList();
    for (final candidate in candidates) {
      f.advance(const Duration(seconds: 1));
      f.planner.beginAttempt(song, candidate)();
    }
    final entries = saved.last['entries'] as List;
    expect(entries, hasLength(32));
    expect(
      entries.map((entry) => (entry as Map)['sourceId']),
      candidates.skip(3).map((candidate) => candidate.id),
    );
    f.planner.beginAttempt(_song('other'), candidates.last)();
    expect(saved.last['entries'], hasLength(32));
  });

  test('自适应等待保留快速官方，第三方或近期可靠备用提前到250毫秒', () {
    final fixture = _Fixture();
    final song = _song('adaptive');
    final candidates = fixture.plan(song);
    final official = candidates.firstWhere((candidate) => candidate.official);
    final backup = candidates.firstWhere((candidate) => candidate.name == 'B');
    Duration delay(SourceCandidate active) =>
        fixture.planner.adaptiveHedgeDelay(
          song,
          active,
          backup,
          fallback: const Duration(seconds: 1),
        );
    expect(delay(official), const Duration(seconds: 1));
    expect(delay(backup), const Duration(milliseconds: 250));
    fixture.planner.observeSlowSource(
      song,
      official,
      const Duration(milliseconds: 250),
    );
    expect(delay(official), const Duration(seconds: 1));
    fixture.planner.observeSlowSource(
      song,
      official,
      const Duration(seconds: 1),
    );
    expect(delay(official), const Duration(milliseconds: 250));
    fixture.advance(const Duration(minutes: 3));
    expect(delay(official), const Duration(seconds: 1));
    fixture.planner.beginAttempt(song, backup)();
    expect(delay(official), const Duration(milliseconds: 250));
    fixture.advance(const Duration(minutes: 6));
    expect(delay(official), const Duration(seconds: 1));
  });

  test('跨歌成功备用提前，其他平台和过期记录不影响顺序', () {
    final fixture = _Fixture();
    fixture.policy = fixture.policy.copyWith(sourceFirst: false);
    final firstSong = _song('first');
    final nextSong = _song('next');
    final candidates = buildSourceCandidatesV3(
      nextSong,
      AudioLevel.low,
      fixture.policy,
    );
    fixture.planner.configure(fixture.policy);
    final success = candidates.firstWhere((candidate) => candidate.name == 'C');
    fixture.planner.beginAttempt(firstSong, success)();
    List<String> names(Song song) => fixture.planner
        .orderAdaptiveBackups(
          song,
          fixture.policy,
          candidates,
          keepQualityOrder: true,
        )
        .map((candidate) => candidate.name)
        .toList();
    expect(names(nextSong).skip(1), ['C', 'A', 'B']);
    expect(names(_song('other', PlatformType.kugou)).skip(1), ['A', 'B', 'C']);
    fixture.advance(const Duration(minutes: 6));
    expect(names(nextSong).skip(1), ['A', 'B', 'C']);
  });

  test('源级失败暂时后置可恢复，普通歌曲失败和关闭自动切换保留顺序', () {
    final fixture = _Fixture();
    fixture.policy = fixture.policy.copyWith(sourceFirst: false);
    final song = _song('failure');
    final candidates = buildSourceCandidatesV3(
      song,
      AudioLevel.low,
      fixture.policy,
    );
    fixture.planner.configure(fixture.policy);
    final a = candidates.firstWhere((candidate) => candidate.name == 'A');
    List<String> names() => fixture.planner
        .orderAdaptiveBackups(
          song,
          fixture.policy,
          candidates,
          keepQualityOrder: true,
        )
        .map((candidate) => candidate.name)
        .toList();
    fixture.planner.observeSourceFailure(
      song,
      a,
      const SourceFailure('quality', '档位不可用'),
    );
    expect(names().skip(1), ['A', 'B', 'C']);
    fixture.planner.beginAttempt(song, a)();
    fixture.planner.observeSourceFailure(
      song,
      a,
      const SourceFailure('script', '启动失败', sourceWide: true),
    );
    expect(names().skip(1), ['B', 'C', 'A']);
    expect(fixture.planner.hasRecentSourceSuccess(song, a), isFalse);
    fixture.advance(const Duration(minutes: 3));
    expect(names().skip(1), ['A', 'B', 'C']);
    fixture.policy = fixture.policy.copyWith(autoSwitch: false);
    expect(names(), candidates.map((candidate) => candidate.name));
  });

  test('最高音质分组不被低档热命中抢占，首选与候选集合完整', () {
    final fixture = _Fixture();
    fixture.policy = fixture.policy.copyWith(
      sourceFirst: false,
      highestQuality: true,
    );
    final song = _song('quality');
    final candidates = fixture.eligible(song);
    fixture.planner.configure(fixture.policy);
    final low = candidates.firstWhere(
      (candidate) =>
          candidate.name == 'C' && candidate.quality == AudioLevel.low,
    );
    fixture.planner.beginAttempt(_song('other'), low)();
    final cHigh = candidates.firstWhere(
      (candidate) =>
          candidate.name == 'C' && candidate.quality == AudioLevel.high,
    );
    final b = candidates.firstWhere(
      (candidate) =>
          candidate.name == 'B' && candidate.quality == AudioLevel.low,
    );
    fixture.planner.beginAttempt(_song('other'), b)();
    fixture.planner.beginAttempt(_song('other'), cHigh)();
    final balanced = fixture.planner.orderAdaptiveBackups(
      song,
      fixture.policy,
      candidates,
      keepQualityOrder: false,
    );
    expect(balanced.take(3).map((candidate) => candidate.name), [
      'QQ音乐',
      'C',
      'B',
    ]);
    final ordered = fixture.planner.orderAdaptiveBackups(
      song,
      fixture.policy,
      candidates,
      keepQualityOrder: true,
    );
    expect(ordered.first, same(candidates.first));
    expect(
      ordered.map((candidate) => candidate.key).toSet(),
      candidates.map((candidate) => candidate.key).toSet(),
    );
    expect(ordered.length, candidates.length);
    expect(
      ordered.map((candidate) => candidate.quality.index).toList(),
      ordered.map((candidate) => candidate.quality.index).toList()
        ..sort((a, b) => b.compareTo(a)),
    );
    fixture.planner.configure(fixture.policy.copyWith(preferredId: low.id));
    expect(
      fixture.planner.adaptiveHedgeDelay(
        song,
        candidates.first,
        low,
        fallback: const Duration(seconds: 1),
      ),
      const Duration(seconds: 1),
    );
  });

  test('官方标准保底受真实解析时限触发，迟到结果不能覆盖官方', () async {
    final fixture = _Fixture(rotateColdSources: true);
    final lateResponse = Completer<ResolvedSource>();
    final cancelled = Completer<void>();
    final planned = fixture.plan(_song('pending-backup'));
    final session = OfficialStandardOnTimeoutSession(
      candidates: planned,
      resolveTimeout: const Duration(milliseconds: 30),
      budget: const Duration(seconds: 15),
      resolve: (candidate, token) {
        if (!candidate.official) {
          unawaited(
            token.whenCancel.then((_) {
              if (!cancelled.isCompleted) cancelled.complete();
            }),
          );
          return lateResponse.future;
        }
        return Future.value(
          ResolvedSource(candidate, Uri.parse('https://example.com/official')),
        );
      },
    );
    addTearDown(session.cancel);
    final result = await session.next();
    expect(result?.candidate.quality, AudioLevel.low);
    await cancelled.future;
    lateResponse.complete(
      ResolvedSource(planned.first, Uri.parse('https://example.com/late')),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.attempts.map((attempt) => attempt.stage), [
      SourceStage.failed,
      SourceStage.resolved,
    ]);
    expect(session.attempts.last.candidate.official, isTrue);
  });

  for (final allowOfficialStandard in [true, false]) {
    test('官方标准保底${allowOfficialStandard ? '已获' : '未获'}资格：耗尽时全量不丢不重', () async {
      final fixture = _Fixture(rotateColdSources: true);
      final planned = fixture
          .plan(_song('all-unavailable'))
          .where(
            (candidate) =>
                allowOfficialStandard ||
                !candidate.official ||
                candidate.quality != AudioLevel.low,
          )
          .toList();
      final session = OfficialStandardOnTimeoutSession(
        candidates: List.unmodifiable(planned),
        resolve: (candidate, _) async {
          throw candidate.official
              ? const SourceFailure('unavailable', '官方不可用')
              : const SourceFailure('requestTimeout', '备用请求超时');
        },
      );
      addTearDown(session.cancel);
      expect(await session.next(), isNull);
      expect(session.remaining, 0);
      expect(session.canContinue, isFalse);
      expect(session.attempts, hasLength(planned.length));
      expect(
        session.attempts.map((attempt) => attempt.candidate.key).toSet(),
        planned.map((candidate) => candidate.key).toSet(),
      );
      expect(
        session.attempts[1].candidate.label,
        allowOfficialStandard ? 'QQ音乐 · 标准' : 'B · 极高',
      );
      expect(session.summary, contains('备用请求超时'));
      expect(session.summary, contains('官方不可用'));
    });
  }

  test('官方标准保底：待取流时取消不会发起官方请求', () async {
    final fixture = _Fixture(rotateColdSources: true);
    final pending = Completer<ResolvedSource>();
    final session = OfficialStandardOnTimeoutSession(
      candidates: fixture.plan(_song('cancelled')),
      resolve: (_, _) => pending.future,
    );
    final result = session.next();
    session.cancel();
    expect(await result, isNull);
    expect(session.canContinue, isFalse);
    expect(session.attempts.single.stage, SourceStage.cancelled);
    expect(session.attempts.single.candidate.official, isFalse);
  });

  for (final expireFirstRound in [false, true]) {
    test('备用超时后官方标准${expireFirstRound ? '在用户续试时优先' : '在同轮获得机会'}', () async {
      final fixture = _Fixture(
        rotateColdSources: true,
        sources: ['A', 'B', 'C', 'D'],
      );
      final song = _song('official-fallback');
      final planned = fixture.plan(song);
      final originalKeys = planned.map((candidate) => candidate.key).toList();
      final session = OfficialStandardOnTimeoutSession(
        candidates: List.unmodifiable(planned),
        budget: const Duration(seconds: 15),
        resolveTimeout: const Duration(seconds: 5),
        now: () => fixture.now,
        resolve: (candidate, _) async {
          if (candidate.official && candidate.quality == AudioLevel.low) {
            fixture.advance(const Duration(milliseconds: 250));
            return ResolvedSource(
              candidate,
              Uri.parse('https://example.com/ok'),
            );
          }
          if (expireFirstRound && candidate.name != 'C') {
            fixture.advance(const Duration(seconds: 5));
            throw const SourceFailure('quality', '该档不可用');
          }
          fixture.advance(const Duration(seconds: 5));
          throw const SourceFailure('timeout', '备用解析超时');
        },
      );
      addTearDown(session.cancel);
      final start = fixture.now;
      var result = await session.next();
      if (expireFirstRound) {
        expect(result, isNull);
        expect(session.budgetExpired && session.canContinue, isTrue);
        expect(session.remaining, planned.length - 3);
        session.renewBudget();
        result = await session.next();
      }
      expect(session.attempts.map((attempt) => attempt.candidate.label), [
        'A · 无损',
        if (expireFirstRound) ...['B · 极高', 'C · 标准'],
        'QQ音乐 · 标准',
      ]);
      expect(result?.candidate.official, isTrue);
      expect(session.attempts.last.stage, SourceStage.resolved);
      expect(
        fixture.now.difference(start).inMilliseconds,
        expireFirstRound ? 15250 : 5250,
      );
      expect(planned.map((candidate) => candidate.key), originalKeys);
    });
  }

  for (final renew in [false, true]) {
    test('冷首听跨来源轮换：${renew ? '首轮超时后从下一来源续试' : '一轮内触达可播普通档'}', () async {
      final fixture = _Fixture(
        rotateColdSources: true,
        sources: ['A', 'B', 'C', 'D'],
      );
      final song = _song('cold-sources');
      final planned = fixture.plan(song);
      final original = fixture.eligible(song);
      expect(
        planned.map((c) => c.key).toSet(),
        original.map((c) => c.key).toSet(),
      );
      expect(planned.length, original.length);
      final session = SourceSession(
        candidates: planned,
        budget: const Duration(seconds: 15),
        resolveTimeout: const Duration(seconds: 5),
        now: () => fixture.now,
        resolve: (candidate, _) async {
          if (candidate.name == 'D' && candidate.quality == AudioLevel.high) {
            fixture.advance(const Duration(milliseconds: 400));
            return ResolvedSource(
              candidate,
              Uri.parse('https://example.com/ok'),
            );
          }
          if (!renew &&
              candidate.name == 'B' &&
              candidate.quality == AudioLevel.high) {
            fixture.advance(const Duration(milliseconds: 100));
            throw const SourceFailure('permission', '请求地址不被允许');
          }
          fixture.advance(const Duration(seconds: 5));
          throw const SourceFailure('timeout', '上游未及时返回');
        },
      );
      addTearDown(session.cancel);
      final start = fixture.now;
      var result = await session.next();
      if (renew) {
        expect(result, isNull);
        expect(session.budgetExpired && session.canContinue, isTrue);
        expect(session.remaining, planned.length - 3);
        session.renewBudget();
        result = await session.next();
      }
      expect(session.attempts.map((a) => a.candidate.label), [
        'A · 无损',
        'B · 极高',
        'C · 标准',
        'D · 极高',
      ]);
      expect(result?.candidate.name, 'D');
      expect(
        fixture.now.difference(start).inMilliseconds,
        renew ? 15400 : 10500,
      );
      expect(session.attempts.last.stage, SourceStage.resolved);
      final firstHires = planned.indexWhere(
        (c) => c.quality == AudioLevel.hires,
      );
      expect(
        planned
            .skip(firstHires)
            .any(
              (c) =>
                  c.quality == AudioLevel.high || c.quality == AudioLevel.low,
            ),
        isFalse,
      );
    });
  }

  test('轮换遵守首选、官方优先和关闭自动切换；真正起播的同曲沿用原命中', () {
    final f = _Fixture(rotateColdSources: true);
    final song = _song('policies');
    f.policy = f.policy.prefer(f.policy.entries[1].id);
    expect(f.plan(song).take(3).map((c) => c.name), ['B', 'A', 'C']);
    f.heard(song, 'C', AudioLevel.low, 150);
    expect(f.plan(song).take(2).map((c) => c.label), ['B · 标准', 'C · 标准']);
    f.policy = f.policy.copyWith(sourceFirst: false);
    expect(f.plan(song).take(3).every((c) => c.official), isTrue);
    f.policy = f.policy.copyWith(autoSwitch: false);
    expect(
      f.plan(song).map((c) => c.key),
      BalancedSourcePlanner()
          .plan(song, f.policy, f.eligible(song))
          .map((c) => c.key),
    );
    expect(f.plan(song).map((c) => c.name).toSet(), {'B', 'QQ音乐'});
  });

  test('有证据的 Hi-Res 可以首听，未实际起播的同档来源不能借用或越过首选', () {
    final f = _Fixture(rotateColdSources: true);
    final target = _song('next');
    f.heard(_song('heard'), 'B', AudioLevel.hires, 200);
    expect(f.plan(target).first.label, 'B · Hi-Res');
    f.advance(const Duration(minutes: 30));
    expect(f.plan(target).first.label, 'A · 无损');
    f.policy = f.policy.prefer(f.policy.entries.first.id);
    f.heard(_song('heard-2'), 'B', AudioLevel.hires, 100);
    expect(f.plan(target).first.label, 'A · 无损');
  });

  test('相同慢源和十五秒预算：均衡首轮起播，原顺序继续尝试时不重复', () async {
    for (final available in [AudioLevel.high, AudioLevel.low]) {
      for (final balanced in [false, true]) {
        final fixture = _Fixture();
        final song = _song('timed');
        final keys = <String>[];
        final session = SourceSession(
          candidates: balanced ? fixture.plan(song) : fixture.eligible(song),
          now: () => fixture.now,
          budget: const Duration(seconds: 15),
          resolve: (candidate, _) async {
            keys.add(candidate.key);
            if (candidate.quality == available) {
              fixture.advance(const Duration(milliseconds: 500));
              return ResolvedSource(
                candidate,
                Uri.parse('https://example.com/ok'),
              );
            }
            fixture.advance(
              candidate.quality == AudioLevel.high
                  ? Duration.zero
                  : const Duration(seconds: 5),
            );
            throw const SourceFailure('timeout', '上游未及时返回');
          },
        );
        final start = fixture.now;
        final result = await session.next();
        if (balanced) {
          expect(result?.candidate.quality, available);
          expect(
            fixture.now.difference(start),
            const Duration(milliseconds: 5500),
          );
          expect(keys.length, available == AudioLevel.high ? 2 : 3);
        } else {
          expect(result, isNull);
          expect(session.budgetExpired && session.canContinue, isTrue);
          ResolvedSource? continued;
          while (continued == null && session.canContinue) {
            session.renewBudget();
            continued = await session.next();
          }
          expect(continued?.candidate.quality, available);
          expect(keys.toSet(), hasLength(keys.length));
        }
        session.cancel();
      }
    }
  });

  test('保底提前、未试高档仍排在后续，完整候选不丢不重；关闭切源不扩大范围', () {
    final f = _Fixture();
    final song = _song('1');
    final original = f.eligible(song);
    final planned = f.plan(song);
    expect(planned.take(3).map((c) => c.quality), [
      AudioLevel.lossless,
      AudioLevel.high,
      AudioLevel.low,
    ]);
    expect(planned.take(3).map((c) => c.name), ['A', 'A', 'A']);
    final early = planned.take(3).map((c) => c.key).toSet();
    expect(
      planned.skip(3).map((c) => c.key),
      original.map((c) => c.key).where((k) => !early.contains(k)),
    );
    expect(planned.map((c) => c.key).toSet().length, original.length);
    f.policy = f.policy.copyWith(
      autoSwitch: false,
      preferredId: f.policy.entries[1].id,
    );
    expect(f.plan(song).map((c) => c.name).toSet(), {'B', 'QQ音乐'});
    expect(f.plan(song).first.name, 'B');
  });

  test('同曲标准命中五分钟到期；同名不同曲和不同平台不借用本曲命中', () {
    final f = _Fixture();
    final song = _song('1');
    f.heard(song, 'B', AudioLevel.low, 600);
    expect(
      f.plan(song).first.key,
      f
          .eligible(song)
          .singleWhere((c) => c.name == 'B' && c.quality == AudioLevel.low)
          .key,
    );
    expect(f.plan(_song('2')).first.quality, AudioLevel.lossless);
    expect(
      f.plan(_song('1', PlatformType.kugou)).first.quality,
      AudioLevel.lossless,
    );
    f.advance(const Duration(minutes: 5));
    expect(f.plan(song).first.quality, AudioLevel.lossless);
    f.heard(song, 'B', AudioLevel.hires, 500);
    expect(f.plan(_song('2')).first.quality, AudioLevel.hires);
    f.advance(const Duration(minutes: 30));
    expect(f.plan(song).first.quality, AudioLevel.lossless);
  });

  test('同平台同档按单个来源最近三次起播中位数，平局保持原顺序；用户优先组优先', () {
    final f = _Fixture();
    for (final ms in [1, 900, 700, 100]) {
      f.heard(_song('a$ms'), 'A', AudioLevel.lossless, ms);
    }
    for (final ms in [800, 400, 500]) {
      f.heard(_song('b$ms'), 'B', AudioLevel.lossless, ms);
    }
    final target = _song('new');
    expect(f.plan(target).first.name, 'B');
    f.heard(_song('C'), 'C', AudioLevel.lossless, 500);
    expect(f.plan(target).first.name, 'B');
    expect(f.plan(_song('kg', PlatformType.kugou)).first.name, 'A');
    f.policy = f.policy.prefer(f.policy.entries.first.id);
    f.heard(target, 'B', AudioLevel.low, 200);
    expect(f.plan(target).take(2).map((c) => c.name), ['A', 'B']);
    expect(
      f.plan(target).take(2).every((c) => c.quality == AudioLevel.low),
      isTrue,
    );
    f.policy = f.policy.copyWith(sourceFirst: false);
    f.heard(target, 'B', AudioLevel.low, 200);
    expect(f.plan(target).first.official, isTrue);
  });

  test('改顺序、更新、撤用与切账号令在途记录失效；只改下载授权不误清', () {
    final f = _Fixture();
    final song = _song('1');
    final b = f.policy.entries[1];
    f.heard(song, 'B', AudioLevel.low, 500);
    f.policy = f.policy.replace(
      b.id,
      b.config.copyWith(allowForDownloads: true),
    );
    expect(f.plan(song).first.quality, AudioLevel.low);
    final pending = f.start(song, 'B', AudioLevel.low);
    f.policy = f.policy.move(b.id, -1);
    f.plan(song);
    pending();
    expect(f.plan(song).first.quality, AudioLevel.lossless);
    f.heard(song, 'B', AudioLevel.low, 500);
    final update = LxSourceConfig(
      name: 'B',
      version: '2',
      origin: b.config.origin,
      sha256: 'update',
      script: 'fixture',
      enabled: true,
      sources: b.config.sources,
    );
    f.policy = f.policy.upsert(update);
    expect(f.plan(song).first.quality, AudioLevel.lossless);
    f.heard(song, 'B', AudioLevel.low, 500);
    f.policy = f.policy.replace(b.id, update.copyWith(enabled: false));
    expect(f.plan(song).any((c) => c.name == 'B'), isFalse);
    final accountAttempt = f.start(song, 'A', AudioLevel.low);
    f.planner.clear();
    accountAttempt();
    expect(f.plan(song).first.quality, AudioLevel.lossless);
  });

  test('内存只留最近128次真实起播，已用的回执不能重复登记', () {
    final f = _Fixture();
    final oldest = _song('oldest');
    final mark = f.start(oldest, 'B', AudioLevel.low);
    mark();
    for (var i = 0; i < 127; i++) {
      f.heard(_song('$i'), 'A', AudioLevel.high, 2);
    }
    mark();
    expect(f.plan(oldest).first.quality, AudioLevel.low);
    f.heard(_song('last'), 'A', AudioLevel.high, 1);
    expect(f.plan(oldest).first.quality, AudioLevel.lossless);
  });
}
