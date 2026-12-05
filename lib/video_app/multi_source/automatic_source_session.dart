part of 'source_coordinator.dart';

/// 逐次向同一播放器交付地址；慢请求只有一个可撤销的备用探测。
class AutomaticSourceSession extends SourceSession {
  AutomaticSourceSession({
    required List<SourceCandidate> candidates,
    required super.resolve,
    super.onChanged,
    super.exclusions,
    super.budget = const Duration(seconds: 30),
    super.resolveTimeout,
    super.resolveTimeoutFor,
    super.now,
    this.allowParallel = true,
    this.sameQualityOnly = false,
    this.hedgeDelay = const Duration(seconds: 1),
    this.hedgeDelayFor,
    this.onHedge,
    this.firstProbeTimeoutFor,
    this.promoteOfficialStandardOnTimeout = false,
  }) : super(candidates: _ordered(candidates, sameQualityOnly));

  final bool allowParallel, sameQualityOnly, promoteOfficialStandardOnTimeout;
  final Duration hedgeDelay;
  final Duration Function(SourceCandidate active, SourceCandidate backup)?
  hedgeDelayFor;
  final void Function(SourceCandidate active, Duration elapsed)? onHedge;
  final Duration? Function(SourceCandidate candidate)? firstProbeTimeoutFor;
  final _deferred = <String>{};
  final _resolving =
      <SourceAttempt, ({CancelToken token, Timer limit, DateTime started})>{};
  final _ready = <ResolvedSource>[];
  ResolvedSource? _delivered;
  Completer<ResolvedSource?>? _waiting;
  Timer? _hedge;
  bool _standardOffered = false;

  static List<SourceCandidate> _ordered(
    List<SourceCandidate> candidates,
    bool sameQualityOnly,
  ) {
    final seen = <String>{};
    final eligible = [
      for (final c in candidates)
        if (seen.add(c.key)) c,
    ];
    if (!sameQualityOnly) return eligible;
    final tiers = eligible.map((c) => c.quality).toSet();
    return [
      for (final tier in tiers) ...eligible.where((c) => c.quality == tier),
    ];
  }

  @override
  int get remaining => super.remaining + _ready.length;

  @override
  Future<ResolvedSource?> next() {
    if (cancelled || _fatal || _delivered != null || _waiting != null) {
      return Future.value();
    }
    if (budgetExpired) {
      _stopResolving(
        failure: const SourceFailure('timeout', SourceStrings.timeout),
      );
      return Future.value();
    }
    final waiting = _waiting = Completer<ResolvedSource?>();
    // 唯有上次交付的媒体已失败时，才会带着旧的在途探测再次索取。
    _advance(replaceFailed: _resolving.isNotEmpty);
    return waiting.future;
  }

  // 游标之前全是已经发起或跳过的候选。不同来源可越过同源的后续档位。
  int _nextEligible() {
    final active = _resolving.keys.firstOrNull?.candidate;
    for (var i = _next; i < candidates.length; i++) {
      final candidate = candidates[i];
      if (active == null ||
          (allowParallel &&
              candidate.id != active.id &&
              (!sameQualityOnly || candidate.quality == active.quality))) {
        return i;
      }
    }
    return -1;
  }

  void _advance({bool replaceFailed = false}) {
    _hedge?.cancel();
    if (_waiting == null) return;
    if (cancelled || _fatal || budgetExpired) {
      if (budgetExpired) {
        _stopResolving(
          failure: const SourceFailure('timeout', SourceStrings.timeout),
        );
      }
      _finish(null);
      return;
    }
    if (_ready.isNotEmpty) {
      _delivered = _ready.removeAt(0);
      _finish(_delivered);
      return;
    }
    if (_resolving.length >= 2) return;
    final index = _nextEligible();
    if (index < 0) {
      if (_resolving.isEmpty) _finish(null);
      return;
    }
    if (_resolving.isEmpty || replaceFailed) {
      _start(index);
    } else {
      final active = _resolving.keys.single;
      final request = _resolving[active]!;
      final delay =
          hedgeDelayFor?.call(active.candidate, candidates[index]) ??
          hedgeDelay;
      _hedge = Timer(delay, () {
        if (_waiting != null &&
            _resolving.length == 1 &&
            identical(_resolving.keys.single, active) &&
            !request.token.isCancelled &&
            !budgetExpired) {
          _start(index, hedged: active);
        }
      });
    }
  }

  void _finish(ResolvedSource? source) {
    _hedge?.cancel();
    final waiting = _waiting;
    _waiting = null;
    waiting?.complete(source);
  }

