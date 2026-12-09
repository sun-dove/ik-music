import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mconnect/features/player/data/impulse_audio_capability.dart';
import 'package:mconnect/video_app/ik/ik_impulse_library.dart';

class _Library extends IkImpulseLibrary {
  _Library({
    super.initial,
    required super.save,
    required super.supportDirectory,
    super.bundledAssets,
  });

  IkImpulseLibraryState get snapshot => state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('正式装配提供十四项且五份包内音效实际字节摘要全部匹配', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final actual = container.read(ikImpulseLibraryProvider);
    final targeted = Platform.isWindows || Platform.isAndroid || Platform.isIOS;
    expect(actual.presets, hasLength(targeted ? 14 : 9));
    // macOS CI 的 Flutter 组件宿主不是目标手机，资源与目录门显式装配同一列表。
    final state = const IkImpulseLibraryState().withBundledAssets(
      ikAndroidImpulseAssets,
    );
    expect(state.presets, hasLength(14));
    expect(state.presets.map((item) => item.id).toSet(), hasLength(14));
    expect(state.presets.where((item) => item.id == 109), hasLength(1));
    expect(state.imported, hasLength(5));
    for (final asset in ikAndroidImpulseAssets) {
      if (asset.builtInId != null) continue;
      final loaded = await rootBundle.load(asset.assetPath);
      final bytes = loaded.buffer.asUint8List(
        loaded.offsetInBytes,
        loaded.lengthInBytes,
      );
      expect(bytes.length, greaterThan(44), reason: asset.fileName);
      expect(
        sha256.convert(bytes).toString(),
        asset.digest,
        reason: asset.fileName,
      );
      expect(
        state.imported.singleWhere((item) => item.digest == asset.digest).name,
        asset.name,
      );
    }
  });

  test('五份包内文件实际落地并复用，损坏副本由原始摘要校验后恢复', () async {
    final folder = await Directory.systemTemp.createTemp('lukmusic-impulse-');
    final library = _Library(
      save: (_) async {},
      supportDirectory: () async => folder,
      bundledAssets: ikAndroidImpulseAssets,
    );
    try {
      for (final item in library.snapshot.imported) {
        final first = await library.filePath(item.id);
        expect(first, isNotNull);
        final file = File(first!);
        expect(
          sha256.convert(await file.readAsBytes()).toString(),
          item.digest,
          reason: item.name,
        );
        expect(await library.filePath(item.id), first);
        await file.writeAsBytes([1, 2, 3]);
        expect(await library.filePath(item.id), first);
        expect(
          sha256.convert(await file.readAsBytes()).toString(),
          item.digest,
          reason: item.name,
        );
      }
    } finally {
      library.dispose();
      await folder.delete(recursive: true);
    }
  });

  final fullLibrary = const IkImpulseLibraryState().withBundledAssets(
    ikAndroidImpulseAssets,
  );
  for (final preset in fullLibrary.presets) {
    test('${preset.name} 删除后重新装配不复活，明确恢复后重新出现', () async {
      final folder = await Directory.systemTemp.createTemp('lukmusic-impulse-');
      Map<String, Object>? persisted;
      var stopped = 0;
      final library = _Library(
        save: (value) async => persisted = value,
        supportDirectory: () async => folder,
        bundledAssets: ikAndroidImpulseAssets,
      );
      _Library? restored;
      try {
        final imported = library.snapshot.importedById(preset.id);
        if (imported != null) {
          expect(await library.filePath(preset.id), isNotNull);
        }
        await library.remove(preset.id, beforeRemove: () async => stopped++);
        expect(stopped, 1);
        expect(library.snapshot.presets, hasLength(13));
        expect(library.snapshot.presets.any((p) => p.id == preset.id), isFalse);
        if (imported != null) {
          expect(
            library.snapshot.removedBundledDigests,
            contains(imported.digest),
          );
        } else {
          expect(library.snapshot.removedBuiltInIds, contains(preset.id));
        }
        restored = _Library(
          initial: IkImpulseLibraryState.fromMap(persisted),
          save: (value) async => persisted = value,
          supportDirectory: () async => folder,
          bundledAssets: ikAndroidImpulseAssets,
        );
        expect(restored.snapshot.presets, hasLength(13));
        expect(
          restored.snapshot.presets.any((p) => p.name == preset.name),
          isFalse,
        );
        await restored.restoreBuiltIns();
        expect(restored.snapshot.presets, hasLength(14));
        expect(
          restored.snapshot.presets.where((p) => p.name == preset.name),
          hasLength(1),
        );
      } finally {
        restored?.dispose();
        library.dispose();
        await folder.delete(recursive: true);
      }
    });
  }

  test('已有同正文TruStadio保留原ID与名称并隐藏重复内置项', () async {
    final folder = await Directory.systemTemp.createTemp('lukmusic-impulse-');
    final library = _Library(
      save: (_) async {},
      supportDirectory: () async => folder,
      bundledAssets: ikAndroidImpulseAssets,
    );
    var validated = 0;
    try {
      final source = File('native/ik_impulse/data/kugou/effect-109.irs');
      final item = await library.importFile(
        source,
        '我的环绕.irs',
        validate: (_) async => validated++,
      );
      expect(validated, 1);
      expect(item.name, '我的环绕');
      expect(item.id, lessThan(0));
      expect(library.snapshot.presets, hasLength(14));
      expect(library.snapshot.presets.any((item) => item.id == 109), isFalse);
      final restored = IkImpulseLibraryState.fromMap(library.snapshot.toMap())
          .withBundledAssets(ikAndroidImpulseAssets);
      expect(restored.presets, hasLength(14));
      expect(
        restored.presets.singleWhere((entry) => entry.id == item.id).name,
        '我的环绕',
      );
      expect(restored.bundledDuplicateIds, contains(109));
      expect(impulsePresets, hasLength(9));
    } finally {
      library.dispose();
      await folder.delete(recursive: true);
    }
  });
}
