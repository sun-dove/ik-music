import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/l10n/expanded_strings.dart';
import 'package:mconnect/video_app/built_in/catalog.dart';
import 'package:mconnect/video_app/built_in/catalog_coordinator.dart';
import 'package:mconnect/video_app/built_in/catalog_panel.dart';
import 'package:mconnect/video_app/built_in/fixed_importer.dart';
import 'package:mconnect/video_app/built_in/managed_settings.dart';
import 'package:mconnect/video_app/custom_source/custom_source_models.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';
import 'package:mconnect/video_app/video_preferences.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final fontPath = Platform.environment['IK_SOURCE_CAPTURE_FONT'];
    if (fontPath == null) return;
    final bytes = ByteData.sublistView(await File(fontPath).readAsBytes());
    await (FontLoader('SourceCapture')..addFont(Future.value(bytes))).load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets('现代音源首屏以来源为主，添加为主按钮，策略有独立入口', (tester) async {
    await _mount(tester);
    expect(_key('manager-tab-add').hitTestable(), findsOneWidget);
    expect(tester.widget(_key('manager-tab-add')), isA<FilledButton>());
    expect(_key('manager-tab-policy').hitTestable(), findsOneWidget);
    expect(_key('manager-enabled-s1').hitTestable(), findsOneWidget);
    expect(_key('manager-auto-switch'), findsNothing);
    expect(find.text('20 个音源 · 19 个启用'), findsOneWidget);
    expect(_key('manager-import-link'), findsNothing);
    expect(tester.takeException(), isNull);
    await _capture(tester, '音源工作区-真实列表');
  });

  testWidgets('现代列表二十个来源逐项可达，详情与首选按来源标识', (tester) async {
    final model = await _mount(tester);
    for (var index = 1; index <= 20; index++) {
      await _show(tester, _key('manager-enabled-s$index'));
      expect(_key('manager-enabled-s$index').hitTestable(), findsOneWidget);
    }
    await _show(tester, _key('manager-entry-details-s20'));
    await tester.tap(_key('manager-entry-details-s20'));
    await tester.pumpAndSettle();
    expect(find.textContaining('example.org'), findsWidgets);
    await tester.tap(_key('manager-enabled-s20'));
    await tester.pumpAndSettle();
    await _show(tester, _key('manager-prefer-s20'));
    await tester.tap(_key('manager-prefer-s20'));
    await tester.pumpAndSettle();
    expect(model.draft.preferredId, 's20');
    expect(tester.takeException(), isNull);
  });

  testWidgets('失败摘要直接到三条原因，链接与内置目录各自保留', (tester) async {
    await _mount(tester, failures: true, size: const Size(1050, 760));
    await tester.tap(_key('manager-notice-details'));
    await tester.pumpAndSettle();
    expect(_key('manager-import-link').hitTestable(), findsOneWidget);
    for (final reason in _failureReasons) {
      expect(find.text(reason), findsOneWidget);
      await _show(tester, find.text(reason));
      expect(find.text(reason).hitTestable(), findsOneWidget);
    }
    expect(find.text('本机已准备 15 / 20 项'), findsOneWidget);
    expect(find.text('20 个音源 · 19 个启用'), findsOneWidget);
    await _capture(tester, '音源工作区-真实失败详情');
    await tester.tap(find.text('来自本机 LX 的音源'));
    await tester.pumpAndSettle();
    await tester.drag(_key('manager-scroll'), const Offset(0, -700));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-tab-list'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-notice-details'));
    await tester.pumpAndSettle();
    expect(_key('manager-import-link').hitTestable(), findsOneWidget);
    for (final reason in _failureReasons) {
      expect(find.text(reason), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索和草稿跨添加维护策略保留，音质即时且保存只写一次', (tester) async {
    final model = await _mount(tester);
    await tester.enterText(_key('manager-search'), '19');
    await tester.tap(_key('manager-platform-tx'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-enabled-s19'));
    await tester.pumpAndSettle();
    for (final view in ['add', 'updates', 'policy']) {
      await tester.tap(_key('manager-tab-$view'));
      await tester.pumpAndSettle();
    }
    await tester.tap(_key('manager-playback-quality'));
    await tester.pumpAndSettle();
    expect(model.quality, '智能均衡');
    await tester.tap(_key('manager-tab-list'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(_key('manager-search')).controller!.text,
      '19',
    );
    expect(tester.widget<Switch>(_key('manager-enabled-s19')).value, isFalse);
    expect(find.text('20 个音源 · 18 个启用'), findsOneWidget);
    expect(model.saved, isEmpty);
    await tester.tap(_key('manager-save'));
    await tester.pumpAndSettle();
    expect(model.saved, hasLength(1));
    expect(model.saved.single.enabled, hasLength(18));
    expect(tester.widget<FilledButton>(_key('manager-save')).onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('后台维护跨区可取消，重复请求禁用而草稿仍可编辑', (tester) async {
    final model = await _mount(tester);
    await tester.tap(_key('manager-tab-updates'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-check-updates'));
    await tester.pump();
    expect(model.checks, 1);
    expect(
      tester.widget<OutlinedButton>(_key('manager-update-all')).onPressed,
      isNull,
    );
    await tester.tap(_key('manager-tab-add'));
    await tester.pump();
    expect(
      tester.widget<TextField>(_key('manager-import-link')).enabled,
      isFalse,
    );
    await tester.tap(_key('manager-tab-list'));
    await tester.pump();
    await tester.enterText(_key('manager-search'), '11');
    await tester.pump();
    await _show(tester, _key('manager-enabled-s11'), settle: false);
    await tester.tap(_key('manager-enabled-s11'));
    await tester.pump();
    expect(model.draft.enabled, hasLength(18));
    expect(_key('manager-cancel-background').hitTestable(), findsOneWidget);
    await tester.tap(_key('manager-cancel-background'));
    await tester.pumpAndSettle();
    expect(model.cancels, 1);
    expect(model.updates, 0);
    expect(model.saved, isEmpty);
    expect(tester.widget<Switch>(_key('manager-enabled-s11')).value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存失败保留草稿并可重试；导入失败在输入处可恢复', (tester) async {
    final model = await _mount(tester);
    await tester.tap(_key('manager-enabled-s1'));
    await tester.pumpAndSettle();
    model.failSave = true;
    await tester.tap(_key('manager-save'));
    await tester.pumpAndSettle();
    expect(find.text(ExpandedStrings.saveFailed), findsOneWidget);
    expect(
      tester.widget<FilledButton>(_key('manager-save')).onPressed,
      isNotNull,
    );
    model.failSave = false;
    await tester.tap(_key('manager-save'));
    await tester.pumpAndSettle();
    expect(model.saved, hasLength(1));
    await tester.tap(_key('manager-tab-add'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('manager-import-link'), '无效链接');
    await tester.tap(_key('manager-import'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(_key('manager-import-link'))
          .decoration!
          .errorText,
      '请输入有效的 HTTPS 音源链接',
    );
    await tester.enterText(
      _key('manager-import-link'),
      'https://example.org/new.js',
    );
    await tester.tap(_key('manager-import'));
    await tester.pumpAndSettle();
    expect(_key('manager-search'), findsOneWidget);
    expect(model.draft.entries, hasLength(21));
    expect(model.saved, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('导入成功但检查记录保存失败时列表显示提示，重复导入仍保留草稿', (tester) async {
    final model = await _mount(tester, failChecks: true);
    for (var attempt = 1; attempt <= 2; attempt++) {
      await tester.tap(_key('manager-tab-add'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(_key('manager-import-link'))
            .decoration!
            .errorText,
        isNull,
      );
      await tester.enterText(
        _key('manager-import-link'),
        'https://example.org/new.js',
      );
      await tester.tap(_key('manager-import'));
      await tester.pumpAndSettle();
      expect(model.checkWrites, attempt);
      expect(model.draft.entries, hasLength(21));
      expect(_key('manager-search'), findsOneWidget);
      expect(
        find.text(ExpandedStrings.checkSaveFailed).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester.widget<FilledButton>(_key('manager-save')).onPressed,
        isNotNull,
      );
      expect(model.saved, isEmpty);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('真实目录二十项逐个展开，十五准备与十九启用独立，跨区恢复不串类型', (tester) async {
    final model = await _mount(tester, size: const Size(900, 720));
    await tester.tap(_key('manager-tab-add'));
    await tester.pumpAndSettle();
    final catalogTitle = find.text('内置目录与版本资料');
    await _show(tester, catalogTitle);
    await tester.tap(catalogTitle);
    await tester.pumpAndSettle();
    for (final item in model.catalog.items) {
      final title = find.text(item.entry.displayName);
      await _show(tester, title);
      await tester.tap(title);
      await tester.pumpAndSettle();
      await _show(tester, find.text(item.entry.licenseNote));
      expect(find.text(item.entry.licenseNote).hitTestable(), findsOneWidget);
      await _show(tester, title, down: false);
      await tester.tap(title);
      await tester.pumpAndSettle();
    }
    for (final view in ['updates', 'add', 'list', 'add']) {
      await tester.tap(_key('manager-tab-$view'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await _show(tester, catalogTitle, down: false);
    expect(
      find.text(model.catalog.items.first.entry.displayName),
      findsOneWidget,
    );
    expect(find.text('本机已准备 15 / 20 项'), findsOneWidget);
    expect(find.text('20 个音源 · 19 个启用'), findsOneWidget);
  });

  for (final layout in [
    (const Size(340, 520), 1.5),
    (const Size(960, 650), 1.5),
  ]) {
    testWidgets('现代页窄正文与大字可用 ${layout.$1.width}', (tester) async {
      await _mount(tester, size: layout.$1, scale: layout.$2, failures: true);
      final titleTop = tester.getTopLeft(find.text('音源管理')).dy;
      for (final view in ['updates', 'add', 'policy', 'list']) {
        await tester.ensureVisible(_key('manager-tab-$view'));
        await tester.tap(_key('manager-tab-$view'));
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(find.text('音源管理')).dy, titleTop);
        expect(tester.takeException(), isNull);
      }
      await _show(tester, _key('manager-enabled-s1'));
      expect(_key('manager-enabled-s1').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, '音源工作区-${layout.$1.width.toInt()}宽-150字号');
    });
  }

  for (final layout in [
    (
      size: const Size(900, 720),
      scale: 1.0,
      compact: false,
      label: '桌面900×720-100字号',
    ),
    (
      size: const Size(960, 650),
      scale: 1.5,
      compact: false,
      label: '桌面960×650-150字号',
    ),
    (
      size: const Size(360, 780),
      scale: 1.0,
      compact: false,
      label: '窄正文360×780-100字号',
    ),
    (
      size: const Size(320, 640),
      scale: 1.5,
      compact: false,
      label: '窄正文320×640-150字号',
    ),
    (
      size: const Size(900, 440),
      scale: 1.0,
      compact: true,
      label: '紧凑900×440-100字号',
    ),
    (
      size: const Size(340, 450),
      scale: 1.5,
      compact: true,
      label: '紧凑340×450-150字号',
    ),
  ]) {
    testWidgets('筛选留白三带完整可见且二十来源全部可达 ${layout.label}', (tester) async {
      await _mount(tester, size: layout.size, scale: layout.scale);
      final search = _key('manager-search');
      final searchRow = layout.compact
          ? find.ancestor(of: search, matching: find.byType(Row)).first
          : find.byKey(const PageStorageKey('manager-search-field'));
      expect(searchRow, findsOneWidget);
      expect(tester.widget(searchRow), isA<Row>());
      if (layout.compact) {
        expect(_key('manager-compact-filters').hitTestable(), findsOneWidget);
        expect(_key('manager-platform-all'), findsNothing);
        await tester.tap(_key('manager-compact-filters'));
        await tester.pumpAndSettle();
      }
      final searchBounds = tester.getRect(searchRow);
      final fieldBounds = tester.getRect(search);
      final choices = [
        for (final platform in ['all', 'tx', 'wy', 'kg'])
          _key('manager-platform-$platform'),
        find.widgetWithText(FilterChip, ExpandedStrings.enabled),
      ];
      final chipBounds = choices.map(tester.getRect).toList();
      final filterBounds = chipBounds.reduce(
        (combined, current) => combined.expandToInclude(current),
      );
      final hint = find.text(ExpandedStrings.orderHint);
      final hintBounds = tester.getRect(hint);
      final viewport = tester.getRect(_key('manager-scroll'));
      expect(fieldBounds.left, closeTo(searchBounds.left, .1));
      expect(fieldBounds.right, lessThanOrEqualTo(searchBounds.right + .1));
      expect(
        filterBounds.top - searchBounds.bottom,
        greaterThanOrEqualTo(layout.compact ? 8.0 : 12.0),
        reason: '搜索和筛选必须是有明确留白的两带，而不是贴靠的控件',
      );
      expect(
        hintBounds.top - filterBounds.bottom,
        greaterThanOrEqualTo(8.0),
        reason: '排序提示必须与最后一行筛选标签保留至少8像素',
      );
      for (var index = 0; index < choices.length; index++) {
        final bounds = chipBounds[index];
        expect(bounds.left, greaterThanOrEqualTo(searchBounds.left - .1));
        expect(bounds.right, lessThanOrEqualTo(searchBounds.right + .1));
        expect(bounds.top, greaterThanOrEqualTo(viewport.top - .1));
        expect(bounds.bottom, lessThanOrEqualTo(viewport.bottom + .1));
        expect(choices[index].hitTestable(), findsOneWidget);
        final label = find.descendant(
          of: choices[index],
          matching: find.byType(Text),
        );
        final paragraph = tester.renderObject<RenderParagraph>(label);
        expect(paragraph.didExceedMaxLines, isFalse);
        final labelBounds = tester.getRect(label);
        expect(labelBounds.left, greaterThanOrEqualTo(bounds.left - .1));
        expect(labelBounds.right, lessThanOrEqualTo(bounds.right + .1));
      }
      expect(
        tester.renderObject<RenderParagraph>(hint).didExceedMaxLines,
        isFalse,
        reason: '窄正文和大字也必须完整显示排序说明，不能用省略号掩盖',
      );
      expect(hintBounds.left, greaterThanOrEqualTo(searchBounds.left - .1));
      expect(hintBounds.right, lessThanOrEqualTo(searchBounds.right + .1));
      expect(hintBounds.top, greaterThanOrEqualTo(viewport.top - .1));
      expect(hintBounds.bottom, lessThanOrEqualTo(viewport.bottom + .1));
      expect(tester.takeException(), isNull);
      await _capture(tester, '音源筛选留白-${layout.label}');
      if (layout.compact) {
        await tester.tap(_key('manager-compact-filters'));
        await tester.pumpAndSettle();
        expect(_key('manager-platform-all'), findsNothing);
        expect(tester.getRect(searchRow), searchBounds);
        final first = _key('manager-enabled-s1');
        final firstBounds = tester.getRect(first);
        expect(first.hitTestable(), findsOneWidget);
        expect(firstBounds.top, greaterThanOrEqualTo(viewport.top - .1));
        expect(firstBounds.bottom, lessThanOrEqualTo(viewport.bottom + .1));
      }
      for (var index = 1; index <= 20; index++) {
        final toggle = _key('manager-enabled-s$index');
        await _show(tester, toggle);
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        final bounds = tester.getRect(toggle);
        final visibleBounds = tester.getRect(_key('manager-scroll'));
        expect(toggle.hitTestable(), findsOneWidget);
        expect(bounds.left, greaterThanOrEqualTo(visibleBounds.left - .1));
        expect(bounds.right, lessThanOrEqualTo(visibleBounds.right + .1));
        expect(bounds.top, greaterThanOrEqualTo(visibleBounds.top - .1));
        expect(bounds.bottom, lessThanOrEqualTo(visibleBounds.bottom + .1));
        expect(_key('manager-save').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '来源s$index必须完整可操作');
      }
    });
  }

  testWidgets('筛选留白兼容搜索平台启用交集，清除不改顺序且过滤禁止移动', (tester) async {
    final model = await _mount(tester);
    final originalOrder = model.draft.entries.map((entry) => entry.id).toList();
    await _show(tester, _key('manager-enabled-s12'));
    await tester.tap(_key('manager-enabled-s12'));
    await tester.pumpAndSettle();
    await _show(tester, _key('manager-search'), down: false);
    await tester.enterText(_key('manager-search'), '1');
    await tester.tap(_key('manager-platform-kg'));
    await tester.pumpAndSettle();
    expect(find.text(ExpandedStrings.filterCount(5)), findsOneWidget);
    final enabled = find.widgetWithText(FilterChip, ExpandedStrings.enabled);
    await tester.tap(enabled);
    await tester.pumpAndSettle();
    expect(find.text(ExpandedStrings.filterCount(4)), findsOneWidget);
    expect(_key('manager-enabled-s12'), findsNothing);
    for (final source in ['s10', 's14', 's16', 's18']) {
      await _show(tester, _key('manager-enabled-$source'));
    }
    await _show(tester, _key('manager-entry-details-s10'), down: false);
    await tester.tap(_key('manager-entry-details-s10'));
    await tester.pumpAndSettle();
    final first = _key('s10');
    for (final action in [ExpandedStrings.moveUp, ExpandedStrings.moveDown]) {
      final control = find.descendant(
        of: first,
        matching: find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == action,
        ),
      );
      expect(tester.widget<IconButton>(control).onPressed, isNull);
    }
    expect(
      find.descendant(
        of: first,
        matching: find.byType(ReorderableDragStartListener),
      ),
      findsNothing,
    );
    await _show(tester, _key('manager-search'), down: false);
    await tester.tap(find.byTooltip(ExpandedStrings.clearSearch));
    await tester.pumpAndSettle();
    expect(find.text(ExpandedStrings.filterCount(8)), findsOneWidget);
    expect(
      tester.widget<ChoiceChip>(_key('manager-platform-kg')).selected,
      isTrue,
    );
    expect(tester.widget<FilterChip>(enabled).selected, isTrue);
    await tester.tap(_key('manager-platform-all'));
    await tester.pumpAndSettle();
    expect(find.text(ExpandedStrings.filterCount(18)), findsOneWidget);
    await tester.tap(enabled);
    await tester.pumpAndSettle();
    expect(find.text(ExpandedStrings.orderHint), findsOneWidget);
    expect(model.draft.entries.map((entry) => entry.id), originalOrder);
    expect(model.draft.enabled, hasLength(18));
    expect(model.saved, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('缺省入口保留已有整理布局和行为', (tester) async {
    await _mount(tester, modern: false);
    expect(tester.widget(_key('manager-tab-add')), isA<ChoiceChip>());
    expect(_key('manager-tab-policy'), findsNothing);
    expect(_key('manager-auto-switch'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('现代入口键盘可启用，分区选择与来源开关进入语义树', (tester) async {
    final semantics = tester.ensureSemantics();
    final model = await _mount(tester);
    expect(
      tester.getSemantics(_key('manager-tab-list')),
      matchesSemantics(
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
        hasFocusAction: true,
        isFocusable: true,
        label: '来源列表',
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(
      tester
          .getSemantics(_key('manager-tab-add'))
          .getSemanticsData()
          .flagsCollection
          .isFocused,
      ui.Tristate.isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_key('manager-import-link').hitTestable(), findsOneWidget);
    await tester.tap(_key('manager-tab-policy'));
    await tester.pumpAndSettle();
    await tester.tap(_key('manager-policy-trigger'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(model.draft.sourceFirst, isFalse);
    expect(_key('manager-policy-option-true'), findsNothing);
    expect(_key('manager-tab-policy').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });
}

const _failureReasons = [
  '来源甲：初始化超时，可稍后重试',
  '来源乙：文件缺失，请检查后重试',
  '来源丙：本机初始化失败，可稍后重试',
];
const _script = '/* @name 目录验收源\n * @version 1\n */\nfixture';
Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _show(
  WidgetTester tester,
  Finder target, {
  bool down = true,
  bool settle = true,
}) async {
  for (
    var attempt = 0;
    target.hitTestable().evaluate().isEmpty && attempt < 65;
    attempt++
  ) {
    await tester.drag(_key('manager-scroll'), Offset(0, down ? -140 : 140));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }
  expect(target.hitTestable(), findsOneWidget);
}

LxSourceConfig _config(
  String id, {
  bool enabled = true,
  String platform = 'tx',
}) => LxSourceConfig(
  name: '来源 ${id.substring(1).padLeft(2, '0')}',
  version: '1.0',
  origin: Uri.parse('https://example.org/$id.js'),
  script: 'fixture',
  sha256: id,
  sources: {
    platform: ['128k'],
  },
  enabled: enabled,
);

class _Model {
  _Model(this.catalog);
  final IkSourceCatalogCoordinator catalog;
  SourceCollection draft = SourceCollection(
    entries: [
      for (var index = 1; index <= 20; index++)
        SourceEntry(
          's$index',
          _config(
            's$index',
            enabled: index != 20,
            platform: index.isOdd ? 'tx' : 'kg',
          ),
        ),
    ],
  );
  final saved = <SourceCollection>[];
  var busy = false, dirty = false, failSave = false;
  var checks = 0, cancels = 0, updates = 0, checkWrites = 0;
  var quality = '高品质';
}

Future<_Model> _mount(
  WidgetTester tester, {
  bool modern = true,
  bool failures = false,
  bool failChecks = false,
  Size size = const Size(850, 560),
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final bytes = utf8.encode(_script);
  final settings = IkManagedSourceSettings(VideoPreferences(_Box()))..load();
  final catalog = IkSourceCatalogCoordinator(
    catalog: IkSourceCatalog(
      catalogVersion: 1,
      commit: 'ed8328dbd1a77aee3ee0116d835eb9d907eeaad2',
      entries: [
        for (var index = 1; index <= 20; index++)
          IkCatalogEntry(
            sourceKey: 'pdone:source$index',
            displayName: '内置目录 $index',
            path: 'source$index/1.js',
            byteLength: bytes.length,
            contentSha256: sha256.convert(bytes).toString(),
            autoPolicy: index <= 15 ? 'prepare' : 'metadataOnly',
            licenseEvidence: 'none',
            licenseNote: '第 $index 项目录说明：独立验收样例',
            reason: index <= 15 ? '' : '当前环境暂不支持',
          ),
      ],
    ),
    settings: settings,
    importer: IkFixedSourceImporter(
      engine: _Engine(),
      fetch: (_, _) async => bytes,
    ),
    runtimeId: 'windows-lx3',
  );
  await catalog.prepareOnce();
  expect(catalog.readyCount, 15);
  addTearDown(catalog.dispose);
  final model = _Model(catalog);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [ikSourceCatalogProvider.overrideWithValue(catalog)],
      child: MaterialApp(
        theme: ThemeData(
          useMaterial3: true,
          fontFamily: Platform.environment['IK_SOURCE_CAPTURE_FONT'] == null
              ? null
              : 'SourceCapture',
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff6262ba)),
        ),
        home: RepaintBoundary(
          key: const ValueKey('modern-source-capture'),
          child: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: StatefulBuilder(
                  builder: (context, change) => SourceManagerPage(
                    initial: model.draft,
                    embedded: true,
                    refinedLayout: true,
                    organizedLayout: true,
                    modernWorkspace: modern,
                    modernPolicyMenu: true,
                    keepBackgroundDraft: true,
                    backgroundBusy: model.busy,
                    backgroundDirty: model.dirty,
                    onDraftChanged: (value) => change(() {
                      model.draft = value;
                      model.dirty = true;
                    }),
                    playbackQualityControl: OutlinedButton(
                      key: const ValueKey('manager-playback-quality'),
                      onPressed: () => change(() => model.quality = '智能均衡'),
                      child: Text(model.quality),
                    ),
                    updatePanel: const Text('自动更新设置'),
                    maintenanceNotice: failures ? '本机导入有 3 项需要处理' : null,
                    maintenanceNoticeIsImport: failures,
                    localImportPanel: failures
                        ? ExpansionTile(
                            key: const PageStorageKey('manager-local-import'),
                            initiallyExpanded: true,
                            title: const Text('来自本机 LX 的音源'),
                            children: [
                              for (final reason in _failureReasons)
                                ListTile(title: Text(reason)),
                            ],
                          )
                        : null,
                    catalogPanel:
                        const IkSourceCatalogPanel.inSourceWorkspace(),
                    onBackgroundCheck: (_) async => change(() {
                      model.checks++;
                      model.busy = true;
                    }),
                    onBackgroundUpdateAll: (_) async =>
                        change(() => model.updates++),
                    onCancelBackground: () => change(() {
                      model.cancels++;
                      model.busy = false;
                    }),
                    onImport: (link, _) async {
                      if (!link.startsWith('https://')) {
                        throw const LxSourceException(
                          'url',
                          '请输入有效的 HTTPS 音源链接',
                        );
                      }
                      return _config('s21');
                    },
                    onInspect: (_, _) async {},
                    onChecksChanged: (_) async {
                      model.checkWrites++;
                      if (failChecks) throw StateError('检查记录保存验收失败');
                    },
                    onSave: (value) async {
                      if (model.failSave) throw StateError('保存验收失败');
                      change(() {
                        model.saved.add(value);
                        model.dirty = false;
                      });
                    },
                    onHttp: () {},
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return model;
}

Future<void> _capture(WidgetTester tester, String name) async {
  final output = Platform.environment['IK_SOURCE_CAPTURE_DIR'];
  if (output == null) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    _key('modern-source-capture'),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(output).create(recursive: true);
      await File('$output/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

class _Box extends Fake implements Box {
  final _data = <dynamic, dynamic>{};
  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _data[key] ?? defaultValue;
  @override
  bool containsKey(dynamic key) => _data.containsKey(key);
  @override
  Future<void> put(dynamic key, dynamic value) async => _data[key] = value;
  @override
  Future<void> putAll(Map<dynamic, dynamic> values) async =>
      _data.addAll(values);
}

class _Engine implements LxSourceEngine {
  @override
  Future<Map<String, List<String>>> inspect(
    String script, {
    CancelToken? cancelToken,
  }) async => {
    'tx': ['128k'],
  };
  @override
  Future<String> resolve(
    LxSourceConfig config,
    CustomSourceRequest request, {
    CancelToken? cancelToken,
  }) => throw UnimplementedError();
}
