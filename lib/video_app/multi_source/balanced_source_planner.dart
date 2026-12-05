import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../models/audio_quality.dart';
import '../../models/platform_type.dart';
import '../../models/song.dart';
import 'source_collection.dart';
import 'source_coordinator.dart';

typedef _Success = ({
  PlatformType platform,
  String songId,
  String sourceId,
  String key,
  AudioLevel quality,
  DateTime heardAt,
  Duration elapsed,
});

class BalancedSourcePlanner {
  BalancedSourcePlanner({
    DateTime Function()? now,
    this.rotateColdSources = false,
  }) : _now = now ?? DateTime.now;

  final bool rotateColdSources;
  final DateTime Function() _now;
  final _successes = <_Success>[];
  final _successVersions = <(PlatformType, String, String), int>{};
  final _sourceObservations =
      <(PlatformType, String), ({DateTime at, bool failed})>{};
  final _persistentSuccesses = <(PlatformType, String, AudioLevel), DateTime>{};
  void Function(Map<String, Object?>)? _historyChanged;
  String? _configuration;
  int _generation = 0;

  void enablePersistentHistory(
    Object? raw,
    SourceCollection policy,
    void Function(Map<String, Object?>) onChanged,
  ) {
    configure(policy);
    final now = _now();
    final enabled = policy.enabled.map((entry) => entry.id).toSet();
    if (raw is Map &&
        raw['schema'] == 1 &&
        raw['fingerprint'] == _historyFingerprint &&
        raw['entries'] is List) {
      for (final value in raw['entries'] as List) {
        if (value is! Map) continue;
        final platform = PlatformType.values
            .where(
              (item) => item.isMusicService && item.name == value['platform'],
            )
            .firstOrNull;
        final quality = AudioLevel.values
            .where((item) => item.name == value['quality'])
            .firstOrNull;
        final sourceId = value['sourceId'];
        final timestamp = value['heardAtMs'];
        if (platform == null ||
            quality == null ||
            sourceId is! String ||
            !enabled.contains(sourceId) ||
            timestamp is! int ||
            timestamp > now.millisecondsSinceEpoch ||
            timestamp <=
                now
                    .subtract(const Duration(hours: 24))
                    .millisecondsSinceEpoch) {
          continue;
        }
        _rememberPersistentSuccess((
          platform,
          sourceId,
          quality,
        ), DateTime.fromMillisecondsSinceEpoch(timestamp));
      }
    }
    // 账号初始化期间已实际起播的记录优先保留。
    for (final record in _successes) {
      if (enabled.contains(record.sourceId)) {
        _rememberPersistentSuccess((
          record.platform,
          record.sourceId,
          record.quality,
        ), record.heardAt);
      }
    }
    _historyChanged = onChanged;
    _publishHistory();
  }

  String get _historyFingerprint =>
      sha256.convert(utf8.encode(_configuration ?? '')).toString();

  void _rememberPersistentSuccess(
    (PlatformType, String, AudioLevel) key,
    DateTime heardAt,
  ) {
    final previous = _persistentSuccesses[key];
    if (previous == null || previous.isBefore(heardAt)) {
      _persistentSuccesses[key] = heardAt;
    }
    if (_persistentSuccesses.length > 32) {
      final oldest = _persistentSuccesses.entries.reduce(
        (left, right) => left.value.isBefore(right.value) ? left : right,
      );
      _persistentSuccesses.remove(oldest.key);
    }
  }

  void _publishHistory() {
    final callback = _historyChanged;
    if (callback == null) return;
    final now = _now();
    _persistentSuccesses.removeWhere(
      (_, at) =>
          at.isAfter(now) || now.difference(at) >= const Duration(hours: 24),
    );
    try {
      callback({
        'schema': 1,
        'fingerprint': _historyFingerprint,
        'entries': [
          for (final record in _persistentSuccesses.entries)
            {
              'platform': record.key.$1.name,
              'sourceId': record.key.$2,
              'quality': record.key.$3.name,
              'heardAtMs': record.value.millisecondsSinceEpoch,
            },
        ],
      });
    } catch (_) {
      // 历史存储失败不影响当前播放。
    }
  }

  void clear() {
    _successes.clear();
    _successVersions.clear();
    _sourceObservations.clear();
    _persistentSuccesses.clear();
    _generation++;
    _publishHistory();
  }

