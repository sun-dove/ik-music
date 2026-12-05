import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// FilePicker 的官方测试替身入口通过平台接口注册。
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_impulse_preset_picker.dart';
import 'package:mconnect/video_app/ik/ik_impulse_runtime.dart';
import 'package:mconnect/video_app/ik/ik_impulse_library.dart';
import 'package:mconnect/video_app/ik/ik_quick_effects_button.dart';
import 'package:mconnect/video_app/ik/ik_spatial_runtime.dart';
import 'package:mconnect/video_app/ik/ik_audio_runtime.dart';
import 'package:mconnect/features/audio_effects/presentation/providers/audio_effects_provider.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';

import 'support/ik_desktop_app_fixture.dart';

class _PresetAudio implements ImpulseAudioCapable, ImpulsePresetCapable {
  _PresetAudio({this.supported = true});

  final bool supported;
  ImpulseSettings settings = const ImpulseSettings();
  int request = -1;
  int applyCount = 0;

  @override
  Future<bool> supportsImpulseAudio() async => true;

  @override
  Future<bool> supportsImpulsePresets() async => supported;

  @override
  Future<void> applyImpulseAudio(ImpulseSettings value, int requestId) async {
    applyCount++;
    settings = value;
    request = requestId;
  }

  @override
  Future<ImpulseProcessingReport> readImpulseAudio() async =>
      ImpulseProcessingReport(
        requestId: request,
        processedFrames: 1024,
        enabled: settings.enabled,
        presetId: settings.presetId,
        sampleRate: 48000,
      );
}

class _ImportedAudio extends _PresetAudio implements ImpulseImportCapable {
  bool rejectFile = false;
  final imports = <int, String>{};

  @override
  Future<bool> supportsImpulseImports() async => true;

  @override
  Future<void> importImpulseFile(int presetId, String path) async {
    if (rejectFile) throw const FormatException('音效文件损坏或 WAV 数据不完整');
    expect(await File(path).readAsBytes(), [1, 2, 3]);
    imports[presetId] = path;
  }

  @override
  Future<void> removeImportedImpulse(int presetId) async {
    imports.remove(presetId);
  }
}

class _BundledAudio extends _ImportedAudio {
  @override
  Future<void> importImpulseFile(int presetId, String path) async {
    expect(await File(path).length(), greaterThan(44));
    imports[presetId] = path;
  }
}

class _BundledAssetBundle extends CachingAssetBundle {
  final gate = Completer<void>();

  @override
  Future<ByteData> load(String key) async {
    await gate.future;
    return ByteData.sublistView(await File(key).readAsBytes());
  }
}

class _VpfAudio extends _ImportedAudio
    implements VpfImportCapable, KugouBuiltinEffectCapable {
  _VpfAudio({this.needsImpulse = false, this.errorCode});

  final bool needsImpulse;
  final int? errorCode;
  final vpfImports = <int, String>{};
  final attempts = <({int id, String path, String? impulsePath})>[];
  final builtInAttempts = <({int id, int effectType})>[];
  int probes = 0;

  @override
  Future<bool> supportsVpfImports() async {
    probes++;
    return true;
  }

  @override
  Future<void> importVpfFile(
    int presetId,
    String path, {
    String? impulsePath,
  }) async {
    attempts.add((id: presetId, path: path, impulsePath: impulsePath));
    expect(await File(path).readAsBytes(), [4, 5, 6]);
    if (errorCode != null) throw VpfImportException(errorCode!);
    if (needsImpulse && impulsePath == null) throw VpfImportException(7);
    if (impulsePath != null) {
      expect(await File(impulsePath).readAsBytes(), [1, 2, 3]);
    }
    vpfImports[presetId] = path;
  }

  @override
  Future<void> removeImportedVpf(int presetId) async {
    vpfImports.remove(presetId);
  }

  @override
  Future<void> importKugouBuiltin(int presetId, int effectType) async {
    builtInAttempts.add((id: presetId, effectType: effectType));
    vpfImports[presetId] = 'builtin:$effectType';
  }
}

class _ImpulseFilePicker extends FilePickerPlatform {
  _ImpulseFilePicker(
    File file, {
    List<File?>? selections,
    this.firstExtensions = const ['wav', 'irs'],
  }) : selections = selections ?? [file];

