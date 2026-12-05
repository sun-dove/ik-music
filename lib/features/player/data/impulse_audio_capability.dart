import '../../../l10n/ik_impulse_strings.dart';

class ImpulsePreset {
  const ImpulsePreset({
    required this.id,
    required this.name,
    required this.author,
  });

  final int id;
  final String name, author;
}

const impulsePresets = <ImpulsePreset>[
  ImpulsePreset(id: 0, name: IkImpulseStrings.clearName, author: 'Sakura'),
  ImpulsePreset(
    id: 35,
    name: IkImpulseStrings.srsName,
    author: IkImpulseStrings.viperAuthor,
  ),
  ImpulsePreset(
    id: 109,
    name: IkImpulseStrings.truStudioName,
    author: IkImpulseStrings.viperAuthor,
  ),
  ImpulsePreset(
    id: 211,
    name: IkImpulseStrings.kugouM1Name,
    author: IkImpulseStrings.viperAuthor,
  ),
  ImpulsePreset(id: 255, name: IkImpulseStrings.xhifiName, author: 'Archy'),
  ImpulsePreset(
    id: 4371,
    name: IkImpulseStrings.kirinName,
    author: IkImpulseStrings.ultrasoundAuthor,
  ),
  ImpulsePreset(
    id: 5895,
    name: IkImpulseStrings.naturalHifiName,
    author: IkImpulseStrings.ultrasoundAuthor,
  ),
  ImpulsePreset(
    id: 6347,
    name: IkImpulseStrings.crazyHifiName,
    author: IkImpulseStrings.mokeAuthor,
  ),
  ImpulsePreset(
    id: 5741,
    name: IkImpulseStrings.cinemaName,
    author: IkImpulseStrings.deletedAccountAuthor,
  ),
];

ImpulsePreset impulsePresetById(int id) => impulsePresets.firstWhere(
  (preset) => preset.id == id,
  orElse: () => impulsePresets.first,
);

class ImpulseSettings {
  const ImpulseSettings({this.enabled = false, this.presetId = 0});

  final bool enabled;
  final int presetId;

  ImpulseSettings copyWith({bool? enabled, int? presetId}) => ImpulseSettings(
    enabled: enabled ?? this.enabled,
    presetId: presetId ?? this.presetId,
  );

  Map<String, Object> toMap() => {
    'enabled': enabled,
    if (presetId != 0) 'presetId': presetId,
  };

  factory ImpulseSettings.fromMap(Object? value) {
    final id = value is Map ? value['presetId'] : null;
    return ImpulseSettings(
      enabled: value is Map && value['enabled'] == true,
      presetId: id is int ? impulsePresetById(id).id : 0,
    );
  }

  factory ImpulseSettings.fromLibraryMap(
    Object? value,
    bool Function(int) hasImportedPreset,
  ) {
    final id = value is Map ? value['presetId'] : null;
    if (id is int && id < 0) {
      return hasImportedPreset(id)
          ? ImpulseSettings(
              enabled: value is Map && value['enabled'] == true,
              presetId: id,
            )
          : const ImpulseSettings();
    }
    return ImpulseSettings.fromMap(value);
  }
}

class ImpulseProcessingReport {
  const ImpulseProcessingReport({
    required this.requestId,
    required this.processedFrames,
    this.enabled = false,
    this.sampleRate = 0,
    this.delayMicroseconds = 0,
    this.transitioning = false,
    this.presetId = 0,
    this.error,
  });

  final int requestId, processedFrames, sampleRate, delayMicroseconds, presetId;
  final bool enabled, transitioning;
  final String? error;
}

/// 独立附加能力，原播放器接口和其他音效设置保持原有契约。
abstract interface class ImpulseAudioCapable {
  Future<bool> supportsImpulseAudio();
  Future<void> applyImpulseAudio(ImpulseSettings settings, int requestId);
  Future<ImpulseProcessingReport> readImpulseAudio();
}

/// 新预设单独发现，旧版 Clear 后端无需实现此接口。
abstract interface class ImpulsePresetCapable {
  Future<bool> supportsImpulsePresets();
}

/// 文件导入通过独立能力发现，旧内置预设接口可继续使用。
abstract interface class ImpulseImportCapable {
  Future<bool> supportsImpulseImports();
  Future<void> importImpulseFile(int presetId, String path);
  Future<void> removeImportedImpulse(int presetId);
}

/// Windows VPF 配置单独探测，已有脉冲导入后端保持原有行为。
abstract interface class VpfImportCapable {
  Future<bool> supportsVpfImports();
  Future<void> importVpfFile(int presetId, String path, {String? impulsePath});
  Future<void> removeImportedVpf(int presetId);
}

abstract interface class KugouBuiltinEffectCapable {
  Future<void> importKugouBuiltin(int presetId, int effectType);
}

class VpfImportException extends FormatException {
  VpfImportException(this.code) : super(vpfImportErrorMessage(code));

  final int code;
}

String vpfImportErrorMessage(int code) => switch (code) {
  1 => IkImpulseStrings.vpfReadFailed,
  2 => IkImpulseStrings.vpfInvalid,
  3 => IkImpulseStrings.vpfModulesUnsupported,
  4 => IkImpulseStrings.vpfResourceLimit,
  5 => IkImpulseStrings.vpfInvalidValues,
  6 => IkImpulseStrings.idConflict,
  7 => IkImpulseStrings.vpfImpulseRequired,
  _ => IkImpulseStrings.vpfPrepareFailed,
};

String impulseImportErrorMessage(int code) => switch (code) {
  1 => IkImpulseStrings.importReadFailed,
  2 => IkImpulseStrings.importInvalid,
  3 => IkImpulseStrings.importSupportedFormats,
  4 => IkImpulseStrings.importTooLarge,
  5 => IkImpulseStrings.importInvalidValues,
  6 => IkImpulseStrings.importMemoryUnavailable,
  _ => IkImpulseStrings.importFailedRetry,
};