  void forgetSuccess(Song song, SourceCandidate candidate) {
    final key = (song.platform, song.id, candidate.key);
    _successVersions[key] = (_successVersions[key] ?? 0) + 1;
    _successes.removeWhere(
      (record) =>
          record.platform == song.platform &&
          record.songId == song.id &&
          record.key == candidate.key,
    );
    if (_persistentSuccesses.remove((
          song.platform,
          candidate.id,
          candidate.quality,
        )) !=
        null) {
      _publishHistory();
    }
  }

  void configure(SourceCollection policy) {
    final configuration = jsonEncode([
      policy.autoSwitch,
      policy.sourceFirst,
      policy.preferredId,
      for (final entry in policy.entries)
        [
          entry.id,
          entry.config.enabled,
          entry.config.version,
          entry.config.sha256,
          entry.config.sources,
        ],
    ]);
    if (_configuration == configuration) return;
    _configuration = configuration;
    clear();
  }

  void Function() beginAttempt(Song song, SourceCandidate candidate) {
    final generation = _generation;
    final key = (song.platform, song.id, candidate.key);
    final version = _successVersions[key] ?? 0;
    final started = _now();
    var recorded = false;
    return () {
      if (recorded ||
          generation != _generation ||
          version != (_successVersions[key] ?? 0)) {
        return;
      }
      recorded = true;
      final now = _now();
      _sourceObservations.remove((song.platform, candidate.id));
      _successes.add((
        platform: song.platform,
        songId: song.id,
        sourceId: candidate.id,
        key: candidate.key,
        quality: candidate.quality,
        heardAt: now,
        elapsed: now.difference(started),
      ));
      if (_successes.length > 128) _successes.removeAt(0);
      if (_historyChanged != null && !candidate.official) {
        _rememberPersistentSuccess((
          song.platform,
          candidate.id,
          candidate.quality,
        ), now);
        _publishHistory();
      }
    };
  }

  void observeSlowSource(
    Song song,
    SourceCandidate candidate,
    Duration elapsed,
  ) {
    if (elapsed < const Duration(seconds: 1)) return;
    _observeSource(song, candidate, failed: false);
  }

  void observeSourceFailure(
    Song song,
    SourceCandidate candidate,
    SourceFailure failure,
  ) {
    if (!failure.sourceWide) return;
    _observeSource(song, candidate, failed: true);
    final previousLength = _persistentSuccesses.length;
    _persistentSuccesses.removeWhere(
      (key, _) => key.$1 == song.platform && key.$2 == candidate.id,
    );
    if (_persistentSuccesses.length != previousLength) _publishHistory();
  }

  void _observeSource(
    Song song,
    SourceCandidate candidate, {
    required bool failed,
  }) {
    final key = (song.platform, candidate.id);
    _sourceObservations.remove(key);
    _sourceObservations[key] = (at: _now(), failed: failed);
    if (_sourceObservations.length > 128) {
      _sourceObservations.remove(_sourceObservations.keys.first);
    }
  }

  Duration adaptiveHedgeDelay(
    Song song,
    SourceCandidate active,
    SourceCandidate backup, {
    required Duration fallback,
  }) {
    final now = _now();
    final observation = _sourceObservations[(song.platform, active.id)];
    final recentlySlow =
        observation != null &&
        now.difference(observation.at) < const Duration(minutes: 2);
    final provenBackup = _successes.any(
      (record) =>
          record.platform == song.platform &&
          record.key == backup.key &&
          now.difference(record.heardAt) < const Duration(minutes: 5),
    );
    // 第三方已有等待成本；快官方保留独立完成机会，命中备用可提前接手。
    if (active.official && !recentlySlow && !provenBackup) return fallback;
    const early = Duration(milliseconds: 250);
    return fallback < early ? fallback : early;
  }

  bool hasRecentSourceSuccess(Song song, SourceCandidate candidate) {
    final now = _now();
    final observation = _sourceObservations[(song.platform, candidate.id)];
    if (observation?.failed == true &&
        now.difference(observation!.at) < const Duration(minutes: 2)) {
      return false;
    }
    final saved =
        _persistentSuccesses[(song.platform, candidate.id, candidate.quality)];
    return (saved != null &&
            !saved.isAfter(now) &&
            now.difference(saved) < const Duration(hours: 24)) ||
        _successes.any(
          (record) =>
              record.platform == song.platform &&
              record.key == candidate.key &&
              now.difference(record.heardAt) < const Duration(minutes: 5),
        );
  }