  final List<File?> selections;
  final List<String> firstExtensions;
  final titles = <String?>[];

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async {
    expect(type, FileType.custom);
    expect(
      allowedExtensions,
      titles.isEmpty ? firstExtensions : ['wav', 'irs'],
    );
    final file = selections[titles.length % selections.length];
    titles.add(dialogTitle);
    if (file == null) return null;
    return FilePickerResult([
      PlatformFile(name: file.uri.pathSegments.last, path: file.path, size: 3),
    ]);
  }
}

void main() {
  for (final width in [320.0, 360.0, 1100.0]) {
    for (final scale in [1.0, 1.4]) {
      testWidgets('音效预设在 $width 宽与 $scale 字号可选择长名称', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final audio = _PresetAudio();
        final saved = <ImpulseSettings>[];
        final runtime = IkImpulseCoordinator(
          capability: () => audio,
          initial: const ImpulseSettings(),
          save: (settings) async => saved.add(settings),
          pollAutomatically: false,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [ikImpulseRuntimeProvider.overrideWith((_) => runtime)],
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: const Scaffold(
                body: Padding(
                  padding: EdgeInsets.all(12),
                  child: IkImpulsePresetPicker(showControls: true),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('ik-impulse-switch')), findsOneWidget);
        await tester.tap(find.byType(OutlinedButton));
        await tester.pumpAndSettle();
        expect(find.byType(MenuItemButton), findsNWidgets(9));
        final item = find.widgetWithText(MenuItemButton, '全景Sound™临场影院');
        await tester.ensureVisible(item);
        await tester.tap(item);
        await tester.pumpAndSettle();
        expect(runtime.state.desired.presetId, 5741);
        expect(runtime.state.desired.enabled, isFalse);
        expect(saved.last.presetId, 5741);
        expect(find.textContaining('帐号已注销'), findsNothing);
        expect(tester.takeException(), isNull);
        final control = tester.getRect(
          find.byKey(const ValueKey('ik-impulse-switch')),
        );
        expect(control.right, lessThanOrEqualTo(width));
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
  }

  testWidgets('旧后端仍保留 Clear 开关且界面只显示名称', (tester) async {
    final audio = _PresetAudio(supported: false);
    final runtime = IkImpulseCoordinator(
      capability: () => audio,
      initial: const ImpulseSettings(),
      save: (_) async {},
      pollAutomatically: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [ikImpulseRuntimeProvider.overrideWith((_) => runtime)],
        child: const MaterialApp(
          home: Scaffold(body: IkImpulsePresetPicker(showControls: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Clear 音效'), findsOneWidget);
    expect(find.textContaining('Sakura'), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ik-impulse-switch')));
    await tester.pumpAndSettle();
    expect(audio.settings.enabled, isTrue);
    expect(audio.settings.presetId, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mobile in [false, true]) {
    for (final current in [false, true]) {
      testWidgets(
        '${mobile ? '手机' : '桌面'}移除${current ? '当前' : '其他'}内置音效先确认，取消遮罩返回均保留，确认后可恢复',
        (tester) async {
          await tester.binding.setSurfaceSize(Size(mobile ? 320 : 1100, 800));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final audio = _PresetAudio();
          final selectedId = current ? 4371 : 35;
          final runtime = IkImpulseCoordinator(
            capability: () => audio,
            initial: ImpulseSettings(enabled: true, presetId: selectedId),
            save: (_) async {},
            pollAutomatically: false,
          );
          var saves = 0;
          final library = IkImpulseLibrary(
            save: (_) async => saves++,
            supportDirectory: () async => Directory.systemTemp,
          );
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                ikImpulseRuntimeProvider.overrideWith((_) => runtime),
                ikImpulseLibraryProvider.overrideWith((_) => library),
              ],
              child: MaterialApp(
                builder: (context, child) {
                  final scaled = MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(textScaler: TextScaler.linear(mobile ? 1.4 : 1)),
                    child: child!,
                  );
                  return mobile
                      ? IkMobileScope.configured(
                          compactDetails: true,
                          refinedPages: true,
                          onRecent: () {},
                          child: scaled,
                        )
                      : scaled;
                },
                home: const Scaffold(
                  body: IkImpulsePresetPicker(showControls: true),
                ),
              ),
            ),
          );
          await runtime.initialize();
          await runtime.refresh();
          await tester.pumpAndSettle();
          final initialApplies = audio.applyCount;
          await tester.tap(find.byKey(const ValueKey('ik-impulse-manage')));
          await tester.pumpAndSettle();
          final remove = find.byKey(const ValueKey('ik-impulse-remove-4371'));
          await tester.scrollUntilVisible(
            remove,
            200,
            scrollable: find
                .descendant(
                  of: find.byType(ListView).last,
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          final confirmation = find.byKey(
            const ValueKey('ik-impulse-remove-confirmation'),
          );
          for (final dismissal in ['取消', '遮罩', '返回']) {
            final press = tester.widget<IconButton>(remove).onPressed!;
            press();
            press();
            await tester.pumpAndSettle();
            expect(confirmation, findsOneWidget);
            expect(find.text('移除“麒麟音效·中华有为”？'), findsOneWidget);
            expect(find.textContaining('恢复内置音效'), findsWidgets);
            expect(
              find.textContaining('移除后会关闭音效'),
              current ? findsOneWidget : findsNothing,
            );
            expect(saves, 0);
            expect(audio.applyCount, initialApplies);
            expect(library.state.removedBuiltInIds, isEmpty);
            expect(
              tester
                  .widget<IconButton>(
                    find.byKey(
                      const ValueKey('ik-impulse-remove-4371'),
                      skipOffstage: false,
                    ),
                  )
                  .onPressed,
              isNull,
            );
            switch (dismissal) {
              case '取消':
                await tester.tap(
                  find.byKey(const ValueKey('ik-impulse-remove-cancel')),
                );
              case '遮罩':
                await tester.tapAt(const Offset(4, 4));
              case '返回':
                await tester.binding.handlePopRoute();
            }
            await tester.pumpAndSettle();
            expect(confirmation, findsNothing);
            expect(saves, 0);
            expect(audio.applyCount, initialApplies);
            expect(library.state.removedBuiltInIds, isEmpty);
            expect(runtime.state.desired.presetId, selectedId);
            expect(runtime.state.desired.enabled, isTrue);
            expect(find.text('管理音效'), findsOneWidget);
            expect(tester.widget<IconButton>(remove).onPressed, isNotNull);
          }
          await tester.tap(remove);
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const ValueKey('ik-impulse-remove-confirm')),
          );
          await tester.pumpAndSettle();
          expect(saves, 1);
          expect(library.state.removedBuiltInIds, contains(4371));
          expect(runtime.state.desired.presetId, current ? 0 : selectedId);
          expect(runtime.state.desired.enabled, !current);
          if (!current) expect(audio.applyCount, initialApplies);
          await tester.tap(find.byKey(const ValueKey('ik-impulse-restore')));
          await tester.pumpAndSettle();
          expect(saves, 2);
          expect(library.state.presets.length, 9);
          expect(find.textContaining('调音师'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('安卓打包音效准备忙态和小屏移除取消确认恢复沿用真实管理入口', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final temporary = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('ik-bundled-picker-'),
    ))!;
    addTearDown(() => temporary.deleteSync(recursive: true));
    late _BundledAssetBundle bundle;
    late IkImpulseLibrary library;
    late _BundledAudio audio;
    late IkImpulseCoordinator runtime;
    await tester.runAsync(() async {
      bundle = _BundledAssetBundle();
      library = IkImpulseLibrary(
        save: (_) async {},
        supportDirectory: () async => temporary,
        bundledAssets: ikAndroidImpulseAssets,
        assetBundle: bundle,
      );
      audio = _BundledAudio();
      runtime = IkImpulseCoordinator(
        capability: () => audio,
        initial: const ImpulseSettings(),
        save: (_) async {},
        pollAutomatically: false,
        presetLookup: (id) => library.state.presetById(id),
        importedFilePath: library.filePath,
        importedFormat: (id) => library.state.importedById(id)?.format,
      );
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ikImpulseRuntimeProvider.overrideWith((_) => runtime),
          ikImpulseLibraryProvider.overrideWith((_) => library),
        ],
        child: MaterialApp(
          builder: (context, child) => IkMobileScope.configured(
            compactDetails: true,
            refinedPages: true,
            onRecent: () {},
            child: MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.4)),
              child: child!,
            ),
          ),
          home: const Scaffold(body: IkImpulsePresetPicker(showControls: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final item = library.state.imported.first;
    late Future<void> enabling;
    await tester.runAsync(() async {
      await runtime.selectPreset(item.id);
      enabling = runtime.setEnabled(true);
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pump();
    expect(runtime.state.status, IkImpulseStatus.applying);
    expect(audio.imports, isEmpty);
    expect(find.text('正在准备音效…'), findsOneWidget);
    await tester.runAsync(() async {
      bundle.gate.complete();
      await enabling;
      await runtime.refresh();
    });
    await tester.pumpAndSettle();
    expect(runtime.state.status, IkImpulseStatus.active);
    expect(audio.imports.keys, [item.id]);
    await tester.tap(find.byKey(const ValueKey('ik-impulse-manage')));
    await tester.pumpAndSettle();
    final remove = find.byKey(ValueKey('ik-impulse-remove-${item.id}'));
    await tester.scrollUntilVisible(
      remove,
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.runAsync(() async {
      tester.widget<IconButton>(remove).onPressed!();
    });
    await tester.pumpAndSettle();
    expect(find.text('移除“${item.name}”？'), findsOneWidget);
    expect(find.textContaining('恢复内置音效'), findsOneWidget);
    expect(find.textContaining('移除后会关闭音效'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ik-impulse-remove-cancel')));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(library.state.importedById(item.id), same(item));
    expect(runtime.state.desired.enabled, isTrue);
    await tester.runAsync(() async {
      tester.widget<IconButton>(remove).onPressed!();
    });
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      tester
          .widget<FilledButton>(
            find.byKey(const ValueKey('ik-impulse-remove-confirm')),
          )
          .onPressed!();
      for (
        var attempt = 0;
        attempt < 100 && library.state.importedById(item.id) != null;
        attempt++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpAndSettle();
    expect(library.state.importedById(item.id), isNull);
    expect(library.state.removedBundledDigests, contains(item.digest));
    expect(runtime.state.desired.enabled, isFalse);
    await tester.runAsync(() async {
      tester
          .widget<TextButton>(find.byKey(const ValueKey('ik-impulse-restore')))
          .onPressed!();
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(library.state.presets.length, 14);
    expect(library.state.removedBundledDigests, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('用户目录为空时提供管理与添加，播放开关禁用', (tester) async {
    final runtime = IkImpulseCoordinator(
      capability: () => _PresetAudio(),
      initial: const ImpulseSettings(),
      save: (_) async {},
      pollAutomatically: false,
    );
    final library = IkImpulseLibrary(
      initial: IkImpulseLibraryState(
        removedBuiltInIds: impulsePresets.map((preset) => preset.id).toSet(),
      ),
      save: (_) async {},
      supportDirectory: () async => Directory.systemTemp,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ikImpulseRuntimeProvider.overrideWith((_) => runtime),
          ikImpulseLibraryProvider.overrideWith((_) => library),
        ],
        child: const MaterialApp(
          home: Scaffold(body: IkImpulsePresetPicker(showControls: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('添加音效'), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    await tester.tap(find.byKey(const ValueKey('ik-impulse-manage')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ik-impulse-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('ik-impulse-restore')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mobile in [false, true]) {
    testWidgets('${mobile ? '手机' : '桌面'}管理入口完成文件导入、校验失败和当前项移除', (tester) async {
      final temporary = Directory.systemTemp.createTempSync('ik-effect-ui-');
      final file = File('${temporary.path}/个人音效.irs')
        ..writeAsBytesSync([1, 2, 3]);
      addTearDown(() => temporary.deleteSync(recursive: true));
      await tester.binding.setSurfaceSize(Size(mobile ? 320 : 1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final oldPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _ImpulseFilePicker(file);
      addTearDown(() => FilePickerPlatform.instance = oldPicker);
      final audio = mobile ? _VpfAudio() : _ImportedAudio();
      Map<String, Object>? saved;
      late IkImpulseLibrary library;
      late IkImpulseCoordinator runtime;
      await tester.runAsync(() async {
        library = IkImpulseLibrary(
          save: (value) async => saved = value,
          supportDirectory: () async => Directory('${temporary.path}/support'),
        );
        runtime = IkImpulseCoordinator(
          capability: () => audio,
          initial: const ImpulseSettings(),
          save: (_) async {},
          pollAutomatically: false,
          presetLookup: (id) => library.state.presetById(id),
          importedFilePath: library.filePath,
        );
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ikImpulseRuntimeProvider.overrideWith((_) => runtime),
            ikImpulseLibraryProvider.overrideWith((_) => library),
          ],
          child: MaterialApp(
            builder: (context, child) {
              final scaled = MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(mobile ? 1.4 : 1)),
                child: child!,
              );
              return mobile
                  ? IkMobileScope.configured(
                      compactDetails: true,
                      refinedPages: true,
                      onRecent: () {},
                      child: scaled,
                    )
                  : scaled;
            },
            home: const Scaffold(
              body: IkImpulsePresetPicker(showControls: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ik-impulse-manage')));
      await tester.pumpAndSettle();
      expect(find.text('支持 WAV、IRS 音效文件'), findsOneWidget);
      expect(find.textContaining('本机酷狗引擎'), findsNothing);
      expect(find.text('添加 3D 丽音'), findsNothing);
      if (audio is _VpfAudio) expect(audio.probes, 0);
      audio.rejectFile = true;
      Future<void> activateImport() async => tester.runAsync(
        () =>
            (tester
                    .widget<FilledButton>(
                      find.byKey(const ValueKey('ik-impulse-import')),
                    )
                    .onPressed!
                as Future<void> Function())(),
      );
      await activateImport();
      await tester.pumpAndSettle();
      expect(find.text('音效文件损坏或 WAV 数据不完整'), findsOneWidget);
      expect(library.state.imported, isEmpty);
      audio.rejectFile = false;
      await activateImport();
      await tester.pumpAndSettle();
      expect(library.state.imported.single.name, '个人音效');
      expect(runtime.state.desired.presetId, -1);
      expect(IkImpulseLibraryState.fromMap(saved).imported.single.name, '个人音效');
      final importedPath = await tester.runAsync(() => library.filePath(-1));
      await tester.runAsync(() async {
        await runtime.setEnabled(true);
        await runtime.refresh();
      });
      await tester.pumpAndSettle();
      expect(runtime.state.desired.enabled, isTrue);
      final remove = find.byKey(const ValueKey('ik-impulse-remove--1'));
      await tester.scrollUntilVisible(
        remove,
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      for (final dismissal in ['取消', '遮罩', '返回']) {
        await tester.runAsync(() async {
          tester.widget<IconButton>(remove).onPressed!();
        });
        await tester.pumpAndSettle();
        expect(find.text('移除“个人音效”？'), findsOneWidget);
        expect(find.textContaining('将删除 IK Music 保存的音效副本'), findsOneWidget);
        expect(find.textContaining('原始文件仍保留在原位置'), findsOneWidget);
        expect(find.textContaining('移除后会关闭音效'), findsOneWidget);
        expect(File(importedPath!).existsSync(), isTrue);
        switch (dismissal) {
          case '取消':
            await tester.tap(
              find.byKey(const ValueKey('ik-impulse-remove-cancel')),
            );
          case '遮罩':
            await tester.tapAt(const Offset(4, 4));
          case '返回':
            await tester.binding.handlePopRoute();
        }
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        expect(library.state.imported.single.name, '个人音效');
        expect(runtime.state.desired.presetId, -1);
        expect(runtime.state.desired.enabled, isTrue);
        expect(File(importedPath).existsSync(), isTrue);
      }
      await tester.runAsync(() async {
        tester.widget<IconButton>(remove).onPressed!();
      });
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('ik-impulse-remove-confirm')),
            )
            .onPressed!();
        for (
          var attempt = 0;
          attempt < 100 && File(importedPath!).existsSync();
          attempt++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();
      expect(library.state.imported, isEmpty);
      expect(runtime.state.desired.enabled, isFalse);
      expect(runtime.state.desired.presetId, 0);
      expect(File(importedPath!).existsSync(), isFalse);
      expect(file.existsSync(), isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final scenario in ['直接导入', '配套脉冲', '取消配套脉冲', '无效配置']) {
    testWidgets('Windows VPF $scenario 通过真实管理选择入口处理', (tester) async {
      final temporary = Directory.systemTemp.createTempSync('ik-vpf-ui-');
      final profile = File('${temporary.path}/耳机配置.vpf')
        ..writeAsBytesSync([4, 5, 6]);
      final impulse = File('${temporary.path}/配套脉冲.irs')
        ..writeAsBytesSync([1, 2, 3]);
      addTearDown(() => temporary.deleteSync(recursive: true));
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final needsImpulse = scenario == '配套脉冲' || scenario == '取消配套脉冲';
      final succeeds = scenario == '直接导入' || scenario == '配套脉冲';
      final audio = _VpfAudio(
        needsImpulse: needsImpulse,
        errorCode: scenario == '无效配置' ? 3 : null,
      );
      final picker = _ImpulseFilePicker(
        profile,
        firstExtensions: const ['wav', 'irs', 'vpf'],
        selections: [
          profile,
          if (needsImpulse) scenario == '取消配套脉冲' ? null : impulse,
        ],
      );
      final previousPicker = FilePickerPlatform.instance;
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);
      var saves = 0;
      late IkImpulseLibrary library;
      late IkImpulseCoordinator runtime;
      await tester.runAsync(() async {
        library = IkImpulseLibrary(
          save: (_) async => saves++,
          supportDirectory: () async => Directory('${temporary.path}/support'),
        );
        runtime = IkImpulseCoordinator(
          capability: () => audio,
          initial: const ImpulseSettings(),
          save: (_) async {},
          pollAutomatically: false,
          presetLookup: (id) => library.state.presetById(id),
          importedFilePath: library.filePath,
          importedFormat: (id) => library.state.importedById(id)?.format,
          importedVpfImpulsePath: library.vpfImpulsePath,
        );
      });
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ikImpulseRuntimeProvider.overrideWith((_) => runtime),
            ikImpulseLibraryProvider.overrideWith((_) => library),
          ],
          child: const MaterialApp(
            home: Scaffold(body: IkImpulsePresetPicker(showControls: true)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ik-impulse-manage')));
      await tester.pumpAndSettle();
      expect(find.text('支持 WAV、IRS、VPF，VPF 与 3D 丽音使用本机酷狗引擎'), findsOneWidget);
      await tester.runAsync(
        () =>
            (tester
                    .widget<FilledButton>(
                      find.byKey(const ValueKey('ik-impulse-import')),
                    )
                    .onPressed!
                as Future<void> Function())(),
      );
      await tester.pumpAndSettle();
      expect(picker.titles.length, needsImpulse ? 2 : 1);
      if (needsImpulse) {
        expect(picker.titles.last, '选择 耳机配置.vpf 配套的脉冲文件');
      }
      expect(audio.attempts.length, scenario == '配套脉冲' ? 2 : 1);
      expect(audio.vpfImports, isEmpty);
      expect(saves, succeeds ? 1 : 0);
      expect(library.state.imported.length, succeeds ? 1 : 0);
      expect(runtime.state.desired.presetId, succeeds ? -1 : 0);
      expect(runtime.state.desired.enabled, isFalse);
      if (succeeds) {
        final imported = library.state.imported.single;
        expect(imported.name, '耳机配置');
        expect(imported.format, 'vpf');
        final savedProfile = await tester.runAsync(() => library.filePath(-1));
        expect(File(savedProfile!).readAsBytesSync(), [4, 5, 6]);
        final savedImpulse = await tester.runAsync(
          () => library.vpfImpulsePath(-1),
        );
        if (needsImpulse) {
          expect(File(savedImpulse!).readAsBytesSync(), [1, 2, 3]);
        } else {
          expect(savedImpulse, isNull);
        }
        await tester.runAsync(() async {
          await runtime.setEnabled(true);
          await runtime.refresh();
        });
        await tester.pumpAndSettle();
        expect(runtime.state.status, IkImpulseStatus.active);
        expect(audio.vpfImports.keys, [-1]);
        expect(audio.attempts.last.impulsePath, savedImpulse);
      } else {
        expect(
          Directory('${temporary.path}/support')
              .listSync(recursive: true)
              .whereType<File>(),
          isEmpty,
        );
      }
      if (scenario == '无效配置') {
        expect(find.text('这份 VPF 包含尚未支持的模块或参数'), findsOneWidget);
      } else {
        expect(find.text('音效操作未完成，请重试'), findsNothing);
      }
      expect(profile.readAsBytesSync(), [4, 5, 6]);
      expect(impulse.readAsBytesSync(), [1, 2, 3]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !Platform.isWindows);
  }

  testWidgets('Windows 3D丽音可添加启用，移除先确认且可再次添加', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final audio = _VpfAudio();
    var saves = 0;
    final library = IkImpulseLibrary(
      save: (_) async => saves++,
      supportDirectory: () async => throw StateError('3D丽音无需文件目录'),
    );
    final runtime = IkImpulseCoordinator(
      capability: () => audio,
      initial: const ImpulseSettings(),
      save: (_) async {},
      pollAutomatically: false,
      presetLookup: (id) => library.state.presetById(id),
      importedFilePath: library.filePath,
      importedFormat: (id) => library.state.importedById(id)?.format,
      importedVpfImpulsePath: library.vpfImpulsePath,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ikImpulseRuntimeProvider.overrideWith((_) => runtime),
          ikImpulseLibraryProvider.overrideWith((_) => library),
        ],
        child: const MaterialApp(
          home: Scaffold(body: IkImpulsePresetPicker(showControls: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ik-impulse-manage')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '添加 3D 丽音'));
    await tester.pumpAndSettle();
    expect(library.state.imported.single.name, '3D丽音');
    expect(library.state.imported.single.format, 'kugou3d');
    expect(saves, 1);
    expect(runtime.state.desired.presetId, -1);
    expect(audio.builtInAttempts.single, (id: -2147483647, effectType: 1));
    expect(audio.vpfImports, isEmpty);
    expect(find.text('添加 3D 丽音'), findsNothing);
    await runtime.setEnabled(true);
    await runtime.refresh();
    await tester.pumpAndSettle();
    expect(runtime.state.status, IkImpulseStatus.active);
    expect(audio.builtInAttempts.last, (id: -1, effectType: 1));
    final remove = find.byKey(const ValueKey('ik-impulse-remove--1'));
    await tester.scrollUntilVisible(
      remove,
      200,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(find.text('移除“3D丽音”？'), findsOneWidget);
    expect(find.textContaining('移除后可通过“添加 3D 丽音”重新加入'), findsOneWidget);
    expect(find.textContaining('移除后会关闭音效'), findsOneWidget);
    expect(find.textContaining('删除 IK Music 保存的音效副本'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('ik-impulse-remove-cancel')));
    await tester.pumpAndSettle();
    expect(library.state.imported.single.format, 'kugou3d');
    expect(runtime.state.desired.enabled, isTrue);
    expect(saves, 1);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ik-impulse-remove-confirm')));
    await tester.pumpAndSettle();
    expect(library.state.imported, isEmpty);
    expect(saves, 2);
    expect(runtime.state.desired.enabled, isFalse);
    expect(runtime.state.desired.presetId, 0);
    await tester.tap(find.widgetWithText(TextButton, '添加 3D 丽音'));
    await tester.pumpAndSettle();
    expect(library.state.imported.single.format, 'kugou3d');
    expect(library.state.imported.single.id, -2);
    expect(saves, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !Platform.isWindows);

  testWidgets('旧后端读取新预设后可以切回 Clear', (tester) async {
    final audio = _PresetAudio(supported: false);
    final runtime = IkImpulseCoordinator(
      capability: () => audio,
      initial: const ImpulseSettings(presetId: 5741),
      save: (_) async {},
      pollAutomatically: false,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [ikImpulseRuntimeProvider.overrideWith((_) => runtime)],
        child: const MaterialApp(
          home: Scaffold(body: IkImpulsePresetPicker(showControls: true)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, 'Clear 音效'));
    await tester.pumpAndSettle();
    expect(runtime.state.desired.presetId, 0);
    expect(find.text('Clear 音效'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  if (ikClearImpulsePreviewEnabled) {
    for (final mobile in [false, true]) {
      testWidgets('快捷音效${mobile ? '手机' : '桌面'}入口可以选择并开启预设', (tester) async {
        await tester.binding.setSurfaceSize(Size(mobile ? 360 : 1100, 850));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final audio = _PresetAudio();
        final runtime = IkImpulseCoordinator(
          capability: () => audio,
          initial: const ImpulseSettings(),
          save: (_) async {},
          pollAutomatically: false,
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ikImpulseRuntimeProvider.overrideWith((_) => runtime),
              audioEffectsSettingsStoreProvider.overrideWithValue(
                MemoryAudioEffectsSettingsStore(),
              ),
              ikAudioRuntimeProvider.overrideWith(
                (_) => IkAudioCoordinator(
                  setFade: (_, _) {},
                  applyEqualizer: (_) async {},
                ),
              ),
              ikSpatialRuntimeProvider.overrideWith(
                (_) => IkSpatialCoordinator(
                  capability: () => null,
                  initial: const SpatialSettings(),
                  save: (_) async {},
                  pollAutomatically: false,
                ),
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: mobile
                      ? ikMobileQuickEffects(onAudioSettings: () {})
                      : IkQuickEffectsButton(onAudioSettings: () {}),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (!mobile) {
          await tester.tap(find.byTooltip('快捷音效'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byType(OutlinedButton));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(MenuItemButton, '麒麟音效·中华有为'));
        await tester.pumpAndSettle();
        expect(runtime.state.desired.presetId, 4371);
        var toggle = find.byKey(const ValueKey('ik-quick-impulse'));
        if (!mobile && toggle.evaluate().isEmpty) {
          await tester.tap(find.byTooltip('快捷音效'));
          await tester.pumpAndSettle();
        }
        toggle = find.byKey(const ValueKey('ik-quick-impulse'));
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        await runtime.refresh();
        expect(runtime.state.status, IkImpulseStatus.active);
        expect(audio.settings.presetId, 4371);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }
    group('实际设置入口', () {
      final app = IkDesktopAppTestEnvironment();
      setUpAll(app.initialize);
      setUp(app.reset);
      tearDown(app.resetPlatform);
      tearDownAll(app.dispose);

      for (final mobile in [false, true]) {
        testWidgets('${mobile ? '安卓' : 'Windows'}设置可以选择并应用音效', (tester) async {
          final audio = _PresetAudio();
          final runtime = IkImpulseCoordinator(
            capability: () => audio,
            initial: const ImpulseSettings(),
            save: (_) async {},
            pollAutomatically: false,
          );
          final harness = await app.mount(
            tester,
            mobileExperience: mobile,
            compactMobileDetails: mobile,
            platform: mobile ? AppPlatform.android : AppPlatform.windows,
            size: Size(mobile ? 360 : 1280, 850),
            extraOverrides: [
              ikImpulseRuntimeProvider.overrideWith((_) => runtime),
            ],
          );
          if (mobile) {
            await tester.tap(find.byKey(const ValueKey('ik-mobile-settings')));
            await pumpIkDesktopApp(tester);
            await tester.tap(
              find.byKey(const ValueKey('ik-mobile-settings-audio')),
            );
          } else {
            harness.router!.go('/settings/audio');
          }
          await pumpIkDesktopApp(tester);
          final picker = find.byKey(const ValueKey('ik-impulse-preset-picker'));
          await tester.ensureVisible(picker);
          await tester.tap(
            find.descendant(of: picker, matching: find.byType(OutlinedButton)),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(MenuItemButton, 'XHIFI音效Pro'));
          await tester.pumpAndSettle();
          final toggle = find.byKey(const ValueKey('ik-impulse-switch'));
          await tester.ensureVisible(toggle);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
          await runtime.refresh();
          expect(runtime.state.status, IkImpulseStatus.active);
          expect(runtime.state.effective.presetId, 255);
          expect(tester.takeException(), isNull);
          await harness.close();
        });
      }
    });
  }
}
