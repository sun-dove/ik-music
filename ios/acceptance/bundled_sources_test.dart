import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/l10n/expanded_strings.dart';
import 'package:mconnect/l10n/ik_local_lx_strings.dart';
import 'package:mconnect/l10n/source_strings.dart';
import 'package:mconnect/video_app/built_in/bundled_source_assets.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/catalog_coordinator.dart';
import 'package:mconnect/video_app/built_in/catalog_panel.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/built_in/local_lx_source_bridge.dart';
import 'package:mconnect/video_app/built_in/managed_settings.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/source_checks.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';

// 正式包内源验收门：仅人工脚本，无私人源、账号或在线依赖。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Box realBox;
  late _Box box;
  late IkManagedSourceSettings settings;
  late _Assets bundle;
  late _Engine engine;
  late IkSourceCatalog catalog;
  final bridges = <IkLocalLxSourceBridge>[];
  const sourceKey = 'bundled:fixture';
  const publicKey = 'pdone:fixture';
  const script = '/*\n * @name 验收源\n * @version 1\n */\nvoid 0;';
  String digest(String text) => sha256.convert(utf8.encode(text)).toString();

  Map<String, Object> row(String text, {bool public = true}) => {
    'sourceKey': sourceKey,
    'name': '验收源',
    'version': '1',
    'relativeFile': 'scripts/${digest(text)}.js',
    'byteLength': utf8.encode(text).length,
    'sha256': digest(text),
    if (public) 'publicSourceKey': publicKey,
  };
  void package(String text, {bool public = true}) {
    bundle.rows = [row(text, public: public)];
    bundle.files['assets/bundled-sources/scripts/${digest(text)}.js'] = utf8
        .encode(text);
  }

  IkLocalLxSourceBridge bridge({
    bool Function()? busy,
    String runtimeId = 'fixture-runtime',
  }) {
    final value = IkLocalLxSourceBridge.bundled(
      settings: settings,
      engine: engine,
      directory: Directory('${root.path}/released'),
      runtimeId: runtimeId,
      catalog: catalog,
      assets: IkBundledSourceAssets(bundle: bundle),
      isSourceWorkBusy: busy,
    );
    bridges.add(value);
    return value;
  }

  SourceEntry entry(
    String id, {
    String text = script,
    bool enabled = true,
    bool downloads = false,
    bool public = false,
  }) => SourceEntry(
    id,
    LxSourceConfig(
      name: '验收源',
      version: '1',
      origin: public
          ? catalog.origin(catalog.entries.single)
          : Uri.file('${root.path}/$id.js'),
      script: text,
      sha256: digest(text),
      sources: const {
        'tx': ['128k'],
      },
      enabled: enabled,
      allowForDownloads: downloads,
    ),
  );
  Future<void> seed(
    List<SourceEntry> entries, {
    Map<String, IkManagedRecord> records = const {},
    String? preferred,
  }) => settings.serialize(
    () => settings.persist(
      SourceCollection(entries: entries, preferredId: preferred),
      IkManagedState(records: records),
    ),
  );
  Future<void> receipt(String id) => realBox.put(
    IkLocalLxSourceBridge.receiptKey,
    jsonEncode({
      'schemaVersion': 1,
      'sources': {
        digest(script): {
          'state': 'complete',
          'entryId': id,
          'scriptSha256': digest(script),
          'runtimeId': 'another-runtime',
        },
      },
    }),
  );
  IkSourceCatalogCoordinator coordinator({_Engine? runtime}) {
    final importer = IkFixedSourceImporter(
      engine: runtime ?? _Engine(),
      fetch: (_, _) async => utf8.encode(script),
    );
    final value = IkSourceCatalogCoordinator(
      catalog: catalog,
      settings: settings,
      importer: importer,
      runtimeId: 'fixture-runtime',
    );
    addTearDown(value.dispose);
    addTearDown(importer.dispose);
    return value;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('lukmusic-bundled-gate-');
    Hive.init(root.path);
    realBox = await Hive.openBox('settings');
    box = _Box(realBox);
    settings = IkManagedSourceSettings(VideoPreferences(box))..load();
    engine = _Engine();
    bundle = _Assets();
    package(script);
    catalog = IkSourceCatalog(
      catalogVersion: 1,
      commit: 'a' * 40,
      entries: [
        IkCatalogEntry(
          sourceKey: publicKey,
          displayName: '公开验收源',
          path: 'fixture/1.js',
          byteLength: utf8.encode(script).length,
          contentSha256: digest(script),
          autoPolicy: 'prepare',
          licenseEvidence: 'fixture',
          licenseNote: '人工验收样例',
        ),
      ],
    );
  });
  tearDown(() async {
    for (final value in bridges) {
      value.dispose();
    }
    bridges.clear();
    settings.dispose();
    await realBox.close();
    // 仅删除本用例 createTemp 创建的目录。
    await root.delete(recursive: true);
  });

  test('空资源清单即使残留旧伴随清单也不导入', () async {
    bundle.rows = [];
    final directory = Directory('${root.path}/released')..createSync();
    File('${directory.path}/manifest.json').writeAsStringSync('legacy');
    final value = bridge();
    await value.reconcileStartup();
    await value.importOnce();
    expect(settings.value.entries, isEmpty);
    expect(value.results, isEmpty);
    expect(engine.inspections, 0);
    expect(value.message, IkLocalLxStrings.noManifest);
  });

  testWidgets('手机管理页删除内置源并保存后，重新启动不恢复', (tester) async {
    final first = bridge();
    await tester.runAsync(first.importOnce);
    final original = settings.value.entries.single;
    final public = coordinator();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [ikSourceCatalogProvider.overrideWithValue(public)],
        child: MaterialApp(
          home: IkSourceEditingScope(
            child: SourceManagerPage.mobile(
              initial: settings.value,
              onImport: (_, _) async => throw StateError('此场景不手动导入'),
              onInspect: (_, _) async {},
              onSave: settings.save,
              onHttp: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(settings.editing, isTrue);
    expect(find.text('验收源'), findsOneWidget);
    final menu = find.byKey(
      ValueKey('manager-mobile-entry-menu-${original.id}'),
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    final remove = find.byKey(const ValueKey('manager-mobile-action-remove'));
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text(SourceStrings.deleteNamed('验收源')), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, ExpandedStrings.delete));
    await tester.pumpAndSettle();
    expect(find.text(SourceStrings.empty), findsOneWidget);
    expect(settings.value.entries.single.id, original.id);
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('manager-save')));
      await settings.serialize(() async {});
    });
    await tester.pumpAndSettle();
    expect(settings.value.entries, isEmpty);
    expect(settings.managed.records[sourceKey]!.removed, isTrue);
    expect(settings.managed.records[publicKey]!.removed, isTrue);
    expect(find.byKey(const ValueKey('manager-save')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(settings.editing, isFalse);
    await tester.runAsync(() async {
      // 重新加载真实持久化设置，模拟覆盖安装后的新进程。
      settings.dispose();
      settings = IkManagedSourceSettings(VideoPreferences(box))..load();
    });
    final restarted = bridge();
    await tester.runAsync(restarted.importOnce);
    expect(settings.value.entries, isEmpty);
    expect(restarted.results.single.state, 'removed');
    expect(engine.inspections, 1);
    final stored = jsonDecode(
      realBox.get(IkManagedSourceSettings.managedKey) as String,
    ) as Map;
    expect((stored['records'] as Map)[sourceKey]['removed'], isTrue);
  });

  test('旧默认构造继续按伴随清单导入并保留原选择策略', () async {
    final directory = Directory('${root.path}/legacy');
    Directory('${directory.path}/scripts').createSync(recursive: true);
    File('${directory.path}/scripts/${digest(script)}.js')
        .writeAsBytesSync(utf8.encode(script));
    File('${directory.path}/manifest.json').writeAsStringSync(
      jsonEncode({
        'schemaVersion': 1,
        'preferSelected': true,
        'sourceFirstWhenSelected': true,
        'sources': [
          {...row(script, public: false), 'selected': true},
        ],
      }),
    );
    final value = IkLocalLxSourceBridge(
      settings: settings,
      engine: engine,
      directory: directory,
      runtimeId: 'fixture-runtime',
    );
    bridges.add(value);
    await value.importOnce();
    expect(settings.value.entries, hasLength(1));
    expect(settings.value.sourceFirst, isTrue);
    expect(settings.value.preferredId, settings.value.entries.single.id);
    expect(settings.managed.records, isEmpty);
    expect(realBox.get(IkLocalLxSourceBridge.receiptKey), contains('complete'));
  });

  for (final failure in ['length', 'hash', 'utf8', 'header']) {
    test('原始$failure失败不初始化、不保存音源', () async {
      final source = bundle.rows.single;
      final path = 'assets/bundled-sources/${source['relativeFile']}';
      if (failure == 'length') {
        source['byteLength'] = (source['byteLength'] as int) + 1;
      } else if (failure == 'hash') {
        bundle.files[path] = List.filled(utf8.encode(script).length, 32);
      } else if (failure == 'header') {
        source['name'] = '其他名称';
      } else {
        final bytes = [0xff, 0xfe];
        final hash = sha256.convert(bytes).toString();
        source['sha256'] = hash;
        source['byteLength'] = bytes.length;
        source['relativeFile'] = 'scripts/$hash.js';
        source.remove('publicSourceKey');
        bundle.files['assets/bundled-sources/scripts/$hash.js'] = bytes;
      }
      final value = bridge();
      await value.importOnce();
      expect(engine.inspections, 0);
      expect(settings.value.entries, isEmpty);
      expect(value.results.single.state, 'failed');
    });
  }

  test('公共别名必须逐字节匹配固定目录证据', () async {
    package('$script\n', public: true);
    final value = bridge();
    await value.importOnce();
    expect(engine.inspections, 0);
    expect(settings.value.entries, isEmpty);
    expect(value.results.single.state, 'failed');
  });

  for (final alias in [true, false]) {
    for (final platform in ['metadata', 'windows']) {
      test('已知公开$platform限制不能通过包内入口或省略别名$alias绕过', () async {
        final old = catalog.entries.single;
        catalog = IkSourceCatalog(
          catalogVersion: 1,
          commit: catalog.commit,
          entries: [
            IkCatalogEntry(
              sourceKey: old.sourceKey,
              displayName: old.displayName,
              path: old.path,
              byteLength: old.byteLength,
              contentSha256: old.contentSha256,
              autoPolicy: platform == 'metadata' ? 'metadataOnly' : 'prepare',
              licenseEvidence: 'fixture',
              licenseNote: '人工限制验收',
              reason: '固定目录禁止自动准备',
              windowsBlockReason: 'Windows平台限制',
            ),
          ],
        );
        package(script, public: alias);
        final value = bridge(runtimeId: 'windows-fixture');
        await value.importOnce();
        expect(settings.value.entries, isEmpty);
        expect(engine.inspections, 0);
        expect(value.results.single.state, 'failed');
      });
    }
  }

  test('冷启动迁移不调用尚未装配消费者的busy闭包', () async {
    final value = bridge(busy: () => throw StateError('消费者尚未装配'));
    await value.reconcileStartup();
    expect(value.results.single.state, 'waiting');
    expect(engine.inspections, 0);
  });

  test('公共先发布、包内随后复用原ID和用户配置', () async {
    await coordinator().prepareOnce();
    final original = settings.value.entries.single;
    await settings.save(
      settings.value
          .replace(
            original.id,
            original.config.copyWith(allowForDownloads: true),
          )
          .prefer(original.id),
    );
    await bridge().importOnce();
    expect(settings.value.entries.single.id, original.id);
    expect(settings.value.preferredId, original.id);
    expect(settings.value.entries.single.config.allowForDownloads, isTrue);
    expect(settings.managed.records[sourceKey]!.entryId, original.id);
    expect(settings.managed.records[publicKey]!.entryId, original.id);
  });

  test('包内先发布时同次写公共别名，随后公共发布不重复', () async {
    await bridge().importOnce();
    final original = settings.value.entries.single.id;
    expect(settings.managed.records[publicKey]!.entryId, original);
    await coordinator().prepareOnce();
    expect(settings.value.entries.single.id, original);
  });

  test('公共初始化在途时包内先提交，公共最终锁仍复用同ID', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final publicEngine = _Engine()
      ..onInspect = () async {
        entered.complete();
        await release.future;
      };
    final pending = coordinator(runtime: publicEngine).prepareOnce();
    await entered.future;
    await bridge().importOnce();
    final original = settings.value.entries.single.id;
    release.complete();
    await pending;
    expect(settings.value.entries.single.id, original);
    expect(settings.managed.records[publicKey]!.entryId, original);
  });

  test('包内初始化在途时公共先提交，复用最新选择与同ID', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    engine.onInspect = () async {
      entered.complete();
      await release.future;
    };
    final value = bridge();
    final pending = value.importOnce();
    await entered.future;
    await coordinator().prepareOnce();
    final original = settings.value.entries.single;
    await settings.save(
      settings.value
          .replace(
            original.id,
            original.config.copyWith(allowForDownloads: true),
          )
          .prefer(original.id)
          .copyWith(sourceFirst: true),
    );
    release.complete();
    await pending;
    expect(settings.value.entries.single.id, original.id);
    expect(settings.value.entries.single.config.allowForDownloads, isTrue);
    expect(settings.value.sourceFirst, isTrue);
    expect(settings.value.preferredId, original.id);
    expect(settings.managed.records[sourceKey]!.entryId, original.id);
  });

  test('同名同版本不同正文不按名称合并', () async {
    await seed([entry('manual', text: '$script\nvoid 1;')]);
    await bridge().importOnce();
    expect(settings.value.entries, hasLength(2));
    expect(settings.value.entries.first.id, 'manual');
  });

  test('删除墓碑在同稳定身份换摘要及重试后仍有效', () async {
    await seed([], records: {sourceKey: const IkManagedRecord(removed: true)});
    package('$script\nvoid 1;', public: false);
    final value = bridge();
    await value.importOnce();
    await value.retryFailures();
    expect(settings.value.entries, isEmpty);
    expect(engine.inspections, 0);
    expect(value.results.single.state, 'removed');
  });

  test('初始化期间删除已有项，最终锁不恢复且没有虚假成功', () async {
    await seed([entry('manual')]);
    final entered = Completer<void>();
    final release = Completer<void>();
    engine.onInspect = () async {
      entered.complete();
      await release.future;
    };
    final value = bridge();
    await value.reconcileStartup();
    final pending = value.importOnce();
    await entered.future;
    await settings.save(settings.value.remove('manual'));
    release.complete();
    await pending;
    expect(settings.value.entries, isEmpty);
    expect(settings.managed.records[sourceKey]!.removed, isTrue);
    expect(value.results.single.state, 'removed');
  });

  test('停用源保留原项且不初始化或自动启用', () async {
    await seed([entry('disabled', enabled: false)]);
    await bridge().importOnce();
    expect(settings.value.entries.single.id, 'disabled');
    expect(settings.value.entries.single.config.enabled, isFalse);
    expect(settings.managed.records[sourceKey]!.disabled, isTrue);
    expect(engine.inspections, 0);
  });

  test('旧停用收据认领公共别名后不会从公开目录再创建一份', () async {
    await seed([entry('disabled', enabled: false)]);
    await receipt('disabled');
    await bridge().importOnce();
    await coordinator().prepareOnce();
    expect(settings.value.entries.single.id, 'disabled');
    expect(settings.managed.records[publicKey]!.disabled, isTrue);
  });

  test('旧收据原ID已删时不认领另一存活同正文项', () async {
    await seed([entry('canonical', public: true)]);
    await receipt('deleted-original');
    final value = bridge();
    await value.importOnce();
    expect(settings.value.entries.single.id, 'canonical');
    expect(settings.managed.records[sourceKey]!.removed, isTrue);
    expect(settings.managed.records[sourceKey]!.entryId, 'deleted-original');
    expect(value.results.single.state, 'removed');
    expect(engine.inspections, 0);
  });

  test('旧收据原ID已删且没有存活同正文项时公开目录也不重建', () async {
    await receipt('deleted-original');
    await bridge().importOnce();
    expect(settings.managed.records[sourceKey]!.removed, isTrue);
    expect(settings.managed.records[publicKey]!.removed, isTrue);
    await coordinator().prepareOnce();
    expect(settings.value.entries, isEmpty);
  });

  test('包内初始化期间公共发布后删除，未绑定稳定身份也继承删除', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    engine.onInspect = () async {
      entered.complete();
      await release.future;
    };
    final value = bridge();
    final importing = value.importOnce();
    await entered.future;
    await coordinator().prepareOnce();
    await settings.save(
      settings.value.remove(settings.value.entries.single.id),
    );
    release.complete();
    await importing;
    expect(settings.managed.records[sourceKey]!.removed, isTrue);
    expect(settings.value.entries, isEmpty);
    package('$script\nvoid 8;', public: false);
    engine.onInspect = null;
    await bridge().importOnce();
    expect(settings.value.entries, isEmpty);
  });

  test('单开头BOM兼容固定导入器，换行差异不规范化', () async {
    package('\uFEFF$script', public: false);
    await seed([entry('existing')]);
    await bridge().importOnce();
    expect(settings.value.entries.single.id, 'existing');
    expect(engine.inspections, 1);
  });

  test('跨运行时旧收据不作为本端初始化通过', () async {
    await seed([entry('original')]);
    await receipt('original');
    await bridge().importOnce();
    expect(engine.inspections, 1);
    final check = SourceCheckStore(box).load()['original']!;
    expect(check.runtimeId, 'fixture-runtime');
    expect(
      check.applies(settings.value.entries.single, 'fixture-runtime'),
      isTrue,
    );
  });

  test('保存失败保留旧集合和状态且结果不报已导入', () async {
    final value = bridge();
    await value.reconcileStartup();
    final before = settings.managed;
    box.rejectWrites = true;
    await value.importOnce();
    expect(settings.value.entries, isEmpty);
    expect(identical(settings.managed, before), isTrue);
    expect(value.results.single.state, 'failed');
    box.rejectWrites = false;
    await value.retryFailures();
    expect(settings.value.entries, hasLength(1));
  });

  test('已有pending与回滚、跟随上游控制状态不被资源认领覆盖', () async {
    final saved = entry('saved', downloads: true);
    final pending = entry('pending', text: '$script\n').config;
    await seed(
      [saved],
      records: {
        publicKey: IkManagedRecord(
          entryId: saved.id,
          pending: pending,
          pendingContentSha256: pending.sha256,
          pendingRuntimeId: 'other-runtime',
          rollbackHold: true,
          followsUpstream: true,
          downloadChoice: true,
        ),
      },
    );
    await bridge().importOnce();
    final record = settings.managed.records[publicKey]!;
    expect(identical(record.pending, pending), isTrue);
    expect(record.rollbackHold, isTrue);
    expect(record.followsUpstream, isTrue);
    expect(record.downloadChoice, isTrue);
    expect(settings.value.entries.single.id, saved.id);
    expect(engine.inspections, 0);
  });

  for (final control in ['pending', 'rollback', 'upstream']) {
    test('没有已发布项时$control控制不会被包内首次发布绕过', () async {
      final pending = entry('pending').config;
      await seed(
        [],
        records: {
          publicKey: IkManagedRecord(
            pending: control == 'pending' ? pending : null,
            pendingRuntimeId: control == 'pending' ? 'fixture-runtime' : null,
            pendingContentSha256: control == 'pending' ? pending.sha256 : null,
            rollbackHold: control == 'rollback',
            followsUpstream: control == 'upstream',
          ),
        },
      );
      await bridge().importOnce();
      expect(settings.value.entries, isEmpty);
      expect(engine.inspections, 0);
      expect(
        settings.managed.records[publicKey]!.pending,
        control == 'pending' ? same(pending) : isNull,
      );
    });
  }

  test('已有跟随上游新正文保持原配置，包内旧版本不覆盖', () async {
    final updated = entry('updated', text: '$script\nvoid 2;', downloads: true);
    await seed(
      [updated],
      records: {
        publicKey: IkManagedRecord(entryId: updated.id, followsUpstream: true),
      },
    );
    await bridge().importOnce();
    expect(
      identical(settings.value.entries.single.config, updated.config),
      isTrue,
    );
    expect(engine.inspections, 0);
  });

  test('初始化期间进入编辑状态不发布，空闲重试只发布一份', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    engine.onInspect = () async {
      entered.complete();
      await release.future;
    };
    final value = bridge();
    final pending = value.importOnce();
    await entered.future;
    settings.beginEditing();
    release.complete();
    await pending;
    expect(settings.value.entries, isEmpty);
    expect(value.results.single.state, 'deferred');
    settings.endEditing();
    engine.onInspect = null;
    await value.retryFailures();
    expect(settings.value.entries, hasLength(1));
  });

  test('冷启动窄去重保留原ID排序首选授权及有效检查，冗余身份留墓碑', () async {
    final canonical = entry('canonical', public: true);
    final redundant = entry('redundant', enabled: false);
    final other = entry('other', text: '$script\nvoid 1;');
    await seed(
      [other, canonical, redundant],
      preferred: canonical.id,
      records: {publicKey: IkManagedRecord(entryId: canonical.id)},
    );
    final checked = SourceCheckRecord(
      entryId: canonical.id,
      scriptSha256: canonical.config.sha256,
      runtimeId: 'fixture-runtime',
      outcome: 'initialized',
      checkedAt: DateTime.utc(2026, 12, 1),
    );
    await SourceCheckStore(realBox).save({canonical.id: checked});
    await receipt(redundant.id);
    final value = bridge();
    await value.reconcileStartup();
    expect(engine.inspections, 0);
    expect(settings.value.entries.map((e) => e.id), ['other', 'canonical']);
    expect(settings.value.preferredId, canonical.id);
    final keptCheck = SourceCheckStore(box).load()[canonical.id]!;
    expect(keptCheck.toJson(), checked.toJson());
    final tombstone = settings.managed.records[sourceKey]!;
    expect(tombstone.removed, isTrue);
    expect(tombstone.disabled, isTrue);
    expect(tombstone.entryId, isNull);
    await settings.save(settings.value);
    expect(settings.managed.records[sourceKey]!.removed, isTrue);
    expect(settings.managed.records[sourceKey]!.disabled, isTrue);
    expect(settings.value.entries.last.config.allowForDownloads, isFalse);
  });

  for (final conflict in ['preferred', 'download']) {
    test('窄去重遇到$conflict冲突保留原项并显示冲突', () async {
      final canonical = entry('canonical', public: true);
      final redundant = entry(
        'redundant',
        enabled: false,
        downloads: conflict == 'download',
      );
      await seed(
        [canonical, redundant],
        preferred: conflict == 'preferred' ? redundant.id : canonical.id,
        records: {publicKey: IkManagedRecord(entryId: canonical.id)},
      );
      await receipt(redundant.id);
      final value = bridge();
      await value.reconcileStartup();
      expect(settings.value.entries, hasLength(2));
      expect(value.results.single.status, contains('冲突'));
    });
  }
}

