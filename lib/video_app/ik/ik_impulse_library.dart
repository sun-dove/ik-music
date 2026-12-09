import '../../l10n/ik_impulse_strings.dart';

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../features/player/data/impulse_audio_capability.dart';

const _firstReservedId = -2147483647;
final _kugou3dDigest = sha256
    .convert('kugou-builtin-effect-1'.codeUnits)
    .toString();

class IkBundledImpulseAsset {
  const IkBundledImpulseAsset(this.fileName, this.digest, {this.builtInId});

  final String fileName, digest;
  final int? builtInId;

  String get name => path.basenameWithoutExtension(fileName);
  String get assetPath => 'assets/audio-effects/android-presets/$fileName';
}

const ikAndroidImpulseAssets = <IkBundledImpulseAsset>[
  IkBundledImpulseAsset(
    '通用耳机（脉冲部分）.irs', // i18n-exempt: 固定音效资源文件名，与 assets 清单一致
    'f914c3adc2143b71428d8fbbc0933e6275205f7bd5aef3c5d1a41243a4dfdd28',
  ),
  IkBundledImpulseAsset(
    '通用汽车音效.irs', // i18n-exempt: 固定音效资源文件名，与 assets 清单一致
    '962ed1c46c0ba81a8e4451a1017043083c2c3d467a95a3816a44778508d220b2',
  ),
  IkBundledImpulseAsset(
    '虚拟空间氛围感音效.irs', // i18n-exempt: 固定音效资源文件名，与 assets 清单一致
    'ed18183ad9ae663714c72f4b43dcd4a0811860b9aa0c931169805e8843086a0f',
  ),
  IkBundledImpulseAsset(
    'Adaptive EQ Pro™.wav',
    'b60ff166329ce343ea0864e5bd51d32b25039d8569100ef9b385b91321525d44',
  ),
  IkBundledImpulseAsset(
    'ClearAudio+音效.irs', // i18n-exempt: 固定音效资源文件名，与 assets 清单一致
    '43708f4c8e75057ee7fc2f145f46eddedb3cb40c85d05275e263b250e88863c1',
  ),
  IkBundledImpulseAsset(
    'TruStadio Pro环绕音效.irs', // i18n-exempt: 固定音效资源文件名，与 assets 清单一致
    '0ede8c7f790c7ce3bb912b9af8be19215fd40af567aec81c3c14651f31448de8',
    builtInId: 109,
  ),
];

class IkImportedImpulse {
  const IkImportedImpulse({
    required this.id,
    required this.name,
    required this.digest,
    this.format = 'irs',
    this.impulseDigest,
    this.bundled = false,
  });

  final int id;
  final String name, digest, format;
  final String? impulseDigest;
  final bool bundled;

  bool get isVpf => format == 'vpf';
  bool get isKugouBuiltin => format == 'kugou3d';

  ImpulsePreset get preset => ImpulsePreset(id: id, name: name, author: '');

  Map<String, Object> toMap() => {
    'id': id,
    'name': name,
    'digest': digest,
    if (format != 'irs') 'format': format,
    'impulseDigest': ?impulseDigest,
    if (bundled) 'bundled': true,
  };

  static IkImportedImpulse? fromMap(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final name = value['name'];
    final digest = value['digest'];
    final format = value['format'] ?? 'irs';
    final impulseDigest = value['impulseDigest'];
    final bundled = value['bundled'] == true;
    if (id is! int ||
        id >= 0 ||
        id <= _firstReservedId ||
        name is! String ||
        name.trim().isEmpty ||
        digest is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
        !{'irs', 'vpf', 'kugou3d'}.contains(format) ||
        (bundled && format != 'irs') ||
        (format == 'kugou3d' && digest != _kugou3dDigest) ||
        (impulseDigest != null &&
            (format != 'vpf' ||
                impulseDigest is! String ||
                !RegExp(r'^[0-9a-f]{64}$').hasMatch(impulseDigest)))) {
      return null;
    }
    return IkImportedImpulse(
      id: id,
      name: name.trim(),
      digest: digest,
      format: format as String,
      impulseDigest: impulseDigest as String?,
      bundled: bundled,
    );
  }
}