  void _start(int index, {SourceAttempt? hedged}) {
    final candidate = candidates.removeAt(index);
    candidates.insert(_next++, candidate);
    final attempt = SourceAttempt(candidate, SourceStage.resolving);
    final token = CancelToken();
    attempts.add(attempt);
    final fullWindow = resolveTimeoutFor?.call(candidate) ?? resolveTimeout;
    final probeWindow = sameQualityOnly || _deferred.contains(candidate.key)
        ? null
        : firstProbeTimeoutFor?.call(candidate);
    final shortProbe =
        probeWindow != null &&
        probeWindow > Duration.zero &&
        probeWindow < fullWindow;
    final window = shortProbe ? probeWindow : fullWindow;
    final remainingTime = timeLeft;
    final duration = remainingTime < window ? remainingTime : window;
    // VM 计时器按整毫秒纳入事件队列。向上取整可避免总截止之前误补新候选。
    final milliseconds = (duration.inMicroseconds + 999) ~/ 1000;
    final limit = Timer(Duration(milliseconds: milliseconds), () {
      _settle(
        attempt,
        failure: const SourceFailure('timeout', SourceStrings.timeout),
        defer: shortProbe,
      );
    });
    _resolving[attempt] = (token: token, limit: limit, started: _now());
    onChanged?.call();
    if (!_resolving.containsKey(attempt)) return;
    final started = _now();
    _resolving[attempt] = (token: token, limit: limit, started: started);
    Future.sync(() => resolve(candidate, token)).then<void>(
      (result) => _settle(attempt, result: result),
      onError: (Object error, StackTrace _) =>
          _settle(attempt, failure: sourceFailure(error)),
    );
    final active = _resolving[hedged];
    if (hedged != null &&
        active != null &&
        _waiting != null &&
        !token.isCancelled &&
        !active.token.isCancelled &&
        !budgetExpired) {
      onHedge?.call(hedged.candidate, started.difference(active.started));
    }
    _advance();
  }

  void _settle(
    SourceAttempt attempt, {
    ResolvedSource? result,
    SourceFailure? failure,
    bool defer = false,
  }) {
    final request = _resolving.remove(attempt);
    if (request == null) return;
    request.limit.cancel();
    request.token.cancel(SourceStrings.resolutionEnded);
    if (budgetExpired) {
      failure = const SourceFailure('timeout', SourceStrings.timeout);
      // 先取消本轮所有请求，再让调用方看到到期结果并可能同步续试。
      _stopResolving(failure: failure);
    } else if (defer && _deferred.add(attempt.candidate.key)) {
      // 仅首次短探测到期可后置一次；移动现有候选，保持队列键唯一。
      candidates.remove(attempt.candidate);
      candidates.add(attempt.candidate);
      _next--;
    } else if (result != null &&
        (_failedUrls.contains(result.url.toString()) ||
            _delivered?.url == result.url ||
            _ready.any((r) => r.url == result.url))) {
      failure = const SourceFailure('duplicate', SourceStrings.duplicateUrl);
    }
    if (failure == null) {
      attempt.stage = SourceStage.resolved;
      _ready.add(result!);
    } else {
      attempt.stage = SourceStage.failed;
      attempt.message = failure.message;
      if (failure.sourceWide) _excludeSource(attempt.candidate.id);
      if (failure.fatal) {
        _fatal = true;
        _stopResolving();
        _ready.clear();
      }
      if (promoteOfficialStandardOnTimeout &&
          !_standardOffered &&
          !sameQualityOnly &&
          !attempt.candidate.official &&
          (failure.code == 'timeout' || failure.code == 'requestTimeout')) {
        _standardOffered = true;
        final standard = candidates.indexWhere(
          (c) => c.official && c.quality == AudioLevel.low,
          _next,
        );
        if (standard > _next) {
          candidates.insert(_next, candidates.removeAt(standard));
        }
      }
    }
    _advance(replaceFailed: failure != null);
    onChanged?.call();
  }

  void _excludeSource(String id) {
    _unavailable.add(id);
    final skipped = candidates.skip(_next).where((c) => c.id == id).toList();
    for (final candidate in skipped) {
      candidates.remove(candidate);
      candidates.insert(_next++, candidate);
      attempts.add(
        SourceAttempt(
          candidate,
          SourceStage.skipped,
          SourceStrings.sourceUnavailable,
        ),
      );
    }
  }

  void _stopResolving({SourceFailure? failure}) {
    _hedge?.cancel();
    for (final entry in _resolving.entries) {
      entry.key.stage = failure == null
          ? SourceStage.cancelled
          : SourceStage.failed;
      entry.key.message = failure?.message;
      entry.value.limit.cancel();
      entry.value.token.cancel(SourceStrings.resolutionEnded);
    }
    _resolving.clear();
  }

  /// 起播后撤销尚未结束的竞争请求。已就绪且未尝试解码的地址可供故障恢复。
  void confirmPlayback() => _stopResolving();

  @override
  void failed(ResolvedSource source, SourceFailure failure) {
    if (!identical(_delivered, source)) return;
    _delivered = null;
    super.failed(source, failure);
  }

  @override
  void cancel() {
    super.cancel();
    _stopResolving();
    _ready.clear();
    _delivered = null;
    _finish(null);
  }
}
