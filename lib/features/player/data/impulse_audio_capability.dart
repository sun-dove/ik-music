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
  ImpulsePreset(id: 0, name: 'Clear 音效', author: 'Sakura'),
  ImpulsePreset(id: 35, name: 'SRS 3D音效', author: '蝰蛇音效'),
  ImpulsePreset(id: 109, name: 'TruStadio Pro环绕音效', author: '蝰蛇音效'),
  ImpulsePreset(id: 211, name: '酷狗M1耳机音效', author: '蝰蛇音效'),
  ImpulsePreset(id: 255, name: 'XHIFI音效Pro', author: 'Archy'),
  ImpulsePreset(id: 4371, name: '麒麟音效·中华有为', author: '超声巨无霸'),
  ImpulsePreset(id: 5895, name: '然音-原声HiFi', author: '超声巨无霸'),
  ImpulsePreset(id: 6347, name: '疯狂HiFi', author: '魔客'),
  ImpulsePreset(id: 5741, name: '全景Sound™临场影院', author: '帐号已注销'),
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
  1 => '无法读取 VPF 配置或配套脉冲文件',
  2 => 'VPF 配置损坏或版本不支持',
  3 => '这份 VPF 包含尚未支持的模块或参数',
  4 => 'VPF 配置或配套脉冲超过资源限制',
  5 => 'VPF 配置包含无效数值',
  6 => '音效编号已被其他配置使用，请重新添加',
  7 => '这份 VPF 需要配套的 WAV 或 IRS 脉冲文件',
  _ => 'VPF 音效准备失败，请重新选择',
};

String impulseImportErrorMessage(int code) => switch (code) {
  1 => '无法读取音效文件，请重新选择',
  2 => '音效文件损坏或 WAV 数据不完整',
  3 => '支持单声道或双声道的 PCM、浮点 WAV/IRS 音效文件',
  4 => '音效文件过大，请选择长度不超过 10 秒的脉冲文件',
  5 => '音效文件包含无效数值或全部静音',
  6 => '音效准备所需内存不足，请关闭部分音效后重试',
  _ => '音效文件导入失败，请重新选择',
};