class IkImpulseLibraryState {
  const IkImpulseLibraryState({
    this.removedBuiltInIds = const {},
    this.imported = const [],
    this.nextId = -1,
    this.removedBundledDigests = const {},
    this.bundledDuplicateIds = const {},
  });

  final Set<int> removedBuiltInIds;
  final List<IkImportedImpulse> imported;
  final int nextId;
  final Set<String> removedBundledDigests;
  // 由当前资产目录和手工导入记录计算，持久化继续保存真实的移除记录。
  final Set<int> bundledDuplicateIds;

  bool get hasRemovedBuiltIns =>
      removedBuiltInIds.isNotEmpty || removedBundledDigests.isNotEmpty;

  List<ImpulsePreset> get presets => [
    for (final preset in impulsePresets)
      if (!removedBuiltInIds.contains(preset.id) &&
          !bundledDuplicateIds.contains(preset.id))
        preset,
    for (final item in imported) item.preset,
  ];

  IkImportedImpulse? importedById(int id) =>
      imported.where((item) => item.id == id).firstOrNull;

  ImpulsePreset? presetById(int id) => id < 0
      ? importedById(id)?.preset
      : impulsePresets.where((preset) => preset.id == id).firstOrNull;

  Map<String, Object> toMap() => {
    'removedBuiltInIds': removedBuiltInIds.toList(),
    'imported': [for (final item in imported) item.toMap()],
    'nextId': nextId,
    if (removedBundledDigests.isNotEmpty)
      'removedBundledDigests': removedBundledDigests.toList(),
  };

  factory IkImpulseLibraryState.fromMap(Object? value) {
    if (value is! Map) return const IkImpulseLibraryState();
    final hidden = value['removedBuiltInIds'];
    final entries = value['imported'];
    final removedBundled = value['removedBundledDigests'];
    final seenIds = <int>{};
    final seenDigests = <String>{};
    final imported = <IkImportedImpulse>[];
    var nextId = -1;
    if (entries is List) {
      for (final entry in entries) {
        final item = IkImportedImpulse.fromMap(entry);
        if (item == null ||
            !seenIds.add(item.id) ||
            !seenDigests.add(
              '${item.format}:${item.digest}:${item.impulseDigest}',
            )) {
          continue;
        }
        imported.add(item);
        if (item.id <= nextId) nextId = item.id - 1;
      }
    }
    if (value['nextId'] case final int savedId
        when savedId < nextId && savedId >= _firstReservedId) {
      nextId = savedId;
    }
    return IkImpulseLibraryState(
      removedBuiltInIds: hidden is List
          ? Set.unmodifiable(
              hidden.whereType<int>().where(
                (id) => impulsePresets.any((preset) => preset.id == id),
              ),
            )
          : const {},
      imported: List.unmodifiable(imported),
      nextId: nextId,
      removedBundledDigests: removedBundled is List
          ? Set.unmodifiable(
              removedBundled.whereType<String>().where(
                (digest) => RegExp(r'^[0-9a-f]{64}$').hasMatch(digest),
              ),
            )
          : const {},
    );
  }

  IkImpulseLibraryState withBundledAssets(List<IkBundledImpulseAsset> assets) {
    final added = [...imported];
    var availableId = nextId;
    for (final asset in assets) {
      if (asset.builtInId != null ||
          removedBundledDigests.contains(asset.digest) ||
          added.any(
            (item) => item.format == 'irs' && item.digest == asset.digest,
          )) {
        continue;
      }
      if (availableId <= _firstReservedId || availableId >= 0) break;
      added.add(
        IkImportedImpulse(
          id: availableId--,
          name: asset.name,
          digest: asset.digest,
          bundled: true,
        ),
      );
    }
    return IkImpulseLibraryState(
      removedBuiltInIds: removedBuiltInIds,
      bundledDuplicateIds: Set.unmodifiable({
        for (final asset in assets)
          if (asset.builtInId != null &&
              imported.any(
                (item) => item.format == 'irs' && item.digest == asset.digest,
              ))
            asset.builtInId!,
      }),
      imported: List.unmodifiable(added),
      nextId: availableId,
      removedBundledDigests: removedBundledDigests,
    );
  }
}

