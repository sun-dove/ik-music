part of 'local_lx_source_bridge.dart';

extension _IkBundledSourceBridge on IkLocalLxSourceBridge {
  IkCatalogEntry? _publicBundleIdentity(IkBundledSource source) {
    final entry = _bundledCatalog!.entries
        .where(
          (entry) => source.publicSourceKey == null
              ? entry.contentSha256 == source.sha256 &&
                    entry.byteLength == source.byteLength
              : entry.sourceKey == source.publicSourceKey,
        )
        .firstOrNull;
    if (source.publicSourceKey != null &&
        (entry == null ||
            entry.contentSha256 != source.sha256 ||
            entry.byteLength != source.byteLength)) {
      throw IkLocalLxSourceBridge._invalidManifest;
    }
    return entry;
  }

  IkCatalogEntry? _publicBundleEntry(IkBundledSource source) {
    final entry = _publicBundleIdentity(source);
    final blocked = entry?.blockReason(runtimeId);
    if (blocked != null) throw LxSourceException('platform', blocked);
    return entry;
  }

  String _bundleScript(String raw) =>
      raw.startsWith('\uFEFF') ? raw.substring(1) : raw;

  bool _bundleMatches(SourceEntry entry, String raw) =>
      hashes.sha256.convert(utf8.encode(entry.config.script)).toString() ==
          entry.config.sha256 &&
      (entry.config.script == raw || entry.config.script == _bundleScript(raw));

  void _setBundled(IkBundledSource source, String state, String status) {
    _results[source.sourceKey] = IkLocalLxSourceResult(
      name: source.name,
      version: source.version,
      sha256: source.sha256,
      selected: false,
      state: state,
      status: status,
    );
    _notify();
  }

  Future<IkBundledSourceManifest> _bundleManifest() async =>
      _bundledManifest ??= await _bundledAssets!.loadManifest();

  /// 只做本地校验与冷启动迁移；不得读取容器尚未建立的 busy 回调。
  Future<void> _reconcileBundledStartup() async {
    if (_bundledAssets == null || _startupReconciled || _disposed) return;
    try {
      final manifest = await _bundleManifest();
      _loadReceipts();
      for (final source in manifest.sources) {
        if (_disposed) return;
        try {
          final raw = await _bundledAssets.readScript(source);
          final public = _publicBundleEntry(source);
          await settings.serialize(() async {
            if (_disposed || settings.writesBlocked || settings.editing) {
              _setBundled(source, 'deferred', IkLocalLxStrings.waitForIdle);
              return;
            }
            final plan = _planBundle(source, raw, public, cleanup: true);
            await _persistBundlePlan(plan, notifyPlayback: false);
            _showBundlePlan(source, plan);
          });
        } catch (error) {
          final code = error is LxSourceException ? error.code : 'storage';
          _setBundled(source, 'failed', IkLocalLxSourceBridge._failure(code));
        }
      }
      _startupReconciled = true;
    } catch (error) {
      final code = error is LxSourceException ? error.code : 'metadata';
      message = IkLocalLxSourceBridge._failure(code);
      _notify();
    }
  }

