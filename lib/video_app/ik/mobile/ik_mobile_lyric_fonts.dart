import '../../../l10n/ik_lyrics_style_strings.dart';

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../ios/ios_ui_capabilities.dart';
import '../../windows/windows_appearance.dart';
import '../ik_single_font_preview.dart';
import 'ik_mobile_preview.dart';

const ikMobileAppFontPreference = 'ik.mobile.app.font';

/// 随包 SC 单字面字体；用户选择的文件复制到应用私有目录，供下次启动使用。
class IkMobileLyricFonts {
  IkMobileLyricFonts(this.box);

  final Box? box;
  static const pingFangFamily = ikSingleFontFamily;
  static const pingFangAsset = 'assets/fonts/PingFangSC-Regular.otf';
  static const bundled = {
    pingFangFamily: pingFangAsset,
    IkLyricsStyleStrings.sansChinese:
        'assets/lyrics-fonts/NotoSansSC-Regular.otf',
    IkLyricsStyleStrings.serifChinese:
        'assets/lyrics-fonts/NotoSerifSC-Regular.otf',
  };
  static const _stored = 'ik.mobile.lyrics.fonts.v1';
  static final _id = RegExp(r'^YueyinLyric_([0-9a-f]{64})$');
  static final _registered = <String>{};
  static final _loading = <String, Future<void>>{};
  static final _imports = <String, Future<void>>{};

  Map<String, String> get labels {
    if (ikFixedFont) {
      return const {pingFangFamily: IkLyricsStyleStrings.pingFang};
    }
    final saved = box?.get(_stored);
    return {
      for (final family in bundled.keys)
        if ((!ikSingleFontPreview && !ikIosUiEnabled) ||
            family == pingFangFamily)
          family: family == pingFangFamily
              ? IkLyricsStyleStrings.pingFang
              : family,
      if (saved is Map)
        for (final entry in saved.entries)
          if (entry.key is String &&
              _id.hasMatch(entry.key as String) &&
              entry.value is String)
            entry.key as String: entry.value as String,
    };
  }

  String? resolveFamily(String? family) {
    if (ikFixedFont) return pingFangFamily;
    if ((ikAndroidFontImport || ikIosUiEnabled) &&
        family != null &&
        bundled.containsKey(family)) {
      return pingFangFamily;
    }
    return family;
  }

  String? get appFamily {
    final saved = box?.get(ikMobileAppFontPreference);
    final family = saved is String ? resolveFamily(saved) : null;
    if (family != null &&
        ((!ikAndroidFontImport && !ikIosUiEnabled) ||
            family.isEmpty ||
            manages(family))) {
      return family;
    }
    return ikSingleFontPreview || ikAndroidPagePreviewEnabled || ikIosUiEnabled
        ? pingFangFamily
        : null;
  }

  bool isReady(String family) => _registered.contains(resolveFamily(family));
  bool manages(String family) =>
      ikFixedFont ||
      (ikIosUiEnabled
          ? family == pingFangFamily
          : bundled.containsKey(family)) ||
      _id.hasMatch(family);

  Future<File> _file(String family) async {
    if (!_id.hasMatch(family)) {
      throw const FormatException(IkLyricsStyleStrings.fontRecordInvalid);
    }
    final support = await getApplicationSupportDirectory();
    return File(
      p.join(
        support.path,
        'lyrics-fonts',
        '${_id.firstMatch(family)![1]}.font',
      ),
    );
  }

  Future<void> ensure(String family) {
    family = resolveFamily(family)!;
    if (isReady(family)) return Future.value();
    return _loading.putIfAbsent(family, () async {
      try {
        final asset = bundled[family];
        final Uint8List bytes;
        if (asset == null) {
          bytes = await (await _file(family)).readAsBytes();
        } else {
          final data = await rootBundle.load(asset);
          bytes = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
        }
        await WindowsAppearance.registerFontBytes(bytes, family);
        _registered.add(family);
      } finally {
        unawaited(_loading.remove(family));
      }
    });
  }

  /// 原生浮窗与 Flutter 使用同一份已验证的字体。
  Future<File> nativeFile(String family) async {
    family = resolveFamily(family)!;
    await ensure(family);
    final asset = bundled[family];
    if (asset == null) return _file(family);
    final support = await getApplicationSupportDirectory();
    final file = File(p.join(support.path, 'lyrics-fonts', p.basename(asset)));
    if (!await file.exists()) {
      final data = await rootBundle.load(asset);
      await file.parent.create(recursive: true);
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
    }
    return file;
  }

  Future<String?> pick() async {
    final result = await FilePicker.pickFiles(type: FileType.any);
    final picked = result?.files.single;
    if (picked == null) return null;
    if (picked.path == null) {
      throw const FormatException(IkLyricsStyleStrings.pickedFontUnavailable);
    }
    final source = File(picked.path!);
    try {
      return await importFile(source, picked.name);
    } finally {
      // 安卓文件选择器返回 cache/file_picker 下的临时副本。
      if (ikAndroidFontImport && Platform.isAndroid) {
        try {
          final cache = await getTemporaryDirectory();
          final pickerCache = p.join(
            await cache.resolveSymbolicLinks(),
            'file_picker',
          );
          if (p.isWithin(pickerCache, await source.resolveSymbolicLinks())) {
            await source.delete();
          }
        } on FileSystemException {
          // 系统可以提前清理临时副本。
        }
      }
    }
  }

  Future<String> importFile(File source, String name) async {
    final extension = p.extension(name).toLowerCase();
    if (extension == '.ttc' || extension == '.otc') {
      throw const FormatException(
        IkLyricsStyleStrings.fontCollectionUnsupported,
      );
    }
    if (!const {'.otf', '.ttf'}.contains(extension)) {
      throw const FormatException(IkLyricsStyleStrings.selectFontFile);
    }
    if (await source.length() > 64 * 1024 * 1024) {
      throw const FormatException(IkLyricsStyleStrings.fontFileTooLarge);
    }
    final bytes = await source.readAsBytes();
    if (bytes.length >= 4 &&
        ByteData.sublistView(bytes).getUint32(0) == 0x74746366) {
      throw const FormatException(
        IkLyricsStyleStrings.fontCollectionUnsupported,
      );
    }
    final family = 'YueyinLyric_${sha256.convert(bytes)}';
    final pending = _imports.putIfAbsent(
      family,
      () => _storeImport(bytes, family, name),
    );
    try {
      await pending;
    } finally {
      if (identical(_imports[family], pending)) {
        unawaited(_imports.remove(family));
      }
    }
    return family;
  }

  Future<void> _storeImport(Uint8List bytes, String family, String name) async {
    if (!isReady(family)) {
      await WindowsAppearance.registerFontBytes(bytes, family);
      _registered.add(family);
    }
    final file = await _file(family);
    await file.parent.create(recursive: true);
    if (!await file.exists()) {
      final partial = File('${file.path}.part');
      try {
        await partial.writeAsBytes(bytes, flush: true);
        await partial.rename(file.path);
      } finally {
        if (await partial.exists()) await partial.delete();
      }
    }
    final imports = {...labels}
      ..removeWhere((key, _) => bundled.containsKey(key));
    imports[family] = p.basenameWithoutExtension(name);
    await box!.put(_stored, imports);
  }
}