final ikImpulseLibraryProvider =
    StateNotifierProvider<IkImpulseLibrary, IkImpulseLibraryState>((ref) {
      final box = Hive.isBoxOpen('settings') ? Hive.box('settings') : null;
      return IkImpulseLibrary(
        initial: IkImpulseLibraryState.fromMap(
          box?.get('ik.impulse.library.v1'),
        ),
        save: (value) async {
          final store = box ?? await Hive.openBox('settings');
          await store.put('ik.impulse.library.v1', value);
        },
        supportDirectory: getApplicationSupportDirectory,
        bundledAssets:
            Platform.isAndroid || Platform.isIOS || Platform.isWindows
            ? ikAndroidImpulseAssets
            : const [],
      );
    });

class IkImpulseLibrary extends StateNotifier<IkImpulseLibraryState> {
  IkImpulseLibrary({
    IkImpulseLibraryState initial = const IkImpulseLibraryState(),
    required this.save,
    required this.supportDirectory,
    this.bundledAssets = const [],
    AssetBundle? assetBundle,
  }) : assetBundle = assetBundle ?? rootBundle,
       super(initial.withBundledAssets(bundledAssets));

  final Future<void> Function(Map<String, Object>) save;
  final Future<Directory> Function() supportDirectory;
  final List<IkBundledImpulseAsset> bundledAssets;
  final AssetBundle assetBundle;
  Future<void> _pending = Future.value();
  final _assetPreparations = <String, Future<File>>{};

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<File> _file(IkImportedImpulse item) async {
    if (item.isVpf) {
      return File(path.join((await _vpfDirectory(item)).path, 'profile.vpf'));
    }
    final directory = await supportDirectory();
    return File(
      path.join(directory.path, 'impulse-effects', '${item.digest}.irs'),
    );
  }

  Future<Directory> _vpfDirectory(IkImportedImpulse item) async {
    final directory = await supportDirectory();
    return Directory(
      path.join(
        directory.path,
        'impulse-effects',
        'vpf',
        '${item.id}-${item.digest}-${item.impulseDigest ?? 'none'}',
      ),
    );
  }

  Future<String?> vpfImpulsePath(int id) async {
    final item = state.importedById(id);
    if (item == null || !item.isVpf || item.impulseDigest == null) return null;
    return path.join((await _vpfDirectory(item)).path, 'impulse.irs');
  }

  Future<String?> filePath(int id) async {
    final item = state.importedById(id);
    if (item == null || item.isKugouBuiltin) return null;
    if (!item.bundled) return (await _file(item)).path;
    final file = await _assetPreparations.putIfAbsent(
      item.digest,
      () => _prepareAsset(item).whenComplete(() {
        _assetPreparations.remove(item.digest);
      }),
    );
    return state.importedById(id) == null ? null : file.path;
  }