  Future<void> _runBundled({required bool retry}) async {
    if (_disposed || busy) return;
    busy = true;
    message = IkLocalLxStrings.opening;
    _notify();
    try {
      await _reconcileBundledStartup();
      final manifest = await _bundleManifest();
      if (manifest.sources.isEmpty) {
        _results.clear();
        message = IkLocalLxStrings.noManifest;
        return;
      }
      _loadReceipts();
      final unavailable = <(IkBundledSource, String)>[];
      for (final source in manifest.sources) {
        if (_disposed) break;
        try {
          final raw = await _bundledAssets!.readScript(source);
          final public = _publicBundleEntry(source);
          if (_paused) {
            _setBundled(source, 'deferred', IkLocalLxStrings.waitForIdle);
            continue;
          }
          await _prepareBundled(source, raw, public);
        } catch (error) {
          if (_disposed) break;
          final code = error is LxSourceException ? error.code : 'storage';
          if (code == 'busy' || code == 'cancelled') {
            _setBundled(source, 'deferred', IkLocalLxStrings.deferred);
          } else {
            final recorded = await _recordBundleFailure(source, code);
            if (retainUnavailableSources) unavailable.add((source, code));
            _setBundled(
              source,
              'failed',
              IkLocalLxStrings.failed(
                IkLocalLxSourceBridge._failure(code),
                recorded,
              ),
            );
          }
        }
      }
      for (final (source, failureCode) in unavailable) {
        if (_disposed) break;
        try {
          await _retainUnavailableBundled(source, failureCode);
        } catch (error) {
          final code = error is LxSourceException ? error.code : 'storage';
          _setBundled(
            source,
            code == 'busy' || code == 'cancelled' ? 'deferred' : 'failed',
            IkLocalLxSourceBridge._failure(code),
          );
        }
      }
      if (!_disposed) {
        message = IkLocalLxStrings.builtInSummary(
          results.where((r) => r.state == 'imported').length,
          results.where((r) => r.state == 'existing').length,
          results.where((r) => r.state == 'failed').length,
          results.where((r) => r.state == 'deferred').length,
          results.where((r) => r.state == 'removed').length,
        );
      }
    } catch (error) {
      final code = error is LxSourceException ? error.code : 'metadata';
      message = IkLocalLxSourceBridge._failure(code);
    } finally {
      busy = false;
      _activeToken = null;
      _notify();
    }
    if (!_disposed &&
        results.any((result) => result.state == 'deferred') &&
        !settings.writesBlocked &&
        _paused &&
        !retryQueued) {
      unawaited(retryFailures());
    }
  }

  SourceEntry? _bundleEntry(String? id, SourceCollection collection) =>
      collection.entries.where((entry) => entry.id == id).firstOrNull;

  IkManagedRecord _bundleIdentity(
    IkManagedRecord record,
    SourceEntry entry,
    IkBundledSource source,
    String raw,
  ) => record.copyWith(
    entryId: entry.id,
    contentSha256: _bundleMatches(entry, raw) ? source.sha256 : null,
    scriptSha256:
        record.runtimeId != null && record.scriptSha256 != entry.config.sha256
        ? null
        : entry.config.sha256,
    disabled: record.disabled || !entry.config.enabled,
    downloadChoice: entry.config.allowForDownloads,
  );

