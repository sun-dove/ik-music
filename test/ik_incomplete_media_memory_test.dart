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
    Song(id: id, platform: platform, name: '公开人工同名歌曲', artists: const []);

class _Fixture {
  _Fixture({this.resilient = true}) {
    policy = SourceCollection(
      autoSwitch: true,
      sourceFirst: true,
      entries: [
        for (final name in ['A', 'B', 'C'])
          SourceEntry(
            name,
            LxSourceConfig(
              name: name,
              version: '1',
              origin: Uri.https('fixture.example', '/$name.js'),
              script: 'public-fixture',
              sha256: name,
              enabled: true,
              sources: const {
                'tx': ['128k', '320k', 'flac', 'flac24bit'],
                'wy': ['128k', '320k', 'flac', 'flac24bit'],
              },
            ),
          ),
      ],
    );
  }

  final bool resilient;
  DateTime now = DateTime.utc(2026, 11, 28);
  late SourceCollection policy;
  late final planner = BalancedSourcePlanner(
    now: () => now,
    rotateColdSources: true,
  );

  List<SourceCandidate> eligible(Song song) => buildSourceCandidatesV3(
    song,
    AudioLevel.low,
    policy.copyWith(highestQuality: true),
  );

  SourceCandidate candidate(Song song, String name, AudioLevel quality) =>
      eligible(
        song,
      ).singleWhere((value) => value.name == name && value.quality == quality);

  List<String> plan(Song song) =>
      (resilient ? planner.planResilient : planner.plan)(
        song,
        policy,
        List.unmodifiable(eligible(song)),
      ).map((candidate) => candidate.key).toList();

  List<String> freshPlan(Song song) {
    final fresh = BalancedSourcePlanner(
      now: () => now,
      rotateColdSources: true,
    );
    return (resilient ? fresh.planResilient : fresh.plan)(
      song,
      policy,
      List.unmodifiable(eligible(song)),
    ).map((candidate) => candidate.key).toList();
  }

  void advance(Duration elapsed) => now = now.add(elapsed);

  void Function() start(Song song, String name, AudioLevel quality) {
    planner.configure(policy);
    return planner.beginAttempt(song, candidate(song, name, quality));
  }

  void heard(Song song, String name, AudioLevel quality, {int ms = 200}) {
    final mark = start(song, name, quality);
    advance(Duration(milliseconds: ms));
    mark();
  }

  void forget(Song song, String name, AudioLevel quality) =>
      planner.forgetSuccess(song, candidate(song, name, quality));
}