  List<SourceCandidate> orderAdaptiveBackups(
    Song song,
    SourceCollection policy,
    List<SourceCandidate> candidates, {
    required bool keepQualityOrder,
  }) {
    final ordered = orderBackups(
      song,
      policy,
      candidates,
      keepQualityOrder: keepQualityOrder,
    );
    if (!policy.autoSwitch || ordered.length < 2) return ordered;
    final now = _now();
    final recent = _successes.reversed.where(
      (record) =>
          record.platform == song.platform &&
          now.difference(record.heardAt) < const Duration(minutes: 5),
    );
    final persistent =
        _persistentSuccesses.entries
            .where(
              (record) =>
                  record.key.$1 == song.platform &&
                  !record.value.isAfter(now) &&
                  now.difference(record.value) < const Duration(hours: 24),
            )
            .toList()
          ..sort((left, right) => right.value.compareTo(left.value));
    List<SourceCandidate> group(List<SourceCandidate> pool) {
      bool recentlyFailed(SourceCandidate candidate) {
        final observation = _sourceObservations[(song.platform, candidate.id)];
        return observation?.failed == true &&
            now.difference(observation!.at) < const Duration(minutes: 2);
      }

      final successful = <SourceCandidate>[];
      final promotedSources = <String>{};
      for (final key in [
        ...recent
            .where((record) => record.songId == song.id)
            .map((record) => record.key),
        ...recent
            .where((record) => record.songId != song.id)
            .map((record) => record.key),
        ...persistent.map((record) => '${record.key.$2}:${record.key.$3.name}'),
      ]) {
        final index = pool.indexWhere((candidate) => candidate.key == key);
        if (index < 0 ||
            recentlyFailed(pool[index]) ||
            !promotedSources.add(pool[index].id)) {
          continue;
        }
        successful.add(pool.removeAt(index));
      }
      return [
        ...successful,
        ...pool.where((candidate) => !recentlyFailed(candidate)),
        ...pool.where(recentlyFailed),
      ];
    }

    final first = ordered.first;
    final rest = ordered.skip(1);
    if (!keepQualityOrder) {
      return [first, ...group(rest.toList())];
    }
    return [
      first,
      for (final tier in rest.map((candidate) => candidate.quality).toSet())
        ...group(rest.where((candidate) => candidate.quality == tier).toList()),
    ];
  }

  /// 第一个候选由用户的来源/音质策略决定，热命中只调整其后的顺序。
  List<SourceCandidate> orderBackups(
    Song song,
    SourceCollection policy,
    List<SourceCandidate> candidates, {
    required bool keepQualityOrder,
  }) {
    configure(policy);
    if (!policy.autoSwitch || candidates.length < 2) return candidates;
    final now = _now();
    final recent = _successes.reversed.where(
      (record) =>
          record.platform == song.platform &&
          record.songId == song.id &&
          now.difference(record.heardAt) <
              Duration(minutes: record.quality == AudioLevel.low ? 5 : 30),
    );
    List<SourceCandidate> group(List<SourceCandidate> pool, Set<String> used) {
      final result = <SourceCandidate>[];
      for (final hit in recent) {
        final index = pool.indexWhere((candidate) => candidate.key == hit.key);
        if (index < 0) continue;
        final candidate = pool.removeAt(index);
        result.add(candidate);
        used.add(candidate.id);
        break;
      }
      for (final candidate in pool) {
        if (used.add(candidate.id)) result.add(candidate);
      }
      final chosen = result.map((candidate) => candidate.key).toSet();
      return [
        ...result,
        ...pool.where((candidate) => !chosen.contains(candidate.key)),
      ];
    }

    final first = candidates.first;
    final rest = candidates.skip(1);
    if (!keepQualityOrder) {
      return [
        first,
        ...group(rest.toList(), {first.id}),
      ];
    }
    return [
      first,
      for (final tier in rest.map((candidate) => candidate.quality).toSet())
        ...group(
          rest.where((candidate) => candidate.quality == tier).toList(),
          {if (tier == first.quality) first.id},
        ),
    ];
  }