  // 必须在 settings.serialize 内调用；不持有初始化前的集合快照。
  _BundledPlan _planBundle(
    IkBundledSource source,
    String raw,
    IkCatalogEntry? public, {
    bool cleanup = false,
  }) {
    var collection = settings.value;
    final records = {...settings.managed.records};
    var publicRecord = public == null ? null : records[public.sourceKey];
    if (publicRecord?.entryId != null &&
        publicRecord?.removed != true &&
        _bundleEntry(publicRecord!.entryId, collection) == null) {
      publicRecord = publicRecord.copyWith(removed: true, clearPending: true);
      records[public!.sourceKey] = publicRecord;
    }
    var record = records[source.sourceKey];
    if (record == null) {
      final receipt = _receipts[source.sha256];
      if (receipt?['state'] == 'complete') {
        final id = receipt!['entryId'] as String?;
        final original = _bundleEntry(id, collection);
        // 原ID消失就是该旧身份已被删除；绝不能先按hash认领其他存活项。
        record = IkManagedRecord(
          entryId: id,
          contentSha256: source.sha256,
          scriptSha256: receipt['scriptSha256'] as String?,
          removed: original == null,
          disabled: original != null && !original.config.enabled,
          downloadChoice: original?.config.allowForDownloads ?? false,
        );
      } else if (publicRecord?.removed == true ||
          publicRecord?.disabled == true) {
        record = IkManagedRecord(
          entryId: publicRecord!.entryId,
          removed: publicRecord.removed,
          disabled: publicRecord.disabled,
          downloadChoice: publicRecord.downloadChoice,
        );
      } else {
        record = const IkManagedRecord();
      }
    }
    var existing = _bundleEntry(record.entryId, collection);
    if (record.entryId == null &&
        (publicRecord?.removed == true || publicRecord?.disabled == true)) {
      record = record.copyWith(
        entryId: publicRecord!.entryId,
        removed: publicRecord.removed,
        disabled: publicRecord.disabled,
        clearPending: publicRecord.removed,
      );
      existing = _bundleEntry(record.entryId, collection);
    }
    if (record.entryId != null && existing == null && !record.removed) {
      record = record.copyWith(removed: true, clearPending: true);
    }
    records[source.sourceKey] = record;
    if (record.removed) {
      if (public != null &&
          publicRecord == null &&
          !collection.entries.any((entry) => _bundleMatches(entry, raw))) {
        // 旧身份已删且没有另一存活身份时，公开目录也必须认同该删除。
        records[public.sourceKey] = const IkManagedRecord(removed: true);
      }
      return _BundledPlan(collection, records, state: 'removed', stopped: true);
    }

    var canonical = _bundleEntry(publicRecord?.entryId, collection);
    canonical ??= public == null
        ? null
        : collection.entries
              .where(
                (entry) =>
                    _bundledCatalog!.matchesOrigin(
                      public,
                      entry.config.origin,
                    ) &&
                    _bundleMatches(entry, raw),
              )
              .firstOrNull;

    // 仅清理已证实的公开/旧私人别名；停用、首选及下载授权有冲突就保留。
    if (existing != null &&
        canonical != null &&
        existing.id != canonical.id &&
        _bundleMatches(existing, raw) &&
        _bundleMatches(canonical, raw)) {
      final removable =
          cleanup &&
          !existing.config.enabled &&
          canonical.config.enabled &&
          collection.preferredId != existing.id &&
          existing.config.allowForDownloads ==
              canonical.config.allowForDownloads &&
          publicRecord?.removed != true &&
          publicRecord?.disabled != true;
      if (removable) {
        final removedId = existing.id;
        collection = collection.remove(removedId);
        for (final key in records.keys.toList()) {
          if (records[key]!.entryId == removedId) {
            records[key] = records[key]!.copyWith(
              disabled: true,
              removed: true,
              clearPending: true,
              clearEntryId: true,
            );
          }
        }
        if (public != null && publicRecord == null) {
          records[public.sourceKey] = _bundleIdentity(
            const IkManagedRecord(),
            canonical,
            source,
            raw,
          );
        }
        return _BundledPlan(
          collection,
          records,
          state: 'removed',
          stopped: true,
        );
      }
      return _BundledPlan(
        collection,
        records,
        entry: existing,
        stopped: true,
        status: '同正文音源的停用、首选或下载授权存在冲突，已保留原设置',
      );
    }
    if (record.disabled || (existing != null && !existing.config.enabled)) {
      if (existing != null) {
        records[source.sourceKey] = _bundleIdentity(
          record,
          existing,
          source,
          raw,
        );
        if (public != null &&
            publicRecord == null &&
            _bundleMatches(existing, raw)) {
          records[public.sourceKey] = _bundleIdentity(
            const IkManagedRecord(),
            existing,
            source,
            raw,
          );
        }
      }
      return _BundledPlan(
        collection,
        records,
        entry: existing,
        stopped: true,
        status: existing == null ? '当前已停用，保留原设置' : null,
      );
    }
    if (publicRecord?.removed == true || publicRecord?.disabled == true) {
      return _BundledPlan(
        collection,
        records,
        entry: existing,
        stopped: true,
        status: '公开身份的删除或停用设置存在冲突，已保留原设置',
      );
    }
    existing ??= canonical;
    existing ??= collection.entries
        .where((entry) => _bundleMatches(entry, raw))
        .firstOrNull;
    if (existing != null) {
      record = _bundleIdentity(record, existing, source, raw);
      records[source.sourceKey] = record;
    }
    if (public != null && existing != null) {
      final previous = records[public.sourceKey] ?? const IkManagedRecord();
      final priorEntry = _bundleEntry(previous.entryId, collection);
      if (priorEntry != null && priorEntry.id != existing.id) {
        return _BundledPlan(
          collection,
          records,
          entry: existing,
          stopped: true,
          status: '公开身份已有其他音源，已保留原设置与更新状态',
        );
      }
      records[public.sourceKey] = _bundleIdentity(
        previous,
        existing,
        source,
        raw,
      );
    }
    final controlled = [
      records[source.sourceKey],
      if (public != null) records[public.sourceKey],
    ].whereType<IkManagedRecord>();
    final pending = controlled.any((record) => record.pending != null);
    final held = controlled.any(
      (record) => record.rollbackHold || record.followsUpstream,
    );
    return _BundledPlan(
      collection,
      records,
      entry: existing,
      state: pending ? 'deferred' : null,
      status: pending
          ? '已有准备项等待原发布边界，保留原更新状态'
          : held
          ? '保留现有回滚或跟随上游设置，不替换当前音源'
          : null,
      stopped:
          pending ||
          held ||
          existing != null &&
              (!existing.config.enabled || !_bundleMatches(existing, raw)),
    );
  }

