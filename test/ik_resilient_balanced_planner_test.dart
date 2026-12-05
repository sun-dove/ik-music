import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/balanced_source_planner.dart';
import 'package:mconnect/video_app/multi_source/source_candidates_v3.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/multi_source/source_coordinator.dart';

List<SourceCandidate> planUnderTest(
  BalancedSourcePlanner planner,
  Song song,
  SourceCollection policy,
  List<SourceCandidate> eligible,
) => planner.planResilient(song, policy, eligible);

Song _song(String id, [PlatformType platform = PlatformType.qq]) =>
    Song(id: id, platform: platform, name: '同名歌曲', artists: const []);

class _Fixture {
  _Fixture({
    this.rotateColdSources = true,
    bool autoSwitch = true,
    bool sourceFirst = true,
    bool preferred = false,
  }) : policy = SourceCollection(
         autoSwitch: autoSwitch,
         sourceFirst: sourceFirst,
       ) {
    for (final name in ['A', 'B', 'C', 'D']) {
      policy = policy.upsert(
        LxSourceConfig(
          name: name,
          version: '1',
          origin: Uri.parse('https://example.com/$name.js'),
          script: 'fixture',
          sha256: name,
          enabled: true,
          sources: const {
            'tx': ['128k', '320k', 'flac', 'flac24bit'],
            'wy': ['128k', '320k', 'flac', 'flac24bit'],
            'kg': ['128k', '320k', 'flac', 'flac24bit'],
          },
        ),
      );
    }
    if (preferred) policy = policy.prefer(policy.entries[1].id);
  }

  final bool rotateColdSources;
  DateTime now = DateTime.utc(2026, 11, 28);
  SourceCollection policy;
  late final planner = BalancedSourcePlanner(
    now: () => now,
    rotateColdSources: rotateColdSources,
  );

  List<SourceCandidate> eligible(Song song) => buildSourceCandidatesV3(
    song,
    AudioLevel.low,
    policy.copyWith(highestQuality: true),
  );

  List<SourceCandidate> plan(Song song, List<SourceCandidate> eligible) =>
      planUnderTest(planner, song, policy, eligible);

  List<SourceCandidate> cold(Song song, List<SourceCandidate> eligible) =>
      planner.plan(_song('cold:${song.id}', song.platform), policy, eligible);

  void advance(Duration elapsed) => now = now.add(elapsed);

  void Function() start(Song song, String name, AudioLevel quality) {
    planner.configure(policy);
    return planner.beginAttempt(
      song,
      eligible(song).singleWhere(
        (candidate) => candidate.name == name && candidate.quality == quality,
      ),
    );
  }

  void heard(Song song, String name, AudioLevel quality, {int ms = 200}) {
    final markHeard = start(song, name, quality);
    advance(Duration(milliseconds: ms));
    markHeard();
  }
}

void _expectComplete(
  List<SourceCandidate> actual,
  List<SourceCandidate> eligible,
) {
  expect(actual, unorderedEquals(eligible));
  expect(
    actual.map((candidate) => candidate.key).toSet(),
    hasLength(eligible.length),
  );
}

List<SourceCandidate> _expectHotPlan(
  _Fixture fixture,
  Song song,
  List<SourceCandidate> eligible,
  AudioLevel quality,
  List<String> prefixNames,
) {
  final input = List<SourceCandidate>.unmodifiable(eligible);
  final prefix = [
    for (final name in prefixNames)
      input.singleWhere(
        (candidate) => candidate.name == name && candidate.quality == quality,
      ),
  ];
  final prefixKeys = prefix.map((candidate) => candidate.key).toSet();
  final cold = fixture.cold(song, input);
  final expected = [
    ...prefix,
    ...cold.where((candidate) => !prefixKeys.contains(candidate.key)),
  ];
  final actual = fixture.plan(song, input);
  expect(actual.take(prefix.length), prefix);
  _expectComplete(actual, input);
  expect(actual, expected);
  return actual;
}