class _Assets extends CachingAssetBundle {
  List<Map<String, Object>> rows = [];
  final files = <String, List<int>>{};
  @override
  Future<ByteData> load(String key) async {
    final bytes = key == 'assets/bundled-sources/manifest.json'
        ? utf8.encode(
            jsonEncode({
              'schemaVersion': 1,
              'productVersion': '0.6.6',
              'productBuild': 18,
              'sources': rows,
            }),
          )
        : files[key];
    if (bytes == null) throw StateError('missing fixture');
    return ByteData.sublistView(Uint8List.fromList(bytes));
  }
}

class _Engine implements LxSourceEngine {
  int inspections = 0;
  Future<void> Function()? onInspect;
  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async {
    inspections++;
    await onInspect?.call();
    return {
      'tx': ['128k'],
    };
  }

  @override
  Future<String> resolve(
    LxSourceConfig config,
    CustomSourceRequest request, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();
}

class _Box implements Box<dynamic> {
  _Box(this.delegate);
  final Box<dynamic> delegate;
  bool rejectWrites = false;
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      delegate.get(key, defaultValue: defaultValue);
  @override
  bool containsKey(dynamic key) => delegate.containsKey(key);
  @override
  Future<void> put(dynamic key, dynamic value) {
    if (rejectWrites) throw StateError('验收注入保存失败');
    return delegate.put(key, value);
  }

  @override
  Future<void> putAll(Map<dynamic, dynamic> entries) {
    if (rejectWrites) throw StateError('验收注入保存失败');
    return delegate.putAll(entries);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
