import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 仅 iPhone 的正式入口注入同一份音频会话状态。
final iosPlaybackMixProvider = ChangeNotifierProvider<IosPlaybackMix?>(
  (ref) => null,
);

class IosPlaybackMix extends ChangeNotifier {
  IosPlaybackMix({
    required this.readPreference,
    required this.save,
    this.configure = _configure,
    this.readSystem = _readSystem,
  });

  final bool Function() readPreference;
  final Future<void> Function(bool) save;
  final Future<void> Function(bool) configure;
  final Future<bool> Function() readSystem;
  bool? enabled;
  bool busy = false;
  String? issue;

  static Future<void> _configure(bool allow) async {
    final session = await AudioSession.instance;
    await session.configure(
      const AudioSessionConfiguration.music().copyWith(
        avAudioSessionCategoryOptions: allow
            ? AVAudioSessionCategoryOptions.mixWithOthers
            : AVAudioSessionCategoryOptions.none,
      ),
    );
  }

  static Future<bool> _readSystem() async {
    final native = AVAudioSession();
    if (await native.category != AVAudioSessionCategory.playback) {
      throw StateError('系统尚未进入音乐播放模式');
    }
    return (await native.categoryOptions).contains(
      AVAudioSessionCategoryOptions.mixWithOthers,
    );
  }

  Future<void> _apply(bool value) async {
    await configure(value);
    if (await readSystem() != value) throw StateError('系统未应用所选状态');
  }

  Future<void> restore() => _change(readPreference(), persist: false);

  Future<void> setEnabled(bool value) => _change(value, persist: true);

  Future<void> _change(bool value, {required bool persist}) async {
    if (busy) return;
    busy = true;
    issue = null;
    final previous = enabled ?? false;
    notifyListeners();
    var saving = false;
    try {
      await _apply(value);
      if (persist) {
        saving = true;
        await save(value);
      }
      enabled = value;
    } catch (_) {
      issue = saving ? '同时播放设置未能保存。' : '系统未能切换同时播放。';
      try {
        await _apply(previous);
        enabled = previous;
      } catch (_) {
        try {
          enabled = await readSystem();
        } catch (_) {
          enabled = null;
        }
        issue = '$issue 请重试。';
      }
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
