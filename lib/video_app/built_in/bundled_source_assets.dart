import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as hashes;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../l10n/ik_local_lx_strings.dart';
import '../lx_source/lx_source.dart';

class IkBundledSource {
  const IkBundledSource({
    required this.sourceKey,
    required this.name,
    required this.version,
    required this.relativeFile,
    required this.byteLength,
    required this.sha256,
    this.publicSourceKey,
  });
  final String sourceKey, name, version, relativeFile, sha256;
  final int byteLength;
  final String? publicSourceKey;
}

class IkBundledSourceManifest {
  const IkBundledSourceManifest({
    required this.productVersion,
    required this.productBuild,
    required this.sources,
  });
  final String productVersion;
  final int productBuild;
  final List<IkBundledSource> sources;
}

/// 固定资产入口；空清单是有效公共包，不回退扫描任何伴随目录。
class IkBundledSourceAssets {
  IkBundledSourceAssets({AssetBundle? bundle}) : bundle = bundle ?? rootBundle;
  static const root = 'assets/bundled-sources';
  static const maxScriptBytes = 1024 * 1024;
  final AssetBundle bundle;

  Future<List<int>> _read(String path, int limit) async {
    final data = await bundle.load(path);
    if (data.lengthInBytes > limit) {
      throw const LxSourceException('size', IkLocalLxStrings.oversizedFile);
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  Future<IkBundledSourceManifest> loadManifest() async {
    try {
      final bytes = await _read('$root/manifest.json', 128 * 1024);
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: false));
      if (decoded is! Map ||
          decoded['schemaVersion'] != 1 ||
          decoded['productVersion'] is! String ||
          !RegExp(r'^\d+\.\d+\.\d+$')
              .hasMatch(decoded['productVersion'] as String) ||
          decoded['productBuild'] is! int ||
          (decoded['productBuild'] as int) < 1 ||
          decoded['sources'] is! List) {
        throw _invalidManifest;
      }
      final rows = decoded['sources'] as List;
      if (rows.length > 64) throw _invalidManifest;
      final keys = <String>{}, hashes = <String>{}, aliases = <String>{};
      final sources = <IkBundledSource>[];
      var total = 0;
      for (final row in rows) {
        if (row is! Map) throw _invalidManifest;
        final key = row['sourceKey'],
            name = row['name'],
            version = row['version'];
        final hash = row['sha256'], length = row['byteLength'];
        final alias = row['publicSourceKey'];
        if (key is! String ||
            !RegExp(r'^bundled:[a-z0-9][a-z0-9._-]{0,79}$').hasMatch(key) ||
            !keys.add(key) ||
            name is! String ||
            name.trim().isEmpty ||
            name.length > 160 ||
            version is! String ||
            version.length > 160 ||
            hash is! String ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
            !hashes.add(hash) ||
            length is! int ||
            length < 1 ||
            length > maxScriptBytes ||
            row['relativeFile'] != 'scripts/$hash.js' ||
            (alias != null &&
                (alias is! String ||
                    !RegExp(r'^pdone:[a-z0-9]+$').hasMatch(alias) ||
                    !aliases.add(alias)))) {
          throw _invalidManifest;
        }
        total += length;
        sources.add(
          IkBundledSource(
            sourceKey: key,
            name: name,
            version: version,
            relativeFile: row['relativeFile'] as String,
            byteLength: length,
            sha256: hash,
            publicSourceKey: alias as String?,
          ),
        );
      }
      if (total > 8 * maxScriptBytes) throw _invalidManifest;
      return IkBundledSourceManifest(
        productVersion: decoded['productVersion'] as String,
        productBuild: decoded['productBuild'] as int,
        sources: List.unmodifiable(sources),
      );
    } on LxSourceException {
      rethrow;
    } catch (_) {
      throw _invalidManifest;
    }
  }

  /// 返回原始文本（含原有BOM）；此接口不释放文件、不写用户设置。
  Future<String> readScript(IkBundledSource source) async {
    if (source.relativeFile != 'scripts/${source.sha256}.js' ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(source.sha256)) {
      throw _invalidPath;
    }
    List<int> bytes;
    try {
      bytes = await _read('$root/${source.relativeFile}', maxScriptBytes);
    } on LxSourceException {
      rethrow;
    } catch (_) {
      throw _invalidPath;
    }
    if (bytes.length != source.byteLength ||
        hashes.sha256.convert(bytes).toString() != source.sha256) {
      throw const LxSourceException(
        'integrity',
        IkLocalLxStrings.integrityMismatch,
      );
    }
    String script;
    try {
      // 前缀防止 UTF8 decoder 隐式吞掉 BOM，去单个 BOM 仅在导入兼容比较时进行。
      script = utf8.decode([32, ...bytes], allowMalformed: false).substring(1);
    } on FormatException {
      throw const LxSourceException(
        'invalidEncoding',
        IkLocalLxStrings.invalidEncoding,
      );
    }
    final header = script.startsWith('\uFEFF') ? script.substring(1) : script;
    String? field(String key) =>
        RegExp('^\\s*(?:\\*|//)?\\s*@$key\\s+([^\\r\\n]+)', multiLine: true)
            .firstMatch(header)
            ?.group(1)
            ?.replaceFirst(RegExp(r'\s*\*/\s*$'), '')
            .trim();
    if (field('name') != source.name ||
        (field('version') ?? '') != source.version ||
        header.trimLeft().startsWith('<')) {
      throw _invalidManifest;
    }
    return script;
  }

  /// 仅在明确受控目录中释放已核验原始字节，不接受通用 file URI 导入。
  Future<File> materialize(IkBundledSource source, Directory directory) async {
    final script = await readScript(source);
    final type = await FileSystemEntity.type(
      directory.path,
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.directory) {
      throw _invalidPath;
    }
    await directory.create(recursive: true);
    final resolved = await directory.resolveSymbolicLinks();
    final file = File(p.join(resolved, '${source.sha256}.js'));
    if (!p.isWithin(resolved, file.path)) throw _invalidPath;
    final fileType = await FileSystemEntity.type(file.path, followLinks: false);
    if (fileType == FileSystemEntityType.file) {
      final existing = await file.readAsBytes();
      if (existing.length != source.byteLength ||
          hashes.sha256.convert(existing).toString() != source.sha256) {
        throw const LxSourceException(
          'integrity',
          IkLocalLxStrings.integrityMismatch,
        );
      }
      return file;
    }
    if (fileType != FileSystemEntityType.notFound) throw _invalidPath;
    await file.writeAsBytes(utf8.encode(script), flush: true);
    return file;
  }

  static const _invalidManifest = LxSourceException(
    'metadata',
    IkLocalLxStrings.invalidManifest,
  );
  static const _invalidPath = LxSourceException(
    'path',
    IkLocalLxStrings.invalidPath,
  );
}