  List<SourceCandidate> plan(
    Song song,
    SourceCollection policy,
    List<SourceCandidate> eligible,
  ) {
    configure(policy);
    if (eligible.isEmpty) return const [];
    final now = _now();
    final times = <String, List<Duration>>{};
    final keys = eligible.map((c) => c.key).toSet();
    _Success? hot;
    for (final record in _successes.reversed) {
      final ttl = Duration(minutes: record.quality == AudioLevel.low ? 5 : 30);
      if (record.platform != song.platform ||
          !keys.contains(record.key) ||
          now.difference(record.heardAt) >= ttl) {
        continue;
      }
      if (record.songId == song.id) hot ??= record;
      final samples = times.putIfAbsent(record.key, () => []);
      if (samples.length < 3) samples.add(record.elapsed);
    }
    final medians = {
      for (final entry in times.entries) entry.key: _median(entry.value),
    };
    int priority(SourceCandidate candidate) => candidate.official
        ? (policy.sourceFirst ? 2 : 0)
        : (candidate.id == policy.preferredId ? 0 : 1) +
              (policy.sourceFirst ? 0 : 1);
    final order = {
      for (final (index, candidate) in eligible.indexed) candidate.key: index,
    };
    final sorted = [...eligible]
      ..sort((left, right) {
        final tier = right.quality.index.compareTo(left.quality.index);
        if (tier != 0) return tier;
        final group = priority(left).compareTo(priority(right));
        if (group != 0) return group;
        final a = medians[left.key], b = medians[right.key];
        if (a != b) {
          return a == null
              ? 1
              : b == null
              ? -1
              : a.compareTo(b);
        }
        return order[left.key]!.compareTo(order[right.key]!);
      });
    final early = <SourceCandidate>[];
    if (hot != null) {
      final hit = sorted.firstWhere((c) => c.key == hot!.key);
      early.addAll(
        sorted.where(
          (c) => c.quality == hit.quality && priority(c) < priority(hit),
        ),
      );
      early.add(hit);
    } else {
      AudioLevel firstTier = AudioLevel.lossless;
      Duration? best;
      for (final candidate in sorted) {
        if (candidate.quality != AudioLevel.hires &&
            candidate.quality != AudioLevel.lossless) {
          continue;
        }
        final latency = medians[candidate.key];
        if (latency != null && (best == null || latency < best)) {
          best = latency;
          firstTier = candidate.quality;
        }
      }
      if (rotateColdSources && policy.autoSwitch) {
        return _coldRotation(sorted, firstTier, medians, priority);
      }
      if (!sorted.any((c) => c.quality == firstTier)) {
        firstTier = sorted.first.quality;
      }
      for (final tier in {firstTier, AudioLevel.high, AudioLevel.low}) {
        final candidate = sorted.where((c) => c.quality == tier).firstOrNull;
        if (candidate != null) early.add(candidate);
      }
    }
    final tried = early.map((c) => c.key).toSet();
    return [...early, ...sorted.where((c) => !tried.contains(c.key))];
  }