  Future<File> _prepareAsset(IkImportedImpulse item) async {
    final destination = await _file(item);
    if (await destination.exists() &&
        (await sha256.bind(destination.openRead()).first).toString() ==
            item.digest) {
      return destination;
    }
    final asset = bundledAssets
        .where((asset) => asset.digest == item.digest)
        .firstOrNull;
    if (asset == null) {
      throw const FormatException(IkImpulseStrings.bundledUnavailable);
    }
    final data = await assetBundle.load(asset.assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    if (sha256.convert(bytes).toString() != item.digest) {
      throw const FormatException(IkImpulseStrings.bundledInvalid);
    }
    final partial = File('${destination.path}.asset.part');
    try {
      await destination.parent.create(recursive: true);
      await partial.writeAsBytes(bytes, flush: true);
      return await partial.rename(destination.path);
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  }

  Future<IkImportedImpulse> importFile(
    File source,
    String name, {
    required Future<void> Function(String filePath) validate,
  }) => _serialize(() async {
    if (!{'.wav', '.irs'}.contains(path.extension(name).toLowerCase())) {
      throw const FormatException(IkImpulseStrings.selectImpulseFile);
    }
    final digest = (await sha256.bind(source.openRead()).first).toString();
    final duplicate = state.imported
        .where((item) => item.format == 'irs' && item.digest == digest)
        .firstOrNull;
    if (duplicate == null &&
        (state.nextId <= _firstReservedId || state.nextId >= 0)) {
      throw const FormatException(IkImpulseStrings.libraryIdExhausted);
    }
    final item =
        duplicate ??
        IkImportedImpulse(
          id: state.nextId,
          name: path.basenameWithoutExtension(name).trim().isEmpty
              ? IkImpulseStrings.importedName
              : path.basenameWithoutExtension(name).trim(),
          digest: digest,
        );
    if (item.bundled) await filePath(item.id);
    final destination = await _file(item);
    final existed = await destination.exists();
    final partial = File('${destination.path}.part');
    try {
      if (!existed) {
        await destination.parent.create(recursive: true);
        await source.copy(partial.path);
        final copiedDigest = (await sha256.bind(partial.openRead()).first)
            .toString();
        if (copiedDigest != digest) {
          throw const FormatException(IkImpulseStrings.fileChanged);
        }
        await partial.rename(destination.path);
      }
      await validate(destination.path);
      if (duplicate != null) return duplicate;
      final next = IkImpulseLibraryState(
        removedBuiltInIds: state.removedBuiltInIds,
        imported: List.unmodifiable([...state.imported, item]),
        nextId: item.id - 1,
        removedBundledDigests: state.removedBundledDigests,
        bundledDuplicateIds: state.bundledDuplicateIds,
      ).withBundledAssets(bundledAssets);
      await save(next.toMap());
      if (mounted) state = next;
      return item;
    } catch (_) {
      if (!existed && await destination.exists()) await destination.delete();
      rethrow;
    } finally {
      if (await partial.exists()) await partial.delete();
    }
  });

  Future<IkImportedImpulse> importVpfFile(
    File source,
    String name, {
    File? impulse,
    required Future<void> Function(String filePath, String? impulsePath)
    validate,
  }) => _serialize(() async {
    if (path.extension(name).toLowerCase() != '.vpf') {
      throw const FormatException(IkImpulseStrings.selectVpfFile);
    }
    final digest = (await sha256.bind(source.openRead()).first).toString();
    final impulseDigest = impulse == null
        ? null
        : (await sha256.bind(impulse.openRead()).first).toString();
    final duplicate = state.imported
        .where(
          (item) =>
              item.isVpf &&
              item.digest == digest &&
              item.impulseDigest == impulseDigest,
        )
        .firstOrNull;
    if (duplicate == null &&
        (state.nextId <= _firstReservedId || state.nextId >= 0)) {
      throw const FormatException(IkImpulseStrings.libraryIdExhausted);
    }
    final displayName = path.basenameWithoutExtension(name).trim();
    final item =
        duplicate ??
        IkImportedImpulse(
          id: state.nextId,
          name: displayName.isEmpty
              ? IkImpulseStrings.importedName
              : displayName,
          digest: digest,
          format: 'vpf',
          impulseDigest: impulseDigest,
        );
    final directory = await _vpfDirectory(item);
    final destination = File(path.join(directory.path, 'profile.vpf'));
    final impulseDestination = impulse == null
        ? null
        : File(path.join(directory.path, 'impulse.irs'));
    try {
      if (duplicate == null) {
        await directory.create(recursive: true);
        await source.copy(destination.path);
        if (impulse != null && impulseDestination != null) {
          await impulse.copy(impulseDestination.path);
        }
      }
      if ((await sha256.bind(destination.openRead()).first).toString() !=
          digest) {
        throw const FormatException(IkImpulseStrings.vpfChanged);
      }
      if (impulseDestination != null &&
          (await sha256.bind(impulseDestination.openRead()).first).toString() !=
              impulseDigest) {
        throw const FormatException(IkImpulseStrings.pairedImpulseChanged);
      }
      await validate(destination.path, impulseDestination?.path);
      if (duplicate != null) return duplicate;
      final next = IkImpulseLibraryState(
        removedBuiltInIds: state.removedBuiltInIds,
        imported: List.unmodifiable([...state.imported, item]),
        nextId: item.id - 1,
        removedBundledDigests: state.removedBundledDigests,
        bundledDuplicateIds: state.bundledDuplicateIds,
      ).withBundledAssets(bundledAssets);
      await save(next.toMap());
      if (mounted) state = next;
      return item;
    } catch (_) {
      if (duplicate == null && await directory.exists()) {
        await directory.delete(recursive: true);
      }
      rethrow;
    }
  });

  Future<IkImportedImpulse> addKugou3d({
    required Future<void> Function() validate,
  }) => _serialize(() async {
    final existing = state.imported
        .where((item) => item.isKugouBuiltin)
        .firstOrNull;
    if (existing != null) return existing;
    if (state.nextId <= _firstReservedId || state.nextId >= 0) {
      throw const FormatException(IkImpulseStrings.libraryIdExhausted);
    }
    await validate();
    final item = IkImportedImpulse(
      id: state.nextId,
      name: IkImpulseStrings.kugou3dName,
      digest: _kugou3dDigest,
      format: 'kugou3d',
    );
    final next = IkImpulseLibraryState(
      removedBuiltInIds: state.removedBuiltInIds,
      imported: List.unmodifiable([...state.imported, item]),
      nextId: item.id - 1,
      removedBundledDigests: state.removedBundledDigests,
      bundledDuplicateIds: state.bundledDuplicateIds,
    ).withBundledAssets(bundledAssets);
    await save(next.toMap());
    if (mounted) state = next;
    return item;
  });

  Future<void> remove(int id, {Future<void> Function()? beforeRemove}) =>
      _serialize(() async {
        if (state.presetById(id) == null) return;
        await beforeRemove?.call();
        final previous = state;
        final item = state.importedById(id);
        final next = IkImpulseLibraryState(
          removedBuiltInIds: Set.unmodifiable({
            ...state.removedBuiltInIds,
            if (id >= 0) id,
            for (final asset in bundledAssets)
              if (item?.format == 'irs' &&
                  item?.digest == asset.digest &&
                  asset.builtInId != null)
                asset.builtInId!,
          }),
          imported: List.unmodifiable(
            state.imported.where((entry) => entry.id != id),
          ),
          nextId: state.nextId,
          removedBundledDigests: Set.unmodifiable({
            ...state.removedBundledDigests,
            if (item != null &&
                item.format == 'irs' &&
                bundledAssets.any((asset) => asset.digest == item.digest))
              item.digest,
          }),
          bundledDuplicateIds: state.bundledDuplicateIds,
        ).withBundledAssets(bundledAssets);
        await save(next.toMap());
        if (mounted) state = next;
        if (item != null) {
          if (item.isKugouBuiltin) return;
          if (item.isVpf) {
            try {
              final directory = await _vpfDirectory(item);
              if (await directory.exists()) {
                await directory.delete(recursive: true);
              }
            } catch (_) {
              // 多文件清理可能已部分完成，保留已提交的移除状态。
              throw const FormatException(IkImpulseStrings.removeCleanupFailed);
            }
            return;
          }
          try {
            // 已开始的异步准备完成后清理，避免移除后又写回应用副本。
            await _assetPreparations[item.digest]?.then<void>(
              (_) {},
              onError: (Object _) {},
            );
            final file = await _file(item);
            if (await file.exists()) await file.delete();
          } catch (_) {
            await save(previous.toMap());
            if (mounted) state = previous;
            rethrow;
          }
        }
      });

  Future<void> restoreBuiltIns() => _serialize(() async {
    final next = IkImpulseLibraryState(
      imported: state.imported,
      nextId: state.nextId,
    ).withBundledAssets(bundledAssets);
    await save(next.toMap());
    if (mounted) state = next;
  });
}
