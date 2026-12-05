import '../../../l10n/ik_impulse_strings.dart';

import 'package:flutter/services.dart';

import 'impulse_audio_capability.dart';

class AndroidImpulseAudio
    implements ImpulseAudioCapable, ImpulsePresetCapable, ImpulseImportCapable {
  static const _channel = MethodChannel('ik.music/impulse');

  @override
  Future<bool> supportsImpulseAudio() async {
    try {
      return await _channel.invokeMethod<bool>('supports') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> supportsImpulsePresets() async {
    try {
      return await _channel.invokeMethod<bool>('supportsPresets') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<bool> supportsImpulseImports() async {
    try {
      return await _channel.invokeMethod<bool>('supportsImports') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> importImpulseFile(int presetId, String path) async {
    try {
      final code = await _channel.invokeMethod<int>('importFile', {
        'presetId': presetId,
        'path': path,
      });
      if (code != 0) {
        throw FormatException(impulseImportErrorMessage(code ?? -1));
      }
    } on PlatformException catch (error) {
      throw FormatException(error.message ?? IkImpulseStrings.importFailed);
    }
  }

  @override
  Future<void> removeImportedImpulse(int presetId) =>
      _channel.invokeMethod<void>('removeImported', {'presetId': presetId});

  @override
  Future<void> applyImpulseAudio(ImpulseSettings settings, int requestId) =>
      _channel.invokeMethod<void>('apply', {
        ...settings.toMap(),
        'requestId': requestId,
      });

  @override
  Future<ImpulseProcessingReport> readImpulseAudio() async {
    final report = await _channel.invokeMapMethod<String, Object?>('read');
    return ImpulseProcessingReport(
      requestId: (report?['requestId'] as num?)?.toInt() ?? -1,
      processedFrames: (report?['processedFrames'] as num?)?.toInt() ?? 0,
      enabled: report?['enabled'] == true,
      sampleRate: (report?['sampleRate'] as num?)?.toInt() ?? 0,
      delayMicroseconds: (report?['delayMicroseconds'] as num?)?.toInt() ?? 0,
      transitioning: report?['transitioning'] == true,
      presetId: (report?['presetId'] as num?)?.toInt() ?? 0,
      error: report?['error'] as String?,
    );
  }
}