  List<SourceCandidate> planResilient(
    Song song,
    SourceCollection policy,
    List<SourceCandidate> eligible,
  ) {
    if (!rotateColdSources || !policy.autoSwitch) {
      return plan(song, policy, eligible);
    }
    configure(policy);
    if (eligible.isEmpty) return const [];
    final now = _now();
    final keys = eligible.map((candidate) => candidate.key).toSet();
    final times = <String, List<Duration>>{};
    _Success? hot;
    for (final record in _successes.reversed) {
      final ttl = Duration(minutes: record.quality == AudioLevel.low ? 5 : 30);
      if (record.platform != song.platform ||
          !keys.contains(record.key) ||
          now.difference(record.heardAt) >= ttl) {
        continue;
      }
      if (record.songId == song.id) hot ??= record;
      final samples = times.putIfAbsent(record.key, () => []);
      if (samples.length < 3) samples.add(record.elapsed);
    }
    if (hot == null) return plan(song, policy, eligible);
    final medians = {
      for (final entry in times.entries) entry.key: _median(entry.value),
    };
    int priority(SourceCandidate candidate) => candidate.official
        ? (policy.sourceFirst ? 2 : 0)
        : (candidate.id == policy.preferredId ? 0 : 1) +
              (policy.sourceFirst ? 0 : 1);
    final order = {
      for (final (index, candidate) in eligible.indexed) candidate.key: index,
    };
    final sorted = [...eligible]
      ..sort((left, right) {
        final tier = right.quality.index.compareTo(left.quality.index);
        if (tier != 0) return tier;
        final group = priority(left).compareTo(priority(right));
        if (group != 0) return group;
        final leftTime = medians[left.key], rightTime = medians[right.key];
        if (leftTime != rightTime) {
          return leftTime == null
              ? 1
              : rightTime == null
              ? -1
              : leftTime.compareTo(rightTime);
        }
        return order[left.key]!.compareTo(order[right.key]!);
      });
    var firstTier = AudioLevel.lossless;
    Duration? best;
    for (final candidate in sorted) {
      if (candidate.quality != AudioLevel.hires &&
          candidate.quality != AudioLevel.lossless) {
        continue;
      }
      final latency = medians[candidate.key];
      if (latency != null && (best == null || latency < best)) {
        best = latency;
        firstTier = candidate.quality;
      }
    }
    final hit = sorted.firstWhere((candidate) => candidate.key == hot!.key);
    final prefix = [
      ...sorted.where(
        (candidate) =>
            candidate.quality == hit.quality &&
            priority(candidate) < priority(hit),
      ),
      hit,
    ];
    final prefixKeys = prefix.map((candidate) => candidate.key).toSet();
    return [
      ...prefix,
      ..._coldRotation(
        sorted,
        firstTier,
        medians,
        priority,
      ).where((candidate) => !prefixKeys.contains(candidate.key)),
    ];
  }

  List<SourceCandidate> _coldRotation(
    List<SourceCandidate> sorted,
    AudioLevel firstTier,
    Map<String, Duration> medians,
    int Function(SourceCandidate) priority,
  ) {
    final lossless = sorted
        .where((c) => c.quality == AudioLevel.lossless)
        .firstOrNull;
    final provenHires = firstTier == AudioLevel.hires
        ? sorted
              .where(
                (c) =>
                    c.quality == AudioLevel.hires &&
                    medians.containsKey(c.key) &&
                    (lossless == null || priority(c) <= priority(lossless)),
              )
              .firstOrNull
        : null;
    final first =
        provenHires ??
        lossless ??
        sorted
            .where(
              (c) =>
                  c.quality == AudioLevel.high || c.quality == AudioLevel.low,
            )
            .firstOrNull ??
        sorted.first;
    final result = [first];
    final uses = {first.id: 1};
    final high = sorted
        .where((c) => c.quality == AudioLevel.high && c.key != first.key)
        .toList();
    final low = sorted
        .where((c) => c.quality == AudioLevel.low && c.key != first.key)
        .toList();
    var nextHigh = first.quality != AudioLevel.high;
    while (high.isNotEmpty || low.isNotEmpty) {
      final tier = (nextHigh && high.isNotEmpty) || low.isEmpty ? high : low;
      nextHigh = identical(tier, low);
      var best = 0;
      var leastUsed = uses[tier.first.id] ?? 0;
      for (
        var i = 1;
        leastUsed > 0 &&
            i < tier.length &&
            tier[i].official == tier.first.official;
        i++
      ) {
        final used = uses[tier[i].id] ?? 0;
        if (used < leastUsed) {
          best = i;
          leastUsed = used;
        }
      }
      final next = tier.removeAt(best);
      result.add(next);
      uses[next.id] = leastUsed + 1;
    }
    final usedKeys = result.map((c) => c.key).toSet();
    final rest = sorted.where((c) => !usedKeys.contains(c.key));
    bool unprovenHires(SourceCandidate c) =>
        c.quality == AudioLevel.hires && !medians.containsKey(c.key);
    return [
      ...result,
      ...rest.where((c) => !unprovenHires(c)),
      ...rest.where(unprovenHires),
    ];
  }

  Duration _median(List<Duration> values) {
    values.sort();
    return values.length == 2
        ? Duration(
            microseconds:
                (values.first.inMicroseconds + values.last.inMicroseconds) ~/ 2,
          )
        : values[values.length ~/ 2];
  }
}
