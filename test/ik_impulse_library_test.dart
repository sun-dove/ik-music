import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_impulse_library.dart';

void main() {
  late Directory temporary;
  late File source;
  late Map<String, Object>? saved;
  late IkImpulseLibrary library;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('ik-impulse-library-');
    source = await File('${temporary.path}/original.wav')
        .writeAsBytes([1, 2, 3]);
    saved = null;
    library = IkImpulseLibrary(
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
    );
  });

  tearDown(() async {
    library.dispose();
    await temporary.delete(recursive: true);
  });

  Future<IkImportedImpulse> import() => library.importFile(
    source,
    '我的音效.wav',
    validate: (path) async {
      expect(await File(path).readAsBytes(), [1, 2, 3]);
    },
  );

  test('旧配置加载完整内置列表，全部移除后可以恢复', () async {
    expect(library.state.presets.length, 9);
    final ids = library.state.presets.map((preset) => preset.id).toList();
    for (final id in ids) {
      await library.remove(id);
    }
    expect(library.state.presets, isEmpty);
    final restored = IkImpulseLibraryState.fromMap(saved);
    expect(restored.presets, isEmpty);
    await library.restoreBuiltIns();
    expect(library.state.presets.map((preset) => preset.id), ids);
    expect(library.state.removedBuiltInIds, isEmpty);
  });

  test('导入保存应用副本，重启目录和名称恢复，重复文件复用同ID', () async {
    final first = await import();
    expect(first.id, -1);
    expect(first.name, '我的音效');
    expect(library.state.presets.length, 10);
    final filePath = (await library.filePath(first.id))!;
    expect(filePath, startsWith(temporary.path));
    expect(File(filePath).existsSync(), isTrue);
    expect(await source.readAsBytes(), [1, 2, 3]);
    final duplicate = await library.importFile(
      source,
      '其他名称.irs',
      validate: (_) async {},
    );
    expect(duplicate.id, first.id);
    expect(library.state.imported.length, 1);
    final restored = IkImpulseLibraryState.fromMap(saved);
    expect(restored.presetById(-1)?.name, '我的音效');
    expect(restored.importedById(-1)?.digest, first.digest);
    expect(restored.nextId, -2);
  });

  test('无效扩展名和解析失败保持目录，清理新增应用副本', () async {
    await expectLater(
      library.importFile(source, '坏文件.txt', validate: (_) async {}),
      throwsFormatException,
    );
    await expectLater(
      library.importFile(
        source,
        '坏文件.wav',
        validate: (_) async => throw const FormatException('无法解析'),
      ),
      throwsFormatException,
    );
    expect(library.state.imported, isEmpty);
    expect(saved, isNull);
    final folder = Directory('${temporary.path}/support/impulse-effects');
    expect(await folder.list().toList(), isEmpty);
    expect(source.existsSync(), isTrue);
  });

  test('导入保存失败清理新副本，已有文件可重新验证', () async {
    library.dispose();
    library = IkImpulseLibrary(
      save: (_) async => throw const FileSystemException('写入失败'),
      supportDirectory: () async => Directory('${temporary.path}/support'),
    );
    await expectLater(import(), throwsA(isA<FileSystemException>()));
    expect(library.state.imported, isEmpty);
    final folder = Directory('${temporary.path}/support/impulse-effects');
    expect(await folder.list().toList(), isEmpty);
  });

  test('移除先完成关闭回调，再落盘并删除应用副本，原始文件继续可读', () async {
    final first = await import();
    final filePath = (await library.filePath(first.id))!;
    var prepared = false;
    await library.remove(
      first.id,
      beforeRemove: () async {
        expect(library.state.importedById(first.id), isNotNull);
        expect(File(filePath).existsSync(), isTrue);
        prepared = true;
      },
    );
    expect(prepared, isTrue);
    expect(library.state.importedById(first.id), isNull);
    expect(File(filePath).existsSync(), isFalse);
    expect(await source.readAsBytes(), [1, 2, 3]);
    final second = await import();
    expect(second.id, -2);
  });

  test('关闭或保存失败保留自定义项与应用副本', () async {
    final first = await import();
    final filePath = (await library.filePath(first.id))!;
    await expectLater(
      library.remove(
        first.id,
        beforeRemove: () async => throw StateError('暂未关闭'),
      ),
      throwsStateError,
    );
    expect(library.state.importedById(first.id), isNotNull);
    final initial = library.state;
    library.dispose();
    library = IkImpulseLibrary(
      initial: initial,
      save: (_) async => throw StateError('保存失败'),
      supportDirectory: () async => Directory('${temporary.path}/support'),
    );
    await expectLater(library.remove(first.id), throwsStateError);
    expect(library.state.importedById(first.id), isNotNull);
    expect(File(filePath).existsSync(), isTrue);
  });

  test('并发导入按顺序保存，失败后的后续操作可以继续', () async {
    final validation = Completer<void>();
    final first = library.importFile(
      source,
      '第一项.wav',
      validate: (_) => validation.future,
    );
    final secondSource = await File('${temporary.path}/second.irs')
        .writeAsBytes([4, 5, 6]);
    final second = library.importFile(
      secondSource,
      '第二项.irs',
      validate: (_) async {},
    );
    validation.complete();
    final results = await Future.wait([first, second]);
    expect(results.map((item) => item.id), [-1, -2]);
    expect(library.state.imported.map((item) => item.name), ['第一项', '第二项']);
    await expectLater(
      library.importFile(source, '不支持.bin', validate: (_) async {}),
      throwsFormatException,
    );
    await library.remove(-1);
    expect(library.state.imported.single.id, -2);
  });

  test('目录恢复忽略不安全路径和重复项，ID继续单调分配', () {
    final digest = 'a' * 64;
    final state = IkImpulseLibraryState.fromMap({
      'removedBuiltInIds': [35, 9999, '255'],
      'imported': [
        {'id': -4, 'name': '有效', 'digest': digest},
        {'id': -4, 'name': '重复ID', 'digest': 'b' * 64},
        {'id': -5, 'name': '重复文件', 'digest': digest},
        {'id': -6, 'name': '错误摘要', 'digest': '../outside'},
        {'id': -2147483647, 'name': '保留ID', 'digest': 'c' * 64},
        {'id': -2147483648, 'name': '越界ID', 'digest': 'd' * 64},
      ],
      'nextId': -9,
    });
    expect(state.removedBuiltInIds, {35});
    expect(state.imported.single.id, -4);
    expect(state.nextId, -9);
    expect(state.presetById(-6), isNull);
  });

  test('导入ID到达保留值时拒绝创建，损坏nextId恢复到可分配值', () async {
    library.dispose();
    library = IkImpulseLibrary(
      initial: const IkImpulseLibraryState(nextId: -2147483647),
      save: (_) async {},
      supportDirectory: () async => temporary,
    );
    await expectLater(import(), throwsFormatException);
    expect(library.state.imported, isEmpty);
    expect(IkImpulseLibraryState.fromMap({'nextId': -9999999999}).nextId, -1);
  });

  test('VPF 和配套脉冲持久化并按完整组合去重，旧配置默认IRS', () async {
    final impulse = await File('${temporary.path}/headphone.irs')
        .writeAsBytes([4, 5, 6]);
    final first = await library.importVpfFile(
      source,
      '通用耳机.vpf',
      impulse: impulse,
      validate: (profile, ir) async {
        expect(await File(profile).readAsBytes(), [1, 2, 3]);
        expect(await File(ir!).readAsBytes(), [4, 5, 6]);
      },
    );
    expect(first.isVpf, isTrue);
    expect(first.name, '通用耳机');
    final duplicate = await library.importVpfFile(
      source,
      '重命名.vpf',
      impulse: impulse,
      validate: (_, _) async {},
    );
    expect(duplicate.id, first.id);
    final other = await library.importVpfFile(
      source,
      '独立配置.vpf',
      validate: (_, ir) async => expect(ir, isNull),
    );
    expect(other.id, -2);
    final restored = IkImpulseLibraryState.fromMap(saved);
    expect(restored.imported.length, 2);
    expect(restored.importedById(-1)?.impulseDigest, first.impulseDigest);
    expect(restored.importedById(-2)?.format, 'vpf');
    final old = IkImportedImpulse.fromMap({
      'id': -3,
      'name': '旧文件',
      'digest': 'a' * 64,
    });
    expect(old?.format, 'irs');
    expect(old?.toMap().containsKey('format'), isFalse);
  });

  test('VPF验证失败清理新副本，删除只影响独立配置组合', () async {
    await expectLater(
      library.importVpfFile(
        source,
        '损坏.vpf',
        validate: (_, _) async {
          throw const FormatException('配置损坏');
        },
      ),
      throwsFormatException,
    );
    expect(library.state.imported, isEmpty);
    final root = Directory('${temporary.path}/support/impulse-effects/vpf');
    expect(await root.list().toList(), isEmpty);
    final plain = await library.importVpfFile(
      source,
      '耳机.vpf',
      validate: (_, _) async {},
    );
    final paired = await library.importVpfFile(
      source,
      '耳机.vpf',
      impulse: source,
      validate: (_, _) async {},
    );
    final plainPath = (await library.filePath(plain.id))!;
    final pairedPath = (await library.filePath(paired.id))!;
    final pairedIr = (await library.vpfImpulsePath(paired.id))!;
    await library.remove(plain.id);
    expect(await File(plainPath).exists(), isFalse);
    expect(await File(pairedPath).exists(), isTrue);
    await library.remove(paired.id);
    expect(await File(pairedIr).exists(), isFalse);
    expect(await source.readAsBytes(), [1, 2, 3]);
  });

  test('VPF目录拒绝未知格式、越界摘要和IRS附带配置字段', () {
    for (final fields in [
      {'format': 'exe'},
      {'format': 'vpf', 'impulseDigest': '../outside'},
      {'format': 'irs', 'impulseDigest': 'b' * 64},
    ]) {
      expect(
        IkImportedImpulse.fromMap({
          'id': -1,
          'name': '音效',
          'digest': 'a' * 64,
          ...fields,
        }),
        isNull,
      );
    }
  });

  test('VPF上次中断留下半文件时重新导入恢复完整副本', () async {
    final digest = sha256.convert([1, 2, 3]).toString();
    final interrupted = Directory(
      '${temporary.path}/support/impulse-effects/vpf/-1-$digest-none',
    );
    await interrupted.create(recursive: true);
    await File('${interrupted.path}/profile.vpf').writeAsBytes([1]);
    final item = await library.importVpfFile(
      source,
      '恢复.vpf',
      validate: (profile, _) async {
        expect(await File(profile).readAsBytes(), [1, 2, 3]);
      },
    );
    expect(item.id, -1);
    expect(library.state.imported.single.digest, digest);
  });

  test('3D丽音验证后登记，重启保留，重复添加复用，移除无需文件', () async {
    var validated = 0;
    await expectLater(
      library.addKugou3d(
        validate: () async {
          throw UnsupportedError('未找到本机引擎');
        },
      ),
      throwsUnsupportedError,
    );
    expect(library.state.imported, isEmpty);
    final item = await library.addKugou3d(validate: () async => validated++);
    final duplicate = await library.addKugou3d(
      validate: () async => validated++,
    );
    expect(validated, 1);
    expect(duplicate.id, item.id);
    expect(item.name, '3D丽音');
    expect(item.isKugouBuiltin, isTrue);
    expect(await library.filePath(item.id), isNull);
    expect(
      IkImpulseLibraryState.fromMap(saved).imported.single.isKugouBuiltin,
      isTrue,
    );
    await library.remove(item.id);
    expect(library.state.imported, isEmpty);
    expect(await source.exists(), isTrue);
  });

  test('安卓六份音效元数据完整，五份包内原文件与既有TruStadio逐项SHA一致', () async {
    expect(ikAndroidImpulseAssets.map((asset) => asset.fileName), [
      '通用耳机（脉冲部分）.irs',
      '通用汽车音效.irs',
      '虚拟空间氛围感音效.irs',
      'Adaptive EQ Pro™.wav',
      'ClearAudio+音效.irs',
      'TruStadio Pro环绕音效.irs',
    ]);
    expect(
      ikAndroidImpulseAssets.map((asset) => asset.digest).toSet().length,
      6,
    );
    final bundle = _ImpulseAssetBundle();
    library.dispose();
    library = IkImpulseLibrary(
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: bundle,
    );
    expect(library.state.presets.length, 14);
    expect(
      library.state.presets.where(
        (preset) => preset.name == 'TruStadio Pro环绕音效',
      ),
      hasLength(1),
    );
    expect(library.state.imported.map((item) => item.id), [-1, -2, -3, -4, -5]);
    expect(bundle.loads, 0);
    expect(await Directory('${temporary.path}/support').exists(), isFalse);
    for (final asset in ikAndroidImpulseAssets) {
      final bytes = await File(
        asset.builtInId == null
            ? asset.assetPath
            : 'native/ik_impulse/data/kugou/effect-109.irs',
      ).readAsBytes();
      expect(
        sha256.convert(bytes).toString(),
        asset.digest,
        reason: asset.fileName,
      );
      if (asset.builtInId == null) {
        final item = library.state.imported.singleWhere(
          (item) => item.digest == asset.digest,
        );
        expect(item.bundled, isTrue);
        final file = File((await library.filePath(item.id))!);
        expect(await file.readAsBytes(), bytes, reason: asset.fileName);
        expect(await library.filePath(item.id), file.path);
        final same = await library.importFile(
          File(asset.assetPath),
          '另外的名称.wav',
          validate: (_) async {},
        );
        expect(same.id, item.id);
        expect(same.name, asset.name);
      }
    }
    expect(bundle.loads, 5);
    expect(library.state.imported.length, 5);
  });

  test('安卓移除打包项后重启继续隐藏，恢复内置重新加入且沿用原文件', () async {
    library.dispose();
    library = IkImpulseLibrary(
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: _ImpulseAssetBundle(),
    );
    final removed = library.state.imported.first;
    final file = File((await library.filePath(removed.id))!);
    await library.remove(removed.id);
    expect(await file.exists(), isFalse);
    expect(library.state.removedBundledDigests, {removed.digest});
    expect(library.state.hasRemovedBuiltIns, isTrue);
    final restored = IkImpulseLibraryState.fromMap(saved);
    library.dispose();
    library = IkImpulseLibrary(
      initial: restored,
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: _ImpulseAssetBundle(),
    );
    expect(library.state.presets.length, 13);
    expect(
      library.state.imported.where((item) => item.digest == removed.digest),
      isEmpty,
    );
    await library.restoreBuiltIns();
    expect(library.state.presets.length, 14);
    expect(library.state.removedBundledDigests, isEmpty);
    final item = library.state.imported.singleWhere(
      (item) => item.digest == removed.digest,
    );
    expect(item.id, -6);
    expect(
      sha256
          .convert(await File((await library.filePath(item.id))!).readAsBytes())
          .toString(),
      removed.digest,
    );
    expect(
      IkImpulseLibraryState.fromMap(saved).importedById(-6)?.bundled,
      isTrue,
    );
  });

  test('安卓保留同SHA手工项名称ID和删除语义，TruStadio去重并支持恢复', () async {
    final headphone = ikAndroidImpulseAssets.first;
    final truStadio = ikAndroidImpulseAssets.last;
    final manual = await library.importFile(
      File(headphone.assetPath),
      '我的耳机.wav',
      validate: (_) async {},
    );
    final manualTruStadio = await library.importFile(
      File('native/ik_impulse/data/kugou/effect-109.irs'),
      'TruStadio Pro环绕音效.irs',
      validate: (_) async {},
    );
    final initial = library.state;
    library.dispose();
    library = IkImpulseLibrary(
      initial: initial,
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: _ImpulseAssetBundle(),
    );
    expect(library.state.importedById(manual.id)?.name, '我的耳机');
    expect(library.state.importedById(manual.id)?.bundled, isFalse);
    expect(library.state.importedById(manualTruStadio.id)?.bundled, isFalse);
    expect(
      library.state.presets.where((preset) => preset.name == truStadio.name),
      hasLength(1),
    );
    expect(library.state.presets.any((preset) => preset.id == 109), isFalse);
    expect(library.state.hasRemovedBuiltIns, isFalse);
    final manualPath = (await library.filePath(manual.id))!;
    await library.remove(manual.id);
    await library.remove(manualTruStadio.id);
    expect(await File(manualPath).exists(), isFalse);
    expect(await File(headphone.assetPath).exists(), isTrue);
    final afterRestart = IkImpulseLibraryState.fromMap(saved)
        .withBundledAssets(ikAndroidImpulseAssets);
    expect(
      afterRestart.imported.any((item) => item.digest == manual.digest),
      isFalse,
    );
    expect(afterRestart.presets.any((preset) => preset.id == 109), isFalse);
    await library.restoreBuiltIns();
    expect(
      library.state.presets.where((preset) => preset.name == truStadio.name),
      hasLength(1),
    );
    expect(library.state.presets.any((preset) => preset.id == 109), isTrue);
    expect(
      library.state.imported
          .singleWhere((item) => item.digest == manual.digest)
          .bundled,
      isTrue,
    );
  });

  test('隐藏摘要经过普通导入VPF经典3D及移除各写入分支后保留', () async {
    final digest = ikAndroidImpulseAssets.first.digest;
    library.dispose();
    library = IkImpulseLibrary(
      initial: IkImpulseLibraryState(removedBundledDigests: {digest}),
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
    );
    final manual = await import();
    expect(IkImpulseLibraryState.fromMap(saved).removedBundledDigests, {
      digest,
    });
    await library.importVpfFile(source, '配置.vpf', validate: (_, _) async {});
    expect(IkImpulseLibraryState.fromMap(saved).removedBundledDigests, {
      digest,
    });
    await library.addKugou3d(validate: () async {});
    expect(IkImpulseLibraryState.fromMap(saved).removedBundledDigests, {
      digest,
    });
    await library.remove(manual.id);
    expect(IkImpulseLibraryState.fromMap(saved).removedBundledDigests, {
      digest,
    });
    await library.remove(35);
    expect(IkImpulseLibraryState.fromMap(saved).removedBundledDigests, {
      digest,
    });
  });

  test('包内资源失败不写副本和目录，已有损坏副本可异步修复', () async {
    final bundle = _ImpulseAssetBundle()..corrupt = true;
    library.dispose();
    library = IkImpulseLibrary(
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: bundle,
    );
    final item = library.state.imported.first;
    await expectLater(library.filePath(item.id), throwsFormatException);
    expect(saved, isNull);
    expect(library.state.importedById(item.id), same(item));
    expect(await Directory('${temporary.path}/support').exists(), isFalse);
    bundle.corrupt = false;
    bundle.fail = true;
    await expectLater(
      library.filePath(item.id),
      throwsA(isA<FileSystemException>()),
    );
    bundle.fail = false;
    final destination = File((await library.filePath(item.id))!);
    await destination.writeAsBytes([0]);
    expect(await library.filePath(item.id), destination.path);
    expect(
      sha256.convert(await destination.readAsBytes()).toString(),
      item.digest,
    );
    expect(await File('${destination.path}.asset.part').exists(), isFalse);
  });

  test('并发资产准备只加载一次，移除等待准备且重启不回填', () async {
    final bundle = _ImpulseAssetBundle()..gate = Completer<void>();
    library.dispose();
    library = IkImpulseLibrary(
      save: (value) async => saved = value,
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: bundle,
    );
    final item = library.state.imported.first;
    final first = library.filePath(item.id);
    final second = library.filePath(item.id);
    await pumpEventQueue();
    expect(bundle.loads, 1);
    final removal = library.remove(item.id);
    await pumpEventQueue();
    bundle.gate!.complete();
    expect(await first, isNull);
    expect(await second, isNull);
    await removal;
    final files = await Directory('${temporary.path}/support/impulse-effects')
        .list()
        .toList();
    expect(files, isEmpty);
    expect(
      IkImpulseLibraryState.fromMap(saved)
          .withBundledAssets(ikAndroidImpulseAssets)
          .presets
          .length,
      13,
    );
  });

  test('资产移除保存失败保留原目录和文件，Windows缺省不会注入', () async {
    library.dispose();
    library = IkImpulseLibrary(
      save: (_) async => throw StateError('保存失败'),
      supportDirectory: () async => Directory('${temporary.path}/support'),
      bundledAssets: ikAndroidImpulseAssets,
      assetBundle: _ImpulseAssetBundle(),
    );
    final item = library.state.imported.first;
    final file = File((await library.filePath(item.id))!);
    await expectLater(library.remove(item.id), throwsStateError);
    expect(library.state.removedBundledDigests, isEmpty);
    expect(await file.exists(), isTrue);
    expect(library.state.presets.length, 14);
    final windows = IkImpulseLibrary(
      initial: IkImpulseLibraryState(
        imported: [
          IkImportedImpulse(id: -1, name: item.name, digest: item.digest),
        ],
        nextId: -2,
      ),
      save: (_) async {},
      supportDirectory: () async => temporary,
    );
    addTearDown(windows.dispose);
    expect(windows.state.presets.length, 10);
    expect(windows.state.imported.single.bundled, isFalse);
  });
}

class _ImpulseAssetBundle extends CachingAssetBundle {
  int loads = 0;
  bool corrupt = false;
  bool fail = false;
  Completer<void>? gate;

  @override
  Future<ByteData> load(String key) async {
    loads++;
    await gate?.future;
    if (fail) throw const FileSystemException('读取失败');
    final bytes = corrupt
        ? Uint8List.fromList([0])
        : await File(key).readAsBytes();
    return ByteData.sublistView(bytes);
  }
}