  Future<void> _persistBundlePlan(
    _BundledPlan plan, {
    required bool notifyPlayback,
  }) async {
    final changed =
        !identical(plan.collection, settings.value) ||
        jsonEncode(
              plan.records.map((key, value) => MapEntry(key, value.toJson())),
            ) !=
            jsonEncode(
              settings.managed.records.map(
                (key, value) => MapEntry(key, value.toJson()),
              ),
            );
    if (!changed) return;
    await settings.persist(
      plan.collection,
      settings.managed.copyWith(records: plan.records),
      notifyPlayback: notifyPlayback,
    );
  }

  void _showBundlePlan(
    IkBundledSource source,
    _BundledPlan plan, {
    bool imported = false,
  }) {
    final entry = plan.entry;
    _setBundled(
      source,
      plan.state ??
          (imported
              ? 'imported'
              : entry == null && !plan.stopped
              ? 'waiting'
              : 'existing'),
      plan.status ??
          (plan.state == 'removed'
              ? IkLocalLxStrings.removed
              : entry == null
              ? IkLocalLxStrings.waiting
              : imported
              ? IkLocalLxStrings.importedKeepPolicy
              : IkLocalLxStrings.existing(
                  entry.config.name,
                  entry.config.enabled,
                )),
    );
  }

  Future<void> _prepareBundled(
    IkBundledSource source,
    String raw,
    IkCatalogEntry? public,
  ) async {
    _checkAvailable();
    // 先稳定认领已有项，使初始化期间的普通删除/停用能留下同一身份记录。
    final initial = await settings.serialize(() async {
      _checkAvailable();
      final plan = _planBundle(source, raw, public);
      await _persistBundlePlan(plan, notifyPlayback: true);
      return plan;
    });
    if (initial.stopped) {
      _showBundlePlan(source, initial);
      return;
    }
    final existing = initial.entry;
    final script = existing?.config.script ?? _bundleScript(raw);
    final scriptHash = hashes.sha256.convert(utf8.encode(script)).toString();
    final check = existing == null
        ? null
        : SourceCheckStore(settings.preferences.box).load()[existing.id];
    _setBundled(source, 'initializing', IkLocalLxStrings.preparing);
    final sources =
        existing != null &&
            check?.outcome == 'initialized' &&
            check!.applies(existing, runtimeId)
        ? existing.config.sources
        : await _inspect(script);
    if (!sources.entries.any(
      (entry) =>
          ['tx', 'wy', 'kg'].contains(entry.key) && entry.value.isNotEmpty,
    )) {
      throw const LxSourceException(
        'platform',
        IkLocalLxStrings.unsupportedPlatform,
      );
    }
    final file = existing == null && public == null
        ? await _bundledAssets!.materialize(source, directory)
        : null;
    await settings.serialize(() async {
      _checkAvailable();
      var plan = _planBundle(source, raw, public);
      if (plan.stopped) {
        await _persistBundlePlan(plan, notifyPlayback: true);
        _showBundlePlan(source, plan);
        return;
      }
      final prior = plan.entry;
      if (prior != null && prior.config.sha256 != scriptHash) {
        // 初始化期间更新了正文；本次结果不能替新正文发放检查记录。
        await _persistBundlePlan(plan, notifyPlayback: true);
        _showBundlePlan(source, plan);
        return;
      }
      final id = prior?.id ?? source.sourceKey;
      if (prior == null &&
          plan.collection.entries.any((entry) => entry.id == id)) {
        throw const LxSourceException(
          'integrity',
          IkLocalLxStrings.conflictingSource,
        );
      }
      final entry =
          prior ??
          SourceEntry(
            id,
            LxSourceConfig(
              name: source.name,
              version: source.version,
              origin: public == null
                  ? file!.uri
                  : _bundledCatalog!.origin(public),
              script: script,
              sha256: scriptHash,
              sources: sources,
              enabled: true,
            ),
          );
      final records = {...plan.records};
      final checkedAt = DateTime.now().toUtc().toIso8601String();
      for (final key in [
        source.sourceKey,
        if (public != null) public.sourceKey,
      ]) {
        records[key] = (records[key] ?? const IkManagedRecord()).copyWith(
          entryId: id,
          contentSha256: source.sha256,
          scriptSha256: scriptHash,
          runtimeId: runtimeId,
          checkedAt: checkedAt,
          disabled: !entry.config.enabled,
          downloadChoice: entry.config.allowForDownloads,
          clearFailure: true,
        );
      }
      plan = _BundledPlan(
        prior == null
            ? plan.collection.copyWith(
                entries: [...plan.collection.entries, entry],
              )
            : plan.collection,
        records,
        entry: entry,
      );
      await _persistBundlePlan(plan, notifyPlayback: true);
      _showBundlePlan(source, plan, imported: prior == null);
    });
  }

