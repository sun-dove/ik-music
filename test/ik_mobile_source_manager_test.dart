import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/l10n/expanded_strings.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';
import 'package:mconnect/video_app/video_preferences.dart';

const _geometries = [
  (Size(320, 568), 1.0),
  (Size(320, 640), 1.5),
  (Size(360, 800), 1.0),
  (Size(393, 852), 1.3),
  (Size(430, 932), 2.0),
  (Size(640, 360), 1.3),
  (Size(800, 360), 1.0),
  (Size(320, 360), 1.5),
  (Size(719, 900), 1.0),
  (Size(720, 900), 1.0),
  (Size(721, 900), 1.0),
];

void main() {
  late Zone ioZone;
  late Directory hiveDirectory;
  late Box<dynamic> hiveBox;
  setUpAll(() async {
    ioZone = Zone.current;
    hiveDirectory = await Directory.systemTemp.createTemp(
      'ik-mobile-source-gate-',
    );
    Hive.init(hiveDirectory.path);
    hiveBox = await Hive.openBox<dynamic>('mobile-source-settings');
  });
  tearDownAll(() async {
    await hiveBox.close();
    final target = hiveDirectory.absolute.path;
    final parent = Directory.systemTemp.absolute.path;
    final name = hiveDirectory.uri.pathSegments
        .where((part) => part.isNotEmpty)
        .last;
    if (!target.startsWith('$parent${Platform.pathSeparator}') ||
        !name.startsWith('ik-mobile-source-gate-') ||
        await FileSystemEntity.type(target, followLinks: false) !=
            FileSystemEntityType.directory) {
      throw StateError('拒绝清理非本门创建的目录：$target');
    }
    await hiveDirectory.delete(recursive: true);
  });

  for (final (size, scale) in _geometries) {
    final geometry = '${size.width.toInt()}x${size.height.toInt()} 字号$scale';
    testWidgets('M06 $geometry 手机单层筛选与全部20源触控、草稿及IME保存', (tester) async {
      final model = await _mount(tester, size: size, scale: scale);
      expect(_key('manager-save'), findsNothing, reason: '无草稿时不占固定保存区');
      expect(find.text(ExpandedStrings.managerTitle), findsOneWidget);
      expect(_key('ik-mobile-source-page'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.byType(ReorderableDragStartListener), findsNothing);
      expect(_key('manager-import-link'), findsNothing);
      for (final name in [
        'manager-mobile-add',
        'manager-mobile-platform-filter',
        'manager-enabled-filter',
        'manager-mobile-policy',
      ]) {
        await _show(tester, _key(name));
        _expectTouchTarget(tester, _key(name), size);
      }
      for (var index = 1; index <= 20; index++) {
        for (final name in [
          'manager-enabled-s$index',
          'manager-mobile-entry-menu-s$index',
        ]) {
          await _show(tester, _key(name));
          _expectTouchTarget(tester, _key(name), size);
        }
      }
      await _show(tester, _key('manager-search'), down: false);
      await tester.enterText(_key('manager-search'), '来源 1');
      await tester.pumpAndSettle();
      await _show(tester, _key('manager-mobile-platform-filter'));
      await tester.tap(_key('manager-mobile-platform-filter'));
      await tester.pumpAndSettle();
      await _showSheet(tester, _key('manager-platform-tx'));
      await tester.tap(_key('manager-platform-tx'));
      await tester.pumpAndSettle();
      await _show(tester, _key('manager-enabled-filter'));
      await tester.tap(_key('manager-enabled-filter'));
      await tester.pumpAndSettle();
      expect(_key('manager-enabled-s10'), findsNothing);
      expect(_key('manager-enabled-s12'), findsNothing);
      await _show(tester, _key('manager-mobile-entry-menu-s19'));
      await tester.tap(_key('manager-mobile-entry-menu-s19'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      for (final action in ['up', 'down']) {
        await _showSheet(tester, _key('manager-mobile-action-$action'));
        expect(
          tester.widget<ListTile>(_key('manager-mobile-action-$action')).onTap,
          isNull,
        );
      }
      expect(find.text('筛选时不调整全局播放优先级'), findsOneWidget);
      await tester.tap(_key('manager-mobile-sheet-close'));
      await tester.pumpAndSettle();
      await _show(tester, _key('manager-enabled-s19'));
      await tester.tap(_key('manager-enabled-s19'));
      await tester.pumpAndSettle();
      expect(_key('manager-enabled-s19'), findsNothing);
      expect(model.saved, isEmpty);
      expect(find.text(ExpandedStrings.dirty), findsOneWidget);
      _expectTouchTarget(tester, _key('manager-save'), size);
      await _show(tester, _key('manager-search'), down: false);
      await tester.tap(_key('manager-search'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 96);
      await tester.pumpAndSettle();
      _expectTouchTarget(
        tester,
        _key('manager-save'),
        Size(size.width, size.height - 96),
      );
      await tester.tap(_key('manager-save'));
      await tester.pumpAndSettle();
      expect(model.saveCalls, 1);
      expect(model.saved, hasLength(1));
      expect(model.saved.single.entries.map((entry) => entry.id), [
        for (var index = 1; index <= 20; index++) 's$index',
      ]);
      expect(model.saved.single.entries[18].config.enabled, isFalse);
      expect(model.saved.single.entries.last.config.enabled, isFalse);
      expect(_key('manager-save'), findsNothing);
      expect(find.text(ExpandedStrings.saved), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('M06 手机草稿继续编辑、放弃与重新进入保留原保存值', (tester) async {
    final model = await _mount(tester, pushed: true);
    await _toggleFirst(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text(ExpandedStrings.keepEditing));
    await tester.pumpAndSettle();
    expect(_firstEnabled(tester), isFalse);
    expect(model.saved, isEmpty);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ExpandedStrings.discard));
    await tester.pumpAndSettle();
    expect(find.text('手机设置起点'), findsOneWidget);
    expect(model.saveCalls, 0);
    model.open();
    await tester.pumpAndSettle();
    await _show(tester, _key('manager-enabled-s1'));
    expect(_firstEnabled(tester), isTrue);
    expect(_key('manager-save'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 手机保存失败保留草稿和真实失败反馈，重试一次后返回', (tester) async {
    final model = await _mount(tester, pushed: true);
    model.failSave = true;
    await _toggleFirst(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ExpandedStrings.saveAndReturn));
    await tester.pumpAndSettle();
    expect(model.saveCalls, 1);
    expect(model.saved, isEmpty);
    expect(find.byType(SourceManagerPage), findsOneWidget);
    expect(find.text(ExpandedStrings.saveFailed), findsOneWidget);
    expect(find.text(ExpandedStrings.dirty), findsOneWidget);
    expect(
      tester.widget<FilledButton>(_key('manager-save')).onPressed,
      isNotNull,
    );
    await _show(tester, _key('manager-enabled-s1'));
    expect(_firstEnabled(tester), isFalse);
    model.failSave = false;
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ExpandedStrings.saveAndReturn));
    await tester.pumpAndSettle();
    expect(model.saveCalls, 2);
    expect(model.saved, hasLength(1));
    expect(model.saved.single.entries.first.config.enabled, isFalse);
    expect(find.text('手机设置起点'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 手机连续返回只开一个确认，面板先关闭而不离开草稿', (tester) async {
    final model = await _mount(tester, pushed: true);
    await _toggleFirst(tester);
    await tester.tap(_key('manager-mobile-entry-menu-s1'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SourceManagerPage), findsOneWidget);
    final back = tester.widget<BackButton>(find.byType(BackButton)).onPressed!;
    back();
    back();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.text(ExpandedStrings.keepEditing));
    await tester.pumpAndSettle();
    expect(model.saveCalls, 0);
    expect(_firstEnabled(tester), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 手机保存晚完成不弹掉覆盖页，返回后不重复写入', (tester) async {
    final model = await _mount(tester, pushed: true);
    final pending = Completer<void>();
    model.pendingSave = pending;
    await _toggleFirst(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(ExpandedStrings.saveAndReturn));
    await tester.pump();
    expect(model.saveCalls, 1);
    expect(model.saved, isEmpty);
    unawaited(
      model.navigator.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('保存期间的播放详情')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('保存期间的播放详情'), findsOneWidget);
    expect(model.saved, hasLength(1));
    model.navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(SourceManagerPage), findsOneWidget);
    expect(_key('manager-save'), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('手机设置起点'), findsOneWidget);
    expect(model.saveCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 手机旋转与720边界保留搜索筛选草稿和页面状态', (tester) async {
    final model = await _mount(tester, size: const Size(360, 800), scale: 1.3);
    await tester.enterText(_key('manager-search'), '来源 19');
    await tester.pumpAndSettle();
    await _show(tester, _key('manager-enabled-s19'));
    await tester.tap(_key('manager-enabled-s19'));
    await tester.pumpAndSettle();
    final managerState = tester.state(find.byType(SourceManagerPage));
    for (final size in [
      const Size(800, 360),
      const Size(719, 900),
      const Size(720, 900),
      const Size(721, 900),
      const Size(360, 800),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(SourceManagerPage)), same(managerState));
      expect(_key('ik-mobile-source-page'), findsOneWidget);
      await _show(tester, _key('manager-search'), down: false);
      expect(
        tester.widget<TextField>(_key('manager-search')).controller!.text,
        '来源 19',
      );
      await _show(tester, _key('manager-enabled-s19'));
      expect(tester.widget<Switch>(_key('manager-enabled-s19')).value, isFalse);
      _expectTouchTarget(tester, _key('manager-save'), size);
      expect(tester.takeException(), isNull);
    }
    expect(model.saved, isEmpty);
  });

  testWidgets('M06 手机保存通过既有SourceSettings落Hive，20项全量回读', (tester) async {
    final settings = SourceSettings(VideoPreferences(hiveBox))..load();
    addTearDown(settings.dispose);
    Future<void>? persisted;
    final model = await _mount(
      tester,
      persist: (value) {
        persisted = ioZone.run(() => settings.save(value));
        return persisted!;
      },
    );
    await _toggleFirst(tester);
    await tester.tap(_key('manager-save'));
    await tester.pump();
    expect(persisted, isNotNull);
    await tester.runAsync(() async {
      await persisted!.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle();
    final stored = SourceCollection.fromJson(
      Map<String, dynamic>.from(
        jsonDecode(hiveBox.get(SourceSettings.key) as String) as Map,
      ),
    );
    expect(model.saveCalls, 1);
    expect(stored.toJson(), model.saved.single.toJson());
    expect(stored.entries, hasLength(20));
    for (var index = 0; index < stored.entries.length; index++) {
      expect(stored.entries[index].id, 's${index + 1}');
      expect(stored.entries[index].config.enabled, index != 0 && index != 19);
    }
    expect(settings.value.toJson(), stored.toJson());
    expect(_key('manager-save'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 极短高IME220添加音源完整可达，失败留输入且成功只改草稿', (tester) async {
    var failImport = true;
    var importCalls = 0;
    final model = await _mount(
      tester,
      size: const Size(320, 360),
      scale: 1.5,
      importer: (link, token) async {
        importCalls++;
        if (failImport) {
          throw const LxSourceException('link', '链接无效，请重试');
        }
        return LxSourceConfig(
          name: '新导入音源',
          version: '1.0',
          origin: Uri.parse(link),
          script: 'fixture-import',
          sha256: 'fixture-import',
          enabled: true,
          sources: const {
            'tx': ['128k'],
          },
        );
      },
    );
    await tester.tap(_key('manager-mobile-add'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('manager-import-link'), '无效链接');
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    await _showSheet(tester, _key('manager-import-link'));
    await Scrollable.ensureVisible(
      tester.element(_key('manager-import-link')),
      alignment: .5,
    );
    await tester.pumpAndSettle();
    _expectTouchTarget(
      tester,
      _key('manager-import-link'),
      const Size(320, 140),
    );
    _expectTouchTarget(
      tester,
      _key('manager-mobile-sheet-close'),
      const Size(320, 140),
    );
    await _showSheet(tester, _key('manager-import'));
    await Scrollable.ensureVisible(
      tester.element(_key('manager-import')),
      alignment: .5,
    );
    await tester.pumpAndSettle();
    _expectTouchTarget(tester, _key('manager-import'), const Size(320, 140));
    await tester.tap(_key('manager-import'));
    await tester.pumpAndSettle();
    expect(importCalls, 1);
    expect(
      tester.widget<TextField>(_key('manager-import-link')).controller!.text,
      '无效链接',
    );
    expect(
      tester
          .widget<TextField>(_key('manager-import-link'))
          .decoration!
          .errorText,
      '链接无效，请重试',
    );
    expect(model.saved, isEmpty);
    _expectTouchTarget(
      tester,
      _key('manager-mobile-sheet-close'),
      const Size(320, 140),
    );
    failImport = false;
    tester.view.viewInsets = const FakeViewPadding();
    await tester.pumpAndSettle();
    await tester.enterText(
      _key('manager-import-link'),
      'https://example.org/imported.js',
    );
    await _showSheet(tester, _key('manager-import'));
    await tester.tap(_key('manager-import'));
    await tester.pumpAndSettle();
    expect(importCalls, 2);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text(ExpandedStrings.dirty), findsOneWidget);
    expect(model.saved, isEmpty);
    await tester.tap(_key('manager-save'));
    await tester.pumpAndSettle();
    expect(model.saved.single.entries, hasLength(21));
    expect(model.saved.single.entries.last.config.name, '新导入音源');
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 手机策略关闭不改原值，选择只改草稿且保存沿既有字段', (tester) async {
    final model = await _mount(tester);
    await _show(tester, _key('manager-mobile-policy'));
    await tester.tap(_key('manager-mobile-policy'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-mobile-sheet-close'));
    await tester.pumpAndSettle();
    expect(_key('manager-save'), findsNothing);
    expect(model.saveCalls, 0);
    await tester.tap(_key('manager-mobile-policy'));
    await tester.pumpAndSettle();
    await _showSheet(tester, _key('manager-policy-option-true'));
    await tester.tap(_key('manager-policy-option-true'));
    await tester.pumpAndSettle();
    await _showSheet(tester, _key('manager-auto-switch'));
    await tester.tap(_key('manager-auto-switch'));
    await tester.pumpAndSettle();
    await _showSheet(tester, _key('manager-highest'));
    await tester.tap(_key('manager-highest'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-mobile-sheet-close'));
    await tester.pumpAndSettle();
    expect(model.saved, isEmpty);
    expect(find.text(ExpandedStrings.dirty), findsOneWidget);
    await tester.tap(_key('manager-mobile-policy'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(_key('manager-auto-switch')).value,
      isTrue,
    );
    expect(
      tester.widget<SwitchListTile>(_key('manager-highest')).value,
      isTrue,
    );
    await tester.tap(_key('manager-mobile-sheet-close'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-save'));
    await tester.pumpAndSettle();
    expect(model.saveCalls, 1);
    expect(model.saved.single.sourceFirst, isTrue);
    expect(model.saved.single.autoSwitch, isTrue);
    expect(model.saved.single.highestQuality, isTrue);
    expect(model.saved.single.entries.map((entry) => entry.id), [
      for (var index = 1; index <= 20; index++) 's$index',
    ]);
    expect(_key('manager-save'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('M06 旧默认构造继续保留原页及常驻保存，不默认为手机', (tester) async {
    await _mount(tester, legacy: true, size: const Size(1200, 1000));
    expect(_key('ik-mobile-source-page'), findsNothing);
    expect(_key('manager-save'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNWidgets(4));
    expect(find.byType(ExpansionTile), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Finder _key(String value) => find.byKey(ValueKey(value));

void _expectTouchTarget(WidgetTester tester, Finder target, Size viewport) {
  expect(target.hitTestable(), findsOneWidget);
  final rectangle = tester.getRect(target);
  expect(rectangle.width, greaterThanOrEqualTo(48));
  expect(rectangle.height, greaterThanOrEqualTo(48));
  expect(rectangle.left, greaterThanOrEqualTo(0));
  expect(rectangle.right, lessThanOrEqualTo(viewport.width));
  expect(rectangle.top, greaterThanOrEqualTo(0));
  expect(rectangle.bottom, lessThanOrEqualTo(viewport.height));
}

Future<void> _show(
  WidgetTester tester,
  Finder target, {
  bool down = true,
}) async {
  for (
    var attempt = 0;
    target.hitTestable().evaluate().isEmpty && attempt < 100;
    attempt++
  ) {
    await tester.drag(_key('manager-scroll'), Offset(0, down ? -100 : 100));
    await tester.pumpAndSettle();
  }
  expect(target.hitTestable(), findsOneWidget);
  await Scrollable.ensureVisible(tester.element(target), alignment: .5);
  await tester.pumpAndSettle();
}

Future<void> _showSheet(WidgetTester tester, Finder target) async {
  final scrollable = find
      .descendant(
        of: find.byType(BottomSheet),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(target, 80, scrollable: scrollable);
  await tester.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
}

bool _firstEnabled(WidgetTester tester) =>
    tester.widget<Switch>(_key('manager-enabled-s1')).value;

Future<void> _toggleFirst(WidgetTester tester) async {
  await _show(tester, _key('manager-enabled-s1'));
  await tester.tap(_key('manager-enabled-s1'));
  await tester.pumpAndSettle();
  expect(_firstEnabled(tester), isFalse);
  expect(find.text(ExpandedStrings.dirty), findsOneWidget);
}

SourceCollection _sources() => SourceCollection(
  entries: [
    for (var index = 1; index <= 20; index++)
      SourceEntry(
        's$index',
        LxSourceConfig(
          name: '来源 ${index.toString().padLeft(2, '0')}',
          version: '1.0',
          origin: Uri.parse('https://example.org/source-$index.js'),
          script: 'fixture',
          sha256: 'fixture-$index',
          enabled: index != 20,
          sources: {
            index.isOdd ? 'tx' : 'kg': ['128k'],
          },
        ),
      ),
  ],
);

class _Model {
  final navigator = GlobalKey<NavigatorState>();
  final saved = <SourceCollection>[];
  SourceCollection initial = _sources();
  bool failSave = false;
  int saveCalls = 0;
  Completer<void>? pendingSave;
  Future<void> Function(SourceCollection)? persist;
  late VoidCallback open;

  Future<void> save(SourceCollection value) async {
    saveCalls++;
    await pendingSave?.future;
    if (failSave) throw StateError('fixture-save');
    await persist?.call(value);
    saved.add(value);
    initial = value;
  }
}

Future<_Model> _mount(
  WidgetTester tester, {
  Size size = const Size(393, 852),
  double scale = 1,
  bool pushed = false,
  bool legacy = false,
  Future<void> Function(SourceCollection)? persist,
  Future<LxSourceConfig> Function(String, CancelToken)? importer,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetViewInsets);
  final model = _Model()..persist = persist;
  Future<LxSourceConfig> importSource(String _, CancelToken token) async =>
      throw UnimplementedError();
  Future<void> inspect(LxSourceConfig config, CancelToken token) async {}
  Widget page() => legacy
      ? SourceManagerPage(
          initial: model.initial,
          onImport: importer ?? importSource,
          onInspect: inspect,
          onSave: model.save,
          onHttp: () {},
        )
      : SourceManagerPage.mobile(
          initial: model.initial,
          onImport: importer ?? importSource,
          onInspect: inspect,
          onSave: model.save,
          onHttp: () {},
        );
  model.open = () => unawaited(
    model.navigator.currentState!.push<void>(
      MaterialPageRoute<void>(builder: (_) => page()),
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      navigatorKey: model.navigator,
      theme: ThemeData(useMaterial3: true, platform: TargetPlatform.android),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: pushed ? const Scaffold(body: Text('手机设置起点')) : page(),
    ),
  );
  if (pushed) model.open();
  await tester.pumpAndSettle();
  return model;
}