void main() {
  for (final quality in [AudioLevel.high, AudioLevel.low, AudioLevel.hires]) {
    for (final sourceFirst in [true, false]) {
      for (final preferred in [false, true]) {
        test('热${quality.name}保留优先前缀后接完整冷轮换：'
            '备用优先=$sourceFirst，首选=$preferred', () {
          final fixture = _Fixture(
            sourceFirst: sourceFirst,
            preferred: preferred,
          );
          final song = _song('hot-${quality.name}');
          fixture.heard(song, 'C', quality);
          final prefix = [if (!sourceFirst) 'QQ音乐', if (preferred) 'B', 'C'];
          final actual = _expectHotPlan(
            fixture,
            song,
            fixture.eligible(song),
            quality,
            prefix,
          );
          final tail = actual.skip(prefix.length).toList();
          final firstUnprovenHires = tail.indexWhere(
            (candidate) => candidate.quality == AudioLevel.hires,
          );
          expect(firstUnprovenHires, greaterThanOrEqualTo(0));
          expect(
            tail
                .skip(firstUnprovenHires)
                .any(
                  (candidate) =>
                      candidate.quality == AudioLevel.high ||
                      candidate.quality == AudioLevel.low,
                ),
            isFalse,
          );
        });
      }
    }
  }

  for (final quality in [AudioLevel.high, AudioLevel.low, AudioLevel.hires]) {
    for (final sourceFirst in [true, false]) {
      test('官方热${quality.name}保留全部更高优先级同档：备用优先=$sourceFirst', () {
        final fixture = _Fixture(sourceFirst: sourceFirst, preferred: true);
        final song = _song('official-hot');
        fixture.heard(song, 'QQ音乐', quality);
        _expectHotPlan(fixture, song, fixture.eligible(song), quality, [
          if (sourceFirst) ...['B', 'A', 'C', 'D'],
          'QQ音乐',
        ]);
      });
    }
  }

  for (final expected in {
    AudioLevel.high: ['C · 极高', 'A · 无损', 'B · 标准', 'D · 极高', 'A · 标准'],
    AudioLevel.low: ['C · 标准', 'A · 无损', 'B · 极高', 'D · 极高', 'A · 标准'],
    AudioLevel.hires: ['C · Hi-Res', 'A · 极高', 'B · 标准', 'D · 极高', 'A · 标准'],
  }.entries) {
    test('固定四源${expected.key.name}热失败后不回整组Hi-Res且不重新计算冷轮换', () {
      final fixture = _Fixture();
      final song = _song('explicit-order');
      fixture.heard(song, 'C', expected.key);
      final actual = fixture.plan(song, fixture.eligible(song));
      expect(
        actual.take(5).map((candidate) => candidate.label),
        expected.value,
      );
    });
  }

  test('原plan热命中尾序保持不变，新入口不替换既有公开行为', () {
    final fixture = _Fixture();
    final song = _song('legacy-contract');
    fixture.heard(song, 'C', AudioLevel.high);
    final actual = fixture.planner.plan(
      song,
      fixture.policy,
      fixture.eligible(song),
    );
    expect(actual.take(6).map((candidate) => candidate.label), [
      'C · 极高',
      'A · Hi-Res',
      'B · Hi-Res',
      'C · Hi-Res',
      'D · Hi-Res',
      'QQ音乐 · Hi-Res',
    ]);
  });

  for (final sourceFirst in [true, false]) {
    for (final preferred in [false, true]) {
      for (final historical in [false, true]) {
        test('无同曲热命中完全沿用旧冷序：备用优先=$sourceFirst，'
            '首选=$preferred，跨曲证据=$historical', () {
          final fixture = _Fixture(
            sourceFirst: sourceFirst,
            preferred: preferred,
          );
          if (historical) {
            fixture.heard(_song('history'), 'C', AudioLevel.hires);
            fixture.heard(
              _song('lossless-history'),
              'D',
              AudioLevel.lossless,
              ms: 600,
            );
          }
          final song = _song('cold-target');
          final eligible = List<SourceCandidate>.unmodifiable(
            fixture.eligible(song),
          );
          final expected = fixture.planner.plan(song, fixture.policy, eligible);
          final actual = fixture.plan(song, eligible);
          expect(actual, expected);
          _expectComplete(actual, eligible);
        });
      }
    }
  }

  for (final mode in [
    (rotate: false, autoSwitch: true),
    (rotate: true, autoSwitch: false),
    (rotate: false, autoSwitch: false),
  ]) {
    for (final sourceFirst in [true, false]) {
      test('旧模式不改热尾序：轮换=${mode.rotate}，自动=${mode.autoSwitch}，'
          '备用优先=$sourceFirst', () {
        for (final quality in [
          AudioLevel.high,
          AudioLevel.low,
          AudioLevel.hires,
        ]) {
          final fixture = _Fixture(
            rotateColdSources: mode.rotate,
            autoSwitch: mode.autoSwitch,
            sourceFirst: sourceFirst,
            preferred: true,
          );
          final song = _song('legacy-mode');
          fixture.heard(song, 'B', quality);
          final eligible = List<SourceCandidate>.unmodifiable(
            fixture.eligible(song),
          );
          expect(
            fixture.plan(song, eligible),
            fixture.planner.plan(song, fixture.policy, eligible),
          );
          if (!mode.autoSwitch) {
            expect(eligible.map((candidate) => candidate.name).toSet(), {
              'B',
              'QQ音乐',
            });
          }
        }
      });
    }
  }

  for (final quality in [AudioLevel.low, AudioLevel.high, AudioLevel.hires]) {
    for (final expired in [false, true]) {
      test('${quality.name}热记录TTL${expired ? '整点失效' : '前一微秒仍有效'}', () {
        final fixture = _Fixture();
        final song = _song('ttl');
        fixture.heard(song, 'C', quality);
        final ttl = Duration(minutes: quality == AudioLevel.low ? 5 : 30);
        fixture.advance(expired ? ttl : ttl - const Duration(microseconds: 1));
        final eligible = fixture.eligible(song);
        if (expired) {
          final actual = fixture.plan(song, eligible);
          expect(actual, fixture.cold(song, eligible));
          expect(actual.first.label, 'A · 无损');
        } else {
          _expectHotPlan(fixture, song, eligible, quality, ['C']);
        }
      });
    }
  }

  for (final atExpiry in [false, true]) {
    test('单次时间快照在标准热TTL${atExpiry ? '整点' : '前一微秒'}不混入另一热记录前缀', () {
      final fixture = _Fixture();
      final song = _song('advancing-clock');
      final eligible = List<SourceCandidate>.unmodifiable(
        fixture.eligible(song),
      );
      var now = fixture.now;
      var advancing = false;
      var snapshotReads = 0;
      final planner = BalancedSourcePlanner(
        rotateColdSources: true,
        now: () =>
            advancing ? now.add(Duration(microseconds: snapshotReads++)) : now,
      );
      planner.configure(fixture.policy);
      for (final success in [
        (name: 'B', quality: AudioLevel.high),
        (name: 'C', quality: AudioLevel.low),
      ]) {
        final candidate = eligible.singleWhere(
          (candidate) =>
              candidate.name == success.name &&
              candidate.quality == success.quality,
        );
        final markHeard = planner.beginAttempt(song, candidate);
        now = now.add(const Duration(milliseconds: 200));
        markHeard();
      }
      now = now.add(const Duration(minutes: 5));
      if (!atExpiry) now = now.subtract(const Duration(microseconds: 1));
      advancing = true;
      final actual = planUnderTest(planner, song, fixture.policy, eligible);
      expect(actual.take(5).map((candidate) => candidate.label), [
        atExpiry ? 'B · 极高' : 'C · 标准',
        'A · 无损',
        atExpiry ? 'C · 标准' : 'B · 极高',
        'D · 极高',
        'A · 标准',
      ]);
      expect(snapshotReads, 1);
      _expectComplete(actual, eligible);
    });
  }

  test('同MID同平台的新Song对象仍命中，同名不同MID不借用热前缀', () {
    final fixture = _Fixture();
    fixture.heard(_song('shared-mid'), 'C', AudioLevel.high);
    final same = _song('shared-mid');
    _expectHotPlan(fixture, same, fixture.eligible(same), AudioLevel.high, [
      'C',
    ]);
    final different = _song('different-mid');
    final eligible = fixture.eligible(different);
    final actual = fixture.plan(different, eligible);
    expect(actual, fixture.cold(different, eligible));
    expect(actual.first.label, 'A · 无损');
  });

  for (final platform in [PlatformType.netease, PlatformType.kugou]) {
    test('同MID不同${platform.name}平台不借用热命中或Hi-Res证据', () {
      final fixture = _Fixture();
      fixture.heard(_song('shared-mid'), 'C', AudioLevel.hires);
      final song = _song('shared-mid', platform);
      final eligible = fixture.eligible(song);
      final actual = fixture.plan(song, eligible);
      expect(actual, fixture.cold(song, eligible));
      expect(actual.first.label, 'A · 无损');
      _expectComplete(actual, eligible);
    });
  }

  test('使用最新仍有效同曲热记录，标准到期后回到较早未过期极高记录', () {
    final fixture = _Fixture();
    final song = _song('recent-valid');
    fixture.heard(song, 'B', AudioLevel.high);
    fixture.heard(song, 'C', AudioLevel.low);
    _expectHotPlan(fixture, song, fixture.eligible(song), AudioLevel.low, [
      'C',
    ]);
    fixture.advance(const Duration(minutes: 5));
    _expectHotPlan(fixture, song, fixture.eligible(song), AudioLevel.high, [
      'B',
    ]);
  });

  test('热键不在eligible时不重新注入候选，仍可选择更早的有效热键', () {
    final fixture = _Fixture();
    final song = _song('excluded-hot');
    fixture.heard(song, 'B', AudioLevel.high);
    fixture.heard(song, 'C', AudioLevel.low);
    final eligible = fixture
        .eligible(song)
        .where(
          (candidate) =>
              candidate.name != 'C' || candidate.quality != AudioLevel.low,
        )
        .toList();
    _expectHotPlan(fixture, song, eligible, AudioLevel.high, ['B']);
  });

  test('唯一热键不再具备资格时与新冷计划一致且候选不丢不重', () {
    final fixture = _Fixture();
    final song = _song('removed-hot');
    fixture.heard(song, 'C', AudioLevel.high);
    final eligible = List<SourceCandidate>.unmodifiable(
      fixture
          .eligible(song)
          .where(
            (candidate) =>
                candidate.name != 'C' || candidate.quality != AudioLevel.high,
          ),
    );
    final actual = fixture.plan(song, eligible);
    final fresh = BalancedSourcePlanner(
      now: () => fixture.now,
      rotateColdSources: true,
    );
    expect(actual, fresh.plan(song, fixture.policy, eligible));
    _expectComplete(actual, eligible);
  });

  final mutations = <String, SourceCollection Function(SourceCollection)>{
    '列表顺序': (policy) => policy.move(policy.entries[1].id, -1),
    '停用来源': (policy) {
      final entry = policy.entries[1];
      return policy.replace(entry.id, entry.config.copyWith(enabled: false));
    },
    '删除来源': (policy) => policy.remove(policy.entries[1].id),
    '脚本版本': (policy) {
      final entry = policy.entries[1];
      return policy.replace(
        entry.id,
        LxSourceConfig.fromJson({...entry.config.toJson(), 'version': '2'}),
      );
    },
    '脚本摘要': (policy) {
      final entry = policy.entries[1];
      return policy.replace(
        entry.id,
        LxSourceConfig.fromJson({
          ...entry.config.toJson(),
          'sha256': 'updated',
        }),
      );
    },
    '支持档位': (policy) {
      final entry = policy.entries[1];
      return policy.replace(
        entry.id,
        LxSourceConfig.fromJson({
          ...entry.config.toJson(),
          'sources': {
            ...entry.config.sources,
            'tx': ['128k', '320k'],
          },
        }),
      );
    },
    '官方优先': (policy) => policy.copyWith(sourceFirst: false),
    '显式首选': (policy) => policy.prefer(policy.entries[1].id),
    '自动切换': (policy) => policy.copyWith(autoSwitch: false),
  };
  for (final mutation in mutations.entries) {
    test('${mutation.key}变更清记忆，旧代次在途回执不能复活热记录', () {
      final fixture = _Fixture();
      final song = _song('configuration-generation');
      fixture.heard(song, 'C', AudioLevel.high);
      final pending = fixture.start(song, 'A', AudioLevel.low);
      fixture.policy = mutation.value(fixture.policy);
      final eligible = List<SourceCandidate>.unmodifiable(
        fixture.eligible(song),
      );
      final fresh = BalancedSourcePlanner(
        now: () => fixture.now,
        rotateColdSources: true,
      ).plan(song, fixture.policy, eligible);
      expect(fixture.plan(song, eligible), fresh);
      pending();
      final actual = fixture.plan(song, eligible);
      expect(actual, fresh);
      _expectComplete(actual, eligible);
    });
  }

  for (final downloadOnly in [false, true]) {
    test('${downloadOnly ? '仅下载授权' : '仅最高音质开关'}变化不误清热记忆', () {
      final fixture = _Fixture();
      final song = _song('non-invalidating-policy');
      fixture.heard(song, 'C', AudioLevel.high);
      if (downloadOnly) {
        final entry = fixture.policy.entries[2];
        fixture.policy = fixture.policy.replace(
          entry.id,
          entry.config.copyWith(allowForDownloads: true),
        );
      } else {
        fixture.policy = fixture.policy.copyWith(highestQuality: true);
      }
      _expectHotPlan(fixture, song, fixture.eligible(song), AudioLevel.high, [
        'C',
      ]);
    });
  }

  test('切换账号clear清除热记录与延迟证据，旧回执不能恢复，新代次可重新登记', () {
    final fixture = _Fixture();
    final song = _song('account-generation');
    fixture.heard(song, 'C', AudioLevel.hires);
    final pending = fixture.start(song, 'D', AudioLevel.low);
    fixture.planner.clear();
    pending();
    final eligible = fixture.eligible(song);
    final fresh = BalancedSourcePlanner(
      now: () => fixture.now,
      rotateColdSources: true,
    ).plan(song, fixture.policy, eligible);
    expect(fixture.plan(song, eligible), fresh);
    fixture.heard(song, 'B', AudioLevel.low);
    _expectHotPlan(fixture, song, fixture.eligible(song), AudioLevel.low, [
      'B',
    ]);
  });

  test('稀疏资格集合仍先普通档后未证明Hi-Res，保持全部原候选对象', () {
    final fixture = _Fixture();
    final song = _song('partial-capabilities');
    fixture.heard(song, 'C', AudioLevel.high);
    final allowed = {
      'C · 极高',
      'D · 标准',
      'QQ音乐 · 标准',
      'B · Hi-Res',
      'QQ音乐 · Hi-Res',
    };
    final eligible = fixture
        .eligible(song)
        .where((candidate) => allowed.contains(candidate.label))
        .toList();
    final actual = _expectHotPlan(fixture, song, eligible, AudioLevel.high, [
      'C',
    ]);
    expect(actual.map((candidate) => candidate.label), [
      'C · 极高',
      'D · 标准',
      'QQ音乐 · 标准',
      'B · Hi-Res',
      'QQ音乐 · Hi-Res',
    ]);
  });

  test('空候选及单候选不扩充、不重复、不改输入', () {
    final fixture = _Fixture();
    final song = _song('small-eligible');
    fixture.heard(song, 'C', AudioLevel.high);
    expect(fixture.plan(song, const []), isEmpty);
    for (final name in ['A', 'C']) {
      final candidate = fixture
          .eligible(song)
          .singleWhere(
            (candidate) =>
                candidate.name == name && candidate.quality == AudioLevel.high,
          );
      final eligible = List<SourceCandidate>.unmodifiable([candidate]);
      final actual = fixture.plan(song, eligible);
      expect(actual, eligible);
      _expectComplete(actual, eligible);
    }
  });
}