void main() {
  for (final resilient in [false, true]) {
    for (final quality in [
      AudioLevel.low,
      AudioLevel.high,
      AudioLevel.lossless,
      AudioLevel.hires,
    ]) {
      test('IM01 ${resilient ? '新' : '原'}计划精准撤销${quality.name}全部热记录与证据', () {
        final fixture = _Fixture(resilient: resilient);
        final song = _song('all-matching-records');
        for (final elapsed in [100, 300, 200, 400]) {
          fixture.heard(song, 'B', quality, ms: elapsed);
        }
        expect(fixture.plan(song).first, 'B:${quality.name}');
        fixture.forget(song, 'B', quality);
        expect(fixture.plan(song), fixture.freshPlan(song));
        expect(
          fixture.plan(_song('another-song')),
          fixture.freshPlan(_song('another-song')),
        );
        expect(
          fixture.plan(song),
          unorderedEquals(
            fixture.eligible(song).map((candidate) => candidate.key),
          ),
        );
      });
    }
  }

  test('IM02 撤销最新坏热键后回退本曲另一候选，不清整曲记忆', () {
    final fixture = _Fixture();
    final song = _song('alternate-success');
    fixture.heard(song, 'C', AudioLevel.low);
    fixture.heard(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    expect(fixture.plan(song).first, 'C:low');
  });

  test('IM03 同来源不同音质仍是独立键，撤销极高不清标准', () {
    final fixture = _Fixture();
    final song = _song('quality-isolation');
    fixture.heard(song, 'B', AudioLevel.low);
    fixture.heard(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    expect(fixture.plan(song).first, 'B:low');
  });

  test('IM04 同名不同MID以及同MID不同平台的记录保持原样', () {
    final fixture = _Fixture();
    final target = _song('shared-mid');
    final otherSong = _song('other-mid');
    final otherPlatform = _song('shared-mid', PlatformType.netease);
    fixture.heard(target, 'B', AudioLevel.high);
    fixture.heard(otherSong, 'B', AudioLevel.high);
    fixture.heard(otherPlatform, 'B', AudioLevel.high);
    final otherSongPlan = fixture.plan(otherSong);
    final otherPlatformPlan = fixture.plan(otherPlatform);
    fixture.forget(target, 'B', AudioLevel.high);
    expect(fixture.plan(target).first, 'A:lossless');
    expect(fixture.plan(otherSong), otherSongPlan);
    expect(fixture.plan(otherPlatform), otherPlatformPlan);
  });

  test('IM05 按歌曲平台ID和候选key匹配，不依赖对象身份或显示名', () {
    final fixture = _Fixture();
    final song = _song('identity');
    fixture.heard(song, 'B', AudioLevel.high);
    final matchingSong = Song(
      id: song.id,
      platform: song.platform,
      name: '另一显示名',
      artists: const [],
    );
    fixture.planner.forgetSuccess(
      matchingSong,
      const SourceCandidate(
        id: 'B',
        name: '候选另一个显示名',
        quality: AudioLevel.high,
      ),
    );
    expect(fixture.plan(song), fixture.freshPlan(song));
  });

  test('IM06 未录成功时也撤销该精确键全部在途回执', () {
    final fixture = _Fixture();
    final song = _song('pending-only');
    final first = fixture.start(song, 'B', AudioLevel.high);
    final second = fixture.start(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    fixture.advance(const Duration(seconds: 1));
    first();
    second();
    first();
    expect(fixture.plan(song), fixture.freshPlan(song));
  });

  test('IM07 精准撤销不使其它MID平台候选音质的在途回执失效', () {
    final fixture = _Fixture();
    final song = _song('pending-target');
    final otherSong = _song('pending-other');
    final otherPlatform = _song('pending-target', PlatformType.netease);
    final targetMark = fixture.start(song, 'B', AudioLevel.high);
    final songMark = fixture.start(otherSong, 'B', AudioLevel.high);
    final platformMark = fixture.start(otherPlatform, 'B', AudioLevel.high);
    final sourceMark = fixture.start(song, 'C', AudioLevel.high);
    final qualityMark = fixture.start(song, 'B', AudioLevel.low);
    fixture.forget(song, 'B', AudioLevel.high);
    fixture.advance(const Duration(milliseconds: 300));
    targetMark();
    songMark();
    platformMark();
    sourceMark();
    expect(fixture.plan(song).first, 'C:high');
    expect(fixture.plan(otherSong).first, 'B:high');
    expect(fixture.plan(otherPlatform).first, 'B:high');
    qualityMark();
    expect(fixture.plan(song).first, 'B:low');
    fixture.forget(song, 'C', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.low);
    expect(fixture.plan(song).first, 'A:lossless');
  });

  test('IM08 遗忘不是永久禁用，新代次同键可重新成功，旧回执不能抢回最新热位', () {
    final fixture = _Fixture();
    final song = _song('fresh-success');
    final old = fixture.start(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    final current = fixture.start(song, 'B', AudioLevel.high);
    fixture.advance(const Duration(milliseconds: 120));
    current();
    expect(fixture.plan(song).first, 'B:high');
    fixture.heard(song, 'C', AudioLevel.low);
    old();
    current();
    expect(fixture.plan(song).first, 'C:low');
  });

  test('IM09 重复遗忘幂等且能再次撤销新代次在途回执', () {
    final fixture = _Fixture();
    final song = _song('repeated-forget');
    fixture.heard(song, 'C', AudioLevel.low);
    final old = fixture.start(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    final next = fixture.start(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    old();
    next();
    expect(fixture.plan(song).first, 'C:low');
    fixture.heard(song, 'B', AudioLevel.high);
    expect(fixture.plan(song).first, 'B:high');
  });

  test('IM10 删除本曲样本后重新计算中位数，保留其他曲同键延迟证据', () {
    final fixture = _Fixture();
    final bad = _song('bad-sample');
    fixture.heard(bad, 'B', AudioLevel.lossless, ms: 100);
    fixture.heard(_song('valid-sample'), 'B', AudioLevel.lossless, ms: 700);
    fixture.heard(_song('competitor'), 'C', AudioLevel.lossless, ms: 500);
    final target = _song('cold-target');
    expect(fixture.plan(target).first, 'B:lossless');
    fixture.forget(bad, 'B', AudioLevel.lossless);
    expect(fixture.plan(target).first, 'C:lossless');
    expect(fixture.plan(_song('valid-sample')).first, 'B:lossless');
  });

  test('IM11 仅目标HiRes记录撤销，不影响其它歌曲同来源HiRes证据', () {
    final fixture = _Fixture();
    final bad = _song('bad-hires');
    final good = _song('good-hires');
    fixture.heard(good, 'B', AudioLevel.hires);
    fixture.heard(bad, 'B', AudioLevel.hires);
    fixture.forget(bad, 'B', AudioLevel.hires);
    expect(fixture.plan(good).first, 'B:hires');
    expect(fixture.plan(_song('third-song')).first, 'B:hires');
    fixture.forget(good, 'B', AudioLevel.hires);
    expect(fixture.plan(_song('third-song')).first, 'A:lossless');
  });

  for (final quality in [AudioLevel.low, AudioLevel.high, AudioLevel.hires]) {
    test('IM12 撤销其他记录不延长${quality.name}保留记录TTL', () {
      final fixture = _Fixture();
      final retained = _song('retained-ttl');
      fixture.heard(retained, 'C', quality);
      final ttl = Duration(minutes: quality == AudioLevel.low ? 5 : 30);
      fixture.advance(ttl - const Duration(microseconds: 1));
      fixture.forget(_song('unrelated'), 'B', AudioLevel.high);
      expect(fixture.plan(retained).first, 'C:${quality.name}');
      fixture.advance(const Duration(microseconds: 1));
      expect(fixture.plan(retained), fixture.freshPlan(retained));
    });
  }

  for (final reset in ['clear', 'configure']) {
    test('IM13 $reset后旧全局与精准代次回执均不能恢复，当前代次可正常登记', () {
      final fixture = _Fixture();
      final song = _song('global-generation');
      final beforeForget = fixture.start(song, 'B', AudioLevel.high);
      fixture.forget(song, 'B', AudioLevel.high);
      final afterForget = fixture.start(song, 'B', AudioLevel.high);
      if (reset == 'clear') {
        fixture.planner.clear();
      } else {
        fixture.policy = fixture.policy.move('C', -2);
        fixture.planner.configure(fixture.policy);
      }
      beforeForget();
      afterForget();
      expect(fixture.plan(song), fixture.freshPlan(song));
      fixture.heard(song, 'B', AudioLevel.high);
      expect(fixture.plan(song).first, 'B:high');
      fixture.forget(song, 'B', AudioLevel.high);
      expect(fixture.plan(song), fixture.freshPlan(song));
    });
  }

  test('IM14 相同配置与仅下载授权不重置精准撤销代次', () {
    final fixture = _Fixture();
    final song = _song('stable-policy');
    final pending = fixture.start(song, 'B', AudioLevel.high);
    fixture.forget(song, 'B', AudioLevel.high);
    fixture.planner.configure(fixture.policy);
    final entry = fixture.policy.entries.first;
    fixture.policy = fixture.policy.replace(
      entry.id,
      entry.config.copyWith(allowForDownloads: true),
    );
    fixture.planner.configure(fixture.policy);
    pending();
    expect(fixture.plan(song), fixture.freshPlan(song));
  });

  test('IM15 无成功无在途的遗忘不改变首选官方优先或候选集合', () {
    final fixture = _Fixture();
    fixture.policy = fixture.policy.prefer('C').copyWith(sourceFirst: false);
    final song = _song('empty-memory');
    final original = fixture.plan(song);
    fixture.forget(song, 'B', AudioLevel.high);
    expect(fixture.plan(song), original);
    expect(
      fixture.plan(song),
      unorderedEquals(fixture.eligible(song).map((candidate) => candidate.key)),
    );
  });

  test('IM16 删除不再eligible的精确键后恢复资格不能复活旧成功', () {
    final fixture = _Fixture();
    final song = _song('eligible-subset');
    final candidate = fixture.candidate(song, 'B', AudioLevel.high);
    fixture.heard(song, 'B', AudioLevel.high);
    final subset = fixture
        .eligible(song)
        .where((value) => value.key != candidate.key)
        .toList();
    expect(
      fixture.planner
          .planResilient(song, fixture.policy, subset)
          .map((value) => value.key),
      isNot(contains(candidate.key)),
    );
    fixture.planner.forgetSuccess(song, candidate);
    expect(fixture.plan(song), fixture.freshPlan(song));
  });
}