  Future<void> _retainUnavailableBundled(
    IkBundledSource source,
    String failureCode,
  ) async {
    _checkAvailable();
    final raw = await _bundledAssets!.readScript(source);
    final public = _publicBundleIdentity(source);
    await settings.serialize(() async {
      _checkAvailable();
      final plan = _planBundle(source, raw, public);
      if (plan.stopped || plan.entry != null) {
        await _persistBundlePlan(plan, notifyPlayback: true);
        _showBundlePlan(source, plan);
        return;
      }
      if (plan.collection.entries.any(
        (entry) => entry.id == source.sourceKey,
      )) {
        throw const LxSourceException(
          'integrity',
          IkLocalLxStrings.conflictingSource,
        );
      }
      final origin = public == null
          ? (await _bundledAssets.materialize(source, directory)).uri
          : _bundledCatalog!.origin(public);
      final script = _bundleScript(raw);
      final scriptHash = hashes.sha256.convert(utf8.encode(script)).toString();
      final entry = SourceEntry(
        source.sourceKey,
        LxSourceConfig(
          name: source.name,
          version: source.version,
          origin: origin,
          script: script,
          sha256: scriptHash,
          sources: const {},
          enabled: false,
        ),
      );
      final records = {...plan.records};
      for (final key in [
        source.sourceKey,
        if (public != null) public.sourceKey,
      ]) {
        // 仅登记可删除的正文身份；失败项不能得到初始化通过记录。
        records[key] = (records[key] ?? const IkManagedRecord()).copyWith(
          entryId: entry.id,
          contentSha256: source.sha256,
          scriptSha256: scriptHash,
          disabled: true,
          failureCode: failureCode,
        );
      }
      await _persistBundlePlan(
        _BundledPlan(
          plan.collection.copyWith(
            entries: [...plan.collection.entries, entry],
          ),
          records,
          entry: entry,
        ),
        notifyPlayback: true,
      );
      _setBundled(
        source,
        'failed',
        '已保留为停用音源，可在音源管理中删除；${IkLocalLxSourceBridge._failure(failureCode)}',
      );
    });
  }

  Future<bool> _recordBundleFailure(IkBundledSource source, String code) async {
    try {
      return await settings.serialize(() async {
        if (_disposed || _paused) return false;
        final record = settings.managed.records[source.sourceKey];
        if (record?.removed == true ||
            record?.disabled == true ||
            _bundleEntry(record?.entryId, settings.value) != null) {
          return false;
        }
        await settings.persist(
          settings.value,
          settings.managed.copyWith(
            records: {
              ...settings.managed.records,
              source.sourceKey: (record ?? const IkManagedRecord()).copyWith(
                failureCode: code,
              ),
            },
          ),
        );
        return true;
      });
    } catch (_) {
      return false;
    }
  }
}

class _BundledPlan {
  const _BundledPlan(
    this.collection,
    this.records, {
    this.entry,
    this.state,
    this.status,
    this.stopped = false,
  });
  final SourceCollection collection;
  final Map<String, IkManagedRecord> records;
  final SourceEntry? entry;
  final String? state, status;
  final bool stopped;
}
